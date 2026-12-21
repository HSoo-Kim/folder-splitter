import AppKit

/// One browser window: global toolbar | sidebar | panes | preview. Owns the pane layout,
/// active pane tracking, two-scope Undo/Redo close history, detached floating preview,
/// comparison column sync, and every window-spanning command.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, WindowCommands, NSMenuItemValidation,
                                  PaneLayoutViewDelegate, MainToolbarViewDelegate {
    static let maxPanes = 4

    private let rootController = NSViewController()
    private let mainToolbar = MainToolbarView(frame: .zero)
    private let topHoverStrip = TopHoverStripView(frame: .zero)
    private let splitController = NSSplitViewController()
    private let sidebar = SidebarViewController()
    private let preview = PreviewPaneController()
    private let workspace = NSViewController()
    private let layoutView = PaneLayoutView(frame: .zero)
    private let notice = NoticeView()
    private let footer = WindowFooterView(frame: .zero)
    private var workspaceContainer: NSView?
    private var updateNotice: UpdateNoticeView?
    private var sidebarItem: NSSplitViewItem!
    private var previewItem: NSSplitViewItem!
    private var splitTopConstraint: NSLayoutConstraint?
    private var detachedPreviewWindow: PreviewDockableWindowController?

    private(set) var panes: [UUID: PaneController] = [:]
    /// Stable slot order (also of hidden panes), so pane 1 stays first when layouts change.
    private var paneOrder: [UUID] = []
    private(set) var layout: PaneLayoutTree
    private var activePaneID: UUID
    /// Most recently active first; "the other pane" is the first visible entry that isn't active.
    private var paneMRU: [UUID] = []
    private var closeHistory = CloseHistory()
    private var lastOpen: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    var onChange: (() -> Void)?

    init(snapshot: WindowSnapshot?, initialFolder: URL? = nil) {
        let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 640, height: 420)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Palette.canvas
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.collectionBehavior.insert(.fullScreenPrimary)

        if let snapshot, !snapshot.panes.isEmpty {
            let restored = snapshot.panes.prefix(Self.maxPanes).map { PaneController(id: $0.id, snapshot: $0) }
            let valid = Set(restored.map(\.id))
            layout = snapshot.layout.normalized(keeping: valid) ?? .pane(restored[0].id)
            let visible = layout.panes
            activePaneID = snapshot.activePane.flatMap { visible.contains($0) ? $0 : nil } ?? visible[0]
            for pane in restored { panes[pane.id] = pane }
            paneOrder = restored.map(\.id)
        } else {
            let pane = PaneController()
            pane.addTab(folder: initialFolder ?? FileManager.default.homeDirectoryForCurrentUser)
            layout = .pane(pane.id)
            activePaneID = pane.id
            panes[pane.id] = pane
            paneOrder = [pane.id]
        }
        let active = activePaneID
        paneMRU = [active] + paneOrder.filter { $0 != active }
        super.init(window: window)
        window.onKeyEquivalent = { [weak self] event in
            self?.handleWindowKeyEquivalent(event) ?? false
        }
        for pane in panes.values { pane.windowController = self }
        window.delegate = self
        buildContent()
        if let frame = snapshot?.frame, frame.count == 4,
           NSScreen.screens.contains(where: { $0.visibleFrame.intersects(NSRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])) }) {
            window.setFrame(NSRect(x: frame[0], y: frame[1], width: max(frame[2], 640), height: max(frame[3], 420)), display: false)
        } else {
            let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
            window.setContentSize(NSSize(width: min(1280, visible.width - 80), height: min(820, visible.height - 60)))
            window.center()
        }
        if OffscreenWindows.enabled { window.setFrameOrigin(OffscreenWindows.origin) }
        if UserDefaults.standard.object(forKey: "NSSplitView Subview Frames FolderSplitter.MainSplit") == nil,
           !sidebarItem.isCollapsed {
            window.layoutIfNeeded()
            splitController.splitView.setPosition(CGFloat(SettingsStore.shared.settings.sidebarWidth), ofDividerAt: 0)
        }
        applyLayout(animated: false)
        activatePane(panes[activePaneID]!, force: true)
        applyToolbarPinLayout(animated: false)
        refreshToolbarState()
        installObservers()
        if snapshot?.isFullScreen == true {
            DispatchQueue.main.async { [weak window] in window?.toggleFullScreen(nil) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Building

    private func buildContent() {
        let settings = SettingsStore.shared.settings
        layoutView.delegate = self

        let container = ThemedCanvasView()
        layoutView.translatesAutoresizingMaskIntoConstraints = false
        notice.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(layoutView)
        container.addSubview(footer)
        container.addSubview(notice)
        NSLayoutConstraint.activate([
            layoutView.topAnchor.constraint(equalTo: container.topAnchor),
            layoutView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            layoutView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            layoutView.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: WindowFooterView.height),
            notice.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            notice.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -Metrics.xl - Metrics.statusBarHeight),
            notice.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -Metrics.xl * 2),
        ])
        workspaceContainer = container
        workspace.view = container

        // Wire Sidebar callbacks
        sidebar.navigator = self
        sidebar.showsFolderTree = settings.showFolderTree
        sidebar.onOpenSavedGroup = { [weak self] saved, inNewWindow in
            self?.openSavedGroup(saved, inNewWindow: inNewWindow)
        }
        sidebar.onOpenServer = { [weak self] profile, disposition in
            self?.openServer(profile, disposition: disposition)
        }
        sidebar.onShowServersMenu = { [weak self] profile, anchorView in
            self?.showServersMenu(profile: profile, relativeTo: anchorView)
        }
        sidebar.onServerProfileMenu = { [weak self] profile in
            guard let self else { return nil }
            return SftpMenus.buildProfileSubmenu(for: profile, context: self.makeSftpMenuContext())
        }
        sidebar.onSearchServer = { [weak self] alias in
            guard let self else { return }
            self.activePane.activate()
            self.activePane.addressBar.beginScopedServerSearch(alias: alias)
        }
        sidebar.onTransferToServer = { [weak self] profile, urls in
            self?.transferURLs(urls, toServer: profile)
        }

        // Wire Preview detach/dock hooks
        preview.onDetachRequested = { [weak self] in
            self?.detachPreviewPane()
        }
        preview.onDockRequested = { [weak self] in
            self?.redockPreviewPane()
        }

        sidebarItem = NSSplitViewItem(viewController: sidebar)
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = !settings.showSidebar
        let workspaceItem = NSSplitViewItem(viewController: workspace)
        workspaceItem.minimumThickness = 320
        previewItem = NSSplitViewItem(viewController: preview)
        previewItem.minimumThickness = 220
        previewItem.maximumThickness = 900
        previewItem.canCollapse = true
        previewItem.isCollapsed = !settings.showPreview
        splitController.splitViewItems = [sidebarItem, workspaceItem, previewItem]
        splitController.splitView.autosaveName = "FolderSplitter.MainSplit"

        // Root view hosting MainToolbarView (pinned or auto-hide overlay) + splitController
        let rootView = ThemedCanvasView()
        rootController.view = rootView
        rootController.addChild(splitController)

        mainToolbar.delegate = self
        topHoverStrip.onHoverChanged = { [weak self] inside in
            self?.mainToolbar.handleTopEdgeHover(inside: inside)
        }

        let splitView = splitController.view
        for sub in [splitView, topHoverStrip, mainToolbar] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(sub)
        }

        let topConstraint = splitView.topAnchor.constraint(
            equalTo: rootView.safeAreaLayoutGuide.topAnchor,
            constant: settings.pinToolbar ? MainToolbarView.barHeight : 0
        )
        splitTopConstraint = topConstraint

        NSLayoutConstraint.activate([
            mainToolbar.topAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.topAnchor),
            mainToolbar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            mainToolbar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            mainToolbar.heightAnchor.constraint(equalToConstant: MainToolbarView.barHeight),

            topHoverStrip.topAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.topAnchor),
            topHoverStrip.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            topHoverStrip.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            topHoverStrip.heightAnchor.constraint(equalToConstant: 8),

            topConstraint,
            splitView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])

        contentViewController = rootController
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .settingsDidChange, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.settingsChanged(note) }
        })
        observers.append(nc.addObserver(forName: .updateStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUpdateNotice() }
        })
    }

    private func applyToolbarPinLayout(animated: Bool) {
        let pinned = SettingsStore.shared.settings.pinToolbar
        topHoverStrip.isHidden = pinned
        let targetTop: CGFloat = pinned ? MainToolbarView.barHeight : 0
        if animated && !Motion.reduceMotion {
            Motion.animate(response: Motion.quickResponse, {
                self.splitTopConstraint?.animator().constant = targetTop
            })
        } else {
            splitTopConstraint?.constant = targetTop
        }
        if pinned {
            mainToolbar.isHidden = false
            mainToolbar.alphaValue = 1
        } else {
            mainToolbar.hideOverlayImmediately()
            mainToolbar.isHidden = true
            mainToolbar.alphaValue = 0
        }
    }

    private func refreshToolbarState() {
        let settings = SettingsStore.shared.settings
        let preset = layout.shape.flatMap { PaneLayoutPreset(rawValue: $0.rawValue) } ?? .one
        let state = MainToolbarState(
            isPinned: settings.pinToolbar,
            showSidebar: settings.showSidebar,
            showFolderTree: settings.showFolderTree,
            showPreview: settings.showPreview,
            activeLayout: preset,
            visiblePaneCount: visiblePaneCount,
            canUndoClose: closeHistory.canUndo,
            canRedoClose: closeHistory.canRedo,
            canCloseTab: !activePane.tabs.isEmpty || visiblePaneCount > 1
        )
        mainToolbar.apply(state)
    }

    // MARK: MainToolbarViewDelegate

    func mainToolbar(_ toolbar: MainToolbarView, didTogglePin pinned: Bool) {
        SettingsStore.shared.update { $0.pinToolbar = pinned }
    }

    func mainToolbar(_ toolbar: MainToolbarView, didSelectLayout preset: PaneLayoutPreset) {
        apply(preset)
    }

    func mainToolbarWorkspacesMenu(_ toolbar: MainToolbarView) -> NSMenu? {
        WorkspaceMenu.make()
    }

    func mainToolbarDidRequestUndoClose(_ toolbar: MainToolbarView) {
        undoClosedTab(nil)
    }

    func mainToolbarDidRequestRedoClose(_ toolbar: MainToolbarView) {
        redoClosedTab(nil)
    }

    func mainToolbar(_ toolbar: MainToolbarView, didChangeOverlayVisibility visible: Bool) {
        guard !SettingsStore.shared.settings.pinToolbar else {
            mainToolbar.isHidden = false
            mainToolbar.alphaValue = 1
            return
        }
        if visible {
            mainToolbar.isHidden = false
            Motion.animate(response: Motion.quickResponse, {
                self.mainToolbar.animator().alphaValue = 1
            })
        } else {
            Motion.animate(response: Motion.quickResponse, {
                self.mainToolbar.animator().alphaValue = 0
            }, completion: { [weak self] in
                guard let self, !SettingsStore.shared.settings.pinToolbar, self.mainToolbar.alphaValue == 0 else { return }
                self.mainToolbar.isHidden = true
            })
        }
    }

    // MARK: Panes

    var activePane: PaneController { panes[activePaneID]! }
    var visiblePaneCount: Int { layout.panes.count }
    var allPanes: [PaneController] { paneOrder.compactMap { panes[$0] } }
    var visiblePanes: [PaneController] { layout.panes.compactMap { panes[$0] } }

    func activatePane(_ pane: PaneController, force: Bool = false) {
        guard force || pane.id != activePaneID, layout.panes.contains(pane.id) else { return }
        activePaneID = pane.id
        paneMRU.removeAll { $0 == pane.id }
        paneMRU.insert(pane.id, at: 0)
        for other in panes.values { other.isActive = other.id == pane.id }
        layoutView.setActivePane(activePaneID)
        activePaneChanged()
    }

    func otherPane(of pane: PaneController) -> PaneController? {
        if let local = paneMRU.lazy.filter({ $0 != pane.id && self.layout.panes.contains($0) }).first.flatMap({ panes[$0] }) {
            return local
        }
        guard let controllers = (NSApp.delegate as? AppDelegate)?.windowControllers else { return nil }
        return controllers.first(where: { $0 !== self && ($0.window?.isVisible ?? false) })?.activePane
    }

    private func applyLayout(animated: Bool) {
        let visible = layout.panes
        for (index, id) in visible.enumerated() {
            panes[id]?.number = index + 1
            panes[id]?.canClose = visible.count > 1
        }
        layoutView.apply(layout, animated: animated)
        layoutView.setActivePane(activePaneID)
        if !visible.contains(activePaneID), let first = visible.first, let pane = panes[first] {
            activatePane(pane, force: true)
        }
        updateComparisonColumns()
        refreshToolbarState()
        for pane in visiblePanes where pane.isViewLoaded { pane.refreshCommandBars() }
        notifyChange()
    }

    /// Auto-toggles the 3-column comparison layout (Name / Size / Date modified) across all local
    /// panes whenever at least one visible pane shows an `sftp://` tab.
    private func updateComparisonColumns() {
        let hasRemote = visiblePanes.contains { $0.isShowingRemoteTab }
        for pane in allPanes {
            pane.setComparisonColumnsEnabled(hasRemote)
        }
    }

    /// Splits `pane` on `edge` with a new empty pane. Returns nil at the four-pane limit.
    @discardableResult
    func split(_ pane: PaneController, edge: SplitEdge) -> PaneController? {
        guard visiblePaneCount < Self.maxPanes else {
            showNotice(tr("Up to four panes fit in a window.", "한 윈도우에서 영역을 최대 4개까지 사용할 수 있습니다.",
                          "一个窗口最多可容纳 4 个窗格。", "1 つのウィンドウには最大 4 つのペインを配置できます。"))
            NSSound.beep()
            return nil
        }
        if panes.count >= Self.maxPanes, let hidden = paneOrder.first(where: { !layout.panes.contains($0) }) {
            discardHiddenPane(hidden)
        }
        let newPane = PaneController()
        newPane.windowController = self
        panes[newPane.id] = newPane
        let index = (paneOrder.firstIndex(of: pane.id) ?? paneOrder.count - 1) + 1
        paneOrder.insert(newPane.id, at: min(index, paneOrder.count))
        paneMRU.append(newPane.id)
        layout = layout.splitting(pane.id, with: newPane.id, edge: edge)
        applyLayout(animated: true)
        return newPane
    }

    private func discardHiddenPane(_ id: UUID) {
        guard let pane = panes[id] else { return }
        for (index, tab) in pane.snapshot.tabs.enumerated() {
            closeHistory.push(.tab(paneID: id, index: index, tab: tab))
        }
        panes[id] = nil
        paneOrder.removeAll { $0 == id }
        paneMRU.removeAll { $0 == id }
    }

    /// Closes a pane. Its tabs go into the close history with it, so one ⇧⌘T brings the pane
    /// back where it was, tabs included. Closing the last pane closes the window.
    func close(_ pane: PaneController) {
        guard visiblePaneCount > 1, let after = layout.removing(pane.id) else {
            window?.performClose(nil)
            return
        }
        closeHistory.push(.pane(pane: pane.snapshot, layoutBefore: layout, layoutAfter: after))
        removePane(pane.id)
        layout = after
        if let next = paneMRU.first(where: { after.panes.contains($0) }).flatMap({ panes[$0] }) {
            activatePane(next, force: true)
        }
        applyLayout(animated: true)
        refreshReopenStates()
    }

    private func removePane(_ id: UUID) {
        panes[id]?.view.removeFromSuperview()
        panes[id] = nil
        paneOrder.removeAll { $0 == id }
        paneMRU.removeAll { $0 == id }
    }

    private func apply(_ preset: PaneLayoutPreset) {
        guard let shape = LayoutShape(rawValue: preset.rawValue) else { return }
        let count = shape.paneCount
        let keep = activePane.tabs.isEmpty
            ? (visiblePanes.first { !$0.tabs.isEmpty }?.id ?? activePaneID)
            : activePaneID
        var chosen = [keep] + paneOrder.filter { $0 != keep }
        while chosen.count < count {
            let pane = PaneController()
            pane.windowController = self
            panes[pane.id] = pane
            paneOrder.append(pane.id)
            paneMRU.append(pane.id)
            chosen.append(pane.id)
        }
        chosen = Array(chosen.prefix(count))
        let ordered = paneOrder.filter { chosen.contains($0) }
        layout = PaneLayoutTree.preset(shape, panes: ordered)
        closeHistory.discardPaneRecords()
        if let pane = panes[keep] { activatePane(pane, force: true) }
        applyLayout(animated: true)
        refreshReopenStates()
    }

    // MARK: Opening & SFTP Integration

    func open(_ url: URL, disposition: OpenDisposition, from pane: PaneController?) {
        let source = pane ?? activePane
        let previous = lastOpen
        lastOpen = Task { @MainActor in
            let target = await LocationResolver.resolve(url)
            await previous?.value
            switch disposition {
            case .current:
                activatePane(source)
                source.navigate(to: target.folder, selecting: target.selection)
            case .newTab(let activate):
                source.addTab(folder: target.folder, selecting: target.selection, activate: activate)
            case .otherPane:
                openInOtherPane(target.folder, selecting: target.selection, from: source)
            case .newPane(let edge):
                if let created = split(source, edge: edge) {
                    activatePane(created)
                    created.addTab(folder: target.folder, selecting: target.selection)
                }
            case .newWindow:
                (NSApp.delegate as? AppDelegate)?.newWindow(folder: target.folder, selecting: target.selection)
            }
        }
    }

    func openInOtherPane(_ folder: URL, selecting: [URL], from pane: PaneController) {
        guard let other = otherPane(of: pane) ?? split(pane, edge: .right) else { return }
        other.windowController?.activatePane(other)
        other.show(folder, selecting: selecting)
        other.focusList()
    }

    func reveal(_ urls: [URL]) {
        guard let first = urls.first else { return }
        Task { @MainActor in
            let target = await LocationResolver.resolve(first)
            let extra = urls.dropFirst().filter {
                LocationURL.isLocal($0) && LocationURL.isLocal(target.folder)
                && $0.deletingLastPathComponent().standardizedFileURL == target.folder
            }
            activePane.show(target.folder, selecting: target.selection + extra)
            activePane.focusList()
        }
    }

    func searchPriorityRoots(from pane: PaneController) -> [String] {
        var roots: [String] = []
        if let folder = pane.currentFolder, LocationURL.isLocal(folder) { roots.append(folder.path) }
        for other in allPanes { roots += other.openLocalFolders.map(\.path) }
        roots += (AppServices.shared?.favorites.favorites ?? []).filter(LocationURL.isLocal(_:)).map(\.path)
        roots += (AppServices.shared?.history.frequentFolders ?? []).filter { !SftpPath.hasScheme($0) }
        var seen = Set<String>()
        return roots.filter { seen.insert($0).inserted }
    }

    private func openSavedGroup(_ saved: SavedGroup, inNewWindow: Bool) {
        let appDelegate = NSApp.delegate as? AppDelegate
        let existingLive = appDelegate?.findLiveSavedGroup(id: saved.id)

        if inNewWindow {
            let urls = saved.paths.compactMap { LocationURL.parse($0, isDirectory: true) }
            guard !urls.isEmpty else { return }
            let groupID = UUID()
            let tabs = urls.map { TabState(folder: $0, groupID: groupID) }
            // Single live-link invariant: if another window/pane already holds the live link,
            // open the new window's copy unlinked so two windows never fight over SavedGroupStore.
            let linkedID: UUID? = existingLive == nil ? saved.id : nil
            let snap = TabGroupSnapshot(id: groupID, name: saved.name, color: saved.color,
                                        savedID: linkedID, isCollapsed: false, start: 0, count: tabs.count)
            appDelegate?.openWindow(with: tabs, group: snap)
            return
        }

        // Search all visible panes, hidden panes, and other open windows for an existing live link.
        if let (ownerWindow, ownerPane) = existingLive {
            ownerWindow.window?.makeKeyAndOrderFront(nil)
            if ownerWindow.layout.panes.contains(ownerPane.id) {
                ownerWindow.activatePane(ownerPane)
                _ = ownerPane.focusSavedGroup(id: saved.id)
                ownerPane.focusList()
                return
            }
            // Existing linked group sits in a hidden pane of `ownerWindow`: move it into the active
            // visible pane if it fits, otherwise expand layout so the hidden pane is visible.
            if let groupID = ownerPane.tabGroupID(forSavedID: saved.id),
               let detached = ownerPane.detachGroup(groupID) {
                if ownerWindow.activePane.insertGroup(detached.group, tabs: detached.tabs, at: nil) {
                    ownerWindow.activatePane(ownerWindow.activePane)
                    _ = ownerWindow.activePane.focusSavedGroup(id: saved.id)
                    ownerWindow.activePane.focusList()
                    return
                }
                _ = ownerPane.insertGroup(detached.group, tabs: detached.tabs, at: nil)
            }
            ownerWindow.revealHiddenPane(ownerPane)
            _ = ownerPane.focusSavedGroup(id: saved.id)
            ownerPane.focusList()
            return
        }

        activePane.openSavedGroup(saved, linked: true)
        activePane.focusList()
    }

    private func revealHiddenPane(_ pane: PaneController) {
        guard !layout.panes.contains(pane.id) else {
            activatePane(pane)
            return
        }
        let targetCount = min(Self.maxPanes, max(visiblePaneCount + 1, (paneOrder.firstIndex(of: pane.id) ?? 0) + 1))
        let shape: LayoutShape
        switch targetCount {
        case 2: shape = .two
        case 3: shape = .threeTwoLeft
        default: shape = .four
        }
        var chosen = layout.panes
        if !chosen.contains(pane.id) {
            if chosen.count >= shape.paneCount {
                chosen[chosen.count - 1] = pane.id
            } else {
                chosen.append(pane.id)
            }
        }
        for id in paneOrder where chosen.count < shape.paneCount && !chosen.contains(id) {
            chosen.append(id)
        }
        let ordered = paneOrder.filter { chosen.contains($0) }
        layout = PaneLayoutTree.preset(shape, panes: ordered)
        closeHistory.discardPaneRecords()
        activatePane(pane, force: true)
        applyLayout(animated: true)
        refreshReopenStates()
    }

    private func openServer(_ profile: SftpProfile, disposition: OpenDisposition) {
        guard let workspace = AppServices.shared?.sftp else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !workspace.connectionState(for: profile.alias).isConnected {
                let ok = await SftpUIConnectionFlow.connect(alias: profile.alias, workspace: workspace, in: self.window)
                guard ok else { return }
            }
            let root = workspace.rootPath(for: profile.alias) ?? (profile.startPath == "." ? "/" : profile.startPath)
            guard let url = LocationURL.sftpURL(alias: profile.alias, posixPath: root)
                    ?? LocationURL.sftpURL(alias: profile.alias, posixPath: "/") else { return }
            self.open(url, disposition: disposition, from: self.activePane)
        }
    }

    private func transferURLs(_ urls: [URL], toServer profile: SftpProfile) {
        guard !urls.isEmpty, let workspace = AppServices.shared?.sftp else { return }
        Task { @MainActor [weak self] in
            guard let self, let window = self.window else { return }
            if !workspace.connectionState(for: profile.alias).isConnected {
                let ok = await SftpUIConnectionFlow.connect(alias: profile.alias, workspace: workspace, in: window)
                guard ok else { return }
            }
            let destDir = workspace.rootPath(for: profile.alias) ?? (profile.startPath == "." ? "/" : profile.startPath)
            let localSources = urls.filter(LocationURL.isLocal(_:)).map(\.standardizedFileURL.path)
            if !localSources.isEmpty {
                let req = SftpTransferRequest(sourceAlias: nil, sourcePaths: localSources,
                                              destinationAlias: profile.alias, destinationDirectory: destDir,
                                              direction: .upload)
                UIHooks.presentSftpTransfer?(req, window, nil)
                return
            }
            let remoteSources = urls.compactMap(LocationURL.sftpPath(from:))
            if let first = remoteSources.first {
                let sameServer = first.alias.caseInsensitiveCompare(profile.alias) == .orderedSame
                let req = SftpTransferRequest(sourceAlias: first.alias, sourcePaths: remoteSources.map(\.path),
                                              destinationAlias: profile.alias, destinationDirectory: destDir,
                                              direction: sameServer ? .sameServerCopy : .serverToServer)
                UIHooks.presentSftpTransfer?(req, window, nil)
            }
        }
    }

    private func makeSftpMenuContext() -> SftpMenuContext {
        let browser = activePane.currentSftpBrowser
        return SftpMenuContext(
            window: window,
            workspace: AppServices.shared?.sftp,
            activeBrowserLocation: browser?.location,
            activeBrowserCanTransfer: browser?.canTransfer ?? false,
            activeBrowserInTrash: browser?.inTrash ?? false,
            onOpenInNewTab: { [weak self] profile, rootPath in
                guard let self,
                      let url = LocationURL.sftpURL(alias: profile.alias, posixPath: rootPath)
                        ?? LocationURL.sftpURL(alias: profile.alias, posixPath: "/") else { return }
                self.activePane.addTab(folder: url, activate: true)
            },
            onSearchServer: { [weak self] alias in
                guard let self else { return }
                self.activePane.activate()
                self.activePane.addressBar.beginScopedServerSearch(alias: alias)
            }
        )
    }

    private func showServersMenu(profile: SftpProfile?, relativeTo anchorView: NSView) {
        let context = makeSftpMenuContext()
        let point = NSPoint(x: 0, y: anchorView.isFlipped ? anchorView.bounds.maxY : 0)
        if let profile {
            SftpMenus.showSingleServerMenu(for: profile, context: context, relativeTo: anchorView, at: point)
        } else {
            SftpMenus.showAllServersMenu(context: context, relativeTo: anchorView, at: point)
        }
    }

    // MARK: Preview Detach / Re-Dock

    private func detachPreviewPane() {
        guard detachedPreviewWindow == nil, let hostWindow = window else { return }
        let frame = preview.view.window.map { w in
            let rectInWin = preview.view.convert(preview.view.bounds, to: nil)
            let screenRect = w.convertToScreen(rectInWin)
            return NSRect(x: screenRect.minX - 18, y: screenRect.minY - 12,
                          width: max(360, screenRect.width), height: max(460, screenRect.height))
        } ?? NSRect(x: hostWindow.frame.maxX - 420, y: hostWindow.frame.minY + 40, width: 400, height: 560)

        let floating = PreviewDockableWindowController(
            initialFrame: frame,
            initialURLs: activePane.selectedURLs,
            pinned: preview.isPinned
        )
        floating.onDockRequested = { [weak self] in
            self?.redockPreviewPane()
        }
        floating.onMoveFinished = { [weak self] screenPoint in
            guard let self, let hostWindow = self.window else { return }
            let previewWidth = max(260, self.detachedPreviewWindow?.window?.frame.width ?? 340)
            if PreviewDockableWindowController.shouldDock(at: screenPoint, in: hostWindow, previewWidth: previewWidth) {
                self.redockPreviewPane()
            }
        }
        floating.onClose = { [weak self] in
            guard let self else { return }
            self.detachedPreviewWindow = nil
            SettingsStore.shared.update { $0.showPreview = false }
        }
        detachedPreviewWindow = floating
        previewItem.isCollapsed = true
        floating.showWindow(nil)
    }

    private func redockPreviewPane() {
        guard let floating = detachedPreviewWindow else { return }
        let pinned = floating.previewController.isPinned
        detachedPreviewWindow = nil
        floating.closeSilently()
        preview.setPinned(pinned)
        if !SettingsStore.shared.settings.showPreview {
            SettingsStore.shared.update { $0.showPreview = true }
        }
        Motion.animate({ self.previewItem.animator().isCollapsed = false })
        preview.show(activePane.selectedURLs)
    }

    private func pushSelectionToPreview(_ urls: [URL]) {
        if let floating = detachedPreviewWindow {
            floating.previewController.show(urls)
        } else if !previewItem.isCollapsed {
            preview.show(urls)
        }
    }

    // MARK: Pane callbacks

    func paneDidChange(_ pane: PaneController) {
        updateComparisonColumns()
        for other in visiblePanes where other !== pane && other.isViewLoaded {
            other.refreshCommandBars()
        }
        if pane.id == activePaneID { activePaneChanged() }
        refreshToolbarState()
        notifyChange()
    }

    func paneContentDidChange(_ pane: PaneController) {
        updateComparisonColumns()
        for other in visiblePanes where other !== pane && other.isViewLoaded {
            other.refreshCommandBars()
        }
        guard pane.id == activePaneID else { return }
        activePaneChanged()
    }

    func paneSelectionDidChange(_ pane: PaneController) {
        guard pane.id == activePaneID else { return }
        pushSelectionToPreview(pane.selectedURLs)
    }

    private func activePaneChanged() {
        let folder = activePane.currentFolder
        window?.title = folder == nil ? "Folder Splitter" : (activePane.selectedTab?.title ?? "Folder Splitter")
        window?.representedURL = folder.flatMap { LocationURL.isLocal($0) ? $0 : nil }
        sidebar.followActiveFolder(folder)
        pushSelectionToPreview(activePane.selectedURLs)
        refreshToolbarState()
    }

    private func notifyChange() { onChange?() }

    // MARK: Two-Scope Undo & Redo Close History

    func recordClosedTab(_ tab: TabSnapshot, pane: UUID, index: Int) {
        guard tab.path != nil else { return }
        closeHistory.push(.tab(paneID: pane, index: index, tab: tab))
        refreshReopenStates()
    }

    func recordClosedTabsBatch(_ tabs: [ClosedIndexedTab], pane: UUID) {
        guard !tabs.isEmpty else { return }
        closeHistory.push(.tabsBatch(paneID: pane, tabs: tabs))
        refreshReopenStates()
    }

    func recordClosedGroup(_ group: TabGroupSnapshot, tabs: [TabSnapshot], selectedMember: Int, pane: UUID) {
        guard !tabs.isEmpty else { return }
        closeHistory.push(.group(paneID: pane, group: group, tabs: tabs, selectedMember: selectedMember))
        refreshReopenStates()
    }

    func canReopenTab(in pane: UUID) -> Bool { closeHistory.canUndo(in: pane) }
    func canUndoClosedTab(in pane: UUID) -> Bool { closeHistory.canUndo(in: pane) }
    func canRedoClosedTab(in pane: UUID) -> Bool { closeHistory.canRedo(in: pane) }

    func reopenClosedTab(in pane: PaneController) { undoClosedTab(in: pane) }

    func undoClosedTab(in pane: PaneController) {
        guard let item = closeHistory.undo(in: pane.id) else { return }
        restore(item)
    }

    func redoClosedTab(in pane: PaneController) {
        guard let item = closeHistory.redo(in: pane.id) else { return }
        reclose(item)
    }

    @objc func reopenClosedTab(_ sender: Any?) { undoClosedTab(sender) }

    @objc func undoClosedTab(_ sender: Any?) {
        guard let item = closeHistory.undoGlobal() else { NSSound.beep(); return }
        restore(item)
    }

    @objc func redoClosedTab(_ sender: Any?) {
        guard let item = closeHistory.redoGlobal() else { NSSound.beep(); return }
        reclose(item)
    }

    private func restore(_ item: ClosedItem) {
        switch item {
        case .tab(let paneID, let index, let tab):
            let target = panes[paneID].flatMap { layout.panes.contains($0.id) ? $0 : nil } ?? activePane
            activatePane(target)
            target.addTab(folder: nil, at: index, history: tab)
        case .tabsBatch(let paneID, let batch):
            let target = panes[paneID].flatMap { layout.panes.contains($0.id) ? $0 : nil } ?? activePane
            activatePane(target)
            for entry in batch.sorted(by: { $0.index < $1.index }) {
                target.addTab(folder: nil, at: entry.index, history: entry.tab)
            }
        case .group(let paneID, let groupSnap, let tabSnaps, let selectedMember):
            let target = panes[paneID].flatMap { layout.panes.contains($0.id) ? $0 : nil } ?? activePane
            activatePane(target)
            let existingIDs = Set((AppServices.shared?.savedGroups?.groups ?? []).map(\.id))
            let alreadyLiveElsewhere = groupSnap.savedID.flatMap {
                (NSApp.delegate as? AppDelegate)?.findLiveSavedGroup(id: $0)
            } != nil
            let resolvedSavedID = SessionValidation.liveSavedID(
                groupSnap.savedID,
                existingSavedIDs: existingIDs,
                alreadyLiveElsewhere: alreadyLiveElsewhere
            )
            let restoredGroup = PaneTabGroup(id: groupSnap.id, name: groupSnap.name, color: groupSnap.color,
                                             savedID: resolvedSavedID, isCollapsed: false)
            let restoredTabs = tabSnaps.map { TabState(snapshot: $0, groupID: restoredGroup.id) }
            target.insertGroup(restoredGroup, tabs: restoredTabs, at: groupSnap.start, selectingMember: selectedMember)
        case .pane(let snapshot, let before, let after):
            guard visiblePaneCount < Self.maxPanes else { NSSound.beep(); break }
            let pane = PaneController(id: snapshot.id, snapshot: snapshot)
            pane.windowController = self
            panes[pane.id] = pane
            paneOrder.append(pane.id)
            if Self.sameStructure(layout, after) {
                layout = before
            } else {
                layout = layout.splitting(activePaneID, with: pane.id, edge: .right)
            }
            applyLayout(animated: true)
            activatePane(pane)
        }
        refreshReopenStates()
    }

    private func reclose(_ item: ClosedItem) {
        switch item {
        case .tab(let paneID, _, let tab):
            let target = panes[paneID] ?? allPanes.first { $0.tabs.contains { $0.id == tab.id } }
            target?.closeTabsWithoutHistory(ids: [tab.id])
        case .tabsBatch(let paneID, let batch):
            let ids = batch.map(\.tab.id)
            let target = panes[paneID] ?? activePane
            target.closeTabsWithoutHistory(ids: ids)
        case .group(let paneID, let groupSnap, let tabSnaps, _):
            let target = panes[paneID] ?? activePane
            target.closeGroupWithoutHistory(groupID: groupSnap.id, fallbackTabIDs: tabSnaps.map(\.id))
        case .pane(let snapshot, _, _):
            guard visiblePaneCount > 1, let pane = panes[snapshot.id],
                  let after = layout.removing(pane.id) else { break }
            removePane(pane.id)
            layout = after
            if let next = paneMRU.first(where: { after.panes.contains($0) }).flatMap({ panes[$0] }) {
                activatePane(next, force: true)
            }
            applyLayout(animated: true)
        }
        refreshReopenStates()
    }

    private func refreshReopenStates() {
        for pane in panes.values where pane.isViewLoaded { pane.refreshReopenState() }
        refreshToolbarState()
    }

    private static func sameStructure(_ a: PaneLayoutTree, _ b: PaneLayoutTree) -> Bool {
        switch (a, b) {
        case (.pane(let x), .pane(let y)): return x == y
        case (.split(let va, _, let fa, let sa), .split(let vb, _, let fb, let sb)):
            return va == vb && sameStructure(fa, fb) && sameStructure(sa, sb)
        default: return false
        }
    }

    // MARK: Tab & Group Moves

    func acceptTab(_ payload: TabDragPayload, into target: PaneController, at index: Int?,
                   joinGroup groupID: UUID? = nil) -> Bool {
        guard let source = (NSApp.delegate as? AppDelegate)?.pane(payload.paneID, inWindow: payload.windowNumber) else { return false }
        var seen = Set<UUID>()
        let allIDs = ([payload.tabID] + (payload.additionalTabIDs ?? [])).filter { seen.insert($0).inserted }
        if source === target {
            let destination = min(index ?? target.tabs.count, target.tabs.count)
            target.tabBar(target.tabBar, didMove: allIDs, to: destination, joinGroup: groupID)
            return true
        }
        guard target.tabs.count + allIDs.count <= PaneController.tabLimit else {
            showNotice(tr("A pane can hold up to 32 tabs.", "한 영역에서 탭을 최대 32개까지 열 수 있습니다.",
                          "每个窗格最多可打开 32 个标签页。", "1 つのペインには最大 32 個のタブを開けます。"))
            NSSound.beep()
            return false
        }
        if let groupID, !target.canAddToGroup(groupID, adding: allIDs.count) {
            showNotice(uiText("A group holds up to 12 tabs."))
            NSSound.beep()
            return false
        }
        let detached = source.detachTabs(allIDs)
        guard !detached.isEmpty else { return false }
        target.insert(detached, at: index, joinGroup: groupID)
        if let window = target.view.window { window.makeKeyAndOrderFront(nil) }
        activatePane(target)
        return true
    }

    func acceptGroup(_ payload: TabGroupDragPayload, into target: PaneController, at index: Int?) -> Bool {
        guard let source = (NSApp.delegate as? AppDelegate)?.pane(payload.paneID, inWindow: payload.windowNumber) else { return false }
        if source === target {
            target.tabBar(target.tabBar, didReorderGroup: payload.groupID, to: index ?? target.tabs.count)
            return true
        }
        guard let detached = source.detachGroup(payload.groupID), !detached.tabs.isEmpty else { return false }
        let ok = target.insertGroup(detached.group, tabs: detached.tabs, at: index)
        if ok {
            if let window = target.view.window { window.makeKeyAndOrderFront(nil) }
            activatePane(target)
        } else {
            _ = source.insertGroup(detached.group, tabs: detached.tabs, at: nil)
        }
        return ok
    }

    func moveTab(_ tabID: UUID, from source: PaneController, toNewPaneAt edge: SplitEdge) {
        moveTabs([tabID], from: source, toNewPaneAt: edge)
    }

    func moveTabs(_ tabIDs: [UUID], from source: PaneController, toNewPaneAt edge: SplitEdge) {
        guard let created = split(source, edge: edge) else { return }
        let detached = source.detachTabs(tabIDs)
        guard !detached.isEmpty else {
            close(created)
            return
        }
        created.insert(detached, at: nil)
        activatePane(created)
    }

    func moveTabsDisabledReason(_ tabIDs: [UUID], from source: PaneController, toPaneNumber paneNumber: Int) -> String? {
        if paneNumber == source.number {
            return tr("Current pane", "현재 영역", "当前窗格", "現在のペイン")
        }
        let visible = visiblePanes
        guard paneNumber >= 1, paneNumber <= visible.count else {
            return tr("Pane \(paneNumber) isn't open", "영역 \(paneNumber)이(가) 열려 있지 않음",
                      "窗格 \(paneNumber) 未打开", "ペイン \(paneNumber) は開いていません")
        }
        let target = visible[paneNumber - 1]
        if target.tabs.count + tabIDs.count > PaneController.tabLimit {
            return tr("Tab limit reached", "탭 제한 도달", "已达到标签页上限", "タブの上限に達しています")
        }
        return nil
    }

    func moveTabs(_ tabIDs: [UUID], from source: PaneController, toPaneNumber paneNumber: Int) {
        let visible = visiblePanes
        guard paneNumber >= 1, paneNumber <= visible.count else { return }
        let target = visible[paneNumber - 1]
        guard target !== source, target.tabs.count + tabIDs.count <= PaneController.tabLimit else {
            showNotice(tr("A pane can hold up to 32 tabs.", "한 영역에서 탭을 최대 32개까지 열 수 있습니다.",
                          "每个窗格最多可打开 32 个标签页。", "1 つのペインには最大 32 個のタブを開けます。"))
            NSSound.beep()
            return
        }
        let detached = source.detachTabs(tabIDs)
        guard !detached.isEmpty else { return }
        target.insert(detached, at: nil)
        activatePane(target)
    }

    func moveGroupDisabledReason(_ groupID: UUID, from source: PaneController, toPaneNumber paneNumber: Int) -> String? {
        if paneNumber == source.number {
            return tr("Current pane", "현재 영역", "当前窗格", "現在のペイン")
        }
        let visible = visiblePanes
        guard paneNumber >= 1, paneNumber <= visible.count else {
            return tr("Pane \(paneNumber) isn't open", "영역 \(paneNumber)이(가) 열려 있지 않음",
                      "窗格 \(paneNumber) 未打开", "ペイン \(paneNumber) は開いていません")
        }
        let target = visible[paneNumber - 1]
        let groupCount = source.tabs.filter { !$0.isPinned && $0.groupID == groupID }.count
        if target.tabs.count + groupCount > PaneController.tabLimit {
            return tr("Tab limit reached", "탭 제한 도달", "已达到标签页上限", "タブの上限に達しています")
        }
        return nil
    }

    func moveGroup(_ groupID: UUID, from source: PaneController, toPaneNumber paneNumber: Int) {
        let visible = visiblePanes
        guard paneNumber >= 1, paneNumber <= visible.count else { return }
        let target = visible[paneNumber - 1]
        guard target !== source, let detached = source.detachGroup(groupID), !detached.tabs.isEmpty else { return }
        if target.insertGroup(detached.group, tabs: detached.tabs, at: nil) {
            activatePane(target)
        } else {
            _ = source.insertGroup(detached.group, tabs: detached.tabs, at: nil)
        }
    }

    // MARK: Notices

    func showNotice(_ text: String) { notice.show(text) }

    // MARK: Update notice

    func refreshUpdateNotice() {
        let updates = UpdateController.shared
        let front = (NSApp.delegate as? AppDelegate)?.frontController === self
        let wanted = updates.wantsNotice && front && (window?.isVisible ?? false)
        guard let container = workspaceContainer else { return }
        if wanted, let release = updates.available {
            let card = updateNotice ?? {
                let card = UpdateNoticeView(frame: .zero)
                card.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(card)
                NSLayoutConstraint.activate([
                    card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Metrics.l),
                    card.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -Metrics.l),
                ])
                updateNotice = card
                card.alphaValue = 0
                container.layoutSubtreeIfNeeded()
                card.layer?.transform = CATransform3DMakeTranslation(0, -12, 0)
                return card
            }()
            card.configure(release, current: updates.current, installable: updates.canInstallAvailable)
            Motion.animate(response: Motion.standardResponse, {
                card.animator().alphaValue = 1
                card.layer?.transform = CATransform3DIdentity
            })
        } else if let card = updateNotice {
            updateNotice = nil
            Motion.animate(response: Motion.quickResponse, {
                card.animator().alphaValue = 0
                card.layer?.transform = CATransform3DMakeTranslation(0, -12, 0)
            }, completion: { card.removeFromSuperview() })
        }
    }

    // MARK: Compare

    func compare(from pane: PaneController) {
        guard let window,
              let left = pane.currentFolder, (LocationURL.isLocal(left) || LocationURL.isSFTP(left)),
              let other = otherPane(of: pane),
              let right = other.currentFolder, (LocationURL.isLocal(right) || LocationURL.isSFTP(right)) else { return }
        CompareSheetController.present(
            left: left,
            right: right,
            leftLabel: pane.selectedTab?.title,
            rightLabel: other.selectedTab?.title,
            leftPaneNumber: pane.number,
            rightPaneNumber: other.number,
            in: window
        ) { [weak pane, weak other] leftItems, rightItems in
            if !leftItems.isEmpty {
                pane?.currentList?.select(leftItems)
                pane?.currentSftpBrowser?.select(urls: leftItems)
            }
            if !rightItems.isEmpty {
                other?.currentList?.select(rightItems)
                other?.currentSftpBrowser?.select(urls: rightItems)
            }
        }
    }

    // MARK: Snapshot

    var snapshot: WindowSnapshot {
        let frame = window?.frame ?? .zero
        let isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        return WindowSnapshot(frame: [frame.minX, frame.minY, frame.width, frame.height],
                              layout: layout, panes: allPanes.map(\.snapshot), activePane: activePaneID,
                              isFullScreen: isFullScreen)
    }

    var workspaceSnapshot: (layout: PaneLayoutTree, panes: [PaneSnapshot], active: UUID) {
        (layout, visiblePanes.map(\.snapshot), activePaneID)
    }

    func load(_ workspace: Workspace) {
        for id in paneOrder { removePane(id) }
        let restored = workspace.panes.prefix(Self.maxPanes).map { PaneController(id: $0.id, snapshot: $0) }
        guard !restored.isEmpty else { return }
        for pane in restored {
            pane.windowController = self
            panes[pane.id] = pane
        }
        paneOrder = restored.map(\.id)
        layout = workspace.layout.normalized(keeping: Set(paneOrder)) ?? .pane(restored[0].id)
        let active = workspace.activePane.flatMap { layout.panes.contains($0) ? $0 : nil } ?? layout.panes[0]
        paneMRU = [active] + paneOrder.filter { $0 != active }
        closeHistory.discardPaneRecords()
        activePaneID = active
        applyLayout(animated: true)
        if let pane = panes[active] { activatePane(pane, force: true) }
    }

    // MARK: PaneLayoutViewDelegate

    func paneLayoutView(_ view: PaneLayoutView, viewFor pane: UUID) -> NSView {
        panes[pane]!.view
    }

    func paneLayoutView(_ view: PaneLayoutView, didChangeRatio ratio: Double, at path: [Int], animated: Bool) {
        layout = layout.settingRatio(ratio, at: path)
        layoutView.apply(layout, animated: animated)
        notifyChange()
    }

    func paneLayoutView(_ view: PaneLayoutView, canAccept payload: TabDragPayload, on pane: UUID, zone: DockZone) -> Bool {
        switch zone {
        case .center: return payload.paneID != pane
        case .edge: return visiblePaneCount < Self.maxPanes
        }
    }

    func paneLayoutView(_ view: PaneLayoutView, accept payload: TabDragPayload, on paneID: UUID, zone: DockZone) -> Bool {
        guard let target = panes[paneID] else { return false }
        switch zone {
        case .center:
            return acceptTab(payload, into: target, at: nil)
        case .edge(let edge):
            guard let created = split(target, edge: edge) else { return false }
            if acceptTab(payload, into: created, at: nil) { return true }
            close(created)
            return false
        }
    }

    func paneLayoutView(_ view: PaneLayoutView, canAcceptGroup payload: TabGroupDragPayload, on pane: UUID, zone: DockZone) -> Bool {
        switch zone {
        case .center: return payload.paneID != pane
        case .edge: return visiblePaneCount < Self.maxPanes
        }
    }

    func paneLayoutView(_ view: PaneLayoutView, acceptGroup payload: TabGroupDragPayload, on paneID: UUID, zone: DockZone) -> Bool {
        guard let target = panes[paneID] else { return false }
        switch zone {
        case .center:
            return acceptGroup(payload, into: target, at: nil)
        case .edge(let edge):
            guard let created = split(target, edge: edge) else { return false }
            if acceptGroup(payload, into: created, at: nil) { return true }
            close(created)
            return false
        }
    }

    // MARK: WindowCommands

    @objc func setPaneLayout(_ sender: Any?) {
        guard let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSToolbarItem)?.tag,
              let preset = PaneLayoutPreset(rawValue: tag) else { return }
        apply(preset)
    }

    @objc func equalizePanes(_ sender: Any?) {
        layout = layout.equalized()
        layoutView.apply(layout, animated: true)
        notifyChange()
    }

    @objc func focusNextPane(_ sender: Any?) { cyclePane(1) }
    @objc func focusPreviousPane(_ sender: Any?) { cyclePane(-1) }

    private func cyclePane(_ step: Int) {
        let visible = layout.panes
        guard visible.count > 1, let index = visible.firstIndex(of: activePaneID),
              let pane = panes[visible[(index + step + visible.count) % visible.count]] else { return }
        activatePane(pane)
        pane.focusList()
    }

    @objc func focusPane(_ sender: Any?) {
        guard let number = (sender as? NSMenuItem)?.tag else { return }
        let visible = layout.panes
        guard number >= 1, number <= visible.count, let pane = panes[visible[number - 1]] else {
            showNotice(tr("Pane \(number) isn't open.", "영역 \(number)이(가) 열려 있지 않습니다.",
                          "窗格 \(number) 未打开。", "ペイン \(number) は開いていません。"))
            return
        }
        activatePane(pane)
        pane.focusList()
    }

    @objc func closePane(_ sender: Any?) {
        guard visiblePaneCount > 1 else { return }
        close(activePane)
    }

    @objc func toggleSidebar(_ sender: Any?) { SettingsStore.shared.update { $0.showSidebar.toggle() } }
    @objc func toggleFolderTree(_ sender: Any?) { SettingsStore.shared.update { $0.showFolderTree.toggle() } }
    @objc func togglePreview(_ sender: Any?) { SettingsStore.shared.update { $0.showPreview.toggle() } }
    @objc func toggleStatusBar(_ sender: Any?) { SettingsStore.shared.update { $0.showStatusBar.toggle() } }
    @objc func toggleHiddenFiles(_ sender: Any?) { SettingsStore.shared.update { $0.showHiddenFiles.toggle() } }
    @objc func toggleFilenameExtensions(_ sender: Any?) { SettingsStore.shared.update { $0.showAllExtensions.toggle() } }
    @objc func toggleFoldersFirst(_ sender: Any?) { SettingsStore.shared.update { $0.foldersFirst.toggle() } }
    @objc func toggleCommandBar(_ sender: Any?) { SettingsStore.shared.update { $0.showCommandBar.toggle() } }
    @objc func toggleVerticalSeparators(_ sender: Any?) { SettingsStore.shared.update { $0.showVerticalSeparators.toggle() } }
    @objc func toggleHighlightSortedColumn(_ sender: Any?) { SettingsStore.shared.update { $0.highlightSortedColumn.toggle() } }
    @objc func togglePinToolbar(_ sender: Any?) { SettingsStore.shared.update { $0.pinToolbar.toggle() } }

    @objc func toggleDetailsPane(_ sender: Any?) {
        SettingsStore.shared.update {
            if $0.showPreview && $0.showPreviewDetails {
                $0.showPreviewDetails = false
            } else {
                $0.showPreview = true
                $0.showPreviewDetails = true
            }
        }
    }

    @objc func selectTheme(_ sender: Any?) {
        guard let themeID = (sender as? NSMenuItem)?.representedObject as? String else { return }
        SettingsStore.shared.update { $0.themeID = themeID }
    }

    @objc func openCustomColors(_ sender: Any?) {
        guard let window else { return }
        UIHooks.presentCustomColors?(window)
    }

    @objc func selectActivePaneColor(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String,
              let color = PaneHighlight(rawValue: raw) else { return }
        SettingsStore.shared.update { $0.paneHighlight = color }
    }

    @objc func restoreFavorites(_ sender: Any?) {
        guard let window else { return }
        UIHooks.presentRestoreFavorites?(window)
    }

    @objc func importFavorites(_ sender: Any?) {
        SidebarFavoritesSupport.presentImportJSON(in: window)
    }

    @objc func exportFavorites(_ sender: Any?) {
        SidebarFavoritesSupport.presentExportJSON(in: window)
    }

    @objc func removeAllFavorites(_ sender: Any?) {
        AppServices.shared?.favorites.removeAll()
    }

    @objc func increaseTextSize(_ sender: Any?) { stepTextSize(1) }
    @objc func decreaseTextSize(_ sender: Any?) { stepTextSize(-1) }

    private func stepTextSize(_ step: Int) {
        let sizes = TextSize.allCases
        let current = sizes.firstIndex(of: SettingsStore.shared.settings.textSize) ?? 1
        let next = min(max(current + step, 0), sizes.count - 1)
        guard next != current else { NSSound.beep(); return }
        SettingsStore.shared.update { $0.textSize = sizes[next] }
    }

    @objc func saveWorkspace(_ sender: Any?) {
        guard let window else { return }
        let store = SessionCoordinator.shared.workspaces
        let suggested = activePane.currentFolder.map { _ in activePane.selectedTab?.title ?? "" } ?? uiText("Workspaces")
        WorkspaceSheets.askName(in: window, suggested: suggested, existing: store.workspaces.map(\.name)) { [weak self] name in
            guard let self, let name else { return }
            let current = self.workspaceSnapshot
            store.save(Workspace(name: name, layout: current.layout, panes: current.panes,
                                 activePane: current.active, savedAt: Date()))
            self.showNotice(tr("Saved “\(name)”.", "“\(name)”을(를) 저장했습니다.",
                               "已保存“\(name)”。", "“\(name)”を保存しました。"))
        }
    }

    @objc func openWorkspace(_ sender: Any?) {
        guard let name = (sender as? NSMenuItem)?.representedObject as? String,
              let workspace = SessionCoordinator.shared.workspaces.workspaces.first(where: { $0.name == name }) else { return }
        load(workspace)
    }

    @objc func manageWorkspaces(_ sender: Any?) {
        guard let window else { return }
        WorkspaceSheets.manage(in: window, store: SessionCoordinator.shared.workspaces) { [weak self] workspace in
            self?.load(workspace)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let settings = SettingsStore.shared.settings
        switch item.action {
        case #selector(reopenClosedTab(_:)), #selector(undoClosedTab(_:)):
            return closeHistory.canUndo
        case #selector(redoClosedTab(_:)):
            return closeHistory.canRedo
        case #selector(setPaneLayout(_:)):
            let shape = LayoutShape(rawValue: item.tag)
            item.state = shape != nil && layout.shape == shape ? .on : .off
            return true
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)),
             #selector(equalizePanes(_:)), #selector(closePane(_:)):
            return visiblePaneCount > 1
        case #selector(focusPane(_:)):
            return item.tag <= visiblePaneCount
        case #selector(toggleSidebar(_:)):
            item.title = settings.showSidebar
                ? tr("Hide Sidebar", "사이드바 가리기", "隐藏侧边栏", "サイドバーを隠す")
                : tr("Show Sidebar", "사이드바 보기", "显示侧边栏", "サイドバーを表示")
        case #selector(toggleFolderTree(_:)):
            item.state = settings.showFolderTree ? .on : .off
        case #selector(togglePreview(_:)):
            item.title = settings.showPreview
                ? tr("Hide Preview", "미리보기 가리기", "隐藏预览", "プレビューを隠す")
                : tr("Show Preview", "미리보기 보기", "显示预览", "プレビューを表示")
        case #selector(toggleStatusBar(_:)):
            item.title = settings.showStatusBar
                ? tr("Hide Status Bar", "상태 막대 가리기", "隐藏状态栏", "ステータスバーを隠す")
                : tr("Show Status Bar", "상태 막대 보기", "显示状态栏", "ステータスバーを表示")
        case #selector(toggleHiddenFiles(_:)):
            item.title = settings.showHiddenFiles
                ? tr("Hide Hidden Files", "숨김 파일 가리기", "隐藏隐藏文件", "隠しファイルを隠す")
                : tr("Show Hidden Files", "숨김 파일 보기", "显示隐藏文件", "隠しファイルを表示")
        case #selector(toggleFilenameExtensions(_:)):
            item.state = settings.showAllExtensions ? .on : .off
        case #selector(toggleFoldersFirst(_:)):
            item.state = settings.foldersFirst ? .on : .off
        case #selector(toggleCommandBar(_:)):
            item.state = settings.showCommandBar ? .on : .off
        case #selector(toggleVerticalSeparators(_:)):
            item.state = settings.showVerticalSeparators ? .on : .off
        case #selector(toggleHighlightSortedColumn(_:)):
            item.state = settings.highlightSortedColumn ? .on : .off
        case #selector(toggleDetailsPane(_:)):
            item.state = (settings.showPreview && settings.showPreviewDetails) ? .on : .off
        case #selector(togglePinToolbar(_:)):
            item.title = uiText(settings.pinToolbar ? "Unpin global toolbar" : "Pin global toolbar")
        case #selector(selectTheme(_:)):
            if let themeID = item.representedObject as? String {
                item.state = settings.themeID == themeID ? .on : .off
            }
        case #selector(selectActivePaneColor(_:)):
            if let raw = item.representedObject as? String {
                item.state = settings.paneHighlight.rawValue == raw ? .on : .off
            }
        case #selector(increaseTextSize(_:)):
            return settings.textSize != TextSize.allCases.last
        case #selector(decreaseTextSize(_:)):
            return settings.textSize != TextSize.allCases.first
        case #selector(manageWorkspaces(_:)):
            return !SessionCoordinator.shared.workspaces.workspaces.isEmpty
        case #selector(removeAllFavorites(_:)):
            return !(AppServices.shared?.favorites.favorites.isEmpty ?? true)
        default:
            break
        }
        return true
    }

    // MARK: Settings

    private func settingsChanged(_ note: Notification) {
        let settings = SettingsStore.shared.settings
        let old = note.userInfo?["old"] as? AppSettings
        window?.backgroundColor = Palette.canvas
        rootController.view.needsDisplay = true
        workspaceContainer?.needsDisplay = true

        if old?.showSidebar != settings.showSidebar {
            Motion.animate({ self.sidebarItem.animator().isCollapsed = !settings.showSidebar })
        }
        if old?.showPreview != settings.showPreview {
            if !settings.showPreview, let floating = detachedPreviewWindow {
                detachedPreviewWindow = nil
                floating.closeSilently()
            }
            if detachedPreviewWindow == nil {
                Motion.animate({ self.previewItem.animator().isCollapsed = !settings.showPreview })
            }
            if settings.showPreview { pushSelectionToPreview(activePane.selectedURLs) }
        }
        if old?.showFolderTree != settings.showFolderTree {
            sidebar.showsFolderTree = settings.showFolderTree
        }
        if old?.pinToolbar != settings.pinToolbar {
            applyToolbarPinLayout(animated: true)
        }
        refreshToolbarState()
    }

    // MARK: Command routing

    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if Self.fileCommands.contains(action) || Self.editCommands.contains(action) {
            guard !(window?.firstResponder is NSText) else { return nil }
            if let browser = activePane.currentSftpBrowser, browser.responds(to: action) {
                return browser
            }
            if let list = activePane.currentList, list.responds(to: action) {
                return list
            }
            return nil
        }
        if Self.paneCommands.contains(action) { return activePane }
        return super.supplementalTarget(forAction: action, sender: sender)
    }

    private static let fileCommands = selectors(in: FileCommands.self)
    private static let paneCommands = selectors(in: PaneCommands.self)
    private static let editCommands: Set<Selector> = [
        #selector(NSText.copy(_:)),
        #selector(NSText.cut(_:)),
        #selector(NSText.paste(_:)),
        #selector(NSText.selectAll(_:)),
        #selector(NSTableView.deselectAll(_:))
    ]

    private static func selectors(in proto: Protocol) -> Set<Selector> {
        var result = Set<Selector>()
        for required in [true, false] {
            var count: UInt32 = 0
            if let list = protocol_copyMethodDescriptionList(proto, required, true, &count) {
                for i in 0..<Int(count) {
                    if let sel = list[i].name { result.insert(sel) }
                }
                free(list)
            }
        }
        return result
    }

    // MARK: Keys not on the menu (intercepted via MainWindow.performKeyEquivalent)

    func handleWindowKeyEquivalent(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isEditingText = window?.firstResponder is NSText
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()

        switch event.keyCode {
        case 122: // F1 → Shortcuts & Help
            if mods.isEmpty {
                NSApp.sendAction(#selector(AppCommands.showShortcutHelp(_:)), to: nil, from: self)
                return true
            }
        case 97: // F6 → pane cycling / ⌃⇧F6 → focus tab bar
            if mods == [.control, .shift] {
                activePane.focusTabBar()
                return true
            }
            if mods == .shift {
                focusPreviousPane(nil)
                return true
            }
            if mods.isEmpty {
                focusNextPane(nil)
                return true
            }
        case 103: // ⌃⇧F11 → Pin/Unpin global toolbar
            if mods == [.control, .shift] {
                togglePinToolbar(nil)
                return true
            }
        case 116: // ⌃⇧PgUp → reorder active tab left
            if mods == [.control, .shift] {
                activePane.reorderActiveTab(by: -1)
                return true
            }
        case 121: // ⌃⇧PgDn → reorder active tab right
            if mods == [.control, .shift] {
                activePane.reorderActiveTab(by: 1)
                return true
            }
        case 96: // F5 → refresh active pane
            if mods.isEmpty && !isEditingText {
                if let browser = activePane.currentSftpBrowser { browser.reload() }
                else { activePane.currentList?.reloadPreservingState() }
                return true
            }
        case 118: // F4 → Edit as text (SFTP)
            if mods.isEmpty && !isEditingText, let browser = activePane.currentSftpBrowser {
                browser.editServerTextFile(nil)
                return true
            }
        case 33: // ⇧⌘[ → previous tab
            if mods == [.command, .shift] {
                activePane.selectPreviousTab(nil)
                return true
            }
        case 30: // ⇧⌘] → next tab
            if mods == [.command, .shift] {
                activePane.selectNextTab(nil)
                return true
            }
        case 35: // ⌥P → toggle preview pane (guarded when editing text)
            if mods == .option && !isEditingText {
                togglePreview(nil)
                return true
            }
        case 40: // ⌃K → SFTP servers menu (guarded when editing text)
            if mods == .control && !isEditingText {
                activePane.openSftpServers(nil)
                return true
            }
        default:
            break
        }

        // Character fallback for non-US keyboard layouts on ⇧⌘[ / ⇧⌘]
        if mods == [.command, .shift] {
            if chars == "[" || chars == "{" {
                activePane.selectPreviousTab(nil)
                return true
            }
            if chars == "]" || chars == "}" {
                activePane.selectNextTab(nil)
                return true
            }
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        if handleWindowKeyEquivalent(event) { return }
        super.keyDown(with: event)
    }

    // MARK: NSWindowDelegate

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        AppServices.shared?.fileOperations.undoManager
    }

    func windowWillClose(_ notification: Notification) {
        detachedPreviewWindow?.closeSilently()
        detachedPreviewWindow = nil
        (NSApp.delegate as? AppDelegate)?.windowWillClose(self)
    }

    func windowDidResize(_ notification: Notification) { notifyChange() }
    func windowDidMove(_ notification: Notification) { notifyChange() }

    func windowDidBecomeKey(_ notification: Notification) {
        (NSApp.delegate as? AppDelegate)?.windowBecameKey(self)
        if window?.firstResponder === window { activePane.focusList() }
        NotificationCenter.default.post(name: .updateStateDidChange, object: nil)
    }
}

// MARK: - NavigationHandling (sidebar)

extension MainWindowController: NavigationHandling {
    func open(_ url: URL, disposition: OpenDisposition) {
        open(url, disposition: disposition, from: activePane)
    }
}

/// Canvas-tinted container view that repaints immediately on theme or appearance switches.
@MainActor
private final class ThemedCanvasView: NSView {
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.canvas.setFill()
        bounds.intersection(dirtyRect).fill()
    }
}

/// Thin transparent top-edge hover sensor that triggers `MainToolbarView` auto-reveal when unpinned.
@MainActor
private final class TopHoverStripView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
}

extension PaneLayoutPreset {
    var title: String {
        switch self {
        case .one: return tr("1 Pane", "영역 1개", "1 个窗格", "1 ペイン")
        case .two: return tr("2 Panes Side by Side", "영역 2개 (좌우)", "2 个窗格（左右）", "2 ペイン（左右）")
        case .twoStacked: return tr("2 Panes Stacked", "영역 2개 (위아래)", "2 个窗格（上下）", "2 ペイン（上下）")
        case .threeSideBySide: return tr("One left, two right", "왼쪽 하나, 오른쪽 둘", "左侧一个，右侧两个", "左に 1 つ、右に 2 つ")
        case .threeTwoLeft: return tr("Two left, one right", "왼쪽 둘, 오른쪽 하나", "左侧两个，右侧一个", "左に 2 つ、右に 1 つ")
        case .threeStacked: return tr("One above, two below", "위쪽 하나, 아래쪽 둘", "上方一个，下方两个", "上に 1 つ、下に 2 つ")
        case .threeTwoTop: return tr("Two above, one below", "위쪽 둘, 아래쪽 하나", "上方两个，下方一个", "上に 2 つ、下に 1 つ")
        case .threeColumns: return tr("3 Columns", "영역 3개 (세로 3열)", "3 列", "3 列")
        case .four: return tr("4 Panes", "영역 4개", "4 个窗格", "4 ペイン")
        }
    }
}

/// Template images that draw each layout exactly as it will appear.
enum LayoutGlyph {
    static func image(for preset: PaneLayoutPreset) -> NSImage {
        let size = NSSize(width: 20, height: 16)
        let image = NSImage(size: size, flipped: true) { rect in
            let frame = rect.insetBy(dx: 1.5, dy: 1.5)
            NSColor.black.setStroke()
            let outline = NSBezierPath(roundedRect: frame, xRadius: 2.5, yRadius: 2.5)
            outline.lineWidth = 1.3
            outline.stroke()
            let path = NSBezierPath()
            path.lineWidth = 1.3
            func v(_ x: CGFloat, _ y0: CGFloat = frame.minY, _ y1: CGFloat = frame.maxY) {
                path.move(to: NSPoint(x: x, y: y0)); path.line(to: NSPoint(x: x, y: y1))
            }
            func h(_ y: CGFloat, _ x0: CGFloat = frame.minX, _ x1: CGFloat = frame.maxX) {
                path.move(to: NSPoint(x: x0, y: y)); path.line(to: NSPoint(x: x1, y: y))
            }
            switch preset {
            case .one: break
            case .two: v(frame.midX)
            case .twoStacked: h(frame.midY)
            case .threeSideBySide: v(frame.midX); h(frame.midY, frame.midX)
            case .threeTwoLeft: v(frame.midX); h(frame.midY, frame.minX, frame.midX)
            case .threeStacked: h(frame.midY); v(frame.midX, frame.midY)
            case .threeTwoTop: h(frame.midY); v(frame.midX, frame.minY, frame.midY)
            case .threeColumns: v(frame.minX + frame.width / 3); v(frame.minX + frame.width * 2 / 3)
            case .four: v(frame.midX); h(frame.midY)
            }
            path.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = preset.title
        return image
    }
}

/// Small translucent capsule for transient status ("Pane 3 isn't open."), rising from the
/// bottom and fading away. Never steals focus or blocks clicks.
@MainActor
final class NoticeView: NSVisualEffectView {
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Metrics.largeRadius
        layer?.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.l),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.l),
            label.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.s),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.s),
        ])
        alphaValue = 0
        isHidden = true
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String) {
        label.stringValue = text
        isHidden = false
        if Motion.reduceTransparency {
            material = .windowBackground
        }
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        Motion.animate(response: Motion.quickResponse, { animator().alphaValue = 1 })
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Motion.animate(response: Motion.standardResponse, { self.animator().alphaValue = 0 }, completion: {
                if self.alphaValue == 0 { self.isHidden = true }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }
}
