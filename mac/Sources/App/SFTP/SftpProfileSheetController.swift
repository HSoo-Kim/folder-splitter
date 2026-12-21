import AppKit

// Add / Edit SFTP server profile sheet + OpenSSH host chooser matching Windows `SftpProfileDialog.cs` 1:1.
// Supports live administrator fingerprint rotation verification via `SftpWorkspaceProviding` before saving.

// MARK: - Profile Sheet Controller

@MainActor
final class SftpProfileSheetController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    private let current: SftpProfile?
    private let existingAliases: Set<String>
    private weak var workspace: (any SftpWorkspaceProviding)?

    private let scrollView = NSScrollView()
    private let fieldsContainer = NSView()
    private let footerDivider = SftpThemedView()

    private let aliasField = NSTextField(string: "")
    private let hostField = NSTextField(string: "")
    private let portField = NSTextField(string: "22")
    private let userField = NSTextField(string: "")
    private let startPathField = NSTextField(string: "")
    private let keyFileField = NSTextField(string: "")
    private var browseButton: NSButton!

    private var passwordNoteLabel: NSTextField!
    private var indexCheckBox: NSButton!
    private var indexHintLabel: NSTextField!
    private var searchPathsRow: NSView!
    private var searchPathsLabel: NSTextField!
    private let searchPathsScroll = NSScrollView()
    private let searchPathsTextView = SftpProfileSearchPathsTextView()
    private var searchPathsHintLabel: NSTextField!

    private var pinNoteLabel: NSTextField?
    private var rotatePinCheckBox: NSButton?
    private var newPinField: NSTextField?

    private var errorLabel: NSTextField!
    private var importButton: NSButton!
    private var saveButton: NSButton!
    private var cancelButton: NSButton!

    private var allFieldLabels: [NSTextField] = []
    private var importStatusError: String?
    private var verifying = false
    private(set) var resultProfile: SftpProfile?
    private var didVerifyAndSaveInWorkspace = false
    private var settingsObserver: NSObjectProtocol?

    private var isEditing: Bool { current != nil }

    /// Presents the Add/Edit sheet. Invokes `onSave` when the user confirms (after live verification
    /// if rotating a pinned fingerprint).
    static func present(
        editing current: SftpProfile? = nil,
        workspace: (any SftpWorkspaceProviding)? = nil,
        in window: NSWindow,
        onSave: ((SftpProfile) -> Void)? = nil
    ) {
        let resolvedWorkspace = workspace ?? AppServices.shared?.sftp
        let controller = SftpProfileSheetController(
            current: current,
            existingProfiles: resolvedWorkspace?.profiles ?? [],
            workspace: resolvedWorkspace
        )
        guard let sheet = controller.window else { return }
        SftpSheetTheme.applyAppearance(to: sheet)
        window.beginSheet(sheet) { [controller] response in
            if response == .OK, let profile = controller.resultProfile {
                onSave?(profile)
            }
        }
    }

    /// Presents the sheet and executes the complete Windows `MainForm.EditServer` save/disconnect/connect flow.
    static func presentAndSave(
        editing current: SftpProfile? = nil,
        workspace: (any SftpWorkspaceProviding)? = nil,
        in window: NSWindow,
        onOpenNewTab: ((SftpProfile) -> Void)? = nil
    ) {
        let resolvedWorkspace = workspace ?? AppServices.shared?.sftp
        let controller = SftpProfileSheetController(
            current: current,
            existingProfiles: resolvedWorkspace?.profiles ?? [],
            workspace: resolvedWorkspace
        )
        guard let sheet = controller.window else { return }
        SftpSheetTheme.applyAppearance(to: sheet)
        window.beginSheet(sheet) { [controller] response in
            guard response == .OK, let edited = controller.resultProfile, edited != current else { return }
            guard let workspace = resolvedWorkspace else { return }
            if controller.didVerifyAndSaveInWorkspace {
                return
            }
            do {
                try workspace.save(edited)
            } catch {
                SftpSheetTheme.showAlert(
                    title: uiText("SFTP servers"),
                    message: error.localizedDescription,
                    style: .critical,
                    in: window
                )
                return
            }
            if let current {
                var onlySearchChanged = current
                onlySearchChanged.indexEnabled = edited.indexEnabled
                onlySearchChanged.searchPaths = edited.searchPaths
                if workspace.connectionState(for: current.alias).isConnected && onlySearchChanged == edited {
                    if edited.indexEnabled {
                        workspace.refreshCatalog(alias: edited.alias)
                    }
                    return
                }
                workspace.disconnect(alias: current.alias, forgetIndex: true)
            } else {
                Task { @MainActor in
                    let connected = await SftpUIConnectionFlow.connect(alias: edited.alias, workspace: workspace, in: window)
                    if connected {
                        onOpenNewTab?(edited)
                    }
                }
            }
        }
    }

    init(current: SftpProfile?, existingProfiles: [SftpProfile], workspace: (any SftpWorkspaceProviding)? = nil) {
        self.current = current
        self.workspace = workspace
        var aliases = Set<String>()
        for p in existingProfiles {
            if let current, p.alias.caseInsensitiveCompare(current.alias) == .orderedSame { continue }
            aliases.insert(p.alias.lowercased())
        }
        self.existingAliases = aliases

        let title = uiText(current != nil ? "Edit SFTP site" : "Add SFTP site")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 420),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("SftpProfileDialog")
        window.setAccessibilityLabel(title)
        super.init(window: window)
        window.delegate = self

        buildContent()
        applyTheme()
        updateSearchPathsVisibility()
        validateInputs()
        fitWindowHeight()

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
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    // MARK: - Build UI

    private func buildContent() {
        guard let window, let root = window.contentView else { return }

        let labelWidth: CGFloat = 148

        func makeRowLabel(_ key: String) -> NSTextField {
            let label = SftpSheetTheme.makeLabel(uiText(key), font: Typography.list(.medium), color: Palette.text)
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
            allFieldLabels.append(label)
            return label
        }

        // Alias
        aliasField.stringValue = current?.alias ?? ""
        aliasField.placeholderString = uiText("Example: {0}", "Lab-01")
        aliasField.isEditable = !isEditing
        aliasField.isSelectable = true
        aliasField.delegate = self
        aliasField.setAccessibilityIdentifier("SftpAlias")
        aliasField.setAccessibilityLabel(uiText("Alias"))

        // Host + Port
        hostField.stringValue = current?.host ?? ""
        hostField.placeholderString = uiText("Example: {0}", "192.0.2.10")
        hostField.delegate = self
        hostField.setAccessibilityIdentifier("SftpHost")
        hostField.setAccessibilityLabel(uiText("Host"))

        let portLabel = SftpSheetTheme.makeLabel(uiText("Port"), font: Typography.list(.medium), color: Palette.text)
        allFieldLabels.append(portLabel)

        portField.stringValue = String(current?.port ?? 22)
        portField.delegate = self
        portField.setAccessibilityIdentifier("SftpPort")
        portField.setAccessibilityLabel(uiText("Port"))
        portField.widthAnchor.constraint(equalToConstant: 76).isActive = true

        let endpointRow = NSStackView(views: [hostField, portLabel, portField])
        endpointRow.orientation = .horizontal
        endpointRow.spacing = Metrics.s
        endpointRow.alignment = .centerY

        // Username
        userField.stringValue = current?.user ?? ""
        userField.placeholderString = uiText("Example: {0}", "user")
        userField.delegate = self
        userField.setAccessibilityIdentifier("SftpUser")
        userField.setAccessibilityLabel(uiText("Username"))

        // Start folder
        if let current, current.startPath != "." {
            startPathField.stringValue = current.startPath
        }
        startPathField.placeholderString = uiText("Home folder (default)")
        startPathField.delegate = self
        startPathField.setAccessibilityIdentifier("SftpStartPath")
        startPathField.setAccessibilityLabel(uiText("Start folder"))

        // Private key + Browse...
        keyFileField.stringValue = current?.keyFile ?? ""
        keyFileField.delegate = self
        keyFileField.setAccessibilityIdentifier("SftpKeyFile")
        keyFileField.setAccessibilityLabel(uiText("Private key (optional)"))

        browseButton = SftpSheetTheme.makeButton(uiText("Browse..."), target: self, action: #selector(browseKeyFile(_:)))
        browseButton.setAccessibilityIdentifier("SftpKeyBrowse")
        browseButton.setAccessibilityLabel(uiText("Choose private key"))

        let keyRow = NSStackView(views: [keyFileField, browseButton])
        keyRow.orientation = .horizontal
        keyRow.spacing = Metrics.s
        keyRow.alignment = .centerY

        // Password notice
        passwordNoteLabel = SftpSheetTheme.makeLabel(
            uiText("Passwords are never saved; you will be asked when connecting."),
            font: Typography.list(.small),
            color: Palette.muted,
            wrapping: true
        )
        passwordNoteLabel.setAccessibilityIdentifier("SftpPasswordNote")

        // File-name search indexing section
        let indexHintText = uiText("Caches file names and paths on this PC after connecting, not file contents.")
        indexCheckBox = NSButton(
            checkboxWithTitle: uiText("Enable file-name search"),
            target: self,
            action: #selector(indexCheckboxChanged(_:))
        )
        indexCheckBox.font = Typography.list(.medium)
        indexCheckBox.state = (current?.indexEnabled ?? false) ? .on : .off
        indexCheckBox.setAccessibilityIdentifier("SftpIndexEnabled")
        indexCheckBox.setAccessibilityLabel(uiText("Enable file-name search"))
        indexCheckBox.setAccessibilityHelp(indexHintText)

        indexHintLabel = SftpSheetTheme.makeLabel(indexHintText, font: Typography.list(.small), color: Palette.muted, wrapping: true)
        indexHintLabel.setAccessibilityIdentifier("SftpIndexHint")

        // Search folders multiline NSTextView
        let searchHintText = uiText("One absolute path per line. Leave blank for the start folder, or enter / for the whole server.")
        searchPathsLabel = makeRowLabel("Search folders")
        searchPathsLabel.setAccessibilityIdentifier("SftpSearchPathsLabel")

        searchPathsTextView.string = current?.searchPaths ?? ""
        searchPathsTextView.delegate = self
        searchPathsTextView.isRichText = false
        searchPathsTextView.allowsUndo = true
        searchPathsTextView.isAutomaticQuoteSubstitutionEnabled = false
        searchPathsTextView.isAutomaticDashSubstitutionEnabled = false
        searchPathsTextView.isAutomaticTextReplacementEnabled = false
        searchPathsTextView.isAutomaticSpellingCorrectionEnabled = false
        searchPathsTextView.isFieldEditor = false
        searchPathsTextView.isVerticallyResizable = true
        searchPathsTextView.isHorizontallyResizable = true
        searchPathsTextView.textContainerInset = NSSize(width: 4, height: 4)
        searchPathsTextView.textContainer?.widthTracksTextView = false
        searchPathsTextView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        searchPathsTextView.setAccessibilityIdentifier("SftpSearchPaths")
        searchPathsTextView.setAccessibilityLabel(uiText("Search folders"))
        searchPathsTextView.setAccessibilityHelp(searchHintText)

        searchPathsScroll.documentView = searchPathsTextView
        searchPathsScroll.hasVerticalScroller = true
        searchPathsScroll.hasHorizontalScroller = true
        searchPathsScroll.autohidesScrollers = true
        searchPathsScroll.borderType = .bezelBorder
        searchPathsScroll.heightAnchor.constraint(equalToConstant: 78).isActive = true

        searchPathsHintLabel = SftpSheetTheme.makeLabel(searchHintText, font: Typography.list(.small), color: Palette.muted, wrapping: true)
        searchPathsHintLabel.setAccessibilityIdentifier("SftpSearchPathsHint")

        let searchPathsRight = NSStackView(views: [searchPathsScroll, searchPathsHintLabel])
        searchPathsRight.orientation = .vertical
        searchPathsRight.alignment = .leading
        searchPathsRight.spacing = Metrics.xs
        searchPathsScroll.widthAnchor.constraint(equalTo: searchPathsRight.widthAnchor).isActive = true
        searchPathsHintLabel.widthAnchor.constraint(equalTo: searchPathsRight.widthAnchor).isActive = true

        let searchRowStack = NSStackView(views: [searchPathsLabel, searchPathsRight])
        searchRowStack.orientation = .horizontal
        searchRowStack.alignment = .top
        searchRowStack.spacing = Metrics.m
        searchPathsRow = searchRowStack

        // Form stack builder
        func labeledRow(_ key: String, control: NSView) -> NSStackView {
            let row = NSStackView(views: [makeRowLabel(key), control])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = Metrics.m
            return row
        }

        func indentedRow(_ control: NSView, extraLeading: CGFloat = 0) -> NSStackView {
            let spacer = NSView()
            spacer.widthAnchor.constraint(equalToConstant: labelWidth + extraLeading).isActive = true
            let row = NSStackView(views: [spacer, control])
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = Metrics.m
            return row
        }

        var fieldRows: [NSView] = [
            labeledRow("Alias", control: aliasField),
            labeledRow("Host", control: endpointRow),
            labeledRow("Username", control: userField),
            labeledRow("Start folder", control: startPathField),
            labeledRow("Private key (optional)", control: keyRow),
            indentedRow(passwordNoteLabel),
            indentedRow(indexCheckBox),
            indentedRow(indexHintLabel, extraLeading: 18),
            searchPathsRow
        ]

        // Host key pin section when editing a pinned profile
        if let current, !current.fingerprint.isEmpty {
            let pinNote = SftpSheetTheme.makeLabel("", font: Typography.list(.small), color: Palette.muted, wrapping: true)
            pinNote.setAccessibilityIdentifier("SftpPinNote")
            pinNoteLabel = pinNote

            let rotate = NSButton(
                checkboxWithTitle: uiText("Verify a new fingerprint from the administrator"),
                target: self,
                action: #selector(rotatePinChanged(_:))
            )
            rotate.font = Typography.list(.medium)
            rotate.setAccessibilityIdentifier("SftpRotatePin")
            rotatePinCheckBox = rotate

            let pinInput = NSTextField(string: "")
            pinInput.placeholderString = "SHA256:"
            pinInput.delegate = self
            pinInput.isHidden = true
            pinInput.setAccessibilityIdentifier("SftpNewPin")
            pinInput.setAccessibilityLabel(uiText("SHA-256 fingerprint"))
            newPinField = pinInput

            fieldRows.append(indentedRow(pinNote))
            fieldRows.append(indentedRow(rotate))
            fieldRows.append(indentedRow(pinInput))
        }

        let fieldsStack = NSStackView(views: fieldRows)
        fieldsStack.orientation = .vertical
        fieldsStack.alignment = .leading
        fieldsStack.spacing = Metrics.s
        fieldsStack.setCustomSpacing(Metrics.m, after: fieldRows[5]) // gap before indexing section
        fieldsStack.setCustomSpacing(Metrics.xs, after: fieldRows[6]) // tight hint under checkbox
        fieldsStack.translatesAutoresizingMaskIntoConstraints = false

        let flippedDoc = SftpThemedView()
        flippedDoc.translatesAutoresizingMaskIntoConstraints = false
        flippedDoc.addSubview(fieldsStack)
        NSLayoutConstraint.activate([
            fieldsStack.leadingAnchor.constraint(equalTo: flippedDoc.leadingAnchor, constant: Metrics.l),
            fieldsStack.trailingAnchor.constraint(equalTo: flippedDoc.trailingAnchor, constant: -Metrics.l),
            fieldsStack.topAnchor.constraint(equalTo: flippedDoc.topAnchor, constant: Metrics.l),
            fieldsStack.bottomAnchor.constraint(equalTo: flippedDoc.bottomAnchor, constant: -Metrics.s)
        ])
        for row in fieldRows {
            row.widthAnchor.constraint(equalTo: fieldsStack.widthAnchor).isActive = true
        }

        scrollView.documentView = flippedDoc
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        errorLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.small), color: Palette.errorText, wrapping: true)
        errorLabel.setAccessibilityIdentifier("SftpValidationError")
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        importButton = SftpSheetTheme.makeButton(uiText("Import SSH config..."), target: self, action: #selector(importOpenSshConfig(_:)))
        importButton.setAccessibilityIdentifier("SftpImportConfig")

        cancelButton = SftpSheetTheme.makeButton(uiText("Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("SftpCancel")

        let saveTitle = uiText(isEditing ? "Save" : "Save and connect")
        saveButton = SftpSheetTheme.makeButton(saveTitle, target: self, action: #selector(saveClicked(_:)), tone: .primary)
        saveButton.keyEquivalent = "\r"
        saveButton.setAccessibilityIdentifier("SftpSave")

        let footer = NSStackView(views: [importButton, NSView(), cancelButton, saveButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = Metrics.s
        footer.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(scrollView)
        root.addSubview(footerDivider)
        root.addSubview(errorLabel)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            flippedDoc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            footerDivider.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerDivider.heightAnchor.constraint(equalToConstant: 1),

            errorLabel.topAnchor.constraint(equalTo: footerDivider.bottomAnchor, constant: 6),
            errorLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.l),
            errorLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.l),

            footer.topAnchor.constraint(equalTo: errorLabel.bottomAnchor, constant: Metrics.s),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.l),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.l),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.l)
        ])

        window.initialFirstResponder = isEditing ? hostField : aliasField
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        for label in allFieldLabels { label.textColor = Palette.text }
        for field in [aliasField, hostField, portField, userField, startPathField, keyFileField] {
            SftpSheetTheme.styleTextField(field)
        }
        if let newPinField {
            SftpSheetTheme.styleTextField(newPinField, monospace: true)
        }
        passwordNoteLabel.textColor = Palette.muted
        indexHintLabel.textColor = Palette.muted
        searchPathsHintLabel.textColor = Palette.muted
        pinNoteLabel?.textColor = Palette.muted
        footerDivider.fillColor = Palette.border
        searchPathsTextView.font = Typography.list(.medium)
        searchPathsTextView.textColor = Palette.text
        searchPathsTextView.backgroundColor = Palette.surface
        searchPathsTextView.insertionPointColor = Palette.text
        SftpSheetTheme.styleButton(saveButton, tone: .primary)
        validateInputs()
    }

    private func updateSearchPathsVisibility() {
        searchPathsRow.isHidden = indexCheckBox.state != .on
    }

    private func fitWindowHeight() {
        guard let window, let doc = scrollView.documentView else { return }
        doc.layoutSubtreeIfNeeded()
        let fieldsHeight = doc.fittingSize.height
        let errHeight = errorLabel.isHidden ? 0 : errorLabel.fittingSize.height + 6
        let footerHeight: CGFloat = 56
        let maxHeight = (window.screen?.visibleFrame.height ?? 780) - 96
        let idealHeight = min(max(300, fieldsHeight + errHeight + footerHeight + 8), maxHeight)
        let width: CGFloat = 556
        window.setContentSize(NSSize(width: width, height: idealHeight))
        footerDivider.isHidden = fieldsHeight + errHeight + footerHeight <= maxHeight
    }

    // MARK: - Delegate & Events

    func controlTextDidChange(_ obj: Notification) {
        importStatusError = nil
        validateInputs()
    }

    func textDidChange(_ notification: Notification) {
        importStatusError = nil
        validateInputs()
    }

    @objc private func indexCheckboxChanged(_ sender: Any?) {
        updateSearchPathsVisibility()
        validateInputs()
        fitWindowHeight()
    }

    @objc private func rotatePinChanged(_ sender: Any?) {
        guard let rotatePinCheckBox, let newPinField else { return }
        let checked = rotatePinCheckBox.state == .on
        newPinField.isHidden = !checked
        if checked {
            window?.makeFirstResponder(newPinField)
        } else {
            newPinField.stringValue = ""
        }
        validateInputs()
        fitWindowHeight()
    }

    @objc private func browseKeyFile(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = uiText("Choose private key")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        let existing = normalizeKeyInput(keyFileField.stringValue)
        if !existing.isEmpty, SftpProfileValidation.isValidKeyFile(existing) {
            let dir = URL(fileURLWithPath: existing).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: dir.path) {
                panel.directoryURL = dir
            }
        } else {
            let sshDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
            if FileManager.default.fileExists(atPath: sshDir.path) {
                panel.directoryURL = sshDir
            }
        }

        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.keyFileField.stringValue = url.path
            self.importStatusError = nil
            self.validateInputs()
        }
    }

    @objc private func importOpenSshConfig(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = uiText("Choose OpenSSH config file")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        let sshDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        if FileManager.default.fileExists(atPath: sshDir.path) {
            panel.directoryURL = sshDir
        }

        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let fileURL = panel.url else { return }
            Task { @MainActor in
                await self.loadOpenSshConfig(from: fileURL)
            }
        }
    }

    private func loadOpenSshConfig(from fileURL: URL) async {
        let contentResult: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
                if let size = (attrs[.size] as? NSNumber)?.int64Value, size > SftpUIOpenSshConfigParser.maxConfigBytes {
                    throw NSError(
                        domain: "SftpOpenSshConfig",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Config file is too large."]
                    )
                }
                return .success(try String(contentsOf: fileURL, encoding: .utf8))
            } catch {
                return .failure(error)
            }
        }.value

        let content: String
        switch contentResult {
        case .success(let text):
            content = text
        case .failure(let error):
            importStatusError = uiText("Could not read the SSH config file: {0}", error.localizedDescription)
            validateInputs()
            fitWindowHeight()
            return
        }

        let entries = SftpUIOpenSshConfigParser.parse(content)
        guard !entries.isEmpty else {
            importStatusError = uiText("No simple Host entries found in the selected SSH config.")
            validateInputs()
            fitWindowHeight()
            return
        }

        let chosen: SftpUIOpenSshHostEntry?
        if entries.count == 1 {
            chosen = entries[0]
        } else {
            chosen = await OpenSshHostChooserSheetController.choose(entries: entries, in: window)
        }
        guard let chosen else { return }

        importStatusError = nil
        if !isEditing {
            aliasField.stringValue = chosen.alias
        }
        hostField.stringValue = chosen.host
        portField.stringValue = String(chosen.port)
        if !chosen.user.isEmpty {
            userField.stringValue = chosen.user
        }
        keyFileField.stringValue = chosen.identityFile
        validateInputs()
        fitWindowHeight()
    }

    // MARK: - Validation & Save

    private func endpointChanged(host: String, portText: String) -> Bool {
        guard let current else { return false }
        guard let port = Int(portText) else { return true }
        return current.host.caseInsensitiveCompare(host) != .orderedSame || current.port != port
    }

    private func validateInputs() {
        let (candidate, validationError) = buildCandidateProfile()
        saveButton.isEnabled = !verifying && candidate != nil

        let missing = importStatusError == nil
            && (aliasField.stringValue.isEmpty || hostField.stringValue.isEmpty || userField.stringValue.isEmpty)
        let message: String?
        if missing {
            message = uiText("Enter an alias, host and username to connect.")
                + "\n"
                + uiText("Example: {0}", "Lab-01   ·   192.0.2.10   ·   user")
        } else {
            message = importStatusError ?? validationError
        }
        errorLabel.textColor = missing ? Palette.muted : Palette.errorText
        errorLabel.stringValue = message ?? ""
        errorLabel.isHidden = (message ?? "").isEmpty

        if let pinNoteLabel, let current, let rotatePinCheckBox {
            let changed = endpointChanged(
                host: SftpProfileValidation.cleanHost(hostField.stringValue),
                portText: portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            rotatePinCheckBox.isEnabled = !verifying && !changed
            if changed {
                rotatePinCheckBox.state = .off
                newPinField?.isHidden = true
                newPinField?.stringValue = ""
            }
            let rotating = rotatePinCheckBox.state == .on
            let saveTitle = uiText(rotating ? "Verify and save" : "Save")
            saveButton.title = saveTitle
            saveButton.setAccessibilityLabel(saveTitle)
            pinNoteLabel.stringValue = changed
                ? uiText("Changing host or port clears the saved host key pin.")
                : uiText("Host key pin saved: {0}", current.fingerprint)
        }
    }

    private func buildCandidateProfile() -> (SftpProfile?, String?) {
        let alias = current?.alias ?? aliasField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SftpPath.isValidAlias(alias) else {
            return (nil, uiText("Alias must be 2–48 characters using letters, digits, '.', '-' or '_'."))
        }
        if current == nil && existingAliases.contains(alias.lowercased()) {
            return (nil, uiText("An SFTP site with this alias already exists."))
        }

        let host = SftpProfileValidation.cleanHost(hostField.stringValue)
        guard SftpProfileValidation.isValidHost(host) else {
            return (nil, uiText("Enter a valid host name or IP address."))
        }

        let trimmedPort = portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(trimmedPort),
              trimmedPort.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              (1...65535).contains(port) else {
            return (nil, uiText("Port must be a number between 1 and 65535."))
        }

        let user = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SftpProfileValidation.isValidUser(user) else {
            return (nil, uiText("Enter a username."))
        }

        let rawStart = startPathField.stringValue
        let trimmedStart = rawStart.trimmingCharacters(in: .whitespacesAndNewlines)
        let startPath: String
        if trimmedStart.isEmpty || trimmedStart == "." {
            startPath = "."
        } else if rawStart.hasPrefix("/"),
                  SftpProfileValidation.isValidStartPath(rawStart),
                  let normalized = try? SftpPath.normalize(rawStart) {
            startPath = normalized
        } else {
            return (nil, uiText("Start folder must be '.' for home or an absolute path starting with '/'."))
        }

        var keyFile = normalizeKeyInput(keyFileField.stringValue)
        if !keyFile.isEmpty {
            if keyFile.hasPrefix("~/") {
                keyFile = (FileManager.default.homeDirectoryForCurrentUser.path as NSString)
                    .appendingPathComponent(String(keyFile.dropFirst(2)))
            }
            keyFile = URL(fileURLWithPath: keyFile).standardizedFileURL.path
            guard SftpProfileValidation.isValidKeyFile(keyFile) else {
                return (nil, uiText("Private key path must be a valid local file path."))
            }
        }

        let indexEnabled = indexCheckBox.state == .on
        let searchPaths: String
        if let normalizedPaths = SftpProfileValidation.normalizeSearchPaths(searchPathsTextView.string) {
            searchPaths = normalizedPaths
        } else if indexEnabled {
            return (nil, uiText("Each search folder must be on its own line, start with '/', and not contain '..'."))
        } else {
            searchPaths = current?.searchPaths ?? ""
        }

        let clearPin = current == nil
            || current!.host.caseInsensitiveCompare(host) != .orderedSame
            || current!.port != port
        var fingerprint = clearPin ? "" : current!.fingerprint
        if !clearPin, rotatePinCheckBox?.state == .on {
            let supplied = (newPinField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !supplied.isEmpty,
                  SftpProfileValidation.isValidFingerprint(supplied),
                  supplied != current!.fingerprint else {
                return (nil, uiText("Paste the new SHA256: fingerprint supplied by your administrator."))
            }
            fingerprint = supplied
        }

        let candidate = SftpProfile(
            alias: alias,
            host: host,
            port: port,
            user: user,
            startPath: startPath,
            keyFile: keyFile,
            fingerprint: fingerprint,
            indexEnabled: indexEnabled,
            searchPaths: searchPaths
        )
        if let err = SftpProfileValidation.validate(candidate) {
            return (nil, err.localizedDescription)
        }
        return (candidate, nil)
    }

    private func normalizeKeyInput(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.first == "\"", trimmed.last == "\"" {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private func setVerifying(_ busy: Bool) {
        verifying = busy
        for field in [aliasField, hostField, portField, userField, startPathField, keyFileField] {
            field.isEnabled = !busy
        }
        newPinField?.isEnabled = !busy
        browseButton.isEnabled = !busy
        indexCheckBox.isEnabled = !busy
        searchPathsTextView.isEditable = !busy
        importButton.isEnabled = !busy
        cancelButton.isEnabled = !busy
        rotatePinCheckBox?.isEnabled = !busy
        saveButton.isEnabled = !busy
        if busy {
            errorLabel.textColor = Palette.muted
            errorLabel.stringValue = uiText("Connecting...")
            errorLabel.isHidden = false
        }
    }

    @objc private func saveClicked(_ sender: Any?) {
        guard !verifying else { return }
        let (candidate, _) = buildCandidateProfile()
        guard let edited = candidate else { return }

        // Administrator fingerprint rotation: live-verify via SftpWorkspaceProviding before saving!
        let rotatingPin = current != nil
            && rotatePinCheckBox?.state == .on
            && !edited.fingerprint.isEmpty
            && edited.fingerprint != current!.fingerprint

        if rotatingPin, let workspace {
            setVerifying(true)
            Task { @MainActor in
                await verifyAndSavePinRotation(edited: edited, workspace: workspace)
            }
            return
        }

        resultProfile = edited
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    private func verifyAndSavePinRotation(edited: SftpProfile, workspace: any SftpWorkspaceProviding) async {
        do {
            try await workspace.connect(
                alias: edited.alias,
                replacing: edited,
                promptSecret: { [weak self] profile, kind in
                    await SecretPromptSheetController.prompt(for: profile, kind: kind, in: self?.window)
                },
                verifyHostKey: { [weak self] challenge in
                    await HostKeyTrustSheetController.prompt(for: challenge, allowEdit: false, in: self?.window)
                }
            )
            // Ensure updated profile is persisted if the workspace didn't save it internally.
            if workspace.find(alias: edited.alias) != edited {
                try workspace.save(edited)
            }
            didVerifyAndSaveInWorkspace = true
            resultProfile = edited
            setVerifying(false)
            SftpSheetTheme.dismiss(window, response: .OK)
        } catch is CancellationError {
            setVerifying(false)
            validateInputs()
        } catch {
            setVerifying(false)
            importStatusError = uiText("Could not connect to {0}.\n{1}", edited.alias, error.localizedDescription)
            validateInputs()
            fitWindowHeight()
        }
    }

    @objc private func cancelClicked(_ sender: Any?) {
        guard !verifying else { return }
        resultProfile = nil
        SftpSheetTheme.dismiss(window, response: .cancel)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !verifying
    }
}

/// Custom `NSTextView` supporting `⌘A` select-all and Tab focus traversal out of the search-paths box.
private final class SftpProfileSearchPathsTextView: NSTextView {
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "a" {
            selectAll(nil)
            return
        }
        if event.keyCode == 48 { // Tab moves focus rather than inserting a tab character
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - OpenSSH Host Chooser Sheet

@MainActor
final class OpenSshHostChooserSheetController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let entries: [SftpUIOpenSshHostEntry]
    private var selectedEntry: SftpUIOpenSshHostEntry?

    private var promptLabel: NSTextField!
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private var importButton: NSButton!
    private var cancelButton: NSButton!
    private var settingsObserver: NSObjectProtocol?

    static func choose(entries: [SftpUIOpenSshHostEntry], in window: NSWindow?) async -> SftpUIOpenSshHostEntry? {
        guard !entries.isEmpty else { return nil }
        let controller = OpenSshHostChooserSheetController(entries: entries)
        guard let sheet = controller.window else { return nil }
        let response = await SftpSheetTheme.presentModal(sheet, in: window)
        return response == .OK ? controller.selectedEntry : nil
    }

    init(entries: [SftpUIOpenSshHostEntry]) {
        self.entries = entries
        let title = uiText("Import SSH host")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 452, height: 276),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("SftpImportHostChooser")
        window.setAccessibilityLabel(title)
        super.init(window: window)
        buildContent()
        applyTheme()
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
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    private func buildContent() {
        guard let window, let root = window.contentView else { return }

        promptLabel = SftpSheetTheme.makeLabel(uiText("Select a host entry to fill this form:"), color: Palette.text, wrapping: true)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("host"))
        column.title = ""
        column.width = 410
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 24
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = false
        tableView.target = self
        tableView.doubleAction = #selector(importClicked(_:))
        tableView.setAccessibilityIdentifier("SftpImportHostList")
        tableView.setAccessibilityLabel(uiText("Import SSH host"))

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.heightAnchor.constraint(equalToConstant: 180).isActive = true

        cancelButton = SftpSheetTheme.makeButton(uiText("Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("SftpImportCancel")

        importButton = SftpSheetTheme.makeButton(uiText("Import"), target: self, action: #selector(importClicked(_:)), tone: .primary)
        importButton.keyEquivalent = "\r"
        importButton.setAccessibilityIdentifier("SftpImportAccept")

        let buttons = NSStackView(views: [NSView(), cancelButton, importButton])
        buttons.orientation = .horizontal
        buttons.spacing = Metrics.s
        buttons.alignment = .centerY

        let stack = NSStackView(views: [promptLabel, scrollView, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Metrics.m
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.l),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.l),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.l),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.l),
            promptLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        tableView.reloadData()
        if !entries.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        importButton.isEnabled = tableView.selectedRow >= 0
        window.initialFirstResponder = tableView
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        promptLabel.textColor = Palette.text
        tableView.backgroundColor = Palette.surface
        SftpSheetTheme.styleButton(importButton, tone: .primary)
        tableView.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < entries.count else { return nil }
        let entry = entries[row]
        let target = entry.user.isEmpty ? "\(entry.host):\(entry.port)" : "\(entry.user)@\(entry.host):\(entry.port)"
        let text = "\(entry.alias)  —  \(target)"
        let id = NSUserInterfaceItemIdentifier("SftpHostCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let view = NSTableCellView()
            view.identifier = id
            let label = NSTextField(labelWithString: "")
            label.font = Typography.list(.medium)
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            view.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            return view
        }()
        cell.textField?.stringValue = text
        cell.textField?.textColor = Palette.text
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        importButton.isEnabled = tableView.selectedRow >= 0
    }

    @objc private func importClicked(_ sender: Any?) {
        let row = tableView.selectedRow
        guard row >= 0 && row < entries.count else { return }
        selectedEntry = entries[row]
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        selectedEntry = nil
        SftpSheetTheme.dismiss(window, response: .cancel)
    }
}
