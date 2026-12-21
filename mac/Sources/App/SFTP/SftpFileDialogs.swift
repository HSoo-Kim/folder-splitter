import AppKit

// Native AppKit prompts matching Windows `SftpFileDialog.cs` 1:1:
// AskName (New folder / Rename), Move to server trash, Delete permanently,
// Stop Auto Save, and Discard unsaved text editor edits.
// Only AskName accepts Return for confirm; destructive/stop prompts default to Cancel.

@MainActor
enum SftpFileDialogs {
    static func askName(location: SftpPath, original: String?, isFolder: Bool, in window: NSWindow?) async -> String? {
        let controller = SftpNameDialogController(location: location, original: original, isFolder: isFolder)
        guard let sheet = controller.window else { return nil }
        let response = await SftpSheetTheme.presentModal(sheet, in: window)
        return response == .OK ? controller.enteredName : nil
    }

    static func confirmTrash(location: SftpPath, items: [SftpEntry], in window: NSWindow?) async -> Bool {
        guard !items.isEmpty else { return false }
        let actionCaption = uiText("Move to trash")
        let heading = items.count == 1
            ? uiText("Move this item to server trash?")
            : uiText("Move {0} items to server trash?", String(items.count))
        let detail = SftpUIFormat.macShortcutHint(
            uiText("Moves into a .foldersplitter-trash folder in this directory. Press Ctrl+Z from this folder to restore.")
        )
        let controller = SftpConfirmDialogController(
            identifier: "ServerDeleteDialog",
            location: location,
            title: actionCaption,
            heading: heading,
            detail: detail,
            actionTitle: actionCaption,
            items: items,
            isDestructive: false
        )
        guard let sheet = controller.window else { return false }
        return await SftpSheetTheme.presentModal(sheet, in: window) == .OK
    }

    static func confirmPermanentDelete(location: SftpPath, items: [SftpEntry], in window: NSWindow?) async -> Bool {
        guard !items.isEmpty else { return false }
        let actionCaption = uiText("Delete permanently")
        let heading = items.count == 1
            ? uiText("Delete this item permanently?")
            : uiText("Delete {0} items permanently?", String(items.count))
        let detail = uiText(items.count == 1
            ? "This cannot be undone. This item and all of its contents will be deleted immediately."
            : "This cannot be undone. Selected items and all of their contents will be deleted immediately.")
        let controller = SftpConfirmDialogController(
            identifier: "ServerDeleteDialog",
            location: location,
            title: actionCaption,
            heading: heading,
            detail: detail,
            actionTitle: actionCaption,
            items: items,
            isDestructive: true
        )
        guard let sheet = controller.window else { return false }
        return await SftpSheetTheme.presentModal(sheet, in: window) == .OK
    }

    static func confirmStopAutoSave(location: SftpPath, localPath: String, in window: NSWindow?) async -> Bool {
        let detail = uiText("Changes will stay on this PC. They won’t be sent to the server.")
            + "\n"
            + uiText("Working copy: {0}", localPath)
        let controller = SftpConfirmDialogController(
            identifier: "ServerStopSyncDialog",
            location: location,
            title: uiText("Server Auto Save"),
            heading: uiText("Stop Auto Save and keep the local file?"),
            detail: detail,
            actionTitle: uiText("Keep copy and stop"),
            items: nil,
            isDestructive: false
        )
        guard let sheet = controller.window else { return false }
        return await SftpSheetTheme.presentModal(sheet, in: window) == .OK
    }

    static func confirmDiscardEdits(location: SftpPath, in window: NSWindow?) async -> Bool {
        let controller = SftpConfirmDialogController(
            identifier: "ServerDiscardDialog",
            location: location,
            title: uiText("Unsaved changes"),
            heading: uiText("Close without saving to the server?"),
            detail: nil,
            actionTitle: uiText("Discard changes"),
            items: nil,
            isDestructive: true
        )
        guard let sheet = controller.window else { return false }
        return await SftpSheetTheme.presentModal(sheet, in: window) == .OK
    }
}

// MARK: - New Folder / Rename Modal

@MainActor
private final class SftpNameDialogController: NSWindowController, NSTextFieldDelegate {
    private static let contentWidth: CGFloat = 396

    private let location: SftpPath
    private let original: String?
    private let isFolder: Bool
    private var headingLabel: NSTextField!
    private var serverLabel: NSTextField!
    private var pathLabel: NSTextField!
    private var fieldCaption: NSTextField!
    private let nameField = NSTextField(string: "")
    private var feedbackLabel: NSTextField!
    private var confirmButton: NSButton!
    private var cancelButton: NSButton!
    private var settingsObserver: NSObjectProtocol?

    private var lastFeedbackIsError = false

    var enteredName: String { nameField.stringValue }

    init(location: SftpPath, original: String?, isFolder: Bool) {
        self.location = location
        self.original = original
        self.isFolder = isFolder
        let renaming = original != nil
        let title = uiText(renaming ? "Rename" : "New folder")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth + 36, height: 224),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("ServerNameDialog")
        window.setAccessibilityLabel(title)
        super.init(window: window)
        buildContent(renaming: renaming)
        applyTheme()
        validateInput(edited: false)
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

    private func buildContent(renaming: Bool) {
        guard let window, let root = window.contentView else { return }

        headingLabel = SftpSheetTheme.makeLabel(
            uiText(renaming ? (isFolder ? "Rename folder" : "Rename file") : "New folder"),
            font: Typography.title(15),
            color: Palette.text,
            wrapping: true
        )
        serverLabel = SftpSheetTheme.makeLabel(
            uiText("Server · {0}", location.alias),
            font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            color: Palette.text,
            wrapping: true
        )
        serverLabel.maximumNumberOfLines = 2
        serverLabel.toolTip = serverLabel.stringValue

        pathLabel = SftpSheetTheme.makeLabel(location.path, font: Typography.list(.medium), color: Palette.muted, wrapping: true)
        pathLabel.maximumNumberOfLines = 3
        pathLabel.toolTip = location.path

        fieldCaption = SftpSheetTheme.makeLabel(
            uiText(renaming ? "New name" : "Folder name"),
            font: Typography.list(.medium),
            color: Palette.text
        )

        nameField.stringValue = original ?? ""
        nameField.delegate = self
        nameField.setAccessibilityIdentifier("ServerNameInput")
        nameField.setAccessibilityLabel(fieldCaption.stringValue)
        SftpSheetTheme.styleTextField(nameField)

        feedbackLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.small), color: Palette.muted, wrapping: true)
        feedbackLabel.maximumNumberOfLines = 2
        feedbackLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 18).isActive = true

        cancelButton = SftpSheetTheme.makeButton(uiText("Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("ServerCancel")

        confirmButton = SftpSheetTheme.makeButton(
            uiText(renaming ? "Rename" : "Create"),
            target: self,
            action: #selector(confirmClicked(_:)),
            tone: .primary
        )
        confirmButton.keyEquivalent = "\r"
        confirmButton.setAccessibilityIdentifier("ServerConfirm")

        let buttons = NSStackView(views: [NSView(), cancelButton, confirmButton])
        buttons.orientation = .horizontal
        buttons.spacing = Metrics.s
        buttons.alignment = .centerY

        let stack = NSStackView(views: [
            headingLabel, serverLabel, pathLabel, fieldCaption, nameField, feedbackLabel, buttons
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Metrics.xs
        stack.setCustomSpacing(10, after: headingLabel)
        stack.setCustomSpacing(2, after: serverLabel)
        stack.setCustomSpacing(14, after: pathLabel)
        stack.setCustomSpacing(6, after: nameField)
        stack.setCustomSpacing(12, after: feedbackLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            headingLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            serverLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pathLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            nameField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            feedbackLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        window.initialFirstResponder = nameField
        window.layoutIfNeeded()

        // Pre-select stem on file rename once the sheet becomes key.
        if let original, !original.isEmpty {
            let selectionLen = Self.initialSelectionLength(name: original, isFolder: isFolder)
            DispatchQueue.main.async { [weak self] in
                guard let self, let editor = self.nameField.currentEditor() else { return }
                editor.selectedRange = NSRange(location: 0, length: selectionLen)
            }
        }
    }

    private static func initialSelectionLength(name: String, isFolder: Bool) -> Int {
        let ns = name as NSString
        if isFolder || ns.length == 0 { return ns.length }
        let dot = ns.range(of: ".", options: .backwards).location
        return (dot != NSNotFound && dot > 0 && dot < ns.length - 1) ? dot : ns.length
    }

    func controlTextDidChange(_ obj: Notification) {
        validateInput(edited: true)
    }

    private func validateInput(edited: Bool) {
        let candidate = nameField.stringValue
        let (valid, message, isError) = Self.validateName(candidate: candidate, original: original, edited: edited)
        lastFeedbackIsError = isError
        confirmButton.isEnabled = valid
        feedbackLabel.textColor = isError ? Palette.errorText : Palette.muted
        feedbackLabel.stringValue = message
        feedbackLabel.setAccessibilityLabel(message)
    }

    private static func validateName(candidate: String, original: String?, edited: Bool) -> (Bool, String, Bool) {
        if candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let showError = edited || !candidate.isEmpty
            let key = (showError || original != nil) ? "Enter a name." : "Enter a folder name."
            return (false, uiText(key), showError)
        }
        if !SftpPath.isValidName(candidate) || candidate.contains("\\") {
            return (false, uiText("Names cannot be '.' or '..', or contain '/' or control characters."), true)
        }
        if candidate.caseInsensitiveCompare(SftpPath.trashFolderName) == .orderedSame {
            return (false, uiText("'{0}' is reserved for Folder Splitter's server trash.", SftpPath.trashFolderName), true)
        }
        if let original, candidate == original {
            return (false, uiText("Enter a different name."), false)
        }
        return (true, "", false)
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        headingLabel.textColor = Palette.text
        serverLabel.textColor = Palette.text
        pathLabel.textColor = Palette.muted
        fieldCaption.textColor = Palette.text
        feedbackLabel.textColor = lastFeedbackIsError ? Palette.errorText : Palette.muted
        SftpSheetTheme.styleTextField(nameField)
        SftpSheetTheme.styleButton(confirmButton, tone: .primary)
    }

    @objc private func confirmClicked(_ sender: Any?) {
        guard confirmButton.isEnabled else { return }
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        SftpSheetTheme.dismiss(window, response: .cancel)
    }
}

// MARK: - Confirmation Modal (Trash, Permanent Delete, Stop Auto Save, Discard Edits)

@MainActor
private final class SftpConfirmDialogController: NSWindowController {
    private static let contentWidth: CGFloat = 396

    private let location: SftpPath
    private let items: [SftpEntry]?
    private let isDestructive: Bool

    private var headingLabel: NSTextField!
    private var detailLabel: NSTextField?
    private var cardView: SftpThemedView?
    private var cardDivider: SftpThemedView?
    private var serverLabel: NSTextField!
    private var pathLabel: NSTextField!
    private var itemLabels: [NSTextField] = []
    private var mutedItemLabels: [NSTextField] = []
    private var confirmButton: NSButton!
    private var cancelButton: NSButton!
    private var settingsObserver: NSObjectProtocol?

    init(
        identifier: String,
        location: SftpPath,
        title: String,
        heading: String,
        detail: String?,
        actionTitle: String,
        items: [SftpEntry]?,
        isDestructive: Bool
    ) {
        self.location = location
        self.items = items
        self.isDestructive = isDestructive
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth + 36, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier(identifier)
        window.setAccessibilityLabel(title)
        super.init(window: window)
        buildContent(heading: heading, detail: detail, actionTitle: actionTitle)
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

    private func buildContent(heading: String, detail: String?, actionTitle: String) {
        guard let window, let root = window.contentView else { return }

        headingLabel = SftpSheetTheme.makeLabel(heading, font: Typography.title(15), color: Palette.text, wrapping: true)

        var topViews: [NSView] = [headingLabel]
        if let detail, !detail.isEmpty {
            let label = SftpSheetTheme.makeLabel(
                detail,
                font: Typography.list(.medium),
                color: isDestructive ? Palette.errorText : Palette.muted,
                wrapping: true
            )
            detailLabel = label
            topViews.append(label)
        }

        serverLabel = SftpSheetTheme.makeLabel(
            uiText("Server · {0}", location.alias),
            font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            color: Palette.text,
            wrapping: true
        )
        serverLabel.maximumNumberOfLines = 2
        serverLabel.toolTip = serverLabel.stringValue

        pathLabel = SftpSheetTheme.makeLabel(location.path, font: Typography.list(.medium), color: Palette.muted, wrapping: true)
        pathLabel.maximumNumberOfLines = 3
        pathLabel.toolTip = location.path

        if let items {
            let card = SftpThemedView()
            card.cornerRadius = Metrics.smallRadius
            card.borderWidth = 1
            cardView = card

            let divider = SftpThemedView()
            divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
            cardDivider = divider

            var cardRows: [NSView] = [serverLabel, pathLabel, divider]
            if items.count > 1 && items.contains(where: \.isDirectory) {
                let inc = SftpSheetTheme.makeLabel(
                    uiText("{0} items (includes folders)", String(items.count)),
                    font: Typography.list(.small),
                    color: Palette.muted,
                    wrapping: true
                )
                mutedItemLabels.append(inc)
                cardRows.append(inc)
            }
            for entry in items.prefix(4) {
                let name = SftpUIFormat.displayName(in: location.path, entry: entry) + (entry.isDirectory ? "/" : "")
                let itemLabel = SftpSheetTheme.makeLabel(
                    name,
                    font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                    color: Palette.text,
                    wrapping: true
                )
                itemLabel.maximumNumberOfLines = items.count == 1 ? 4 : 2
                itemLabel.toolTip = name
                itemLabels.append(itemLabel)
                cardRows.append(itemLabel)
            }
            if items.count > 4 {
                let more = SftpSheetTheme.makeLabel(
                    uiText("And {0} more", String(items.count - 4)),
                    font: Typography.list(.small),
                    color: Palette.muted,
                    wrapping: true
                )
                mutedItemLabels.append(more)
                cardRows.append(more)
            }
            if items.count == 1, let single = items.first {
                let metaText = single.isDirectory ? uiText("Folder") : Format.bytes(max(0, single.size))
                let meta = SftpSheetTheme.makeLabel(metaText, font: Typography.list(.small), color: Palette.muted, wrapping: true)
                mutedItemLabels.append(meta)
                cardRows.append(meta)
            }

            let cardStack = NSStackView(views: cardRows)
            cardStack.orientation = .vertical
            cardStack.alignment = .leading
            cardStack.spacing = Metrics.xs
            cardStack.setCustomSpacing(6, after: pathLabel)
            cardStack.setCustomSpacing(8, after: divider)
            cardStack.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(cardStack)
            NSLayoutConstraint.activate([
                cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
                divider.widthAnchor.constraint(equalTo: cardStack.widthAnchor)
            ])
            for row in cardRows where row !== divider {
                row.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
            }
            topViews.append(card)
        } else {
            topViews.append(serverLabel)
            topViews.append(pathLabel)
        }

        // Cancel is always default on destructive / stop prompts so Enter never deletes accidentally.
        cancelButton = SftpSheetTheme.makeButton(uiText("Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\r"
        cancelButton.setAccessibilityIdentifier("ServerCancel")

        confirmButton = SftpSheetTheme.makeButton(
            actionTitle,
            target: self,
            action: #selector(confirmClicked(_:)),
            tone: isDestructive ? .destructive : .standard
        )
        confirmButton.setAccessibilityIdentifier("ServerConfirm")

        let buttons = NSStackView(views: [NSView(), confirmButton, cancelButton])
        buttons.orientation = .horizontal
        buttons.spacing = Metrics.s
        buttons.alignment = .centerY
        topViews.append(buttons)

        let stack = NSStackView(views: topViews)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Metrics.s
        if let cardView {
            stack.setCustomSpacing(14, after: cardView)
        } else {
            stack.setCustomSpacing(14, after: pathLabel)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            headingLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        detailLabel?.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let cardView {
            cardView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else {
            serverLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            pathLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        window.initialFirstResponder = cancelButton
        window.layoutIfNeeded()
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        headingLabel.textColor = Palette.text
        detailLabel?.textColor = isDestructive ? Palette.errorText : Palette.muted
        cardView?.fillColor = Palette.surface
        cardView?.borderColor = Palette.border
        cardDivider?.fillColor = Palette.border
        serverLabel.textColor = Palette.text
        pathLabel.textColor = Palette.muted
        for label in itemLabels { label.textColor = Palette.text }
        for label in mutedItemLabels { label.textColor = Palette.muted }
        SftpSheetTheme.styleButton(confirmButton, tone: isDestructive ? .destructive : .standard)
    }

    @objc private func confirmClicked(_ sender: Any?) {
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        SftpSheetTheme.dismiss(window, response: .cancel)
    }

    override func cancelOperation(_ sender: Any?) {
        cancelClicked(sender)
    }
}
