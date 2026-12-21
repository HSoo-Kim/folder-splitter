import AppKit

// Built-in 4 MB SFTP text editor matching Windows `SftpEditDialog.cs` 1:1.
// Preserves UTF-8 / UTF-8 BOM / UTF-16 LE / UTF-16 BE encoding and LF / CRLF / CR / Mixed line endings,
// and guards saves with baseline SHA-256 / version-stamp conflict detection.

@MainActor
final class SftpTextEditorWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate {
    private static var openEditors: [String: SftpTextEditorWindowController] = [:]

    private let location: SftpPath
    private let fileName: String
    private weak var workspace: (any SftpWorkspaceProviding)?
    private var onPublished: ((String, String) -> Void)?

    private let headerView = SftpThemedView()
    private var titleLabel: NSTextField!
    private var locationLabel: NSTextField!
    private var saveButton: NSButton!

    private let bodyContainer = SftpThemedView()
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private var noticeLabel: NSTextField!

    private var stateLabel: NSTextField!
    private let footerView = SftpThemedView()
    private var formatLabel: NSTextField!
    private var localCopyButton: NSButton!

    private var textDocument: SftpUITextCodec?
    private var originalData: Data?
    private var baselineStamp: SftpVersionStamp?
    private var dirty = false
    private var conflict = false
    private var busy = false
    private var statusIsError = false
    private var allowingDirtyClose = false
    private(set) var published = false
    private var loadTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?

    static var hasOpenEditors: Bool { !openEditors.isEmpty }

    @discardableResult
    static func open(
        alias: String,
        posixPath: String,
        workspace: (any SftpWorkspaceProviding)? = nil,
        parentWindow: NSWindow? = nil,
        onPublished: ((String, String) -> Void)? = nil
    ) -> SftpTextEditorWindowController {
        let resolvedWorkspace = workspace ?? AppServices.shared?.sftp
        let location = SftpPath(alias: alias, path: posixPath)
        if let existing = openEditors[location.canonicalKey] {
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let controller = SftpTextEditorWindowController(
            location: location,
            workspace: resolvedWorkspace,
            onPublished: onPublished
        )
        openEditors[location.canonicalKey] = controller
        if let window = controller.window {
            if let parentWindow {
                let pf = parentWindow.frame
                let wf = window.frame
                window.setFrameOrigin(NSPoint(
                    x: pf.midX - wf.width / 2,
                    y: pf.midY - wf.height / 2
                ))
            } else {
                window.center()
            }
            window.makeKeyAndOrderFront(nil)
        }
        controller.beginLoading()
        return controller
    }

    init(
        location: SftpPath,
        workspace: (any SftpWorkspaceProviding)? = nil,
        onPublished: ((String, String) -> Void)? = nil
    ) {
        self.location = location
        self.fileName = SftpPath.leaf(location.path)
        self.workspace = workspace ?? AppServices.shared?.sftp
        self.onPublished = onPublished

        let editorWindow = SftpEditorWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 476),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        editorWindow.minSize = NSSize(width: 516, height: 318)
        editorWindow.title = fileName + " — " + uiText("Server · {0}", location.alias)
        editorWindow.isReleasedWhenClosed = false
        editorWindow.setAccessibilityIdentifier("ServerEditor")

        super.init(window: editorWindow)
        editorWindow.delegate = self
        editorWindow.onSaveShortcut = { [weak self] in self?.saveClicked(nil) }
        editorWindow.onSaveLocalShortcut = { [weak self] in self?.saveLocalCopyClicked(nil) }
        editorWindow.onCloseShortcut = { [weak self] in self?.window?.performClose(nil) }

        buildContent()
        applyTheme()
        updateActions(working: true)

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
        loadTask?.cancel()
        saveTask?.cancel()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    // MARK: - Build UI

    private func buildContent() {
        guard let window, let root = window.contentView else { return }

        titleLabel = SftpSheetTheme.makeLabel(fileName, font: Typography.title(15), color: Palette.text)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.toolTip = fileName
        titleLabel.setAccessibilityIdentifier("ServerEditName")

        let parentPath = SftpPath.parent(location.path)
        locationLabel = SftpSheetTheme.makeLabel(
            uiText("Server · {0}", location.alias) + "    " + parentPath,
            font: Typography.list(.medium),
            color: Palette.accent
        )
        locationLabel.lineBreakMode = .byTruncatingMiddle
        locationLabel.toolTip = location.description
        locationLabel.setAccessibilityIdentifier("ServerEditLocation")

        let headerLeft = NSStackView(views: [titleLabel, locationLabel])
        headerLeft.orientation = .vertical
        headerLeft.alignment = .leading
        headerLeft.spacing = 2
        headerLeft.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        saveButton = SftpSheetTheme.makeButton(uiText("Save to server"), target: self, action: #selector(saveClicked(_:)), tone: .primary)
        saveButton.isHidden = true
        saveButton.toolTip = uiText("Save to server") + " (⌘S)"
        saveButton.setAccessibilityIdentifier("ServerEditSave")
        saveButton.setAccessibilityHelp("⌘S")

        headerLeft.translatesAutoresizingMaskIntoConstraints = false
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(headerLeft)
        headerView.addSubview(saveButton)
        NSLayoutConstraint.activate([
            headerLeft.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 15),
            headerLeft.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 10),
            headerLeft.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -10),
            headerLeft.trailingAnchor.constraint(lessThanOrEqualTo: saveButton.leadingAnchor, constant: -14),
            saveButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -15),
            saveButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor)
        ])

        // Editor body
        textView.delegate = self
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.usesFindBar = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = []
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityIdentifier("ServerEditBody")
        textView.setAccessibilityLabel(uiText("Server file"))

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.borderType = .noBorder
        scrollView.isHidden = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        noticeLabel = SftpSheetTheme.makeLabel(uiText("Loading..."), font: Typography.list(.medium), color: Palette.text, wrapping: true)
        noticeLabel.alignment = .center
        noticeLabel.setAccessibilityIdentifier("ServerEditNotice")
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(scrollView)
        bodyContainer.addSubview(noticeLabel)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            noticeLabel.centerXAnchor.constraint(equalTo: bodyContainer.centerXAnchor),
            noticeLabel.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
            noticeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: bodyContainer.leadingAnchor, constant: 24),
            noticeLabel.trailingAnchor.constraint(lessThanOrEqualTo: bodyContainer.trailingAnchor, constant: -24)
        ])

        stateLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.small), color: Palette.muted)
        stateLabel.lineBreakMode = .byTruncatingTail
        stateLabel.setAccessibilityIdentifier("ServerEditState")
        stateLabel.translatesAutoresizingMaskIntoConstraints = false

        formatLabel = SftpSheetTheme.makeLabel("", font: Typography.listSecondary(.small), color: Palette.muted)
        formatLabel.lineBreakMode = .byTruncatingTail
        formatLabel.setAccessibilityIdentifier("ServerEditFormat")
        formatLabel.translatesAutoresizingMaskIntoConstraints = false

        localCopyButton = SftpSheetTheme.makeButton(uiText("Save a local copy…"), target: self, action: #selector(saveLocalCopyClicked(_:)))
        localCopyButton.isEnabled = false
        localCopyButton.toolTip = uiText("Save a local copy…") + " (⇧⌘S)"
        localCopyButton.setAccessibilityIdentifier("ServerEditLocal")
        localCopyButton.translatesAutoresizingMaskIntoConstraints = false

        footerView.translatesAutoresizingMaskIntoConstraints = false
        footerView.addSubview(formatLabel)
        footerView.addSubview(localCopyButton)
        NSLayoutConstraint.activate([
            formatLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 15),
            formatLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            formatLabel.trailingAnchor.constraint(lessThanOrEqualTo: localCopyButton.leadingAnchor, constant: -12),
            localCopyButton.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -15),
            localCopyButton.topAnchor.constraint(equalTo: footerView.topAnchor, constant: 6),
            localCopyButton.bottomAnchor.constraint(equalTo: footerView.bottomAnchor, constant: -9)
        ])

        root.addSubview(headerView)
        root.addSubview(bodyContainer)
        root.addSubview(stateLabel)
        root.addSubview(footerView)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: root.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            bodyContainer.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            bodyContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bodyContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            stateLabel.topAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: 7),
            stateLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stateLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stateLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),

            footerView.topAnchor.constraint(equalTo: stateLabel.bottomAnchor),
            footerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        headerView.fillColor = Palette.canvas
        footerView.fillColor = Palette.canvas
        bodyContainer.fillColor = Palette.surface
        titleLabel.textColor = Palette.text
        locationLabel.textColor = Palette.accent
        noticeLabel.textColor = Palette.text
        formatLabel.textColor = Palette.muted
        stateLabel.textColor = statusIsError ? Palette.errorText : Palette.muted
        textView.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textView.textColor = Palette.text
        textView.backgroundColor = Palette.surface
        textView.insertionPointColor = Palette.text
        scrollView.backgroundColor = Palette.surface
        SftpSheetTheme.styleButton(saveButton, tone: .primary)
    }

    // MARK: - Loading & Saving

    private func setStatus(_ message: String, isError: Bool = false) {
        statusIsError = isError
        stateLabel.textColor = isError ? Palette.errorText : Palette.muted
        stateLabel.stringValue = message
    }

    private func updateActions(working: Bool) {
        busy = working
        textView.isEditable = !working
        saveButton.isEnabled = !working && !conflict && dirty
        localCopyButton.isEnabled = !working && originalData != nil
    }

    private func updateFormatLabel() {
        guard let originalData else {
            formatLabel.stringValue = ""
            return
        }
        let prefix = textDocument.map { $0.formatSummary + "   ·   " } ?? ""
        formatLabel.stringValue = prefix + Format.bytes(Int64(originalData.count))
    }

    private func currentSnapshot() -> Data {
        guard let originalData else { return Data() }
        guard let textDocument, dirty else { return originalData }
        return textDocument.encode(textView.string)
    }

    private func beginLoading() {
        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            await self?.loadFile()
        }
    }

    private func loadFile() async {
        updateActions(working: true)
        setStatus("")
        guard let workspace else {
            noticeLabel.stringValue = uiText("Could not open the file. Check the server connection and read permissions.")
            updateActions(working: false)
            return
        }

        do {
            let (data, stamp) = try await workspace.readTextFile(
                alias: location.alias,
                path: location.path,
                maxBytes: SftpUITextCodec.maxBytes
            )
            guard !Task.isCancelled else { return }
            originalData = data
            baselineStamp = stamp
            let decoded = await Task.detached(priority: .userInitiated) {
                SftpUITextCodec.decode(data)
            }.value
            guard !Task.isCancelled else { return }
            textDocument = decoded

            if let decoded {
                textView.string = decoded.text
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.undoManager?.removeAllActions()
                dirty = false
                noticeLabel.isHidden = true
                saveButton.isHidden = false
                scrollView.isHidden = false
                window?.makeFirstResponder(textView)
            } else {
                // Shrink centered window for uneditable binary format, matching Windows 570x318.
                if let window {
                    let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
                    let targetSize = NSSize(width: 570, height: 318)
                    window.setContentSize(targetSize)
                    let newFrame = window.frame
                    window.setFrameOrigin(NSPoint(x: center.x - newFrame.width / 2, y: center.y - newFrame.height / 2))
                }
                noticeLabel.stringValue = uiText("This format cannot be edited here. Save a local copy to open it safely.")
                noticeLabel.isHidden = false
                scrollView.isHidden = true
            }
            updateFormatLabel()
        } catch is CancellationError {
            return
        } catch {
            noticeLabel.stringValue = uiText("Could not open the file. Check the server connection and read permissions.")
            noticeLabel.isHidden = false
            scrollView.isHidden = true
        }
        updateActions(working: false)
    }

    func textDidChange(_ notification: Notification) {
        guard !dirty else { return }
        dirty = true
        setStatus(uiText("Unsaved changes"))
        updateActions(working: false)
    }

    @objc private func saveClicked(_ sender: Any?) {
        guard saveButton.isEnabled, !busy else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            await self?.performSave()
        }
    }

    private func performSave() async {
        guard let workspace, let originalData, let baselineStamp else { return }
        updateActions(working: true)
        setStatus(uiText("Saving to server…"))

        let doc = textDocument
        let currentText = textView.string
        let isDirty = dirty
        let snapshot: Data = await Task.detached(priority: .userInitiated) {
            guard let doc, isDirty else { return originalData }
            return doc.encode(currentText)
        }.value

        if snapshot.count > SftpUITextCodec.maxBytes {
            setStatus(uiText("Saved changes are too large for direct editing. Save a local copy."), isError: true)
            updateActions(working: false)
            return
        }

        if snapshot == originalData {
            setStatus(uiText("No changes to save."))
            dirty = false
            updateActions(working: false)
            return
        }

        do {
            let nextStamp = try await workspace.writeTextFile(
                alias: location.alias,
                path: location.path,
                data: snapshot,
                expectedBaseline: baselineStamp
            )
            self.originalData = snapshot
            self.baselineStamp = nextStamp
            self.published = true
            if let redecoded = SftpUITextCodec.decode(snapshot) {
                self.textDocument = redecoded
            }
            self.dirty = false
            updateFormatLabel()
            setStatus(uiText("Saved to {0} at {1}", location.alias, SftpUIFormat.timeOnly(Date())))
            onPublished?(location.alias, SftpPath.parent(location.path))
        } catch is CancellationError {
            // Leave dirty as-is
        } catch {
            if SftpUIErrorClassifier.isConflict(error) {
                conflict = true
                setStatus(
                    uiText("The server file changed or was removed. Your edits are here. Save a local copy before reopening."),
                    isError: true
                )
            } else {
                let connected = workspace.connectionState(for: location.alias).isConnected
                setStatus(
                    uiText(connected
                        ? "Could not save to the server. Retry or save a local copy."
                        : "Disconnected. Save a local copy before closing."),
                    isError: true
                )
            }
        }

        updateActions(working: false)
        if !scrollView.isHidden {
            window?.makeFirstResponder(textView)
        }
    }

    @objc private func saveLocalCopyClicked(_ sender: Any?) {
        guard localCopyButton.isEnabled, let window else { return }
        let panel = NSSavePanel()
        panel.title = uiText("Save a local copy…")
        panel.nameFieldStringValue = SftpUILocalAppClassifier.safeLocalName(fileName)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let targetURL = panel.url else { return }
            Task { @MainActor in
                await self.writeLocalCopy(to: targetURL)
            }
        }
    }

    private func writeLocalCopy(to targetURL: URL) async {
        updateActions(working: true)
        let snapshot = currentSnapshot()
        let writeError: Error? = await Task.detached(priority: .userInitiated) {
            do {
                try snapshot.write(to: targetURL, options: .atomic)
                return nil
            } catch {
                return error
            }
        }.value

        if writeError == nil {
            setStatus(uiText("Local copy saved. The server file is unchanged."))
        } else {
            setStatus(uiText("Local copy could not be saved. Choose another location."), isError: true)
        }
        updateActions(working: false)
    }

    // MARK: - Window Close & Dirty Guard

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if busy && originalData != nil { return false }
        if dirty && !allowingDirtyClose {
            Task { @MainActor [weak self] in
                guard let self, let window = self.window else { return }
                let discard = await SftpFileDialogs.confirmDiscardEdits(location: self.location, in: window)
                if discard {
                    self.allowingDirtyClose = true
                    window.close()
                }
            }
            return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        loadTask?.cancel()
        saveTask?.cancel()
        if Self.openEditors[location.canonicalKey] === self {
            Self.openEditors.removeValue(forKey: location.canonicalKey)
        }
    }
}

private final class SftpEditorWindow: NSWindow {
    var onSaveShortcut: (() -> Void)?
    var onSaveLocalShortcut: (() -> Void)?
    var onCloseShortcut: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command && key == "s" {
            onSaveShortcut?()
            return true
        }
        if flags == [.command, .shift] && key == "s" {
            onSaveLocalShortcut?()
            return true
        }
        if flags == .command && key == "a", let tv = firstResponder as? NSTextView {
            tv.selectAll(nil)
            return true
        }
        if flags == .command && key == "w" {
            onCloseShortcut?()
            return true
        }
        if event.keyCode == 53 && flags.isEmpty { // Esc
            onCloseShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
