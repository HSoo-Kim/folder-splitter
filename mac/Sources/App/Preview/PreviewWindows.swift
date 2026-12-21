import AppKit
import CoreServices
import UniformTypeIdentifiers

// MARK: - Dockable / Detachable Floating Preview Window

/// Floating preview window detached from the docked right inspector split.
/// Exposes `[Dock preview]` button (`onDockRequested`) and drag-to-right-edge re-dock detection
/// (`onMoveFinished` + `shouldDock(at:in:previewWidth:)`), matching Windows `PreviewWindow.cs`.
@MainActor final class PreviewDockableWindowController: NSWindowController, NSWindowDelegate {
    let previewController: PreviewPaneController
    var onDockRequested: (() -> Void)?
    var onMoveFinished: ((NSPoint) -> Void)?
    var onClose: (() -> Void)?

    private var moveEndWorkItem: DispatchWorkItem?
    private var settingsObserver: NSObjectProtocol?
    private var closingSilently = false
    private var userDragInProgress = false

    init(initialFrame: NSRect, initialURLs: [URL], pinned: Bool = false) {
        let controller = PreviewPaneController()
        controller.isFloating = true
        self.previewController = controller

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 900)
        let width = min(max(320, initialFrame.width), screen.width)
        let height = min(max(400, initialFrame.height), screen.height)
        let clampedX = min(max(initialFrame.minX, screen.minX), max(screen.minX, screen.maxX - width))
        let clampedY = min(max(initialFrame.minY, screen.minY), max(screen.minY, screen.maxY - height))
        let rect = NSRect(x: clampedX, y: clampedY, width: width, height: height)

        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 260, height: 260)
        panel.title = uiText("Preview")
        panel.contentViewController = controller

        super.init(window: panel)
        panel.delegate = self

        controller.onDockRequested = { [weak self] in
            self?.onDockRequested?()
        }
        controller.onHeaderDragMoved = { [weak self] screenPoint in
            self?.scheduleMoveFinishedCheck(at: screenPoint)
        }
        controller.show(initialURLs)
        controller.setPinned(pinned)

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyThemeAndLanguage() }
        }
        applyThemeAndLanguage()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        moveEndWorkItem?.cancel()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    func closeSilently() {
        closingSilently = true
        moveEndWorkItem?.cancel()
        close()
    }

    func applyThemeAndLanguage() {
        window?.title = uiText("Preview")
        window?.backgroundColor = Palette.canvas
        previewController.applyThemeAndLanguage()
    }

    func windowDidMove(_ notification: Notification) {
        // Ignore programmatic/initial positioning moves when the mouse button is not held down.
        guard (NSEvent.pressedMouseButtons & 1) != 0 else { return }
        userDragInProgress = true
        scheduleMoveFinishedCheck(at: NSEvent.mouseLocation)
    }

    private func scheduleMoveFinishedCheck(at screenPoint: NSPoint) {
        moveEndWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if (NSEvent.pressedMouseButtons & 1) == 0 {
                if self.userDragInProgress {
                    self.userDragInProgress = false
                    self.onMoveFinished?(NSEvent.mouseLocation)
                }
            } else {
                self.scheduleMoveFinishedCheck(at: NSEvent.mouseLocation)
            }
        }
        moveEndWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    func windowWillClose(_ notification: Notification) {
        moveEndWorkItem?.cancel()
        previewController.unload()
        if !closingSilently {
            onClose?()
        }
    }

    /// Exact port of Windows `MainForm.TryDockPreview`: returns true when `screenPoint` lands
    /// inside the host window's right-edge re-dock zone (`min(previewWidth, hostWidth / 3)`).
    static func shouldDock(at screenPoint: NSPoint, in hostWindow: NSWindow, previewWidth: CGFloat) -> Bool {
        guard hostWindow.isVisible, !hostWindow.isMiniaturized else { return false }
        return shouldDock(at: screenPoint, hostFrame: hostWindow.frame, previewWidth: previewWidth)
    }

    static func shouldDock(at screenPoint: NSPoint, hostFrame: NSRect, previewWidth: CGFloat) -> Bool {
        let zoneWidth = min(max(120, previewWidth), hostFrame.width / 3)
        let dropZone = NSRect(x: hostFrame.maxX - zoneWidth, y: hostFrame.minY, width: zoneWidth, height: hostFrame.height)
        return dropZone.contains(screenPoint)
    }
}

// MARK: - Standalone Preview Windows (up to 8, 520×700)

/// Install `PreviewWindows.open` as `UIHooks.openPreviewWindow` after AppServices is ready.
/// Keeps at most eight independently pageable standalone 520×700 preview windows, reusing a window
/// for an existing URL (supports both local `file://` and remote `sftp://` URLs).
@MainActor enum PreviewWindows {
    static let maxOpenWindows = 8
    static let defaultSize = NSSize(width: 520, height: 700)

    private static var windows: [StandalonePreviewController] = []

    static func open(_ url: URL) {
        open(url, relativeTo: NSApp?.keyWindow)
    }

    static func open(_ url: URL, relativeTo hostWindow: NSWindow?) {
        let normalized = LocationURL.normalize(url)
        if let existing = windows.first(where: { LocationURL.sameLocation($0.url, normalized) }) {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        while windows.count >= maxOpenWindows {
            windows.removeFirst().close()
        }
        let controller = StandalonePreviewController(normalized, index: windows.count, hostWindow: hostWindow)
        controller.onClose = { [weak controller] in
            windows.removeAll { $0 === controller }
        }
        windows.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor private final class StandalonePreviewController: NSWindowController, NSWindowDelegate {
    let url: URL
    var onClose: (() -> Void)?
    private let preview: PreviewPaneController
    private var settingsObserver: NSObjectProtocol?

    init(_ url: URL, index: Int, hostWindow: NSWindow?) {
        self.url = url
        let preview = PreviewPaneController()
        preview.isStandalone = true
        self.preview = preview

        let screen = hostWindow?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 900)
        let width = min(PreviewWindows.defaultSize.width, screen.width)
        let height = min(max(PreviewWindows.defaultSize.height, hostWindow?.frame.height ?? 700), screen.height)
        let offset = CGFloat(40 * (index + 1))

        let origin: NSPoint
        if let host = hostWindow?.frame {
            let rightX = host.maxX + 8 + offset - 40
            let leftX = host.minX - width - 8 - offset + 40
            let chosenX: CGFloat
            if rightX + width <= screen.maxX { chosenX = rightX }
            else if leftX >= screen.minX { chosenX = leftX }
            else { chosenX = host.minX + offset }
            let clampedX = min(max(chosenX, screen.minX), max(screen.minX, screen.maxX - width))
            let topY = host.maxY - offset + 40
            let clampedY = min(max(topY - height, screen.minY), max(screen.minY, screen.maxY - height))
            origin = NSPoint(x: clampedX, y: clampedY)
        } else {
            origin = NSPoint(x: screen.midX - width / 2, y: screen.midY - height / 2)
        }

        let window = NSWindow(
            contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = preview
        window.minSize = NSSize(width: 260, height: 260)
        window.isReleasedWhenClosed = false
        window.backgroundColor = Palette.canvas
        let displayName = LocationURL.isSFTP(url) ? LocationURL.displayName(of: url) : FileName.display(url.lastPathComponent)
        window.title = "\(displayName) - \(uiText("Preview"))"

        super.init(window: window)
        window.delegate = self

        preview.show([url])

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.window?.backgroundColor = Palette.canvas
                let name = LocationURL.isSFTP(self.url) ? LocationURL.displayName(of: self.url) : FileName.display(self.url.lastPathComponent)
                self.window?.title = "\(name) - \(uiText("Preview"))"
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    func windowWillClose(_ notification: Notification) {
        preview.unload()
        onClose?()
    }
}

// MARK: - Get Info Windows (Local + Safe Remote SFTP)

/// Install `InfoWindows.show(for:)` as `UIHooks.showInfo`. Closed windows cancel metadata
/// and recursive folder-size work; no more than ten per-item windows are retained.
/// Handles both local `file://` and remote `sftp://` URLs safely without calling local
/// `FileManager` on remote items.
@MainActor enum InfoWindows {
    private static var windows: [InfoWindowController] = []

    static func show(for urls: [URL]) {
        for rawURL in urls {
            let normalized = LocationURL.normalize(rawURL)
            if let existing = windows.first(where: { LocationURL.sameLocation($0.url, normalized) }) {
                existing.showWindow(nil)
                existing.window?.makeKeyAndOrderFront(nil)
                continue
            }
            while windows.count >= 10 {
                windows.removeFirst().close()
            }
            let controller = InfoWindowController(normalized)
            controller.onClose = { [weak controller] in
                windows.removeAll { $0 === controller }
            }
            windows.append(controller)
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
        }
    }
}

@MainActor final class InfoWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private(set) var url: URL
    var onClose: (() -> Void)?

    private var isRemote: Bool { LocationURL.isSFTP(url) }
    private let scroll = NSScrollView()
    private let icon = NSImageView()
    private let name = NSTextField(string: "")
    private let grid = PreviewDetailGrid()
    private let size = NSTextField(wrappingLabelWithString: "")
    private let hiddenExtension = NSButton(checkboxWithTitle: tr("Hide extension", "확장자 가리기", "隐藏扩展名", "拡張子を隠す"), target: nil, action: nil)
    private let locked = NSButton(checkboxWithTitle: tr("Locked", "잠김", "已锁定", "ロック"), target: nil, action: nil)
    private let openWithHeading = NSTextField(labelWithString: tr("Open With", "다음으로 열기", "打开方式", "このアプリケーションで開く"))
    private let openWithSeparator = NSBox()
    private let applications = NSPopUpButton()
    private let changeAll = NSButton(title: tr("Change All…", "모두 변경…", "全部更改…", "すべてを変更…"), target: nil, action: nil)
    private let permissions = NSTextField(wrappingLabelWithString: "")
    private var headingLabels: [NSTextField] = []

    private var metadata: PreviewMetadata?
    private var metadataTask: Task<PreviewMetadata, Never>?
    private var folderTask: Task<PreviewMetadata.FolderSize, Never>?
    private var folderSizePending = false
    private var watcher: PreviewFileWatcher?
    private var settingsObserver: NSObjectProtocol?
    private var generation = 0
    private var closed = false

    init(_ url: URL) {
        self.url = LocationURL.normalize(url)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: LocationURL.isSFTP(url) ? 440 : 650),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 340, height: 340)
        let titleName = LocationURL.isSFTP(url) ? LocationURL.displayName(of: url) : FileName.display(url.lastPathComponent)
        window.title = tr("\(titleName) Info", "\(titleName) 정보", "\(titleName) 简介", "\(titleName) の情報")
        super.init(window: window)
        window.delegate = self
        buildView()
        window.center()

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyTheme() }
        }
        applyTheme()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    private func buildView() {
        guard let window else { return }
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        window.contentView = scroll

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor)
        ])

        icon.imageScaling = .scaleProportionallyDown
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true

        name.font = Typography.title(15)
        name.delegate = self
        name.setAccessibilityLabel(uiText("Name"))
        name.stringValue = isRemote ? LocationURL.displayName(of: url) : FileName.display(url.lastPathComponent)
        if isRemote {
            name.isEditable = false
            name.isBezeled = false
            name.drawsBackground = false
            name.isSelectable = true
        }

        let header = NSStackView(views: [icon, name])
        header.spacing = 12
        header.alignment = .centerY
        header.heightAnchor.constraint(equalToConstant: 64).isActive = true
        stack.addView(header, in: .top)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        addHeading(uiText("General"), to: stack)
        stack.addView(grid, in: .top)
        grid.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        size.font = .systemFont(ofSize: 12)
        size.setAccessibilityLabel(uiText("Size"))
        stack.addView(size, in: .top)

        if !isRemote {
            for checkbox in [hiddenExtension, locked] {
                checkbox.target = self
                checkbox.action = #selector(changeFlags(_:))
                stack.addView(checkbox, in: .top)
            }
            openWithSeparator.boxType = .separator
            stack.addView(openWithSeparator, in: .top)
            openWithSeparator.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
            openWithHeading.font = Typography.sectionHeader
            headingLabels.append(openWithHeading)
            stack.addView(openWithHeading, in: .top)
            applications.target = self
            applications.action = #selector(applicationChanged)
            applications.setAccessibilityLabel(openWithHeading.stringValue)
            stack.addView(applications, in: .top)
            applications.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
            changeAll.target = self
            changeAll.action = #selector(changeAllApplications)
            changeAll.bezelStyle = .rounded
            stack.addView(changeAll, in: .top)
        }

        addHeading(tr("Sharing & Permissions", "공유 및 사용 권한", "共享与权限", "共有とアクセス権"), to: stack)
        permissions.font = .systemFont(ofSize: 12)
        permissions.isSelectable = true
        stack.addView(permissions, in: .top)
        permissions.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
    }

    private func addHeading(_ title: String, to stack: NSStackView) {
        let separator = NSBox()
        separator.boxType = .separator
        stack.addView(separator, in: .top)
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        let label = NSTextField(labelWithString: title)
        label.font = Typography.sectionHeader
        headingLabels.append(label)
        stack.addView(label, in: .top)
    }

    private func applyTheme() {
        window?.backgroundColor = Palette.canvas
        scroll.backgroundColor = Palette.canvas
        name.textColor = Palette.text
        size.textColor = Palette.text
        permissions.textColor = Palette.text
        for heading in headingLabels { heading.textColor = Palette.muted }
        grid.applyTheme()
    }

    private func reload() {
        guard !closed else { return }
        generation += 1
        let currentGeneration = generation
        metadataTask?.cancel()
        let url = self.url

        if !isRemote && watcher == nil {
            watcher = PreviewFileWatcher(url) { [weak self] in
                guard let self, self.url == url else { return }
                self.reload()
            }
        }

        let includeApps = !isRemote
        let task = Task.detached(priority: .userInitiated) {
            await PreviewMetadata.read(url, includeApplications: includeApps)
        }
        metadataTask = task
        Task { [weak self] in
            let value = await task.value
            guard let self, !self.closed, self.generation == currentGeneration, !task.isCancelled else { return }
            self.metadata = value
            self.icon.image = value.icon
            if value.isRemote, let alias = value.serverAlias {
                self.icon.contentTintColor = Palette.serverBadgeColor(for: alias)
            }
            if self.window?.firstResponder !== self.name.currentEditor() {
                self.name.stringValue = value.isRemote ? value.name : FileName.display(url.lastPathComponent)
            }
            self.window?.title = tr("\(value.name) Info", "\(value.name) 정보", "\(value.name) 简介", "\(value.name) の情報")

            let excludedKeys: Set<String> = [
                uiText("Name"),
                uiText("Size"),
                tr("Contains", "포함 항목", "包含", "内容"),
                tr("Permissions", "권한", "权限", "アクセス権")
            ]
            self.grid.setRows(value.detailRows.filter { !excludedKeys.contains($0.0) })

            if value.isRemote {
                if value.isFolder {
                    self.size.stringValue = "\(uiText("Size")): —"
                } else {
                    self.size.stringValue = "\(uiText("Size")): \(Format.bytes(value.size))"
                }
                if let mode = value.posixPermissions {
                    self.permissions.stringValue = "\(tr("POSIX Permissions", "POSIX 권한", "POSIX 权限", "POSIX アクセス権")): \(PreviewMetadata.formatPosixPermissions(mode))"
                } else {
                    self.permissions.stringValue = "\(tr("POSIX Permissions", "POSIX 권한", "POSIX 权限", "POSIX アクセス権")): —"
                }
                return
            }

            self.hiddenExtension.state = value.hiddenExtension ? .on : .off
            self.hiddenExtension.isEnabled = !value.isFolder
            self.locked.state = value.locked ? .on : .off
            let access = value.readable
                ? (value.writable ? tr("Read & Write", "읽기 및 쓰기", "读与写", "読み/書き") : tr("Read Only", "읽기 전용", "只读", "読み出しのみ"))
                : (value.writable ? tr("Write Only", "쓰기 전용", "只写", "書き込みのみ") : tr("No Access", "접근 불가", "无访问权限", "アクセス不可"))
            var permLines = [
                tr("Owner: \(value.owner)", "소유자: \(value.owner)", "所有者：\(value.owner)", "オーナー: \(value.owner)"),
                tr("Group: \(value.group)", "그룹: \(value.group)", "群组：\(value.group)", "グループ: \(value.group)"),
                tr("You can: \(access)", "사용자 권한: \(access)", "权限：\(access)", "アクセス権: \(access)")
            ]
            if let mode = value.posixPermissions {
                permLines.append("POSIX: \(PreviewMetadata.formatPosixPermissions(mode))")
            }
            self.permissions.stringValue = permLines.joined(separator: "\n")
            self.populateApplications(value)

            if value.isFolder {
                if self.folderTask != nil { self.folderSizePending = true }
                else { self.calculateFolderSize(url) }
            } else {
                self.folderTask?.cancel()
                self.folderTask = nil
                self.folderSizePending = false
                self.size.stringValue = "\(uiText("Size")): \(Format.bytes(value.size))"
            }
        }
    }

    private func calculateFolderSize(_ url: URL) {
        guard LocationURL.isLocal(url) else { return }
        if size.stringValue.isEmpty {
            size.stringValue = tr("Size: Calculating…", "크기: 계산 중…", "大小：正在计算…", "サイズ: 計算中…")
        }
        let task = Task.detached(priority: .utility) { PreviewMetadata.recursiveSize(url) }
        folderTask = task
        Task { [weak self] in
            let value = await task.value
            guard let self, self.url == url, !self.closed, !task.isCancelled else { return }
            self.folderTask = nil
            let result = "\(Format.bytes(value.bytes)) · \(Format.items(value.count))"
            self.size.stringValue = "\(uiText("Size")): \(result)"
                + (value.error.map { "\n" + tr("Some items could not be read: \($0)", "일부 항목을 읽을 수 없습니다: \($0)", "无法读取部分项目：\($0)", "一部の項目を読み取れませんでした: \($0)") } ?? "")
            if self.folderSizePending {
                self.folderSizePending = false
                self.calculateFolderSize(url)
            }
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard !isRemote else { return }
        guard name.stringValue != FileName.display(url.lastPathComponent) else { return }
        do {
            watcher = nil
            folderTask?.cancel(); folderTask = nil; folderSizePending = false; size.stringValue = ""
            url = try AppServices.shared.fileOperations.rename(url, to: FileName.disk(name.stringValue))
            reload()
        } catch {
            name.stringValue = FileName.display(url.lastPathComponent)
            NSAlert(error: error).runModal()
            reload()
        }
    }

    @objc private func changeFlags(_ sender: NSButton) {
        guard !isRemote else { return }
        let url = self.url
        let state = sender.state == .on
        let isHidden = sender === hiddenExtension
        Task {
            let error = await Task.detached { () -> String? in
                do {
                    var mutableURL = url
                    var values = URLResourceValues()
                    if isHidden { values.hasHiddenExtension = state } else { values.isUserImmutable = state }
                    try mutableURL.setResourceValues(values)
                    return nil
                } catch { return error.localizedDescription }
            }.value
            if let error {
                let alert = NSAlert()
                alert.messageText = tr("The item could not be changed.", "항목을 변경할 수 없습니다.", "无法更改此项目。", "項目を変更できませんでした。")
                alert.informativeText = error
                alert.runModal()
            }
            reload()
        }
    }

    private func populateApplications(_ value: PreviewMetadata) {
        applications.removeAllItems()
        var apps = value.applications
        if let app = value.defaultApplication, !apps.contains(app) { apps.insert(app, at: 0) }
        for app in apps {
            let isDefault = app == value.defaultApplication
            let title = app.deletingPathExtension().lastPathComponent + (isDefault ? tr(" (default)", " (기본)", "（默认）", " (デフォルト)") : "")
            applications.addItem(withTitle: title)
            applications.lastItem?.representedObject = app
        }
        if let selection = value.defaultApplication, let index = apps.firstIndex(of: selection) {
            applications.selectItem(at: index)
        }
        applications.isEnabled = !value.isFolder && !apps.isEmpty
        changeAll.isEnabled = applications.isEnabled && value.typeIdentifier != nil
    }

    @objc private func applicationChanged() {
        guard !isRemote, let app = applications.selectedItem?.representedObject as? URL else { return }
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenFileAt: url) { [weak self] error in
            Task { @MainActor in
                if let error { NSAlert(error: error).runModal() }
                self?.reload()
            }
        }
    }

    @objc private func changeAllApplications() {
        guard !isRemote, let type = metadata?.typeIdentifier,
              let app = applications.selectedItem?.representedObject as? URL else { return }
        let alert = NSAlert()
        alert.messageText = tr("Change the default application?", "기본 응용 프로그램을 변경하겠습니까?", "更改默认应用程序？", "デフォルトのアプリケーションを変更しますか？")
        alert.informativeText = tr(
            "All documents of this type will open with \(app.deletingPathExtension().lastPathComponent).",
            "이 유형의 모든 문서가 \(app.deletingPathExtension().lastPathComponent)(으)로 열립니다.",
            "所有此类型的文稿都将使用 \(app.deletingPathExtension().lastPathComponent) 打开。",
            "この種類のすべての書類が \(app.deletingPathExtension().lastPathComponent) で開かれます。"
        )
        alert.addButton(withTitle: tr("Continue", "계속", "继续", "続ける"))
        alert.addButton(withTitle: uiText("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            let status = await Task.detached { () -> OSStatus in
                guard let identifier = Bundle(url: app)?.bundleIdentifier else { return OSStatus(kLSApplicationNotFoundErr) }
                return LSSetDefaultRoleHandlerForContentType(type as CFString, .all, identifier as CFString)
            }.value
            if status != noErr { NSAlert(error: NSError(domain: NSOSStatusErrorDomain, code: Int(status))).runModal() }
            reload()
        }
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        metadataTask?.cancel()
        folderTask?.cancel()
        watcher = nil
        onClose?()
    }
}
