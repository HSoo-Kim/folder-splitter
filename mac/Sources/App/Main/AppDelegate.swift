import AppKit
import Carbon.HIToolbox

/// Command-line options. Unknown `-Flag value` pairs (from LaunchServices/Xcode) are skipped.
struct LaunchOptions {
    var sessionURL: URL?
    var indexRoots: [String] = []
    var indexStore: URL?
    var indexDisabled = false
    var qaOutput: URL?
    var language: AppLanguage?
    /// QA: read releases from this feed (a file:// URL) instead of GitHub.
    var updateFeed: URL?
    /// QA: treat this folder as a Dropbox root as well as the real ones.
    var dropboxRoot: URL?
    /// UI checks: keep windows outside every display (see OffscreenWindows).
    var offscreen = false
    /// With --offscreen: where `kill -USR1` writes window images (see OffscreenCapture).
    var captureDirectory: URL?
    var folders: [URL] = []

    static func parse(_ arguments: [String]) -> LaunchOptions {
        var options = LaunchOptions()
        var index = 1
        func value() -> String? {
            index += 1
            return index < arguments.count ? arguments[index] : nil
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--session": options.sessionURL = value().map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            case "--index-root": if let root = value() { options.indexRoots.append((root as NSString).expandingTildeInPath) }
            case "--index-store": options.indexStore = value().map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            case "--no-index": options.indexDisabled = true
            case "--qa": options.qaOutput = value().map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            case "--language": options.language = value().flatMap(AppLanguage.parse)
            case "--update-feed": options.updateFeed = value().flatMap { URL(string: $0) }
            case "--offscreen": options.offscreen = true
            case "--capture-dir": options.captureDirectory = value().map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            case "--dropbox-root": options.dropboxRoot = value().map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            default:
                if argument.hasPrefix("-psn_") { break }
                if argument.hasPrefix("-") { index += 1; break }   // -NSSomething YES
                if let url = PathText.resolve(argument, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) {
                    options.folders.append(url)
                }
            }
            index += 1
        }
        return options
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, AppCommands, NSMenuItemValidation {
    private(set) var windowControllers: [MainWindowController] = []
    private weak var lastKeyWindow: MainWindowController?
    private var options = LaunchOptions()
    private var search: PathSearchService?
    private var session: SessionCoordinator!
    private var launched = false
    /// Open/reveal requests that arrived before the first window existed.
    private var pending: [(urls: [URL], reveal: Bool)] = []
    private var indexStarted = false
    private var terminationSignal: DispatchSourceSignal?
    private var statusItem: NSStatusItem?

    var frontController: MainWindowController? {
        (NSApp.keyWindow?.windowController as? MainWindowController)
            ?? (NSApp.mainWindow?.windowController as? MainWindowController)
            ?? lastKeyWindow ?? windowControllers.last
    }

    // MARK: Launch

    func applicationWillFinishLaunching(_ notification: Notification) {
        let events = NSAppleEventManager.shared()
        // "Reveal in Finder" from other apps once Folder Splitter is the default file viewer.
        events.setEventHandler(self, andSelector: #selector(handleReveal(_:reply:)),
                               forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(kAEMakeObjectsVisible))
        events.setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                               forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        options = LaunchOptions.parse(CommandLine.arguments)
        if options.offscreen { OffscreenWindows.install(captureDirectory: options.captureDirectory) }
        if let root = options.dropboxRoot {
            CloudStatusReader.dropboxRootsOverride = [root] + CloudStatusReader.configuredDropboxRoots()
        }
        session = SessionCoordinator(url: options.sessionURL ?? SessionStore.defaultURL)
        SessionCoordinator.shared = session
        if let language = options.language {
            var forced = SettingsStore.shared.settings
            forced.language = language
            SettingsStore.shared.load(forced)
        }
        let settings = SettingsStore.shared.settings
        applyAppearance(settings)

        let roots = options.indexRoots.isEmpty ? ["/"] : options.indexRoots
        let storeURL = options.indexStore
            ?? (options.sessionURL.map { $0.deletingPathExtension().appendingPathExtension("search.index") })
            ?? PathSearchService.defaultStoreURL
        let search = PathSearchService(roots: roots, storeURL: storeURL, excludedFolders: settings.searchExcludedFolders)
        self.search = search
        AppServices.shared = AppServices(search: search, fileOperations: FileOperationCenter(),
                                         favorites: session.favorites, history: session.visits,
                                         viewMemory: session.views, savedGroups: session.savedGroups,
                                         sftp: session.sftpWorkspace)
        installHooks(search)
        applyMenuBarStatusItem(enabled: settings.keepRunningInMenuBar)
        NSApp.mainMenu = MainMenu.build()
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        session.windowsProvider = { [weak self] in self?.windowControllers.map(\.snapshot) ?? [] }

        if options.qaOutput == nil, settings.restoreSessionOnLaunch, !session.restoredWindows.isEmpty {
            for snapshot in session.restoredWindows { addWindow(MainWindowController(snapshot: snapshot)) }
        } else if pending.isEmpty && options.folders.isEmpty {
            addWindow(MainWindowController(snapshot: nil))
        }
        launched = true
        if !options.folders.isEmpty { pending.append((options.folders, false)) }
        flushPending(activate: false)   // launched with folders: LaunchServices decides activation
        for controller in windowControllers { controller.showWindow(nil) }
        if let warning = session.loadWarning { frontController?.showNotice(warning) }
        if options.qaOutput == nil && !options.offscreen {
            AppInstallLocation.showNoticeIfNeeded()
        }

        // QA runs never reach the network; they check updates only against a feed they provide.
        if options.qaOutput == nil || options.updateFeed != nil {
            UpdateController.shared.start(feed: options.updateFeed)
        }
        if options.qaOutput == nil {
            GlobalHotKey.shared.apply(settings.globalHotKey) { [weak self] in self?.toggleFromHotKey() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)), name: .settingsDidChange, object: nil)

        // `kill` / launchd stop requests quit like ⌘Q, so the session is saved.
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination.setEventHandler { NSApp.terminate(nil) }
        termination.resume()
        terminationSignal = termination

        if let output = options.qaOutput {
            QAHarness.run(output: output)
        } else if !settings.hasShownWelcome {
            WelcomeWindowController.present { [weak self] in
                SettingsStore.shared.update { $0.hasShownWelcome = true }
                self?.startIndexIfEnabled()
            }
        } else {
            startIndexIfEnabled()
        }
    }

    private func installHooks(_ search: PathSearchService) {
        UIHooks.showInfo = { InfoWindows.show(for: $0) }
        UIHooks.presentBulkRename = { BulkRenameSheetController.present(for: $0, in: $1) }
        UIHooks.openPreviewWindow = { PreviewWindows.open($0) }
        UIHooks.presentSftpProfileEditor = { [weak self] profile, window, onSaved in
            guard let workspace = self?.session.sftpWorkspace else { return }
            if let onSaved {
                SftpProfileSheetController.present(editing: profile, workspace: workspace, in: window, onSave: onSaved)
            } else {
                SftpProfileSheetController.presentAndSave(editing: profile, workspace: workspace, in: window) { [weak self] saved in
                    guard let self, let front = self.frontController ?? self.windowControllers.first else { return }
                    let root = workspace.rootPath(for: saved.alias) ?? (saved.startPath == "." ? "/" : saved.startPath)
                    if let url = LocationURL.sftpURL(alias: saved.alias, posixPath: root)
                        ?? LocationURL.sftpURL(alias: saved.alias, posixPath: "/") {
                        front.open(url, disposition: .newTab(activate: true), from: front.activePane)
                    }
                }
            }
        }
        UIHooks.presentSftpTransfer = { [weak self] request, window, completion in
            let workspace = self?.session.sftpWorkspace
            SftpTransferSheetController.present(request: request, workspace: workspace, in: window) { [weak self] summary in
                completion?(summary)
                guard let self, summary.transferredCount > 0 || summary.createdDestinationFolder else { return }
                self.refreshWindowsAfterRemoteChange(alias: request.destinationAlias, directory: request.destinationDirectory)
            }
        }
        UIHooks.openSftpTextEditor = { [weak self] alias, posixPath in
            guard let self else { return }
            let workspace = self.session.sftpWorkspace
            _ = SftpTextEditorWindowController.open(
                alias: alias,
                posixPath: posixPath,
                workspace: workspace,
                parentWindow: self.frontController?.window,
                onPublished: { [weak self] publishedAlias, parentPath in
                    self?.refreshWindowsAfterRemoteChange(alias: publishedAlias, directory: parentPath)
                }
            )
        }
        UIHooks.openSftpLocalAutoSave = { [weak self] alias, posixPath in
            guard let self else { return }
            _ = SftpSyncCoordinator.shared.open(
                alias: alias,
                posixPath: posixPath,
                workspace: self.session.sftpWorkspace,
                parentWindow: self.frontController?.window
            )
        }
        SftpSyncCoordinator.shared.onPublished = { [weak self] alias, parentPath in
            self?.refreshWindowsAfterRemoteChange(alias: alias, directory: parentPath)
        }
        UIHooks.presentExtractDialog = { archive, window, completion in
            ExtractSheetController.present(archive: archive, in: window, completion: completion)
        }
        UIHooks.presentCustomColors = { window in
            CustomColorsSheetController.present(in: window)
        }
        UIHooks.presentRestoreFavorites = { window in
            RestoreFavoritesSheetController.present(in: window)
        }
        SettingsHooks.rebuildSearchIndex = { [weak search] in search?.rebuild() }
        SettingsHooks.searchDeniedPaths = { [weak search] in search?.deniedPaths ?? [] }
        SettingsHooks.searchDefaultExclusions = PathSearchService.defaultExclusions
    }

    private func refreshWindowsAfterRemoteChange(alias: String?, directory: String) {
        for controller in windowControllers {
            for pane in controller.allPanes {
                if let alias {
                    if let browser = pane.currentSftpBrowser,
                       browser.location.alias.caseInsensitiveCompare(alias) == .orderedSame,
                       browser.location.path == directory {
                        browser.reload()
                    }
                } else if let folder = pane.currentFolder,
                          folder.isFileURL,
                          folder.standardizedFileURL.path == URL(fileURLWithPath: directory).standardizedFileURL.path {
                    pane.currentList?.reloadPreservingState()
                }
            }
        }
    }

    func startIndexIfEnabled() {
        guard !options.indexDisabled, SettingsStore.shared.settings.searchIndexEnabled, !indexStarted else { return }
        indexStarted = true
        search?.start()
    }

    private func applyAppearance(_ settings: AppSettings) {
        if settings.themeID == ThemeCatalog.systemID {
            switch settings.appearance {
            case .system: NSApp.appearance = nil
            case .light: NSApp.appearance = NSAppearance(named: .aqua)
            case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        } else {
            let palette = ThemeCatalog.palette(
                for: settings.themeID,
                customAccentHex: settings.customAccentHex,
                customBackgroundHex: settings.customBackgroundHex,
                systemIsDark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            )
            NSApp.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        }
    }

    private func applyMenuBarStatusItem(enabled: Bool) {
        guard options.qaOutput == nil else { return }
        if enabled {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.button?.image = NSImage(systemSymbolName: "rectangle.split.2x2", accessibilityDescription: "Folder Splitter")
                item.button?.toolTip = "Folder Splitter"
                statusItem = item
            }
            rebuildStatusItemMenu()
        } else if let existing = statusItem {
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
        }
    }

    private func rebuildStatusItemMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: tr("Show Folder Splitter", "Folder Splitter 보기", "显示 Folder Splitter", "Folder Splitter を表示")) { [weak self] in
            self?.showFromMenuBar()
        })
        menu.addItem(ClosureMenuItem(title: uiText("New window")) { [weak self] in
            self?.newWindow(nil)
            NSApp.bringForward()
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: tr("Quit Folder Splitter", "Folder Splitter 종료", "退出 Folder Splitter", "Folder Splitter を終了")) {
            NSApp.terminate(nil)
        })
        statusItem.menu = menu
    }

    private func showFromMenuBar() {
        NSApp.unhide(nil)
        NSApp.bringForward()
        if windowControllers.isEmpty { reopenLastWindow() }
        else { frontController?.window?.makeKeyAndOrderFront(nil) }
    }

    @objc private func settingsChanged(_ note: Notification) {
        let settings = SettingsStore.shared.settings
        guard let old = note.userInfo?["old"] as? AppSettings else { return }
        if old.appearance != settings.appearance
            || old.themeID != settings.themeID
            || old.customBackgroundHex != settings.customBackgroundHex
            || old.customAccentHex != settings.customAccentHex {
            applyAppearance(settings)
        }
        if old.language != settings.language {
            if let code = settings.language.appleLanguageCode {
                UserDefaults.standard.set([code], forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            }
            NSApp.mainMenu = MainMenu.build()
            rebuildStatusItemMenu()
        }
        if old.showServerDotfiles != settings.showServerDotfiles {
            session.sftpWorkspace.showDotfiles = settings.showServerDotfiles
        }
        if old.keepRunningInMenuBar != settings.keepRunningInMenuBar {
            applyMenuBarStatusItem(enabled: settings.keepRunningInMenuBar)
        }
        if old.globalHotKey != settings.globalHotKey {
            GlobalHotKey.shared.apply(settings.globalHotKey) { [weak self] in self?.toggleFromHotKey() }
        }
        if old.searchExcludedFolders != settings.searchExcludedFolders {
            search?.setExcludedFolders(settings.searchExcludedFolders)
        }
        if old.searchIndexEnabled != settings.searchIndexEnabled {
            if settings.searchIndexEnabled { startIndexIfEnabled() }
            else { search?.stop(); indexStarted = false }
        }
    }

    // MARK: Lifecycle

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if SftpSyncCoordinator.shared.hasActiveSessions {
            _ = SftpSyncCoordinator.shared.revealActiveSessionForQuitGuard()
            return .terminateCancel
        }
        let runningLocal = AppServices.shared?.fileOperations.hasRunningOperations == true
        let runningSftp = AppServices.shared?.sftp?.hasActiveTransfers == true
        guard runningLocal || runningSftp else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = tr("A transfer is still in progress", "전송이 아직 진행 중입니다",
                               "传输仍在进行中", "転送がまだ進行中です")
        alert.informativeText = tr("Quitting now will stop file operations. Files being copied or moved may be incomplete.",
                                   "지금 종료하면 파일 작업이 중단됩니다. 복사하거나 이동 중인 파일이 완전하지 않을 수 있습니다.",
                                   "现在退出将停止文件操作。正在复制或移动的文件可能不完整。",
                                   "今終了するとファイル操作が中断されます。コピーまたは移動中のファイルが不完全になる可能性があります。")
        alert.addButton(withTitle: tr("Don’t Quit", "종료하지 않음", "不退出", "終了しない"))
        let quit = alert.addButton(withTitle: tr("Stop and Quit", "중단하고 종료", "停止并退出", "中止して終了"))
        quit.keyEquivalent = ""
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if windowControllers.isEmpty { reopenLastWindow() }
        else if !flag { frontController?.showWindow(nil) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        session?.sftpWorkspace.dispose()
        session?.saveNow()
        search?.stop(savingWithin: 2)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func addWindow(_ controller: MainWindowController) {
        controller.onChange = { [weak self] in self?.session.scheduleSave() }
        windowControllers.append(controller)
        if launched { controller.showWindow(nil) }
        session.scheduleSave()
    }

    func windowWillClose(_ controller: MainWindowController) {
        session.lastClosedWindow = controller.snapshot
        windowControllers.removeAll { $0 === controller }
        session.scheduleSave()
    }

    func windowBecameKey(_ controller: MainWindowController) { lastKeyWindow = controller }

    private func reopenLastWindow() {
        let snapshot = session.lastClosedWindow
        session.lastClosedWindow = nil
        addWindow(MainWindowController(snapshot: snapshot))
        windowControllers.last?.showWindow(nil)
    }

    // MARK: Windows

    @objc func newWindow(_ sender: Any?) {
        let folder = frontController?.activePane.currentFolder
        newWindow(folder: folder, selecting: [])
    }

    func newWindow(folder: URL?, selecting: [URL]) {
        let controller = MainWindowController(snapshot: nil, initialFolder: folder)
        cascade(controller)
        addWindow(controller)
        if !selecting.isEmpty { controller.activePane.currentList?.select(selecting) }
    }

    /// A tab torn off its window (or moved with "Move to New Window").
    func openWindow(with tab: TabState, at screenPoint: NSPoint? = nil) {
        openWindow(with: [tab], group: nil, at: screenPoint)
    }

    /// One or more tabs (optionally as a tab group) opened in a new window.
    func openWindow(with tabs: [TabState], group: TabGroupSnapshot? = nil, at screenPoint: NSPoint? = nil) {
        guard !tabs.isEmpty else { return }
        let paneID = UUID()
        let groups = group.map { [$0] } ?? []
        let snapshot = WindowSnapshot(frame: nil, layout: .pane(paneID),
                                      panes: [PaneSnapshot(id: paneID, tabs: tabs.map(\.snapshot),
                                                           selectedTab: 0, tabGroups: groups)],
                                      activePane: paneID, isFullScreen: false)
        let controller = MainWindowController(snapshot: snapshot)
        if let screenPoint, let window = controller.window {
            let size = frontController?.window?.frame.size ?? window.frame.size
            window.setFrame(NSRect(x: screenPoint.x - 120, y: screenPoint.y - size.height + 20, width: size.width, height: size.height), display: false)
        } else {
            cascade(controller)
        }
        addWindow(controller)
    }

    private func cascade(_ controller: MainWindowController) {
        guard let front = frontController?.window, let window = controller.window else { return }
        window.setFrame(front.frame, display: false)
        window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: front.frame.minX, y: front.frame.maxY)))
    }

    func pane(_ id: UUID, inWindow number: Int) -> PaneController? {
        let controller = windowControllers.first { $0.window?.windowNumber == number }
        return controller?.panes[id] ?? windowControllers.lazy.compactMap { $0.panes[id] }.first
    }

    /// Finds any pane across ALL open windows (including hidden panes) that currently holds a
    /// live-linked tab group for `savedGroupID`, enforcing Windows' single live-link invariant.
    func findLiveSavedGroup(id savedGroupID: UUID) -> (window: MainWindowController, pane: PaneController)? {
        for controller in windowControllers {
            for pane in controller.allPanes where pane.hasSavedGroup(id: savedGroupID) {
                return (controller, pane)
            }
        }
        return nil
    }

    // MARK: Opening from outside

    func application(_ application: NSApplication, open urls: [URL]) {
        pending.append((urls, false))
        flushPending()
    }

    @objc private func handleReveal(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        pending.append((Self.fileURLs(in: event), true))
        flushPending()
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let components = URLComponents(string: text) else { return }
        let items = components.queryItems ?? []
        let paths = items.filter { $0.name == "path" }.compactMap(\.value)
        let urls = paths.compactMap { PathText.resolve($0) }
        guard !urls.isEmpty else { return }
        switch components.host {
        case "reveal":
            pending.append((urls, true))
            flushPending()
        case "open":
            let place = items.first { $0.name == "in" }?.value ?? "tab"
            guard launched, let front = frontController ?? windowControllers.first else {
                pending.append((urls, false))
                return
            }
            let disposition: OpenDisposition
            switch place {
            case "current": disposition = .current
            case "other": disposition = .otherPane
            case "right": disposition = .newPane(.right)
            case "below": disposition = .newPane(.bottom)
            case "window": disposition = .newWindow
            default: disposition = .newTab(activate: true)
            }
            for url in urls { front.open(url, disposition: disposition, from: nil) }
            NSApp.bringForward()
        default:
            break
        }
    }

    /// Services ▸ "Open in Folder Splitter" (Finder and other apps).
    @objc(openInFolderSplitter:userData:error:)
    func openInFolderSplitter(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return }
        pending.append((urls, false))
        flushPending()
    }

    /// `activate`: requests from other apps (reveal, open) bring Folder Splitter forward.
    private func flushPending(activate: Bool = true) {
        guard launched, !pending.isEmpty else { return }
        let requests = pending
        pending = []
        if windowControllers.isEmpty { addWindow(MainWindowController(snapshot: nil)) }
        guard let front = frontController else { return }
        for request in requests {
            if request.reveal {
                front.reveal(request.urls)
            } else {
                for url in request.urls { front.open(url, disposition: .newTab(activate: true), from: nil) }
            }
        }
        front.showWindow(nil)
        if activate { NSApp.bringForward() }
    }

    private static func fileURLs(in event: NSAppleEventDescriptor) -> [URL] {
        guard let direct = event.paramDescriptor(forKeyword: keyDirectObject) else { return [] }
        func url(from descriptor: NSAppleEventDescriptor) -> URL? {
            if let url = descriptor.fileURLValue { return url }
            return descriptor.coerce(toDescriptorType: typeFileURL)?.fileURLValue
        }
        if direct.descriptorType == typeAEList {
            guard direct.numberOfItems > 0 else { return [] }
            return (1...direct.numberOfItems).compactMap { direct.atIndex($0).flatMap(url(from:)) }
        }
        return url(from: direct).map { [$0] } ?? []
    }

    // MARK: Global shortcut

    private func toggleFromHotKey() {
        if NSApp.isActive, let window = frontController?.window, window.isVisible, window.isKeyWindow {
            NSApp.hide(nil)
            return
        }
        NSApp.unhide(nil)
        NSApp.bringForward()
        if windowControllers.isEmpty { reopenLastWindow() }
        else { frontController?.window?.makeKeyAndOrderFront(nil) }
    }

    // MARK: AppCommands

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.shared.show() }

    /// The standard About panel, credited like the Windows app.
    @objc func showAbout(_ sender: Any?) {
        let credits = NSMutableAttributedString(string: "Made by HSoo-Kim\n", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        credits.append(NSAttributedString(string: "github.com/HSoo-Kim", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: WindowFooterView.authorURL,
        ]))
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        credits.addAttribute(.paragraphStyle, value: centered, range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.bringForward()
    }

    @objc func checkForUpdates(_ sender: Any?) {
        Task { await UpdateController.shared.check(userInitiated: true) }
    }
    @objc func showShortcutHelp(_ sender: Any?) { ShortcutHelpWindowController.shared.show() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { true }
}
