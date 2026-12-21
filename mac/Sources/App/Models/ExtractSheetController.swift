import AppKit

/// Exact port of Windows `ExtractDialog.cs`: prompts for extraction destination,
/// runs `ArchiveExtractor.extract` asynchronously with progress & cancellation,
/// and invokes completion so the caller can navigate to extracted files.
@MainActor
final class ExtractSheetController: NSWindowController, NSTextFieldDelegate {
    private let archive: URL
    private let completion: ((URL, Bool) -> Void)?

    let destinationField = NSTextField(string: "")
    let showFilesCheckbox: NSButton
    private var browseButton: NSButton!
    private var extractButton: NSButton!
    private var cancelButton: NSButton!
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    private var extractTask: Task<Void, Never>?
    private var cancellation: FileOperationCancellation?
    private var isExtracting = false

    var destinationURL: URL? {
        ArchiveExtractor.validDestination(destinationField.stringValue, for: archive)
    }

    var showExtractedFiles: Bool {
        showFilesCheckbox.state == .on
    }

    static func present(archive: URL, in window: NSWindow, completion: ((URL, Bool) -> Void)? = nil) {
        let controller = ExtractSheetController(archive: archive, completion: completion)
        guard let sheet = controller.window else { return }
        window.beginSheet(sheet) { [controller] _ in
            controller.cancelExtraction()
        }
    }

    init(archive: URL, completion: ((URL, Bool) -> Void)? = nil) {
        self.archive = archive.standardizedFileURL
        self.completion = completion
        self.showFilesCheckbox = NSButton(
            checkboxWithTitle: uiText("Show extracted files when complete"),
            target: nil,
            action: nil
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 204),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = uiText("Extract all")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = Palette.canvas.cgColor

        let heading = NSTextField(labelWithString: uiText("Extract {0} to", archive.lastPathComponent))
        heading.font = Typography.list(.medium)
        heading.textColor = Palette.text
        heading.lineBreakMode = .byTruncatingMiddle

        destinationField.font = Typography.list(.medium)
        destinationField.delegate = self
        destinationField.setAccessibilityLabel(uiText("Extract {0} to", archive.lastPathComponent))
        destinationField.stringValue = ArchiveExtractor.defaultDestination(for: archive).path

        browseButton = NSButton(title: uiText("Browse..."), target: self, action: #selector(browse(_:)))
        browseButton.bezelStyle = .rounded
        browseButton.font = Typography.list(.medium)
        browseButton.setContentHuggingPriority(.required, for: .horizontal)

        let pathRow = NSStackView(views: [destinationField, browseButton])
        pathRow.orientation = .horizontal
        pathRow.alignment = .centerY
        pathRow.spacing = Metrics.s

        showFilesCheckbox.state = .on
        showFilesCheckbox.font = Typography.list(.medium)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        statusLabel.font = Typography.list(.small)
        statusLabel.textColor = Palette.muted
        statusLabel.maximumNumberOfLines = 2
        statusLabel.isHidden = true

        let statusRow = NSStackView(views: [spinner, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = Metrics.s

        cancelButton = NSButton(title: uiText("Cancel"), target: self, action: #selector(cancel(_:)))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.font = Typography.list(.medium)

        extractButton = NSButton(title: uiText("Extract"), target: self, action: #selector(startExtract(_:)))
        extractButton.bezelStyle = .rounded
        extractButton.keyEquivalent = "\r"
        extractButton.font = Typography.list(.medium)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [statusRow, spacer, cancelButton, extractButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = Metrics.s

        let content = NSStackView(views: [heading, pathRow, showFilesCheckbox, footer])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Metrics.m
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.xl),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.xl),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.l),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.l),
            heading.widthAnchor.constraint(equalTo: content.widthAnchor),
            pathRow.widthAnchor.constraint(equalTo: content.widthAnchor),
            footer.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])

        updateValidation()
        window.initialFirstResponder = destinationField
        DispatchQueue.main.async { [weak self] in
            self?.selectLeafNameInField()
        }
    }

    private func selectLeafNameInField() {
        guard let editor = destinationField.currentEditor() else { return }
        let text = destinationField.stringValue as NSString
        let leaf = text.lastPathComponent as NSString
        if leaf.length > 0 && text.length >= leaf.length {
            editor.selectedRange = NSRange(location: text.length - leaf.length, length: leaf.length)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        updateValidation()
    }

    private func updateValidation() {
        extractButton.isEnabled = !isExtracting && destinationURL != nil
    }

    @objc private func browse(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = uiText("Choose folder")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let current = destinationURL, FileManager.default.fileExists(atPath: current.path) {
            panel.directoryURL = current
        } else {
            panel.directoryURL = archive.deletingLastPathComponent()
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let selected = panel.url else { return }
            self.destinationField.stringValue = selected.standardizedFileURL.path
            self.updateValidation()
        }
    }

    @objc private func startExtract(_ sender: Any?) {
        guard !isExtracting, let destination = destinationURL else { return }
        isExtracting = true
        destinationField.isEnabled = false
        browseButton.isEnabled = false
        showFilesCheckbox.isEnabled = false
        extractButton.isEnabled = false
        statusLabel.isHidden = false
        statusLabel.textColor = Palette.muted
        statusLabel.stringValue = uiText("Extracting {0}...", archive.lastPathComponent)
        spinner.startAnimation(nil)

        let token = FileOperationCancellation()
        cancellation = token
        let sourceArchive = archive
        let showFiles = showExtractedFiles

        extractTask = Task { [weak self] in
            do {
                let extractedFolder = try await ArchiveExtractor.extract(
                    sourceArchive,
                    to: destination,
                    cancellation: token
                )
                guard let self else { return }
                self.isExtracting = false
                self.spinner.stopAnimation(nil)
                self.extractTask = nil
                self.cancellation = nil
                self.closeSheet(response: .OK)
                self.completion?(extractedFolder, showFiles)
            } catch ArchiveExtractionError.cancelled {
                guard let self else { return }
                self.resetAfterStop(message: uiText("Extraction cancelled."), isError: false)
                self.closeSheet(response: .cancel)
            } catch {
                guard let self else { return }
                self.resetAfterStop(message: error.localizedDescription, isError: true)
            }
        }
    }

    private func resetAfterStop(message: String, isError: Bool) {
        isExtracting = false
        extractTask = nil
        cancellation = nil
        spinner.stopAnimation(nil)
        destinationField.isEnabled = true
        browseButton.isEnabled = true
        showFilesCheckbox.isEnabled = true
        statusLabel.isHidden = false
        statusLabel.textColor = isError ? Palette.errorText : Palette.muted
        statusLabel.stringValue = message
        updateValidation()
    }

    @objc private func cancel(_ sender: Any?) {
        if isExtracting {
            cancelExtraction()
        } else {
            closeSheet(response: .cancel)
        }
    }

    private func cancelExtraction() {
        cancellation?.cancel()
        extractTask?.cancel()
    }

    private func closeSheet(response: NSApplication.ModalResponse) {
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window, returnCode: response)
        } else {
            window.orderOut(nil)
        }
    }
}
