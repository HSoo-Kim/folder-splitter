import AppKit
import ImageIO
import Quartz
import UniformTypeIdentifiers

private final class PreviewPosterView: NSImageView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

private final class PreviewThemeRootView: NSView {
    var onAppearanceChanged: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

private final class PreviewDraggableTitleView: NSView {
    let label = NSTextField(labelWithString: "")
    var dragEnabled = true
    var onDragBegan: ((NSPoint) -> Void)?
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?

    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() {
        super.resetCursorRects()
        if dragEnabled {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard dragEnabled else { super.mouseDown(with: event); return }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragEnabled, let start = mouseDownPoint else { super.mouseDragged(with: event); return }
        let current = convert(event.locationInWindow, from: nil)
        let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        if !didStartDrag {
            let dx = abs(current.x - start.x)
            let dy = abs(current.y - start.y)
            guard dx >= 6 || dy >= 6 else { return }
            didStartDrag = true
            onDragBegan?(screenPoint)
        }
        onDragMoved?(screenPoint)
    }

    override func mouseUp(with event: NSEvent) {
        if didStartDrag {
            let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            onDragEnded?(screenPoint)
        }
        mouseDownPoint = nil
        didStartDrag = false
    }
}

/// Selection preview & Details sub-pane with 1:1 Windows v0.10.1 parity:
/// - Draggable header with `[New window]`, `[Pin / Unpin]`, and `[Detach preview]` / `[Dock preview]`
/// - Native `PDFKit` page controls (`[Previous page]`, `N / Total`, `[Next page]` + wheel & PgUp/PgDn)
/// - Bottom 40% (min 120px) Details metadata table toggled dynamically by `showPreviewDetails`
/// - Bounded 15 MB LRU SFTP preview caching (`RemotePreviewCache`) with on-demand download for >15 MB files
@MainActor final class PreviewPaneController: NSViewController, NSSplitViewDelegate {
    private(set) var isPinned = false
    var isFloating = false {
        didSet {
            guard isFloating != oldValue, isViewLoaded else { return }
            updateHeaderButtons()
        }
    }
    var isStandalone = false {
        didSet {
            guard isStandalone != oldValue, isViewLoaded else { return }
            updateHeaderButtons()
        }
    }

    /// Optional coordinator hooks for detaching/docking the preview pane. When nil, the controller
    /// manages its own floating `PreviewDockableWindowController` cleanly.
    var onDetachRequested: (() -> Void)?
    var onDockRequested: (() -> Void)?
    var onHeaderDragMoved: ((NSPoint) -> Void)?

    private var urls: [URL] = []
    private var latestSelection: [URL] = []
    private var generation = 0
    private var activeTask: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?
    private var watcher: PreviewFileWatcher?
    private var temporaryPreviewFiles: [URL] = []

    // Self-managed floating window fallback when no external coordinator hooks are attached.
    private var floatingController: PreviewDockableWindowController?
    private var isSelfDetached = false

    // Header UI
    private let headerBar = NSView()
    private let draggableTitle = PreviewDraggableTitleView()
    private let newWindowButton = NSButton()
    private let pinButton = NSButton()
    private let detachButton = NSButton()
    private let headerSeparator = NSView()

    // Body vertical split (preview surface top, Details sub-pane bottom)
    private let bodySplit = NSSplitView()
    private let previewStage = NSView()
    private let detailsTable = PreviewDetailsTableView()
    private var detailsFraction: CGFloat = 0.40
    private var applyingSplit = false

    // Preview renderers inside `previewStage`
    private let messageStack = NSStackView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let actionButton = NSButton()
    private var pendingDownloadAction: (() -> Void)?
    private var quickLook: QLPreviewView?
    private var posterView: PreviewPosterView?
    private var pdfContainer: PDFPreviewContainerView?
    private var textScrollView: NSScrollView?
    private var textView: NSTextView?

    // Track current message state so language/theme changes re-render without reloading files.
    private enum MessageState {
        case none
        case empty
        case multiple(Int)
        case folder
        case loading(String?)
        case unsupported
        case failed(String?)
        case remoteTooLarge(Int64)
        case detached
    }
    private var messageState: MessageState = .empty

    override func loadView() {
        let root = PreviewThemeRootView()
        root.wantsLayer = true
        root.setAccessibilityIdentifier(AccessibilityID.preview)
        root.setAccessibilityLabel(uiText("Preview"))
        root.onAppearanceChanged = { [weak self] in self?.applyThemeAndLanguage() }
        view = root

        headerBar.wantsLayer = true
        headerSeparator.wantsLayer = true
        previewStage.wantsLayer = true

        draggableTitle.onDragBegan = { [weak self] point in self?.handleHeaderDragBegan(at: point) }
        draggableTitle.onDragMoved = { [weak self] point in self?.handleHeaderDragMoved(at: point) }
        draggableTitle.onDragEnded = { [weak self] point in self?.handleHeaderDragEnded(at: point) }

        configureHeaderButton(newWindowButton, action: #selector(openNewWindow))
        configureHeaderButton(pinButton, action: #selector(togglePin))
        configureHeaderButton(detachButton, action: #selector(toggleDetachDock))

        let buttonStack = NSStackView(views: [newWindowButton, pinButton, detachButton])
        buttonStack.orientation = .horizontal
        buttonStack.spacing = 4
        buttonStack.alignment = .centerY
        buttonStack.setContentHuggingPriority(.required, for: .horizontal)
        buttonStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        for child in [draggableTitle, buttonStack] {
            child.translatesAutoresizingMaskIntoConstraints = false
            headerBar.addSubview(child)
        }
        NSLayoutConstraint.activate([
            draggableTitle.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            draggableTitle.topAnchor.constraint(equalTo: headerBar.topAnchor),
            draggableTitle.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            draggableTitle.trailingAnchor.constraint(lessThanOrEqualTo: buttonStack.leadingAnchor, constant: -6),

            buttonStack.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -6),
            buttonStack.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor)
        ])

        bodySplit.isVertical = false
        bodySplit.dividerStyle = .thin
        bodySplit.delegate = self
        bodySplit.addArrangedSubview(previewStage)
        bodySplit.addArrangedSubview(detailsTable)

        messageStack.orientation = .vertical
        messageStack.alignment = .centerX
        messageStack.spacing = 10
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 4
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        actionButton.bezelStyle = .rounded
        actionButton.target = self
        actionButton.action = #selector(actionButtonClicked)
        actionButton.isHidden = true

        messageStack.addArrangedSubview(progress)
        messageStack.addArrangedSubview(messageLabel)
        messageStack.addArrangedSubview(actionButton)
        messageStack.translatesAutoresizingMaskIntoConstraints = false
        previewStage.addSubview(messageStack)

        for child in [headerBar, headerSeparator, bodySplit] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 32),

            headerSeparator.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),

            bodySplit.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            bodySplit.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bodySplit.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bodySplit.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            messageStack.centerXAnchor.constraint(equalTo: previewStage.centerXAnchor),
            messageStack.centerYAnchor.constraint(equalTo: previewStage.centerYAnchor),
            messageStack.widthAnchor.constraint(lessThanOrEqualTo: previewStage.widthAnchor, constant: -24)
        ])

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self else { return }
                let old = notification.userInfo?["old"] as? AppSettings
                let current = SettingsStore.shared.settings
                self.applyThemeAndLanguage()
                if old?.showPreviewDetails != current.showPreviewDetails {
                    self.updateDetailsVisibility()
                }
                if old?.language != current.language {
                    self.renderSelection()
                }
            }
        }

        applyThemeAndLanguage()
        updateHeaderButtons()
        renderSelection()
    }

    deinit {
        activeTask?.cancel()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        for file in temporaryPreviewFiles { try? FileManager.default.removeItem(at: file) }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        applyDetailsSplitPosition()
    }

    private func configureHeaderButton(_ button: NSButton, action: Selector) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = Metrics.smallRadius
        button.target = self
        button.action = action
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    // MARK: - Public Entry Point (backward-compatible with MainWindowController)

    func show(_ urls: [URL]) {
        let normalized = urls.map(LocationURL.normalize(_:))
        latestSelection = normalized
        if isSelfDetached, let floating = floatingController {
            floating.previewController.show(normalized)
            return
        }
        guard !isPinned else { return }
        guard self.urls != normalized else { return }
        self.urls = normalized
        if isViewLoaded { renderSelection() }
    }

    func setPinned(_ pinned: Bool) {
        guard isPinned != pinned else { return }
        isPinned = pinned
        updateHeaderButtons()
        if !isPinned {
            urls = latestSelection
            if isViewLoaded { renderSelection() }
        }
    }

    func unload() {
        generation += 1
        activeTask?.cancel()
        activeTask = nil
        watcher = nil
        clearPreviewRenderers()
        cleanupTemporaryPreviewFiles()
    }

    // MARK: - Header Actions & Drag-to-Detach / Re-dock

    @objc private func openNewWindow() {
        guard let first = urls.first else { return }
        PreviewWindows.open(first, relativeTo: view.window)
    }

    @objc private func togglePin() {
        setPinned(!isPinned)
    }

    @objc private func toggleDetachDock() {
        if isFloating {
            onDockRequested?()
        } else {
            detachIntoFloatingWindow()
        }
    }

    private func handleHeaderDragBegan(at screenPoint: NSPoint) {
        guard !isStandalone else { return }
        if !isFloating {
            if let onDetachRequested {
                onDetachRequested()
            } else {
                detachIntoFloatingWindow(at: screenPoint)
            }
        }
    }

    private func handleHeaderDragMoved(at screenPoint: NSPoint) {
        guard !isStandalone else { return }
        onHeaderDragMoved?(screenPoint)
        if isSelfDetached, let window = floatingController?.window {
            let origin = NSPoint(
                x: screenPoint.x - window.frame.width / 2,
                y: screenPoint.y - window.frame.height + 16
            )
            window.setFrameOrigin(origin)
        } else if isFloating, let window = view.window {
            let origin = NSPoint(
                x: screenPoint.x - window.frame.width / 2,
                y: screenPoint.y - window.frame.height + 16
            )
            window.setFrameOrigin(origin)
        }
    }

    private func handleHeaderDragEnded(at screenPoint: NSPoint) {
        guard !isStandalone else { return }
        if isSelfDetached, let hostWindow = view.window,
           PreviewDockableWindowController.shouldDock(
               at: screenPoint,
               in: hostWindow,
               previewWidth: max(260, view.bounds.width)
           ) {
            redockFromSelfFloating()
        } else if isFloating {
            onHeaderDragMoved?(screenPoint)
        }
    }

    private func detachIntoFloatingWindow(at screenPoint: NSPoint? = nil) {
        if let onDetachRequested {
            onDetachRequested()
            return
        }
        guard !isSelfDetached, let hostWindow = view.window else { return }
        isSelfDetached = true

        let initialRect: NSRect
        if let point = screenPoint {
            let size = NSSize(width: max(320, view.bounds.width), height: max(400, view.bounds.height))
            initialRect = NSRect(x: point.x - size.width / 2, y: point.y - size.height + 16, width: size.width, height: size.height)
        } else {
            let rectInWindow = view.convert(view.bounds, to: nil)
            initialRect = hostWindow.convertToScreen(rectInWindow)
        }

        let dockable = PreviewDockableWindowController(initialFrame: initialRect, initialURLs: urls, pinned: isPinned)
        dockable.onDockRequested = { [weak self] in
            self?.redockFromSelfFloating()
        }
        dockable.onMoveFinished = { [weak self, weak hostWindow] screenPoint in
            guard let self, let hostWindow else { return }
            if PreviewDockableWindowController.shouldDock(
                at: screenPoint,
                in: hostWindow,
                previewWidth: max(260, self.view.bounds.width)
            ) {
                self.redockFromSelfFloating()
            }
        }
        dockable.onClose = { [weak self] in
            self?.floatingDidClose()
        }
        floatingController = dockable
        dockable.showWindow(nil)
        dockable.window?.makeKeyAndOrderFront(nil)

        // Collapse docked inspector split item if hosted in MainWindowController's NSSplitViewController.
        if let splitController = parent as? NSSplitViewController,
           let item = splitController.splitViewItem(for: self) {
            item.isCollapsed = true
        } else {
            unload()
            showMessage(.detached)
            detailsTable.setRows([])
            updateDetailsVisibility()
        }
    }

    private func redockFromSelfFloating() {
        guard isSelfDetached else { return }
        let floating = floatingController
        floatingController = nil
        isSelfDetached = false
        let pinnedState = floating?.previewController.isPinned ?? false
        let currentURLs = floating?.previewController.urls ?? latestSelection
        floating?.closeSilently()

        if let splitController = parent as? NSSplitViewController,
           let item = splitController.splitViewItem(for: self) {
            item.isCollapsed = false
        }
        isPinned = pinnedState
        urls = isPinned ? currentURLs : latestSelection
        updateHeaderButtons()
        renderSelection()
    }

    private func floatingDidClose() {
        guard isSelfDetached else { return }
        floatingController = nil
        isSelfDetached = false
        if let splitController = parent as? NSSplitViewController,
           let item = splitController.splitViewItem(for: self) {
            item.isCollapsed = true
        }
        SettingsStore.shared.update { $0.showPreview = false }
    }

    // MARK: - Selection Rendering

    private func renderSelection() {
        guard isViewLoaded else { return }
        generation += 1
        let currentGeneration = generation
        activeTask?.cancel()
        activeTask = nil
        watcher = nil
        clearPreviewRenderers()
        cleanupTemporaryPreviewFiles()
        pendingDownloadAction = nil
        actionButton.isHidden = true
        progress.stopAnimation(nil)

        if isSelfDetached {
            showMessage(.detached)
            detailsTable.setRows([])
            updateDetailsVisibility()
            return
        }

        updateHeaderButtons()

        if urls.isEmpty {
            draggableTitle.label.stringValue = uiText("Preview")
            detailsTable.setRows([])
            updateDetailsVisibility()
            showMessage(.empty)
            return
        }

        if urls.count > 1 {
            draggableTitle.label.stringValue = Format.items(urls.count)
            showMessage(.multiple(urls.count))
            updateDetailsVisibility()
            let selection = urls
            activeTask = Task { [weak self] in
                let totalBytes = await Task.detached(priority: .utility) { () -> Int64 in
                    var total: Int64 = 0
                    for url in selection where LocationURL.isLocal(url) {
                        if Task.isCancelled { return total }
                        if let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey]),
                           !(vals.isDirectory == true && vals.isPackage != true) {
                            total += Int64(vals.fileSize ?? 0)
                        }
                    }
                    return total
                }.value
                guard let self, currentGeneration == self.generation, !Task.isCancelled else { return }
                var rows: [(String, String)] = [
                    (tr("Selection", "선택 항목", "所选项目", "選択項目"), Format.items(selection.count))
                ]
                if selection.allSatisfy(LocationURL.isLocal(_:)) {
                    rows.append((uiText("Size"), Format.bytes(totalBytes)))
                }
                self.detailsTable.setRows(rows)
                self.updateDetailsVisibility()
            }
            return
        }

        let targetURL = urls[0]
        draggableTitle.label.stringValue = LocationURL.isSFTP(targetURL)
            ? LocationURL.displayName(of: targetURL)
            : FileName.display(targetURL.lastPathComponent)
        updateDetailsVisibility()

        if let remote = LocationURL.sftpPath(from: targetURL) {
            renderRemoteSelection(url: targetURL, remote: remote, generation: currentGeneration)
        } else {
            renderLocalSelection(url: targetURL, generation: currentGeneration)
        }
    }

    private func renderLocalSelection(url: URL, generation currentGeneration: Int) {
        showMessage(.loading(nil))
        progress.startAnimation(nil)

        activeTask = Task { [weak self] in
            let metadata = await Task.detached(priority: .userInitiated) {
                await PreviewMetadata.read(url, richDetails: true, includePoster: true)
            }.value
            guard let self, currentGeneration == self.generation, !Task.isCancelled else { return }
            self.progress.stopAnimation(nil)
            self.draggableTitle.label.stringValue = metadata.name
            self.detailsTable.setRows(metadata.detailRows)
            self.updateDetailsVisibility()

            self.watcher = PreviewFileWatcher(url) { [weak self] in
                guard let self, self.urls == [url] else { return }
                self.renderSelection()
            }

            if metadata.isFolder {
                self.showMessage(.folder)
                return
            }
            if let error = metadata.error {
                self.showMessage(.failed(error))
                return
            }

            let utType = metadata.typeIdentifier.flatMap(UTType.init)
            let ext = url.pathExtension.lowercased()
            if ext == "pdf" || utType?.conforms(to: .pdf) == true {
                self.showPDF(at: url)
            } else if Self.isStaticImageExtension(ext), let image = metadata.poster {
                self.showImage(image)
            } else {
                self.showQuickLook(for: url, poster: metadata.poster)
            }
            self.fadeInPreviewStage()
        }
    }

    private func renderRemoteSelection(url: URL, remote: SftpPath, generation currentGeneration: Int) {
        // Show immediate preliminary remote metadata in Details sub-pane while stat/download runs.
        let preliminary = PreviewMetadata.fromRemote(url: url, alias: remote.alias, posixPath: remote.path, entry: nil)
        detailsTable.setRows(preliminary.detailRows)
        updateDetailsVisibility()
        showMessage(.loading(nil))
        progress.startAnimation(nil)

        activeTask = Task { [weak self] in
            guard let self else { return }
            guard let sftp = AppServices.shared?.sftp else {
                self.progress.stopAnimation(nil)
                self.showMessage(.failed(uiText("Connect to {0} first.", remote.alias)))
                return
            }
            let state = sftp.connectionState(for: remote.alias)
            guard state.isConnected else {
                let meta = PreviewMetadata.fromRemote(
                    url: url, alias: remote.alias, posixPath: remote.path, entry: nil,
                    error: uiText("Connect to {0} first.", remote.alias)
                )
                guard currentGeneration == self.generation, !Task.isCancelled else { return }
                self.progress.stopAnimation(nil)
                self.detailsTable.setRows(meta.detailRows)
                self.showMessage(.failed(uiText("Connect to {0} first.", remote.alias)))
                return
            }

            let entry: SftpEntry?
            do {
                entry = try await sftp.stat(alias: remote.alias, path: remote.path)
            } catch {
                guard currentGeneration == self.generation, !Task.isCancelled else { return }
                let meta = PreviewMetadata.fromRemote(
                    url: url, alias: remote.alias, posixPath: remote.path, entry: nil,
                    error: error.localizedDescription
                )
                self.progress.stopAnimation(nil)
                self.detailsTable.setRows(meta.detailRows)
                self.showMessage(.failed(error.localizedDescription))
                return
            }

            guard currentGeneration == self.generation, !Task.isCancelled else { return }
            let meta = PreviewMetadata.fromRemote(url: url, alias: remote.alias, posixPath: remote.path, entry: entry)
            self.draggableTitle.label.stringValue = meta.name
            self.detailsTable.setRows(meta.detailRows)
            self.updateDetailsVisibility()

            guard let entry else {
                self.progress.stopAnimation(nil)
                self.showMessage(.failed(nil))
                return
            }
            if entry.isDirectory {
                self.progress.stopAnimation(nil)
                self.showMessage(.folder)
                return
            }

            let kind = RemotePreviewCache.previewKind(for: entry.name)
            guard kind != .unsupported else {
                self.progress.stopAnimation(nil)
                self.showMessage(.unsupported)
                return
            }

            if entry.size > RemotePreviewCache.defaultMaxBytes {
                self.progress.stopAnimation(nil)
                self.showRemoteOversizePrompt(
                    remote: remote,
                    entry: entry,
                    kind: kind,
                    generation: currentGeneration
                )
                return
            }

            await self.loadCachedOrDownloadRemote(
                remote: remote,
                entry: entry,
                kind: kind,
                allowOversizeTemp: false,
                generation: currentGeneration
            )
        }
    }

    private func showRemoteOversizePrompt(
        remote: SftpPath,
        entry: SftpEntry,
        kind: RemotePreviewKind,
        generation currentGeneration: Int
    ) {
        showMessage(.remoteTooLarge(entry.size))
        actionButton.title = tr("Download to preview", "다운로드하여 미리보기", "下载并预览", "ダウンロードしてプレビュー")
        actionButton.isHidden = false
        pendingDownloadAction = { [weak self] in
            guard let self, currentGeneration == self.generation else { return }
            self.actionButton.isHidden = true
            self.pendingDownloadAction = nil
            self.showMessage(.loading(nil))
            self.progress.startAnimation(nil)
            self.activeTask?.cancel()
            self.activeTask = Task { [weak self] in
                await self?.loadCachedOrDownloadRemote(
                    remote: remote,
                    entry: entry,
                    kind: kind,
                    allowOversizeTemp: true,
                    generation: currentGeneration
                )
            }
        }
    }

    private func loadCachedOrDownloadRemote(
        remote: SftpPath,
        entry: SftpEntry,
        kind: RemotePreviewKind,
        allowOversizeTemp: Bool,
        generation currentGeneration: Int
    ) async {
        guard let sftp = AppServices.shared?.sftp else {
            progress.stopAnimation(nil)
            showMessage(.failed(uiText("Connect to {0} first.", remote.alias)))
            return
        }

        // 1. Check 15 MB LRU cache first when file fits within cache capacity.
        if !allowOversizeTemp,
           let cached = await RemotePreviewCache.shared.cachedFile(
               alias: remote.alias,
               posixPath: remote.path,
               size: entry.size,
               modifiedUTC: entry.modifiedUTC
           ) {
            guard currentGeneration == self.generation, !Task.isCancelled else { return }
            progress.stopAnimation(nil)
            await renderDownloadedRemoteFile(at: cached, kind: kind, generation: currentGeneration)
            return
        }

        // 2. Download cancellably from SFTP server.
        do {
            let localFile: URL
            if kind == .text && entry.size <= 4 * 1024 * 1024 && !allowOversizeTemp {
                let result = try await sftp.readTextFile(
                    alias: remote.alias,
                    path: remote.path,
                    maxBytes: Int(RemotePreviewCache.defaultMaxBytes)
                )
                guard currentGeneration == self.generation, !Task.isCancelled else { return }
                localFile = try await RemotePreviewCache.shared.store(
                    data: result.data,
                    alias: remote.alias,
                    posixPath: remote.path,
                    size: entry.size,
                    modifiedUTC: entry.modifiedUTC
                )
            } else {
                let downloaded = try await sftp.downloadToWorkingCopy(
                    alias: remote.alias,
                    path: remote.path
                ) { [weak self] percent in
                    Task { @MainActor [weak self] in
                        guard let self, currentGeneration == self.generation else { return }
                        if percent > 0 && percent < 100 {
                            self.showMessage(.loading("\(percent)%"))
                        }
                    }
                }
                if currentGeneration != self.generation || Task.isCancelled {
                    try? FileManager.default.removeItem(at: downloaded.localURL)
                    return
                }
                if allowOversizeTemp || entry.size > RemotePreviewCache.defaultMaxBytes {
                    localFile = downloaded.localURL
                    temporaryPreviewFiles.append(localFile)
                } else {
                    localFile = try await RemotePreviewCache.shared.store(
                        fromFile: downloaded.localURL,
                        alias: remote.alias,
                        posixPath: remote.path,
                        size: entry.size,
                        modifiedUTC: entry.modifiedUTC,
                        removeSource: true
                    )
                }
            }
            guard currentGeneration == self.generation, !Task.isCancelled else { return }
            progress.stopAnimation(nil)
            await renderDownloadedRemoteFile(at: localFile, kind: kind, generation: currentGeneration)
        } catch {
            guard currentGeneration == self.generation, !Task.isCancelled else { return }
            progress.stopAnimation(nil)
            showMessage(.failed(error.localizedDescription))
        }
    }

    private func renderDownloadedRemoteFile(at localURL: URL, kind: RemotePreviewKind, generation currentGeneration: Int) async {
        switch kind {
        case .pdf:
            showPDF(at: localURL)
            fadeInPreviewStage()
        case .image:
            struct DecodedRemoteImage: @unchecked Sendable {
                let image: NSImage?
                let dimensions: CGSize?
            }
            let decoded = await Task.detached(priority: .userInitiated) { () -> DecodedRemoteImage in
                guard !Task.isCancelled else { return DecodedRemoteImage(image: nil, dimensions: nil) }
                guard let source = CGImageSourceCreateWithURL(localURL as CFURL, nil) else {
                    return DecodedRemoteImage(image: NSImage(contentsOf: localURL), dimensions: nil)
                }
                var dims: CGSize?
                if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                   let w = props[kCGImagePropertyPixelWidth] as? NSNumber,
                   let h = props[kCGImagePropertyPixelHeight] as? NSNumber {
                    dims = CGSize(width: w.doubleValue, height: h.doubleValue)
                }
                if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1600
                ] as CFDictionary) {
                    return DecodedRemoteImage(image: NSImage(cgImage: thumb, size: .zero), dimensions: dims)
                }
                return DecodedRemoteImage(image: NSImage(contentsOf: localURL), dimensions: dims)
            }.value
            guard currentGeneration == self.generation, !Task.isCancelled else { return }
            if let image = decoded.image {
                if let dims = decoded.dimensions {
                    var updated = detailsTable.detailRows
                    let dimKey = tr("Dimensions", "치수", "尺寸", "大きさ")
                    if !updated.contains(where: { $0.0 == dimKey }) {
                        updated.append((dimKey, "\(Int(dims.width)) × \(Int(dims.height))"))
                        detailsTable.setRows(updated)
                    }
                }
                showImage(image)
                fadeInPreviewStage()
            } else {
                showMessage(.failed(nil))
            }
        case .text:
            let content = await Task.detached(priority: .userInitiated) { () -> String? in
                guard !Task.isCancelled, let data = try? Data(contentsOf: localURL) else { return nil }
                // Cap displayed text preview cleanly at 512 KB so giant logs never stall NSTextView.
                let slice = data.count > 512 * 1024 ? data.prefix(512 * 1024) : data[...]
                if let utf8 = String(data: slice, encoding: .utf8) { return utf8 }
                if let utf16 = String(data: slice, encoding: .utf16) { return utf16 }
                return String(data: slice, encoding: .isoLatin1)
            }.value
            guard currentGeneration == self.generation, !Task.isCancelled else { return }
            if let content {
                showText(content)
                fadeInPreviewStage()
            } else {
                showMessage(.unsupported)
            }
        case .unsupported:
            showMessage(.unsupported)
        }
    }

    // MARK: - Preview Surfaces

    private func showPDF(at url: URL) {
        clearPreviewRenderers()
        messageStack.isHidden = true
        messageState = .none
        let container = PDFPreviewContainerView()
        container.translatesAutoresizingMaskIntoConstraints = false
        previewStage.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: previewStage.topAnchor),
            container.bottomAnchor.constraint(equalTo: previewStage.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: previewStage.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: previewStage.trailingAnchor)
        ])
        pdfContainer = container
        container.load(url: url)
    }

    private func showImage(_ image: NSImage) {
        clearPreviewRenderers()
        messageStack.isHidden = true
        messageState = .none
        let imageView = PreviewPosterView(image: image)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        previewStage.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: previewStage.leadingAnchor, constant: 8),
            imageView.trailingAnchor.constraint(equalTo: previewStage.trailingAnchor, constant: -8),
            imageView.topAnchor.constraint(equalTo: previewStage.topAnchor, constant: 8),
            imageView.bottomAnchor.constraint(equalTo: previewStage.bottomAnchor, constant: -8)
        ])
        posterView = imageView
    }

    private func showText(_ text: String) {
        clearPreviewRenderers()
        messageStack.isHidden = true
        messageState = .none

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Palette.listBackground
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let editor = NSTextView()
        editor.isEditable = false
        editor.isSelectable = true
        editor.drawsBackground = true
        editor.backgroundColor = Palette.listBackground
        editor.textColor = Palette.text
        editor.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.textContainerInset = NSSize(width: 10, height: 10)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.string = text

        scroll.documentView = editor
        previewStage.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: previewStage.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: previewStage.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: previewStage.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: previewStage.bottomAnchor)
        ])
        textScrollView = scroll
        textView = editor
    }

    private func showQuickLook(for url: URL, poster: NSImage?) {
        clearPreviewRenderers()
        messageStack.isHidden = true
        messageState = .none

        if let poster {
            let imageView = PreviewPosterView(image: poster)
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            previewStage.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: previewStage.leadingAnchor, constant: 8),
                imageView.trailingAnchor.constraint(equalTo: previewStage.trailingAnchor, constant: -8),
                imageView.topAnchor.constraint(equalTo: previewStage.topAnchor, constant: 8),
                imageView.bottomAnchor.constraint(equalTo: previewStage.bottomAnchor, constant: -8)
            ])
            posterView = imageView
        }
        guard let preview = QLPreviewView(frame: previewStage.bounds, style: .normal) else {
            if poster == nil { showMessage(.unsupported) }
            return
        }
        preview.autostarts = false
        preview.shouldCloseWithWindow = true
        preview.translatesAutoresizingMaskIntoConstraints = false
        previewStage.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: previewStage.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: previewStage.trailingAnchor),
            preview.topAnchor.constraint(equalTo: previewStage.topAnchor),
            preview.bottomAnchor.constraint(equalTo: previewStage.bottomAnchor)
        ])
        preview.previewItem = url as NSURL
        quickLook = preview
    }

    private func showMessage(_ state: MessageState) {
        messageState = state
        messageStack.isHidden = false
        switch state {
        case .none:
            messageStack.isHidden = true
        case .empty:
            messageLabel.stringValue = uiText("Select a file to preview it.")
            actionButton.isHidden = true
        case .multiple(let count):
            messageLabel.stringValue = uiText("{0} items selected", "\(count)")
            actionButton.isHidden = true
        case .folder:
            messageLabel.stringValue = uiText("Folders are not previewed.")
            actionButton.isHidden = true
        case .loading(let detail):
            let base = uiText("Loading preview...")
            messageLabel.stringValue = detail.map { "\(base) \($0)" } ?? base
            actionButton.isHidden = true
        case .unsupported:
            messageLabel.stringValue = uiText("No preview is available for this file type.")
            actionButton.isHidden = true
        case .failed(let detail):
            let base = uiText("Could not show a preview of this file.")
            messageLabel.stringValue = detail.flatMap { $0.isEmpty ? nil : "\(base)\n\($0)" } ?? base
            actionButton.isHidden = true
        case .remoteTooLarge(let size):
            let limit = Format.bytes(RemotePreviewCache.defaultMaxBytes)
            messageLabel.stringValue = "\(Format.bytes(size)) (>\(limit))"
            actionButton.title = tr("Download to preview", "다운로드하여 미리보기", "下载并预览", "ダウンロードしてプレビュー")
        case .detached:
            messageLabel.stringValue = uiText("Preview")
            actionButton.title = uiText("Dock preview")
            actionButton.isHidden = false
            pendingDownloadAction = { [weak self] in self?.redockFromSelfFloating() }
        }
    }

    @objc private func actionButtonClicked() {
        pendingDownloadAction?()
    }

    private func clearPreviewRenderers() {
        quickLook?.close()
        quickLook?.removeFromSuperview()
        quickLook = nil

        posterView?.removeFromSuperview()
        posterView = nil

        pdfContainer?.unload()
        pdfContainer?.removeFromSuperview()
        pdfContainer = nil

        textScrollView?.removeFromSuperview()
        textScrollView = nil
        textView = nil
    }

    private func cleanupTemporaryPreviewFiles() {
        for file in temporaryPreviewFiles { try? FileManager.default.removeItem(at: file) }
        temporaryPreviewFiles.removeAll()
    }

    private func fadeInPreviewStage() {
        guard !Motion.reduceMotion else { return }
        previewStage.wantsLayer = true
        if let layer = previewStage.layer {
            layer.opacity = 0
            Motion.fade(layer, to: 1)
        }
    }

    private static func isStaticImageExtension(_ ext: String) -> Bool {
        ["png", "jpg", "jpeg", "webp", "heic", "heif", "bmp", "tif", "tiff", "icns"].contains(ext)
    }

    // MARK: - Details Sub-Pane Split

    private func updateDetailsVisibility() {
        let shouldShow = SettingsStore.shared.settings.showPreviewDetails && !urls.isEmpty && !isSelfDetached
        detailsTable.isHidden = !shouldShow
        applyDetailsSplitPosition()
    }

    private func applyDetailsSplitPosition() {
        let total = bodySplit.bounds.height
        guard total > 0, !applyingSplit else { return }
        applyingSplit = true
        defer { applyingSplit = false }

        if detailsTable.isHidden {
            bodySplit.adjustSubviews()
            previewStage.frame = bodySplit.bounds
            return
        }
        let targetDetails = max(120, min(total - 80, floor(total * detailsFraction)))
        let dividerPos = max(80, total - targetDetails - bodySplit.dividerThickness)
        bodySplit.adjustSubviews()
        bodySplit.setPosition(dividerPos, ofDividerAt: 0)
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        80
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(80, splitView.bounds.height - 120)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !applyingSplit, !detailsTable.isHidden, bodySplit.bounds.height > 0 else { return }
        let ratio = detailsTable.frame.height / bodySplit.bounds.height
        if ratio >= 0.15 && ratio <= 0.75 {
            detailsFraction = ratio
        }
    }

    // MARK: - Theme & Language

    private func updateHeaderButtons() {
        draggableTitle.dragEnabled = !isStandalone
        draggableTitle.window?.invalidateCursorRects(for: draggableTitle)

        newWindowButton.isHidden = isStandalone
        pinButton.isHidden = isStandalone
        detachButton.isHidden = isStandalone

        let hasSingle = urls.count == 1
        newWindowButton.isEnabled = hasSingle && !isSelfDetached
        pinButton.isEnabled = (!urls.isEmpty || isPinned) && !isSelfDetached
        detachButton.isEnabled = !isSelfDetached

        let newWinText = uiText("New window")
        let pinText = uiText(isPinned ? "Unpin" : "Pin")
        let detachText = uiText(isFloating ? "Dock preview" : "Detach preview")

        styleHeaderButton(newWindowButton, title: newWinText, active: false, enabled: newWindowButton.isEnabled)
        styleHeaderButton(pinButton, title: pinText, active: isPinned, enabled: pinButton.isEnabled)
        styleHeaderButton(detachButton, title: detachText, active: false, enabled: detachButton.isEnabled)

        newWindowButton.toolTip = newWinText
        pinButton.toolTip = pinText
        detachButton.toolTip = detachText
    }

    private func styleHeaderButton(_ button: NSButton, title: String, active: Bool, enabled: Bool) {
        let fg: NSColor = !enabled ? Palette.muted.withAlphaComponent(0.5) : (active ? Palette.accent : Palette.text)
        let bg: NSColor = active ? Palette.selected : .clear
        button.layer?.backgroundColor = bg.cgColor
        button.attributedTitle = NSAttributedString(
            string: " \(title) ",
            attributes: [
                .foregroundColor: fg,
                .font: NSFont.systemFont(ofSize: 11, weight: active ? .semibold : .regular)
            ]
        )
        button.setAccessibilityLabel(title)
    }

    func applyThemeAndLanguage() {
        let canvas = Palette.canvas
        view.layer?.backgroundColor = canvas.cgColor
        headerBar.layer?.backgroundColor = canvas.cgColor
        headerSeparator.layer?.backgroundColor = Palette.border.cgColor
        previewStage.layer?.backgroundColor = canvas.cgColor

        draggableTitle.label.font = Typography.tabTitleSelected
        draggableTitle.label.textColor = Palette.text
        messageLabel.font = Typography.list(SettingsStore.shared.settings.textSize)
        messageLabel.textColor = Palette.muted

        detailsTable.applyTheme()
        pdfContainer?.applyThemeAndLanguage()
        textScrollView?.backgroundColor = Palette.listBackground
        textView?.backgroundColor = Palette.listBackground
        textView?.textColor = Palette.text

        updateHeaderButtons()
        if case .none = messageState {} else { showMessage(messageState) }
        if urls.isEmpty { draggableTitle.label.stringValue = uiText("Preview") }
    }
}
