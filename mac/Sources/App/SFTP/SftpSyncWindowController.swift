import AppKit
import Darwin

// Modeless Local App Auto Save window + singleton coordinator matching Windows `SftpSyncWindow.cs`
// and `SftpAutoSave.cs` 1:1. Tracks at most one session per `(alias, posixPath)` and provides
// `hasActiveSessions` for the app-quit guard.

// MARK: - Singleton Coordinator

@MainActor
final class SftpSyncCoordinator {
    static let shared = SftpSyncCoordinator()

    private var controllers: [String: SftpSyncWindowController] = [:]
    var onPublished: ((String, String) -> Void)?

    private init() {}

    /// True while any Local App Auto Save window is open (used for app-quit guard).
    var hasActiveSessions: Bool { !controllers.isEmpty }

    func existingWindow(alias: String, posixPath: String) -> SftpSyncWindowController? {
        let key = SftpPath(alias: alias, path: posixPath).canonicalKey
        return controllers[key]
    }

    @discardableResult
    func open(
        alias: String,
        posixPath: String,
        workspace: (any SftpWorkspaceProviding)? = nil,
        parentWindow: NSWindow? = nil
    ) -> SftpSyncWindowController? {
        let resolvedWorkspace = workspace ?? AppServices.shared?.sftp
        let location = SftpPath(alias: alias, path: posixPath)
        let key = location.canonicalKey
        if let existing = controllers[key] {
            existing.reveal(finishRequested: false)
            return existing
        }
        let kind = SftpUILocalAppClassifier.classify(SftpPath.leaf(location.path))
        guard kind != .none else { return nil }

        let controller = SftpSyncWindowController(
            location: location,
            appKind: kind,
            workspace: resolvedWorkspace,
            onPublished: { [weak self] publishedAlias, parentPath in
                self?.onPublished?(publishedAlias, parentPath)
            },
            onClosed: { [weak self] in
                self?.controllers.removeValue(forKey: key)
            }
        )
        controllers[key] = controller
        controller.present(near: parentWindow)
        return controller
    }

    /// Reveals the first active Auto Save session with a quit-guard reminder and returns `true`
    /// if quit should be aborted while sessions remain active.
    func revealActiveSessionForQuitGuard() -> Bool {
        guard let first = controllers.values.first else { return false }
        first.reveal(finishRequested: true)
        return true
    }
}

// MARK: - Modeless Sync Window Controller

@MainActor
final class SftpSyncWindowController: NSWindowController, NSWindowDelegate {
    private let location: SftpPath
    private let fileName: String
    private let appKind: SftpEditAppKind
    private weak var workspace: (any SftpWorkspaceProviding)?
    private let onPublished: (String, String) -> Void
    private let onClosed: () -> Void

    // UI elements matching SftpSyncWindow.cs
    private var nameLabel: NSTextField!
    private var locationLabel: NSTextField!
    private let divider = SftpThemedView()
    private var statusLabel: NSTextField!
    private var hintLabel: NSTextField!
    private var detailLabel: NSTextField!
    private var openFolderButton: NSButton!
    private var finishButton: NSButton!
    private var contextualButton: NSButton!

    // Session state
    private var profileSnapshot: SftpProfile?
    private var rootPathSnapshot: String?
    private var localFileURL: URL?
    private var baselineStamp: SftpVersionStamp?
    private var baselineHashHex: String?
    private var baselineLength: Int64 = 0

    private var saveState: SftpAutoSaveState = .watching
    private var busy = false
    private var opening = false
    private var openFailed = false
    private var finishing = false
    private var removeWorkingCopyOnClose = false
    private var allowCloseWithoutPrompt = false
    private var stopping = false
    private var paused = false
    private var queuedAfterBusy = false
    private var lastSavedAt: Date?
    private var watchRevision: Int64 = 0
    private var waitingAttempts = 0
    private var lastObservedFileStat: (mtime: Date?, size: Int64)?

    private var activeTask: Task<Void, Never>?
    private var debounceWorkItem: DispatchWorkItem?
    private var retryTimer: Timer?
    private var pollTimer: Timer?
    private var dirWatcher: DispatchSourceFileSystemObject?
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var stateObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?

    init(
        location: SftpPath,
        appKind: SftpEditAppKind,
        workspace: (any SftpWorkspaceProviding)?,
        onPublished: @escaping (String, String) -> Void,
        onClosed: @escaping () -> Void
    ) {
        self.location = location
        self.fileName = SftpPath.leaf(location.path)
        self.appKind = appKind
        self.workspace = workspace
        self.onPublished = onPublished
        self.onClosed = onClosed
        self.profileSnapshot = workspace?.find(alias: location.alias)
        self.rootPathSnapshot = workspace?.rootPath(for: location.alias)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 224),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = uiText("Server Auto Save") + " — " + fileName
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("ServerSync")

        super.init(window: window)
        window.delegate = self

        buildContent()
        applyTheme()

        stateObserver = NotificationCenter.default.addObserver(
            forName: .sftpStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleConnectionStateChanged() }
        }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applyTheme() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        activeTask?.cancel()
        debounceWorkItem?.cancel()
        retryTimer?.invalidate()
        pollTimer?.invalidate()
        dirWatcher?.cancel()
        fileWatcher?.cancel()
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    func present(near parentWindow: NSWindow?) {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        if let parentWindow {
            let pf = parentWindow.frame
            let wf = window.frame
            window.setFrameOrigin(NSPoint(x: pf.midX - wf.width / 2, y: pf.midY - wf.height / 2))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        startSession()
    }

    func reveal(finishRequested: Bool) {
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if finishRequested {
            hintLabel.stringValue = uiText("Finish editing before closing Folder Splitter.")
        }
    }

    // MARK: - Build UI

    private func buildContent() {
        guard let window, let root = window.contentView else { return }

        nameLabel = SftpSheetTheme.makeLabel(fileName, font: Typography.title(15), color: Palette.text)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.toolTip = fileName
        nameLabel.setAccessibilityIdentifier("ServerSyncName")

        locationLabel = SftpSheetTheme.makeLabel(
            uiText("Server · {0}", location.alias) + "    " + SftpPath.parent(location.path),
            font: Typography.list(.medium),
            color: Palette.accent
        )
        locationLabel.lineBreakMode = .byTruncatingMiddle
        locationLabel.toolTip = location.description
        locationLabel.setAccessibilityIdentifier("ServerSyncLocation")

        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true

        statusLabel = SftpSheetTheme.makeLabel(uiText("Loading..."), font: Typography.title(14), color: Palette.text, wrapping: true)
        statusLabel.setAccessibilityIdentifier("ServerSyncStatus")

        hintLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.medium), color: Palette.muted, wrapping: true)
        hintLabel.setAccessibilityIdentifier("ServerSyncHint")

        detailLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.small), color: Palette.muted)
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.setAccessibilityIdentifier("ServerSyncLocal")

        openFolderButton = SftpSheetTheme.makeButton(uiText("Open working folder"), target: self, action: #selector(openWorkingFolderClicked(_:)))
        openFolderButton.isEnabled = false
        openFolderButton.setAccessibilityIdentifier("ServerSyncFolder")

        finishButton = SftpSheetTheme.makeButton(uiText("Cancel"), target: self, action: #selector(finishClicked(_:)))
        finishButton.setAccessibilityIdentifier("ServerSyncFinish")

        contextualButton = SftpSheetTheme.makeButton(uiText("Retry"), target: self, action: #selector(contextualClicked(_:)), tone: .primary)
        contextualButton.isHidden = true
        contextualButton.setAccessibilityIdentifier("ServerSyncRetry")

        let buttons = NSStackView(views: [openFolderButton, NSView(), finishButton, contextualButton])
        buttons.orientation = .horizontal
        buttons.spacing = Metrics.s
        buttons.alignment = .centerY

        let stack = NSStackView(views: [nameLabel, locationLabel, divider, statusLabel, hintLabel, detailLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(10, after: locationLabel)
        stack.setCustomSpacing(12, after: divider)
        stack.setCustomSpacing(6, after: statusLabel)
        stack.setCustomSpacing(8, after: hintLabel)
        stack.setCustomSpacing(14, after: detailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 15),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            stack.widthAnchor.constraint(equalToConstant: 484),
            nameLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            locationLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hintLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        nameLabel.textColor = Palette.text
        locationLabel.textColor = Palette.accent
        divider.fillColor = Palette.border
        hintLabel.textColor = Palette.muted
        detailLabel.textColor = Palette.muted
        SftpSheetTheme.styleButton(contextualButton, tone: .primary)
        if localFileURL != nil {
            renderState()
        } else {
            statusLabel.textColor = Palette.text
        }
    }

    // MARK: - Download & Launch Session

    private func startSession() {
        guard let workspace else {
            showDownloadFailed()
            return
        }
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (localURL, stamp) = try await workspace.downloadToWorkingCopy(
                    alias: self.location.alias,
                    path: self.location.path,
                    progress: { [weak self] pct in
                        Task { @MainActor [weak self] in
                            guard let self, self.localFileURL == nil else { return }
                            self.statusLabel.stringValue = uiText("Downloading from server · {0}%", String(pct))
                        }
                    }
                )
                guard !Task.isCancelled else {
                    self.removeWorkingCopyIfEmpty(localURL)
                    return
                }
                let initialMeta = await Self.hashFile(at: localURL)
                guard !Task.isCancelled else { return }

                self.localFileURL = localURL
                self.baselineStamp = stamp
                self.baselineHashHex = initialMeta?.hashHex ?? stamp.sha256Hex
                self.baselineLength = initialMeta?.length ?? stamp.size
                self.detailLabel.stringValue = uiText("Working copy: {0}", localURL.path)
                self.detailLabel.toolTip = localURL.path
                self.openFolderButton.isEnabled = true

                self.opening = true
                self.statusLabel.stringValue = uiText("Opening local app…")
                self.finishButton.isEnabled = false

                let opened = await SftpUILocalAppClassifier.openLocally(localURL, kind: self.appKind)
                self.opening = false
                if !opened { self.openFailed = true }

                self.startWatching(fileURL: localURL)
                self.saveState = workspace.connectionState(for: self.location.alias).isConnected ? .watching : .offline
                self.renderState()
            } catch is CancellationError {
                return
            } catch {
                self.showDownloadFailed()
            }
        }
    }

    private func showDownloadFailed() {
        statusLabel.textColor = Palette.errorText
        statusLabel.stringValue = uiText("Could not download the file. Check the connection, permissions and free disk space.")
        finishButton.title = uiText("Close")
        finishButton.setAccessibilityLabel(uiText("Close"))
        finishButton.isEnabled = true
    }

    // MARK: - Directory Watcher & Auto Save Sync

    private func startWatching(fileURL: URL) {
        stopWatching()
        let folderURL = fileURL.deletingLastPathComponent()
        let folderFD = Darwin.open(folderURL.path, O_EVTONLY)
        if folderFD >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: folderFD,
                eventMask: [.write, .rename, .attrib, .extend, .delete],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.reattachFileWatcher(fileURL: fileURL)
                self.scheduleFileChangeCheck()
            }
            source.setCancelHandler {
                Darwin.close(folderFD)
            }
            dirWatcher = source
            source.resume()
        }
        reattachFileWatcher(fileURL: fileURL)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.lastObservedFileStat = await Self.statFile(at: fileURL)
        }
        let poll = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.pollWorkingCopyIfNeeded(fileURL: fileURL)
            }
        }
        RunLoop.main.add(poll, forMode: .common)
        pollTimer = poll
    }

    private func pollWorkingCopyIfNeeded(fileURL: URL) async {
        guard !paused, !busy, !finishing, !allowCloseWithoutPrompt else { return }
        guard let current = await Self.statFile(at: fileURL) else { return }
        if let prev = lastObservedFileStat {
            if prev.mtime != current.mtime || prev.size != current.size {
                lastObservedFileStat = current
                reattachFileWatcher(fileURL: fileURL)
                scheduleFileChangeCheck()
            }
        } else {
            lastObservedFileStat = current
        }
    }

    private func reattachFileWatcher(fileURL: URL) {
        fileWatcher?.cancel()
        fileWatcher = nil
        let fd = Darwin.open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleFileChangeCheck()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        fileWatcher = source
        source.resume()
    }

    private func stopWatching() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        retryTimer?.invalidate()
        retryTimer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        dirWatcher?.cancel()
        dirWatcher = nil
        fileWatcher?.cancel()
        fileWatcher = nil
    }

    private func scheduleFileChangeCheck() {
        watchRevision += 1
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.onLocalChangeDetected()
            }
        }
        debounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func onLocalChangeDetected() {
        guard !paused, !allowCloseWithoutPrompt else { return }
        switch saveState {
        case .offline, .failed, .cancelled, .conflict:
            return
        default:
            break
        }
        if busy {
            queuedAfterBusy = true
            return
        }
        activeTask = Task { @MainActor [weak self] in
            await self?.performSync(allowEmpty: false)
        }
    }

    private func handleConnectionStateChanged() {
        guard !busy, saveState != .conflict, let workspace else { return }
        if !workspace.connectionState(for: location.alias).isConnected {
            retryTimer?.invalidate()
            retryTimer = nil
            saveState = .offline
            renderState()
        }
    }

    private func scheduleWaitingRetry() {
        guard workspace?.connectionState(for: location.alias).isConnected == true else {
            saveState = .offline
            renderState()
            return
        }
        waitingAttempts += 1
        let delay: TimeInterval = waitingAttempts > 5 ? 4.0 : 1.0
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onLocalChangeDetected()
            }
        }
        saveState = .waiting
        renderState()
    }

    private func performSync(allowEmpty: Bool) async {
        retryTimer?.invalidate()
        retryTimer = nil
        guard let workspace, let localFileURL, let baselineStamp else { return }
        guard workspace.connectionState(for: location.alias).isConnected else {
            saveState = .offline
            renderState()
            return
        }

        busy = true
        let startRevision = watchRevision
        saveState = .reading
        renderState()

        defer {
            busy = false
            renderState()
            if queuedAfterBusy {
                queuedAfterBusy = false
                if watchRevision != startRevision {
                    onLocalChangeDetected()
                }
            }
        }

        // Capture & settle check off main thread (matches SftpWorkingCopy.PrepareCoreAsync 260ms settle).
        let captured = await Self.captureSettledSnapshot(at: localFileURL)
        guard !Task.isCancelled else {
            saveState = .cancelled
            return
        }
        guard let captured else {
            scheduleWaitingRetry()
            return
        }

        if let baselineHashHex, captured.hashHex == baselineHashHex && captured.length == baselineLength {
            saveState = lastSavedAt.map { .saved(at: $0) } ?? .watching
            return
        }

        if captured.length == 0 && !allowEmpty {
            saveState = .empty
            return
        }

        waitingAttempts = 0
        saveState = .uploading(percent: 0)
        renderState()

        do {
            let updatedStamp = try await workspace.writeTextFile(
                alias: location.alias,
                path: location.path,
                data: captured.data,
                expectedBaseline: baselineStamp
            )
            self.baselineStamp = updatedStamp
            self.baselineHashHex = captured.hashHex
            self.baselineLength = captured.length
            self.lastObservedFileStat = await Self.statFile(at: localFileURL)
            let now = Date()
            self.lastSavedAt = now
            self.saveState = .saved(at: now)
            onPublished(location.alias, SftpPath.parent(location.path))
        } catch is CancellationError {
            saveState = .cancelled
        } catch {
            if SftpUIErrorClassifier.isConflict(error) {
                saveState = .conflict
            } else if !workspace.connectionState(for: location.alias).isConnected {
                saveState = .offline
            } else {
                saveState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Actions

    @objc private func openWorkingFolderClicked(_ sender: Any?) {
        guard let localFileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([localFileURL])
    }

    @objc private func contextualClicked(_ sender: Any?) {
        if busy {
            activeTask?.cancel()
            workspace?.cancelPendingOperation(alias: location.alias)
            return
        }
        activeTask = Task { @MainActor [weak self] in
            await self?.retryOrReconnect()
        }
    }

    private func retryOrReconnect() async {
        guard !busy, saveState != .conflict, let workspace else { return }
        if !workspace.connectionState(for: location.alias).isConnected {
            guard let expectedProfile = profileSnapshot,
                  workspace.find(alias: location.alias) == expectedProfile,
                  !expectedProfile.fingerprint.isEmpty else {
                saveState = .conflict
                renderState()
                return
            }
            busy = true
            renderState()
            let reconnected = await SftpUIConnectionFlow.connect(alias: location.alias, workspace: workspace, in: window)
            busy = false
            guard reconnected else {
                saveState = .offline
                renderState()
                return
            }
            if workspace.find(alias: location.alias) != expectedProfile
                || workspace.rootPath(for: location.alias) != rootPathSnapshot {
                saveState = .conflict
                renderState()
                return
            }
        }
        waitingAttempts = 0
        await performSync(allowEmpty: saveState == .empty)
    }

    @objc private func finishClicked(_ sender: Any?) {
        guard localFileURL != nil else {
            allowCloseWithoutPrompt = true
            window?.close()
            return
        }
        switch saveState {
        case .watching, .saved:
            break
        default:
            // Problem state ("Keep copy and stop"): route through windowShouldClose confirmation.
            window?.performClose(nil)
            return
        }

        finishing = true
        finishButton.isEnabled = false
        statusLabel.stringValue = uiText("Checking local changes…")
        paused = true
        retryTimer?.invalidate()

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.finishing = false
                if !self.allowCloseWithoutPrompt {
                    self.paused = false
                    self.renderState()
                }
            }
            if !(await self.canSafelyRemoveWorkingCopy()) {
                await self.retryOrReconnect()
                if !(await self.canSafelyRemoveWorkingCopy()) {
                    return
                }
            }
            self.removeWorkingCopyOnClose = true
            self.allowCloseWithoutPrompt = true
            self.finishing = false
            self.window?.performClose(nil)
        }
    }

    private func canSafelyRemoveWorkingCopy() async -> Bool {
        guard !busy, let localFileURL, let workspace,
              workspace.connectionState(for: location.alias).isConnected else { return false }
        switch saveState {
        case .watching, .saved:
            break
        default:
            return false
        }
        let rev = watchRevision
        guard let meta = await Self.hashFile(at: localFileURL) else { return false }
        return rev == watchRevision && meta.hashHex == baselineHashHex && meta.length == baselineLength
    }

    // MARK: - Render State

    private func renderState() {
        let isProblem: Bool
        switch saveState {
        case .conflict, .offline, .failed, .cancelled, .empty:
            isProblem = true
        default:
            isProblem = false
        }
        statusLabel.textColor = isProblem ? Palette.errorText : Palette.text

        switch saveState {
        case .reading:
            statusLabel.stringValue = uiText("Checking local changes…")
        case .waiting:
            statusLabel.stringValue = uiText("The file is busy. Auto Save will resume when it is available.")
        case .uploading(let pct):
            statusLabel.stringValue = uiText("Uploading to server · {0}%", String(pct))
        case .verifying(let pct):
            statusLabel.stringValue = uiText("Verifying upload and original · {0}%", String(pct))
        case .saved(let date):
            statusLabel.stringValue = uiText("Saved to {0} at {1}", location.alias, SftpUIFormat.timeOnly(date))
        case .empty:
            statusLabel.stringValue = uiText("The local file is empty. Auto Save paused.")
        case .offline:
            statusLabel.stringValue = uiText(busy ? "Reconnecting…" : "Disconnected. Your changes are in the working folder.")
        case .conflict:
            statusLabel.stringValue = uiText("The server original changed. Auto Save stopped.")
        case .failed:
            statusLabel.stringValue = uiText("Upload failed. The working copy is safe.")
        case .cancelled:
            statusLabel.stringValue = uiText("Save cancelled. Your changes are in the working folder.")
        case .watching:
            statusLabel.stringValue = uiText("Auto Save is on")
        }

        let hintText: String
        switch saveState {
        case .offline:
            hintText = uiText("Reconnect to send your edits after checking the server original.")
        case .empty:
            hintText = uiText("Only save an empty file if you meant to erase all content.")
        case .failed:
            hintText = uiText("Check the connection, free disk space and write permissions, then try again.")
        case .cancelled:
            hintText = uiText("Choose Retry to resume Auto Save.")
        case .conflict:
            hintText = uiText("Compare the local copy with the server file before uploading it manually.")
        default:
            if openFailed {
                hintText = uiText("No app opened. Edit the file in the working folder to sync changes.")
            } else {
                hintText = SftpUIFormat.macShortcutHint(
                    uiText("Save with Ctrl+S in the local app. Close the file there before finishing.")
                )
            }
        }
        hintLabel.stringValue = hintText

        let cancellable: Bool
        switch saveState {
        case .reading, .uploading, .verifying:
            cancellable = busy
        default:
            cancellable = false
        }

        let showContextual: Bool
        let contextualKey: String
        if cancellable {
            showContextual = true
            contextualKey = "Cancel transfer"
        } else {
            switch saveState {
            case .offline:
                showContextual = true
                contextualKey = "Reconnect"
            case .empty:
                showContextual = true
                contextualKey = "Save empty file"
            case .failed, .cancelled:
                showContextual = true
                contextualKey = "Retry"
            default:
                showContextual = false
                contextualKey = "Retry"
            }
        }
        contextualButton.isHidden = !showContextual
        contextualButton.title = uiText(contextualKey)
        contextualButton.setAccessibilityLabel(uiText(contextualKey))
        contextualButton.isEnabled = cancellable || (!busy && !finishing)

        finishButton.isEnabled = !busy && !opening && !finishing
        let finishTitle = uiText(isProblem ? "Keep copy and stop" : "Finish editing")
        finishButton.title = finishTitle
        finishButton.setAccessibilityLabel(finishTitle)
    }

    // MARK: - Window Close Guard

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if opening || stopping || finishing || busy { return false }
        guard let localFileURL else { return true }
        if allowCloseWithoutPrompt {
            stopWatching()
            return true
        }
        stopping = true
        paused = true
        retryTimer?.invalidate()
        Task { @MainActor [weak self] in
            guard let self, let window = self.window else { return }
            let keepAndStop = await SftpFileDialogs.confirmStopAutoSave(
                location: self.location,
                localPath: localFileURL.path,
                in: window
            )
            self.stopping = false
            if keepAndStop {
                self.stopWatching()
                self.removeWorkingCopyOnClose = false
                self.allowCloseWithoutPrompt = true
                window.close()
            } else {
                self.paused = false
                self.onLocalChangeDetected()
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        activeTask?.cancel()
        stopWatching()
        if removeWorkingCopyOnClose, let localFileURL {
            removeWorkingCopyIfEmpty(localFileURL)
        }
        onClosed()
    }

    // MARK: - Off-Main-Thread File Helpers

    private struct SettledSnapshot: Sendable {
        let data: Data
        let hashHex: String
        let length: Int64
    }

    private static func statFile(at url: URL) async -> (mtime: Date?, size: Int64)? {
        await Task.detached(priority: .utility) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value else { return nil }
            return (attrs[.modificationDate] as? Date, size)
        }.value
    }

    private static func hashFile(at url: URL) async -> (hashHex: String, length: Int64)? {
        await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return (SftpUIFormat.sha256Hex(of: data), Int64(data.count))
        }.value
    }

    private static func captureSettledSnapshot(at url: URL) async -> SettledSnapshot? {
        await Task.detached(priority: .userInitiated) {
            guard let first = try? Data(contentsOf: url) else { return nil }
            let firstHash = SftpUIFormat.sha256Hex(of: first)
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled else { return nil }
            guard let second = try? Data(contentsOf: url), second == first else { return nil }
            return SettledSnapshot(data: first, hashHex: firstHash, length: Int64(first.count))
        }.value
    }

    private func removeWorkingCopyIfEmpty(_ fileURL: URL) {
        let folder = fileURL.deletingLastPathComponent()
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            try? fm.removeItem(at: fileURL)
            if let contents = try? fm.contentsOfDirectory(atPath: folder.path), contents.isEmpty {
                try? fm.removeItem(at: folder)
            }
        }
    }
}
