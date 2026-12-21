import AppKit

/// Themed popup filter popover shown when the command bar is hidden (or too narrow for the inline filter field).
/// Anchors below an anchor view (such as `AddressBarView` or a narrow command-bar trigger),
/// provides live `onTextChange` filtering, a clear button, `Enter` to close & focus the list,
/// and `Esc` to clear the filter & close.
@MainActor
final class FilterPopoverController: NSViewController, NSTextFieldDelegate, NSPopoverDelegate {
    var onTextChange: ((String) -> Void)?
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onClose: (() -> Void)?

    private let initialText: String
    private let placeholderText: String
    private let popover = NSPopover()
    private let inputBox = FilterPopoverInputBox()
    private var settingsObserver: NSObjectProtocol?
    private var isClosing = false

    private static var activeController: FilterPopoverController?

    var currentText: String { inputBox.stringValue }

    init(
        initialText: String = "",
        placeholder: String? = nil,
        onTextChange: ((String) -> Void)? = nil,
        onCommit: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.initialText = initialText
        self.placeholderText = placeholder ?? uiText("Filter this folder")
        self.onTextChange = onTextChange
        self.onCommit = onCommit
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
        popover.behavior = .transient
        popover.animates = !Motion.reduceMotion
        popover.contentViewController = self
        popover.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    /// Presents a themed filter popover anchored below `anchorView` and keeps it alive until dismissed.
    @discardableResult
    static func show(
        relativeTo rect: NSRect? = nil,
        of anchorView: NSView,
        preferredEdge: NSRectEdge = .maxY,
        initialText: String = "",
        placeholder: String? = nil,
        onTextChange: @escaping (String) -> Void,
        onCommit: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) -> FilterPopoverController {
        let controller = FilterPopoverController(
            initialText: initialText,
            placeholder: placeholder,
            onTextChange: onTextChange,
            onCommit: onCommit,
            onCancel: onCancel
        )
        controller.present(relativeTo: rect, of: anchorView, preferredEdge: preferredEdge)
        return controller
    }

    func present(relativeTo rect: NSRect? = nil, of anchorView: NSView, preferredEdge: NSRectEdge = .maxY) {
        if let existing = Self.activeController, existing !== self {
            existing.close()
        }
        Self.activeController = self
        let targetRect = rect ?? anchorView.bounds
        popover.show(relativeTo: targetRect, of: anchorView, preferredEdge: preferredEdge)
        focusField()
    }

    func close() {
        guard !isClosing else { return }
        isClosing = true
        popover.performClose(nil)
    }

    func updateText(_ text: String) {
        inputBox.setTextSilently(text)
    }

    func focusField() {
        inputBox.focusAndSelectAll()
    }

    override func loadView() {
        let width: CGFloat = 292
        let height: CGFloat = 46
        let root = FilterPopoverRootView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        inputBox.frame = NSRect(x: 10, y: 9, width: width - 20, height: 28)
        inputBox.field.delegate = self
        inputBox.setTextSilently(initialText)
        inputBox.updateStyle(placeholder: placeholderText)
        inputBox.toolTip = MacShortcutText.adapt(uiText("Filter this folder (Ctrl+F)"))
        inputBox.field.setAccessibilityLabel(placeholderText)
        inputBox.onClear = { [weak self] in
            guard let self else { return }
            self.inputBox.setTextSilently("")
            self.onTextChange?("")
            self.inputBox.focusAndSelectAll()
        }
        root.addSubview(inputBox)

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inputBox.updateStyle(placeholder: self.placeholderText)
                self.inputBox.toolTip = MacShortcutText.adapt(uiText("Filter this folder (Ctrl+F)"))
                self.view.needsDisplay = true
                self.inputBox.needsDisplay = true
            }
        }

        preferredContentSize = NSSize(width: width, height: height)
        view = root
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ obj: Notification) {
        inputBox.isFocused = true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        inputBox.isFocused = false
    }

    func controlTextDidChange(_ obj: Notification) {
        let value = currentText
        inputBox.syncClearVisibility()
        onTextChange?(value)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let value = currentText
            onTextChange?(value)
            close()
            onCommit?()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            inputBox.setTextSilently("")
            onTextChange?("")
            close()
            if let onCancel {
                onCancel()
            } else {
                onCommit?()
            }
            return true
        }
        return false
    }

    // MARK: - NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        isClosing = false
        if Self.activeController === self {
            Self.activeController = nil
        }
        onClose?()
    }
}

@MainActor
private final class FilterPopoverRootView: NSView {
    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        for sub in subviews { sub.needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.surface.setFill()
        bounds.intersection(dirtyRect).fill()
    }
}

@MainActor
private final class FilterPopoverInputBox: NSView {
    let field = NSTextField()
    private let clearButton = NSButton()
    var onClear: (() -> Void)?
    var isFocused = false { didSet { if isFocused != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    var stringValue: String {
        (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Typography.address
        field.textColor = Palette.text
        addSubview(field)

        clearButton.title = ""
        clearButton.isBordered = false
        clearButton.image = NSImage(
            systemSymbolName: "xmark.circle.fill",
            accessibilityDescription: tr("Clear", "지우기", "清除", "クリア")
        )
        clearButton.contentTintColor = Palette.muted
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.isHidden = true
        addSubview(clearButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func setTextSilently(_ text: String) {
        if let editor = field.currentEditor() as? NSTextView {
            editor.string = text
        }
        field.stringValue = text
        syncClearVisibility()
    }

    func updateStyle(placeholder: String) {
        field.font = Typography.address
        field.textColor = Palette.text
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: Typography.address, .foregroundColor: Palette.muted]
        )
        clearButton.contentTintColor = Palette.muted
        needsDisplay = true
    }

    func focusAndSelectAll() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        isFocused = true
    }

    func syncClearVisibility() {
        clearButton.isHidden = stringValue.isEmpty
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let showClear = !stringValue.isEmpty
        clearButton.isHidden = !showClear
        clearButton.frame = NSRect(x: bounds.width - 22, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let rightPad: CGFloat = showClear ? 26 : 8
        let fieldH: CGFloat = 19
        field.frame = NSRect(x: 26, y: (bounds.height - fieldH) / 2, width: max(0, bounds.width - 26 - rightPad), height: fieldH)
    }

    override func draw(_ dirtyRect: NSRect) {
        ChromeStyle.drawInputField(in: bounds, focused: isFocused, radius: 7)
        ChromeStyle.drawSymbol("magnifyingglass", in: NSRect(x: 6, y: 0, width: 18, height: bounds.height),
                               pointSize: 11.5, weight: .regular, color: Palette.muted)
    }

    @objc private func clearClicked() {
        onClear?()
    }
}
