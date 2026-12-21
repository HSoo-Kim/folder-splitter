import AppKit

/// Metadata describing one tab group displayed in `TabBarView`.
struct TabBarGroupInfo: Equatable {
    let id: UUID
    var name: String
    var color: TabGroupColor
    var isCollapsed: Bool
    var savedGroupID: UUID?
    var tabCount: Int
    var memberTitles: [String]

    init(id: UUID = UUID(), name: String = "", color: TabGroupColor = .grey,
         isCollapsed: Bool = false, savedGroupID: UUID? = nil, tabCount: Int = 0,
         memberTitles: [String] = []) {
        self.id = id
        self.name = name
        self.color = color
        self.isCollapsed = isCollapsed
        self.savedGroupID = savedGroupID
        self.tabCount = tabCount
        self.memberTitles = memberTitles
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? color.title : trimmed
    }
}

/// Rounded pill chip rendered ahead of a tab group's members, matching Windows `TabGroupChip.cs`.
/// Shows vector folder glyph + optional group name + collapsed count, plus `+N` badge when armed for drop-join.
@MainActor
final class TabGroupChipView: NSView {
    var group: TabBarGroupInfo { didSet { if group != oldValue { refreshMetadata(); needsDisplay = true } } }
    var dropJoinArmed = false { didSet { if dropJoinArmed != oldValue { needsDisplay = true } } }
    var dropJoinCount = 0 { didSet { if dropJoinCount != oldValue { needsDisplay = true } } }
    var isKeyboardFocused = false { didSet { if isKeyboardFocused != oldValue { needsDisplay = true } } }

    var onToggleCollapse: (() -> Void)?
    var onShowMenu: ((NSEvent?) -> Void)?
    var onStartDrag: ((NSEvent) -> Void)?

    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(group: TabBarGroupInfo) {
        self.group = group
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refreshMetadata()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    /// Preferred label text displayed inside the pill.
    private var pillLabelText: String {
        let name = group.name
        if group.isCollapsed {
            let countString = "\(group.tabCount)"
            return name.isEmpty ? countString : "\(name) \(countString)"
        }
        return name
    }

    var preferredWidth: CGFloat {
        let text = pillLabelText
        let measured = text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: Typography.tabTitleSelected]).width)
        let padding: CGFloat = text.isEmpty ? 30 : 44
        return min(max(measured + padding, 30), 200)
    }

    var minimumLabelWidth: CGFloat {
        min(preferredWidth, 28)
    }

    private func refreshMetadata() {
        let stateText = uiText(group.isCollapsed ? "collapsed" : "expanded")
        let accessible = uiText("Tab group: {0}, {1} tabs, {2}", group.displayName, "\(group.tabCount)", stateText)
        setAccessibilityLabel(accessible)
        setAccessibilityValue(group.isCollapsed ? 0 : 1)

        if group.memberTitles.isEmpty {
            toolTip = accessible
        } else {
            let lines = [accessible] + group.memberTitles.prefix(SavedGroup.maxTabs)
            toolTip = lines.joined(separator: "\n")
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        onShowMenu?(event)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.modifierFlags.contains(.control) {
            onShowMenu?(event)
            return
        }
        pressed = true
        let start = convert(event.locationInWindow, from: nil)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let pt = convert(next.locationInWindow, from: nil)
            if next.type == .leftMouseUp {
                let inside = bounds.contains(pt)
                pressed = false
                if inside { onToggleCollapse?() }
                return
            }
            if hypot(pt.x - start.x, pt.y - start.y) >= 5 {
                pressed = false
                onStartDrag?(next)
                return
            }
        }
        pressed = false
    }

    override func accessibilityPerformPress() -> Bool {
        onToggleCollapse?()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        onShowMenu?(nil)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 4, bounds.height > 4 else { return }
        var pillRect = bounds.insetBy(dx: 2, dy: 2)
        if pressed { pillRect.origin.y += 1 }
        guard pillRect.width > 2, pillRect.height > 2 else { return }

        let colors = Palette.tabGroupColors(group.color)
        let fill: NSColor = pressed ? colors.pressed : ((hovered || dropJoinArmed) ? colors.hover : colors.pill)
        let radius = pillRect.height / 2
        let pillPath = NSBezierPath(roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        fill.setFill()
        pillPath.fill()
        colors.border.setStroke()
        pillPath.lineWidth = 1
        pillPath.stroke()

        let showIncomingCount = dropJoinArmed && group.isCollapsed && dropJoinCount > 0
        var labelText = pillLabelText
        let showLabel = !labelText.isEmpty && pillRect.width >= 44

        let iconSize = min(13, pillRect.height - 6)
        if !showIncomingCount {
            let iconX = pillRect.minX + (showLabel ? 7 : (pillRect.width - iconSize) / 2)
            let iconRect = NSRect(x: iconX, y: pillRect.minY + (pillRect.height - iconSize) / 2, width: iconSize, height: iconSize)
            ChromeStyle.drawGroupFolder(in: iconRect, color: group.color)
        }

        if showLabel || showIncomingCount {
            let font = Typography.tabTitleSelected
            let textHeight = ceil(font.ascender - font.descender + 1)
            let textY = pillRect.minY + (pillRect.height - textHeight) / 2
            var labelMinX = pillRect.minX + (showIncomingCount ? 7 : 24)
            var labelMaxX = pillRect.maxX - 7
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = .center

            if showIncomingCount {
                if !showLabel {
                    labelMinX = pillRect.minX + 4
                    labelMaxX = pillRect.maxX - 4
                }
                let suffix = showLabel ? "\(group.tabCount) +\(dropJoinCount)" : "+\(dropJoinCount)"
                let suffixWidth = min(max(0, labelMaxX - labelMinX), ceil((suffix as NSString).size(withAttributes: [.font: font]).width) + 2)
                let countRect = NSRect(x: labelMaxX - suffixWidth, y: textY, width: suffixWidth, height: textHeight)
                (suffix as NSString).draw(in: countRect, withAttributes: [
                    .font: font,
                    .foregroundColor: colors.text,
                    .paragraphStyle: paragraph
                ])
                labelMaxX = max(labelMinX, labelMaxX - suffixWidth - 3)
                labelText = group.name
            }

            if showLabel && labelMaxX > labelMinX && !labelText.isEmpty {
                let textRect = NSRect(x: labelMinX, y: textY, width: labelMaxX - labelMinX, height: textHeight)
                (labelText as NSString).draw(in: textRect, withAttributes: [
                    .font: font,
                    .foregroundColor: colors.text,
                    .paragraphStyle: paragraph
                ])
            }
        }

        if isKeyboardFocused {
            let ringRect = bounds.insetBy(dx: 1, dy: 1)
            if ringRect.width > 2, ringRect.height > 2 {
                let ring = NSBezierPath(roundedRect: ringRect, xRadius: ringRect.height / 2, yRadius: ringRect.height / 2)
                Palette.accent.setStroke()
                ring.lineWidth = Motion.increaseContrast ? 2.5 : 2.0
                ring.stroke()
            }
        }
    }
}

/// Callback bundle for `GroupEditorMenu`.
struct GroupEditorActions {
    var onRename: (String) -> Void = { _ in }
    var onSelectColor: (TabGroupColor) -> Void = { _ in }
    var onNewTabInGroup: () -> Void = {}
    var onMoveToNewWindow: () -> Void = {}
    var onMoveToPane: (Int) -> Void = { _ in }
    var moveDisabledReason: (Int) -> String? = { _ in nil }
    var onToggleCollapse: () -> Void = {}
    var onToggleSave: () -> Void = {}
    var onCloseGroup: (_ editedName: String) -> Void = { _ in }
    var onUngroup: () -> Void = {}
    var onDeleteGroup: (_ editedName: String) -> Void = { _ in }
}

/// Interactive Tab Group Editor popover matching Windows `ExplorerPane.TabGroups.cs` (`GroupEditorMenu`):
/// - Inline `NSTextField` (max 40 chars, placeholder `Name this group`)
/// - 9-color dot picker row with active outer ring
/// - `New tab in group` (⌥⇧C), `Move group to new window`, `Move group to pane` (1–4),
///   `Collapse/Expand group`, `Save group` toggle, `Close group` (⌥⇧W), `Ungroup`, `Delete group` (when saved).
@MainActor
final class GroupEditorMenu: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let contentController: GroupEditorViewController
    private var committedOnClose = false

    private init(group: TabBarGroupInfo, currentPaneNumber: Int, actions: GroupEditorActions) {
        self.contentController = GroupEditorViewController(
            group: group,
            currentPaneNumber: currentPaneNumber,
            actions: actions
        )
        super.init()
        popover.behavior = .transient
        popover.animates = !Motion.reduceMotion
        popover.contentViewController = contentController
        popover.delegate = self
        contentController.onDismiss = { [weak self] commitName in
            guard let self else { return }
            self.committedOnClose = !commitName
            self.popover.performClose(nil)
        }
    }

    /// Presents the group editor anchored to `positioningView` and keeps it alive until closed.
    @discardableResult
    static func show(for group: TabBarGroupInfo, currentPaneNumber: Int, relativeTo rect: NSRect,
                     of positioningView: NSView, actions: GroupEditorActions) -> GroupEditorMenu {
        let menu = GroupEditorMenu(group: group, currentPaneNumber: currentPaneNumber, actions: actions)
        Self.activeMenu?.popover.performClose(nil)
        Self.activeMenu = menu
        menu.popover.show(relativeTo: rect, of: positioningView, preferredEdge: .maxY)
        menu.contentController.focusNameField()
        return menu
    }

    private static var activeMenu: GroupEditorMenu?

    func popoverWillClose(_ notification: Notification) {
        if !committedOnClose {
            contentController.commitNameIfChanged()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if Self.activeMenu === self { Self.activeMenu = nil }
    }
}

@MainActor
private final class GroupEditorViewController: NSViewController, NSTextFieldDelegate {
    private let group: TabBarGroupInfo
    private let currentPaneNumber: Int
    private let actions: GroupEditorActions
    var onDismiss: ((_ commitName: Bool) -> Void)?

    private let nameContainer = NSView()
    private let nameField = NSTextField()
    private var colorDots: [GroupColorDotButton] = []
    private var rows: [NSView] = []
    private let editorWidth: CGFloat = 292

    init(group: TabBarGroupInfo, currentPaneNumber: Int, actions: GroupEditorActions) {
        self.group = group
        self.currentPaneNumber = currentPaneNumber
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        let root = GroupEditorBackgroundView()
        root.translatesAutoresizingMaskIntoConstraints = false

        // 1. Inline group name field (max 40 chars, placeholder "Name this group")
        nameContainer.wantsLayer = true
        nameContainer.layer?.cornerRadius = 14
        nameContainer.layer?.backgroundColor = Palette.hover.cgColor
        root.addSubview(nameContainer)

        nameField.stringValue = group.name
        nameField.placeholderString = uiText("Name this group")
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.focusRingType = .none
        nameField.font = Typography.address
        nameField.textColor = Palette.text
        nameField.delegate = self
        nameField.setAccessibilityLabel(uiText("Tab group name"))
        nameContainer.addSubview(nameField)

        // 2. 9-color dot picker row
        let colorsRow = NSView()
        for color in TabGroupColor.allCases {
            let dot = GroupColorDotButton(color: color, selected: color == group.color)
            dot.toolTip = color.title
            dot.setAccessibilityLabel(color.title)
            dot.onPress = { [weak self] in
                guard let self else { return }
                self.actions.onSelectColor(color)
                self.onDismiss?(true)
            }
            colorsRow.addSubview(dot)
            colorDots.append(dot)
        }
        root.addSubview(colorsRow)

        // 3. Command rows matching Windows GroupEditorMenu order verbatim
        var items: [NSView] = []
        items.append(makeSeparator())
        items.append(makeRow(title: uiText("New tab in group"), symbol: "plus", shortcut: "⌥⇧C") { [weak self] in
            self?.onDismiss?(true)
            self?.actions.onNewTabInGroup()
        })
        items.append(makeRow(title: uiText("Move group to new window"), symbol: "macwindow.badge.plus") { [weak self] in
            self?.onDismiss?(true)
            self?.actions.onMoveToNewWindow()
        })

        let moveRow = GroupEditorActionRow(title: uiText("Move group to pane"), symbol: "rectangle.split.2x1", shortcut: nil, hasSubmenu: true, checked: false)
        moveRow.onPress = { [weak self, weak moveRow] in
            guard let self, let moveRow else { return }
            self.showMoveToPaneMenu(from: moveRow)
        }
        items.append(moveRow)

        items.append(makeRow(
            title: uiText(group.isCollapsed ? "Expand group" : "Collapse group"),
            symbol: group.isCollapsed ? "chevron.down" : "chevron.up"
        ) { [weak self] in
            self?.onDismiss?(true)
            self?.actions.onToggleCollapse()
        })

        let isSaved = group.savedGroupID != nil
        items.append(makeRow(title: uiText("Save group"), symbol: isSaved ? "checkmark" : "bookmark", checked: isSaved) { [weak self] in
            self?.onDismiss?(true)
            self?.actions.onToggleSave()
        })

        items.append(makeSeparator())

        items.append(makeRow(title: uiText("Close group"), symbol: "xmark", shortcut: "⌥⇧W") { [weak self] in
            guard let self else { return }
            let edited = self.clampedName()
            self.onDismiss?(false)
            self.actions.onCloseGroup(edited)
        })
        items.append(makeRow(title: uiText("Ungroup"), symbol: "link") { [weak self] in
            self?.onDismiss?(true)
            self?.actions.onUngroup()
        })
        if isSaved {
            items.append(makeRow(title: uiText("Delete group"), symbol: "trash", isDestructive: true) { [weak self] in
                guard let self else { return }
                let edited = self.clampedName()
                self.onDismiss?(false)
                self.actions.onDeleteGroup(edited)
            })
        }

        for row in items { root.addSubview(row) }
        rows = items

        // Layout frames top-to-bottom (root is flipped).
        let padX: CGFloat = 12
        var y: CGFloat = 12
        nameContainer.frame = NSRect(x: padX, y: y, width: editorWidth - padX * 2, height: 30)
        nameField.frame = NSRect(x: 10, y: 5, width: nameContainer.frame.width - 20, height: 20)
        y += 38

        let dotAreaWidth = editorWidth - padX * 2
        colorsRow.frame = NSRect(x: padX, y: y, width: dotAreaWidth, height: 28)
        let count = CGFloat(max(1, colorDots.count))
        for (idx, dot) in colorDots.enumerated() {
            let left = floor(dotAreaWidth * CGFloat(idx) / count)
            let right = floor(dotAreaWidth * CGFloat(idx + 1) / count)
            dot.frame = NSRect(x: left, y: 0, width: right - left, height: 28)
        }
        y += 32

        for row in rows {
            if row is GroupEditorSeparatorView {
                row.frame = NSRect(x: padX, y: y, width: editorWidth - padX * 2, height: 9)
                y += 9
            } else {
                row.frame = NSRect(x: 6, y: y, width: editorWidth - 12, height: 30)
                y += 30
            }
        }
        y += 8

        root.frame = NSRect(x: 0, y: 0, width: editorWidth, height: y)
        preferredContentSize = NSSize(width: editorWidth, height: y)
        view = root
    }

    func focusNameField() {
        view.window?.makeFirstResponder(nameField)
        nameField.currentEditor()?.selectAll(nil)
    }

    private func clampedName() -> String {
        let raw = (nameField.currentEditor() as? NSTextView)?.string ?? nameField.stringValue
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(SavedGroup.maxNameLength))
    }

    func commitNameIfChanged() {
        let next = clampedName()
        if next != group.name {
            actions.onRename(next)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if let editor = nameField.currentEditor() as? NSTextView, editor.string.count > SavedGroup.maxNameLength {
            editor.string = String(editor.string.prefix(SavedGroup.maxNameLength))
            nameField.stringValue = editor.string
        } else if nameField.stringValue.count > SavedGroup.maxNameLength {
            nameField.stringValue = String(nameField.stringValue.prefix(SavedGroup.maxNameLength))
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onDismiss?(true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onDismiss?(false)
            return true
        }
        return false
    }

    private func makeSeparator() -> NSView { GroupEditorSeparatorView() }

    private func makeRow(title: String, symbol: String, shortcut: String? = nil,
                         checked: Bool = false, isDestructive: Bool = false,
                         action: @escaping () -> Void) -> NSView {
        let row = GroupEditorActionRow(title: title, symbol: symbol, shortcut: shortcut,
                                       hasSubmenu: false, checked: checked, isDestructive: isDestructive)
        row.onPress = action
        return row
    }

    private func showMoveToPaneMenu(from anchor: NSView) {
        let menu = NSMenu()
        for pane in 1...4 where pane != currentPaneNumber {
            let reason = actions.moveDisabledReason(pane)
            let item = ChromeMenuItem(title: uiText("Pane {0}", "\(pane)")) { [weak self] in
                self?.onDismiss?(true)
                self?.actions.onMoveToPane(pane)
            }
            item.isEnabled = reason == nil
            if let reason { item.toolTip = MacShortcutText.adapt(uiText(reason)) }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.maxX - 4, y: anchor.bounds.minY), in: anchor)
    }
}

@MainActor
private final class GroupEditorBackgroundView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        Palette.surface.setFill()
        bounds.fill()
    }
}

@MainActor
private final class GroupEditorSeparatorView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        Palette.border.setFill()
        NSRect(x: 0, y: floor(bounds.midY), width: bounds.width, height: 1).fill()
    }
}

@MainActor
private final class GroupColorDotButton: NSView {
    let color: TabGroupColor
    let isSelected: Bool
    var onPress: (() -> Void)?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(color: TabGroupColor, selected: Bool) {
        self.color = color
        self.isSelected = selected
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityValue(selected ? 1 : 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }

    override func draw(_ dirtyRect: NSRect) {
        if hovered {
            Palette.hover.setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2)).fill()
        }
        let dotSize: CGFloat = 16
        let circle = NSRect(x: (bounds.width - dotSize) / 2, y: (bounds.height - dotSize) / 2, width: dotSize, height: dotSize)
        let fill = Palette.tabGroupColors(color).fill
        fill.setFill()
        if isSelected {
            let inner = circle.insetBy(dx: 3, dy: 3)
            NSBezierPath(ovalIn: inner).fill()
            fill.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.8, dy: 0.8))
            ring.lineWidth = 1.6
            ring.stroke()
        } else {
            NSBezierPath(ovalIn: circle.insetBy(dx: 0.5, dy: 0.5)).fill()
        }
    }
}

@MainActor
private final class GroupEditorActionRow: NSView {
    private let title: String
    private let symbol: String
    private let shortcut: String?
    private let hasSubmenu: Bool
    private let isChecked: Bool
    private let isDestructive: Bool
    var onPress: (() -> Void)?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(title: String, symbol: String, shortcut: String?, hasSubmenu: Bool, checked: Bool, isDestructive: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.hasSubmenu = hasSubmenu
        self.isChecked = checked
        self.isDestructive = isDestructive
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        pressed = true
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let pt = convert(next.locationInWindow, from: nil)
            hovered = bounds.contains(pt)
            if next.type == .leftMouseUp {
                let inside = bounds.contains(pt)
                pressed = false
                if inside { onPress?() }
                return
            }
        }
        pressed = false
    }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || pressed {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius)
            (pressed ? Palette.selected : Palette.hover).setFill()
            path.fill()
        }
        let fg: NSColor = isDestructive ? Palette.errorText : Palette.text
        ChromeStyle.drawSymbol(isChecked ? "checkmark" : symbol, in: NSRect(x: 10, y: 0, width: 18, height: bounds.height), pointSize: 12.5, weight: .regular, color: fg)

        let font = Typography.address
        let textHeight = ceil(font.ascender - font.descender + 2)
        let textY = (bounds.height - textHeight) / 2

        var trailingSpace: CGFloat = 10
        if let shortcut, !shortcut.isEmpty {
            let hintFont = Typography.status
            let hintWidth = ceil((shortcut as NSString).size(withAttributes: [.font: hintFont]).width) + 2
            let hintHeight = ceil(hintFont.ascender - hintFont.descender + 2)
            let hintRect = NSRect(x: bounds.width - 10 - hintWidth, y: (bounds.height - hintHeight) / 2, width: hintWidth, height: hintHeight)
            (shortcut as NSString).draw(in: hintRect, withAttributes: [.font: hintFont, .foregroundColor: Palette.muted])
            trailingSpace = hintWidth + 18
        } else if hasSubmenu {
            ChromeStyle.drawSymbol("chevron.right", in: NSRect(x: bounds.width - 20, y: 0, width: 12, height: bounds.height), pointSize: 10, weight: .semibold, color: Palette.muted)
            trailingSpace = 24
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let labelRect = NSRect(x: 34, y: textY, width: max(0, bounds.width - 34 - trailingSpace), height: textHeight)
        (title as NSString).draw(in: labelRect, withAttributes: [
            .font: font,
            .foregroundColor: fg,
            .paragraphStyle: paragraph
        ])
    }
}

/// Confirmation alert for closing or deleting a tab group, matching Windows `GroupCloseDialog.cs`.
/// Syncs the `Don't ask again` checkbox directly with `SettingsStore.shared.settings.confirmCloseGroup`.
@MainActor
enum GroupCloseDialog {
    /// Returns `true` if the user confirmed (or if `confirmCloseGroup` is off and `!deleteSaved`).
    static func confirm(groupName: String, tabCount: Int, deleteSaved: Bool,
                        in window: NSWindow? = nil, forcePrompt: Bool = false) -> Bool {
        if !deleteSaved && !forcePrompt && !SettingsStore.shared.settings.confirmCloseGroup {
            return true
        }
        let alert = NSAlert()
        alert.alertStyle = deleteSaved ? .warning : .informational

        let trimmed = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        if deleteSaved {
            alert.messageText = uiText("Delete the saved group '{0}'? Its {1} open tabs will also close.", trimmed, "\(tabCount)")
        } else if trimmed.isEmpty {
            alert.messageText = uiText("Close {0} tabs in this group?", "\(tabCount)")
        } else {
            alert.messageText = uiText("Close {1} tabs in the '{0}' group?", trimmed, "\(tabCount)")
        }

        if !deleteSaved {
            alert.informativeText = MacShortcutText.adapt(uiText("You can reopen them with Ctrl+Shift+T after closing."))
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = uiText("Don't ask again")
        }

        let accept = alert.addButton(withTitle: uiText(deleteSaved ? "Delete" : "Close"))
        if deleteSaved {
            accept.hasDestructiveAction = true
        }
        alert.addButton(withTitle: uiText("Cancel"))

        let response: NSApplication.ModalResponse
        if let window {
            // Keep synchronous API matching Windows `ConfirmGroupCloseRequested` while still parenting cleanly.
            alert.window.appearance = window.effectiveAppearance
            response = alert.runModal()
        } else {
            response = alert.runModal()
        }

        guard response == .alertFirstButtonReturn else { return false }
        if !deleteSaved, alert.suppressionButton?.state == .on {
            SettingsStore.shared.update { $0.confirmCloseGroup = false }
        }
        return true
    }
}
