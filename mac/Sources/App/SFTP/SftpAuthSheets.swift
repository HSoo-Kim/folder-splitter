import AppKit

// Authentication & host-key verification sheets matching Windows `SftpConnector.cs` 1:1.
// Secrets are never logged or persisted, and unverified host keys default to Cancel.

// MARK: - Secret Prompt Sheet

@MainActor
final class SecretPromptSheetController: NSWindowController {
    private let profile: SftpProfile
    private let kind: SftpSecretKind
    private let endpointLabel: NSTextField
    private let promptLabel: NSTextField
    private let secretField = NSSecureTextField(string: "")
    private var connectButton: NSButton!
    private var cancelButton: NSButton!
    private var capturedSecret: String?
    private var settingsObserver: NSObjectProtocol?

    static func prompt(for profile: SftpProfile, kind: SftpSecretKind, in window: NSWindow?) async -> String? {
        let controller = SecretPromptSheetController(profile: profile, kind: kind)
        guard let sheet = controller.window else { return nil }
        let response = await SftpSheetTheme.presentModal(sheet, in: window)
        let secret = response == .OK ? controller.takeCapturedSecret() : nil
        controller.wipeSecret()
        return secret
    }

    init(profile: SftpProfile, kind: SftpSecretKind) {
        self.profile = profile
        self.kind = kind
        let title = uiText("Connect to {0}", profile.alias)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 172),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("SftpSecretPrompt")
        window.setAccessibilityLabel(title)

        endpointLabel = SftpSheetTheme.makeLabel(
            "\(profile.user)@\(profile.host):\(profile.port)",
            font: Typography.list(.medium),
            color: Palette.muted,
            wrapping: true
        )
        let promptText = uiText(kind == .passphrase ? "Passphrase (leave empty if the key has none)" : "Password")
        promptLabel = SftpSheetTheme.makeLabel(promptText, font: Typography.list(.medium), color: Palette.text, wrapping: true)

        super.init(window: window)
        buildContent(promptText: promptText)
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
        MainActor.assumeIsolated { wipeSecret() }
    }

    private func buildContent(promptText: String) {
        guard let window, let root = window.contentView else { return }
        endpointLabel.setAccessibilityIdentifier("SftpSecretEndpoint")
        promptLabel.setAccessibilityIdentifier("SftpSecretLabel")

        secretField.setAccessibilityIdentifier("SftpSecretInput")
        secretField.setAccessibilityLabel(promptText)
        secretField.target = self
        secretField.action = #selector(connectClicked(_:))
        SftpSheetTheme.styleTextField(secretField)

        cancelButton = SftpSheetTheme.makeButton(uiText("Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("SftpSecretCancel")

        connectButton = SftpSheetTheme.makeButton(uiText("Connect"), target: self, action: #selector(connectClicked(_:)), tone: .primary)
        connectButton.keyEquivalent = "\r"
        connectButton.setAccessibilityIdentifier("SftpSecretConnect")

        let buttons = NSStackView(views: [NSView(), cancelButton, connectButton])
        buttons.orientation = .horizontal
        buttons.spacing = Metrics.s
        buttons.alignment = .centerY

        let stack = NSStackView(views: [endpointLabel, promptLabel, secretField, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Metrics.s
        stack.setCustomSpacing(Metrics.m, after: secretField)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.l),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.l),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.l),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.l),
            endpointLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            promptLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            secretField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        window.initialFirstResponder = secretField
        window.layoutIfNeeded()
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        endpointLabel.textColor = Palette.muted
        promptLabel.textColor = Palette.text
        SftpSheetTheme.styleTextField(secretField)
        SftpSheetTheme.styleButton(connectButton, tone: .primary)
    }

    private func takeCapturedSecret() -> String? {
        let value = capturedSecret
        capturedSecret = nil
        return value
    }

    private func wipeSecret() {
        capturedSecret = nil
        secretField.stringValue = ""
    }

    @objc private func connectClicked(_ sender: Any?) {
        capturedSecret = secretField.stringValue
        secretField.stringValue = ""
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        wipeSecret()
        SftpSheetTheme.dismiss(window, response: .cancel)
    }

    override func cancelOperation(_ sender: Any?) {
        cancelClicked(sender)
    }
}

// MARK: - Host Key Trust & Mismatch Sheet

@MainActor
final class HostKeyTrustSheetController: NSWindowController {
    private let challenge: SftpHostKeyChallenge
    private let allowEdit: Bool
    private var decision: SftpHostKeyDecision = .cancel

    private var messageLabel: NSTextField!
    private var endpointCaption: NSTextField!
    private var endpointValue: NSTextField!
    private var receivedCaption: NSTextField!
    private var receivedField: NSTextField!
    private var savedCaption: NSTextField?
    private var savedField: NSTextField?
    private var guidanceLabel: NSTextField?
    private var cancelButton: NSButton!
    private var primaryButton: NSButton?
    private var settingsObserver: NSObjectProtocol?

    static func prompt(for challenge: SftpHostKeyChallenge, allowEdit: Bool = true, in window: NSWindow?) async -> SftpHostKeyDecision {
        let controller = HostKeyTrustSheetController(challenge: challenge, allowEdit: allowEdit)
        guard let sheet = controller.window else { return .cancel }
        _ = await SftpSheetTheme.presentModal(sheet, in: window)
        return controller.decision
    }

    init(challenge: SftpHostKeyChallenge, allowEdit: Bool = true) {
        self.challenge = challenge
        self.allowEdit = allowEdit
        let title = uiText(challenge.isMismatch ? "Connection blocked: host key changed" : "Verify host key")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: challenge.isMismatch ? 286 : 212),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("SftpHostKeyTrustDialog")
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
        let mismatch = challenge.isMismatch

        messageLabel = SftpSheetTheme.makeLabel(
            uiText(mismatch
                ? "The server key changed. Connection blocked. Verify the fingerprints with your administrator."
                : "This server's host key is not saved yet. Verify the SHA-256 fingerprint before trusting it."),
            font: Typography.list(.medium),
            color: mismatch ? Palette.errorText : Palette.text,
            wrapping: true
        )
        messageLabel.setAccessibilityIdentifier("SftpHostKeyMessage")

        endpointCaption = SftpSheetTheme.makeLabel(uiText("Endpoint"), color: Palette.muted)
        endpointValue = SftpSheetTheme.makeLabel(
            "\(challenge.host):\(challenge.port) (\(challenge.alias)) · \(challenge.algorithm)",
            color: Palette.text,
            wrapping: true
        )
        endpointValue.setAccessibilityIdentifier("SftpHostKeyEndpoint")

        receivedCaption = SftpSheetTheme.makeLabel(
            uiText(mismatch ? "Received SHA-256" : "SHA-256 fingerprint"),
            color: Palette.muted
        )
        receivedField = makeReadOnlyMonospaceField(challenge.receivedFingerprint, id: "SftpHostKeyFingerprint", label: receivedCaption.stringValue)

        var rows: [[NSView]] = [
            [endpointCaption, endpointValue],
            [receivedCaption, receivedField]
        ]

        if mismatch {
            let savedLabel = SftpSheetTheme.makeLabel(uiText("Saved SHA-256"), color: Palette.muted)
            let savedBox = makeReadOnlyMonospaceField(challenge.savedFingerprint ?? "", id: "SftpHostKeySaved", label: savedLabel.stringValue)
            savedCaption = savedLabel
            savedField = savedBox
            rows.append([savedLabel, savedBox])
        }

        let grid = NSGridView(views: rows)
        grid.rowSpacing = Metrics.s
        grid.columnSpacing = Metrics.m
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .fill
        grid.rowAlignment = .firstBaseline

        // Default to Cancel / Close so Enter or Esc NEVER trusts an unverified host key by accident.
        cancelButton = SftpSheetTheme.makeButton(
            uiText(mismatch ? "Close" : "Cancel"),
            target: self,
            action: #selector(cancelClicked(_:))
        )
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("SftpHostKeyCancel")

        var buttonViews: [NSView] = [NSView()]
        if mismatch {
            if allowEdit {
                let editButton = SftpSheetTheme.makeButton(uiText("Edit server..."), target: self, action: #selector(editClicked(_:)))
                editButton.setAccessibilityIdentifier("SftpHostKeySettings")
                primaryButton = editButton
                buttonViews.append(editButton)
            }
            cancelButton.keyEquivalent = "\r"
            buttonViews.append(cancelButton)
        } else {
            let trustButton = SftpSheetTheme.makeButton(uiText("Trust and connect"), target: self, action: #selector(trustClicked(_:)))
            trustButton.setAccessibilityIdentifier("SftpHostKeyTrust")
            primaryButton = trustButton
            // Keep Cancel as default (Return + Esc) so unverified host keys require explicit choice.
            cancelButton.keyEquivalent = "\r"
            buttonViews.append(trustButton)
            buttonViews.append(cancelButton)
        }

        let buttons = NSStackView(views: buttonViews)
        buttons.orientation = .horizontal
        buttons.spacing = Metrics.s
        buttons.alignment = .centerY

        var stackViews: [NSView] = [messageLabel, grid]
        if mismatch {
            let guidance = SftpSheetTheme.makeLabel(
                uiText("If your administrator confirms the change, open Edit server and verify the new fingerprint they provide."),
                font: Typography.list(.small),
                color: Palette.muted,
                wrapping: true
            )
            guidanceLabel = guidance
            stackViews.append(guidance)
        }
        stackViews.append(buttons)

        let stack = NSStackView(views: stackViews)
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
            messageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            receivedField.widthAnchor.constraint(greaterThanOrEqualToConstant: 390)
        ])
        if let guidanceLabel {
            guidanceLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        window.initialFirstResponder = cancelButton
        window.layoutIfNeeded()
    }

    private func makeReadOnlyMonospaceField(_ value: String, id: String, label: String) -> NSTextField {
        let field = NSTextField(string: value)
        field.isEditable = false
        field.isSelectable = true
        field.setAccessibilityIdentifier(id)
        field.setAccessibilityLabel(label)
        SftpSheetTheme.styleTextField(field, monospace: true)
        return field
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        messageLabel.textColor = challenge.isMismatch ? Palette.errorText : Palette.text
        endpointCaption.textColor = Palette.muted
        endpointValue.textColor = Palette.text
        receivedCaption.textColor = Palette.muted
        SftpSheetTheme.styleTextField(receivedField, monospace: true)
        savedCaption?.textColor = Palette.muted
        if let savedField { SftpSheetTheme.styleTextField(savedField, monospace: true) }
        guidanceLabel?.textColor = Palette.muted
    }

    @objc private func trustClicked(_ sender: Any?) {
        decision = .trustAndConnect
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    @objc private func editClicked(_ sender: Any?) {
        decision = .editServer
        SftpSheetTheme.dismiss(window, response: .cancel)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        decision = .cancel
        SftpSheetTheme.dismiss(window, response: .cancel)
    }

    override func cancelOperation(_ sender: Any?) {
        cancelClicked(sender)
    }
}

// MARK: - Interactive Connection Helper

@MainActor
enum SftpUIConnectionFlow {
    /// Connects `alias` (or verifies `replacing`) using `SecretPromptSheetController` and `HostKeyTrustSheetController`.
    /// Returns `true` if the server is connected after the flow finishes.
    @discardableResult
    static func connect(
        alias: String,
        replacing: SftpProfile? = nil,
        workspace: (any SftpWorkspaceProviding)? = nil,
        in window: NSWindow?,
        onEditRequested: ((SftpProfile) -> Void)? = nil
    ) async -> Bool {
        guard let workspace = workspace ?? AppServices.shared?.sftp else { return false }
        var editRequested = false
        do {
            try await workspace.connect(
                alias: alias,
                replacing: replacing,
                promptSecret: { profile, kind in
                    await SecretPromptSheetController.prompt(for: profile, kind: kind, in: window)
                },
                verifyHostKey: { challenge in
                    let decision = await HostKeyTrustSheetController.prompt(
                        for: challenge,
                        allowEdit: replacing == nil,
                        in: window
                    )
                    if decision == .editServer { editRequested = true }
                    return decision
                }
            )
            return workspace.connectionState(for: alias).isConnected
        } catch is CancellationError {
            return false
        } catch {
            if editRequested, let saved = workspace.find(alias: alias) {
                if let onEditRequested {
                    onEditRequested(saved)
                } else if let window {
                    SftpProfileSheetController.presentAndSave(editing: saved, workspace: workspace, in: window)
                }
                return false
            }
            // User-cancelled trust/secret prompts typically throw CancellationError or report non-error;
            // only surface actual connection errors.
            if !SftpUIErrorClassifier.isUserCancelled(error) {
                SftpSheetTheme.showAlert(
                    title: uiText("SFTP servers"),
                    message: uiText("Could not connect to {0}.\n{1}", alias, error.localizedDescription),
                    style: .critical,
                    in: window
                )
            }
            return false
        }
    }
}

private extension SftpUIErrorClassifier {
    static func isUserCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return true }
        let lower = error.localizedDescription.lowercased()
        return lower == "cancelled" || lower == "canceled" || lower.contains("user cancelled")
    }
}
