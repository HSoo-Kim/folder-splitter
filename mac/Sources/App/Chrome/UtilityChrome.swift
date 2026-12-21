import AppKit

/// Converts Windows shortcut hints embedded in `UiStrings` (e.g. `Ctrl+Shift+T`, `Alt+Left`)
/// into their macOS equivalents (`⇧⌘T`, `⌘[`) without modifying `Sources/Shared/UiStrings.swift`.
enum MacShortcutText {
    private static let replacements: [(String, String)] = [
        // Multi-modifier combinations (longest / most specific first)
        ("Ctrl+Shift+F11", "⌃⇧F11"),
        ("Ctrl+Shift+F6", "⌃⇧F6"),
        ("Ctrl+Shift+PgUp", "⌃⇧PgUp"),
        ("Ctrl+Shift+PgDn", "⌃⇧PgDn"),
        ("Ctrl+Shift+Tab", "⌃⇧⇥"),
        ("Ctrl+Shift+T", "⇧⌘T"),
        ("Ctrl+Shift+N", "⇧⌘N"),
        ("Ctrl+Shift+E", "⇧⌘E"),
        ("Ctrl+Shift+C", "⌥⌘C"),
        ("Ctrl+Shift+.", "⌃⇧."),
        ("Ctrl+Alt+C", "⌃⌥C"),
        ("Ctrl+Alt+X", "⌃⌥X"),
        ("Ctrl+Alt+O", "⌃⌥O"),
        ("Alt+Shift+C", "⌥⇧C"),
        ("Alt+Shift+W", "⌥⇧W"),
        ("Shift+Delete", "⌥⌘⌫"),

        // Navigation & Alt combinations (including localized arrow symbols in ko/zh-Hans/ja)
        ("Alt+Left", "⌘["),
        ("Alt+Right", "⌘]"),
        ("Alt+Up", "⌘↑"),
        ("Alt+←", "⌘["),
        ("Alt+→", "⌘]"),
        ("Alt+↑", "⌘↑"),
        ("Alt+P", "⇧⌘P"),
        ("Alt+D", "⌘L"),
        ("Alt+1", "⌃1"),
        ("Alt+2", "⌃2"),
        ("Alt+3", "⌃3"),
        ("Alt+4", "⌃4"),

        // Single-modifier Ctrl combinations
        ("Ctrl+Tab", "⌃⇥"),
        ("Ctrl+1", "⌥⌘1"),
        ("Ctrl+2", "⌥⌘2"),
        ("Ctrl+3", "⌥⌘3"),
        ("Ctrl+4", "⌥⌘4"),
        ("Ctrl+T", "⌘T"),
        ("Ctrl+W", "⌘W"),
        ("Ctrl+F", "⌘F"),
        ("Ctrl+K", "⌘K"),
        ("Ctrl+L", "⌘L"),
        ("Ctrl+D", "⌘D"),
        ("Ctrl+N", "⌘N"),
        ("Ctrl+C", "⌘C"),
        ("Ctrl+X", "⌘X"),
        ("Ctrl+V", "⌘V"),
        ("Ctrl+Z", "⌘Z"),
        ("Ctrl+S", "⌘S")
    ]

    static func adapt(_ text: String) -> String {
        guard text.contains("Ctrl+") || text.contains("Alt+") || text.contains("Shift+") else {
            return text
        }
        var result = text
        for (windows, mac) in replacements where result.contains(windows) {
            result = result.replacingOccurrences(of: windows, with: mac)
        }
        return result
    }
}

/// Exact macOS CoreGraphics port of Windows `CloseHistoryButton.cs`:
/// circular 270° counter-clockwise (Undo) or clockwise (Redo) arrow with crisp arrowhead.
@MainActor
final class CloseHistoryButtonView: NSView {
    let isClockwise: Bool
    var isEnabled = false { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    var onPress: (() -> Void)?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(clockwise: Bool, accessibilityLabel: String? = nil) {
        self.isClockwise = clockwise
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        if let accessibilityLabel { setAccessibilityLabel(accessibilityLabel) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }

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
        guard isEnabled, let window else { return }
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

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        ChromeStyle.drawButtonWash(in: bounds, hovered: hovered, pressed: pressed, selected: false, enabled: isEnabled, radius: Metrics.smallRadius)
        let stroke = isEnabled ? Palette.text : Palette.muted
        let radius: CGFloat = 5.5
        let cx = bounds.midX
        let cy = bounds.midY + 0.75
        let dir: CGFloat = isClockwise ? 1 : -1

        // Flipped coordinates: 0° is right (+x), 90° is down (+y), 180° is left (-x), 270° is top (-y).
        // Undo (ccw, dir = -1): starts at 180° (left) -> sweeps counter-clockwise 270° around bottom/right to 270° (top).
        // Redo (cw, dir = +1): starts at 0° (right) -> sweeps clockwise 270° around bottom/left to 270° (top).
        let arc = NSBezierPath()
        arc.lineWidth = 1.3
        arc.lineCapStyle = .round
        arc.lineJoinStyle = .round
        if isClockwise {
            arc.appendArc(withCenter: NSPoint(x: cx, y: cy), radius: radius, startAngle: 0, endAngle: 270, clockwise: false)
        } else {
            arc.appendArc(withCenter: NSPoint(x: cx, y: cy), radius: radius, startAngle: 180, endAngle: 270, clockwise: true)
        }
        stroke.setStroke()
        arc.stroke()

        // Arrowhead at top of circle pointing in sweep direction.
        let head = NSBezierPath()
        head.lineWidth = 1.3
        head.lineCapStyle = .round
        head.lineJoinStyle = .round
        let tipX = cx
        let tipY = cy - radius
        head.move(to: NSPoint(x: tipX - dir * 2.75, y: tipY - 2.5))
        head.line(to: NSPoint(x: tipX, y: tipY))
        head.line(to: NSPoint(x: tipX - dir * 2.75, y: tipY + 2.5))
        head.stroke()
    }
}

/// Pane navigation button row matching Windows `ExplorerPane.cs`:
/// Back (with history menu), Forward (with history menu), Up (`↑`), Choose folder (local) / Refresh F5 (remote),
/// and Pane options (`⚙`). Keeps full backward compatibility with Wave 1 `PaneController` callers.
@MainActor
final class NavigationButtonsView: NSView {
    var canGoBack = false { didSet { back.isEnabled = canGoBack } }
    var canGoForward = false { didSet { forward.isEnabled = canGoForward } }
    var canGoUp = true { didSet { up.isEnabled = canGoUp } }
    /// Switches the 4th button between Choose folder (local) and Refresh F5 (remote).
    var isRemote = false { didSet { if isRemote != oldValue { refreshLocalization() } } }
    /// Controls whether Up, Choose/Refresh, and Pane options buttons are included inline.
    /// Defaults to `true` so all 5 Windows navigation buttons are present; Wave 3 may set `false`
    /// if placing Choose/Refresh and Pane options on the trailing side of the address bar.
    var showsExtendedButtons = true {
        didSet {
            if showsExtendedButtons != oldValue {
                updateVisibility()
                invalidateIntrinsicContentSize()
                needsLayout = true
            }
        }
    }
    var showsForwardButton = true {
        didSet {
            if showsForwardButton != oldValue {
                updateVisibility()
                invalidateIntrinsicContentSize()
                needsLayout = true
            }
        }
    }
    var showsChooseOrRefreshButton = true {
        didSet {
            if showsChooseOrRefreshButton != oldValue {
                updateVisibility()
                invalidateIntrinsicContentSize()
                needsLayout = true
            }
        }
    }

    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onUp: (() -> Void)?
    var onChooseFolder: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onPaneOptions: (() -> Void)?
    var backMenu: (() -> NSMenu?)?
    var forwardMenu: (() -> NSMenu?)?
    var paneOptionsMenu: (() -> NSMenu?)?

    private let back = NavActionButton(symbol: "chevron.left")
    private let forward = NavActionButton(symbol: "chevron.right")
    private let up = NavActionButton(symbol: "arrow.up")
    private let chooseOrRefresh = NavActionButton(symbol: "folder")
    private let paneOptions = NavActionButton(symbol: "gearshape")
    private var settingsObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for button in [back, forward, up, chooseOrRefresh, paneOptions] {
            addSubview(button)
        }
        back.isEnabled = false
        forward.isEnabled = false
        up.isEnabled = true

        back.onPress = { [weak self] in self?.onBack?() }
        forward.onPress = { [weak self] in self?.onForward?() }
        back.history = { [weak self] in self?.backMenu?() }
        forward.history = { [weak self] in self?.forwardMenu?() }

        up.onPress = { [weak self] in
            if let onUp = self?.onUp { onUp() }
            else { NSApp.sendAction(#selector(PaneCommands.goToEnclosingFolder(_:)), to: nil, from: self) }
        }
        chooseOrRefresh.onPress = { [weak self] in
            guard let self else { return }
            if self.isRemote {
                if let onRefresh = self.onRefresh { onRefresh() }
                else { NSApp.sendAction(#selector(FileCommands.refresh(_:)), to: nil, from: self) }
            } else {
                if let onChooseFolder = self.onChooseFolder { onChooseFolder() }
                else { NSApp.sendAction(#selector(PaneCommands.chooseFolder(_:)), to: nil, from: self) }
            }
        }
        paneOptions.onPress = { [weak self] in
            guard let self else { return }
            if let menu = self.paneOptionsMenu?() {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.paneOptions.bounds.maxY + 2), in: self.paneOptions)
            } else {
                self.onPaneOptions?()
            }
        }

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshLocalization()
                self?.needsDisplay = true
                for sub in self?.subviews ?? [] { sub.needsDisplay = true }
            }
        }
        refreshLocalization()
        updateVisibility()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    /// Responsive width helper matching Windows `ExplorerPane.FitNavigation`.
    func adaptToContainerWidth(_ width: CGFloat) {
        showsForwardButton = width >= 310
        showsChooseOrRefreshButton = width >= (isRemote ? 285 : 310)
    }

    private var visibleButtons: [NavActionButton] {
        var list: [NavActionButton] = [back]
        if showsForwardButton { list.append(forward) }
        if showsExtendedButtons {
            list.append(up)
            if showsChooseOrRefreshButton { list.append(chooseOrRefresh) }
            list.append(paneOptions)
        }
        return list
    }

    private func updateVisibility() {
        let visible = Set(visibleButtons.map(ObjectIdentifier.init))
        for button in [back, forward, up, chooseOrRefresh, paneOptions] {
            button.isHidden = !visible.contains(ObjectIdentifier(button))
        }
    }

    private func refreshLocalization() {
        back.toolTip = MacShortcutText.adapt(uiText("Back (Alt+Left); right-click for recent locations"))
        back.setAccessibilityLabel(uiText("Back"))

        forward.toolTip = MacShortcutText.adapt(uiText("Forward (Alt+Right); right-click for recent locations"))
        forward.setAccessibilityLabel(uiText("Forward"))

        up.toolTip = MacShortcutText.adapt(uiText("Up (Alt+Up)"))
        up.setAccessibilityLabel(uiText("Go up"))

        if isRemote {
            chooseOrRefresh.symbolName = "arrow.clockwise"
            chooseOrRefresh.toolTip = MacShortcutText.adapt(uiText("Refresh    F5"))
            chooseOrRefresh.setAccessibilityLabel(uiText("Refresh"))
        } else {
            chooseOrRefresh.symbolName = "folder"
            chooseOrRefresh.toolTip = MacShortcutText.adapt(uiText("Browse for a folder: open folder picker"))
            chooseOrRefresh.setAccessibilityLabel(tr("Choose folder", "폴더 선택", "选择文件夹", "フォルダーを選択"))
        }

        paneOptions.toolTip = MacShortcutText.adapt(uiText("Pane options: view mode, refresh, favorites"))
        paneOptions.setAccessibilityLabel(tr("Pane options", "영역 옵션", "窗格选项", "ペインオプション"))
    }

    override var intrinsicContentSize: NSSize {
        let count = CGFloat(visibleButtons.count)
        let buttonWidth: CGFloat = 26
        let spacing: CGFloat = 2
        let total = count * buttonWidth + max(0, count - 1) * spacing
        return NSSize(width: total, height: Metrics.addressBarHeight)
    }

    override func layout() {
        super.layout()
        let buttons = visibleButtons
        guard !buttons.isEmpty else { return }
        let spacing: CGFloat = 2
        let width = max(18, (bounds.width - spacing * CGFloat(buttons.count - 1)) / CGFloat(buttons.count))
        var x: CGFloat = 0
        for button in buttons {
            button.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + spacing
        }
    }
}

@MainActor
private final class NavActionButton: NSView {
    var symbolName: String { didSet { if symbolName != oldValue { needsDisplay = true } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    var onPress: (() -> Void)?
    var history: (() -> NSMenu?)?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(symbol: String) {
        self.symbolName = symbol
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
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

    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled, let menu = history?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        pressed = true
        if history != nil {
            let heldUntil = Date(timeIntervalSinceNow: 0.45)
            while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: heldUntil, inMode: .eventTracking, dequeue: true) {
                let pt = convert(next.locationInWindow, from: nil)
                hovered = bounds.contains(pt)
                if next.type == .leftMouseUp {
                    pressed = false
                    if bounds.contains(pt) { onPress?() }
                    return
                }
            }
            pressed = false
            if let menu = history?() {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 2), in: self)
            }
            return
        }
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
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

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        ChromeStyle.drawButtonWash(in: bounds, hovered: hovered, pressed: pressed, selected: false, enabled: isEnabled, radius: Metrics.smallRadius)
        let color = isEnabled ? Palette.text : Palette.muted.withAlphaComponent(0.45)
        ChromeStyle.drawSymbol(symbolName, in: bounds, pointSize: 12, weight: .medium, color: color)
    }
}

/// Structured status bar model supporting Windows-parity local & server segments + search scope.
struct StatusBarSegmentState: Equatable {
    var folderName: String = ""
    var fullText: String = ""
    var compactText: String? = nil
    var secondaryText: String = ""

    /// Builds a Windows-parity local status bar summary (`FolderName  |  Pane N  |  M items  |  File total: X  |  K selected · Y`).
    static func local(paneNumber: Int, tabCount: Int, folderName: String, itemCount: Int?,
                      folderBytes: Int64? = nil, selectionCount: Int = 0, selectionBytes: Int64? = nil,
                      statusOverride: String? = nil, availableCapacityText: String = "") -> StatusBarSegmentState {
        let paneStatus = statusOverride ?? (tabCount == 1
            ? uiText("Pane {0}  |  1 tab", "\(paneNumber)")
            : uiText("Pane {0}  |  {1} tabs", "\(paneNumber)", "\(tabCount)"))
        let prefix = folderName.isEmpty ? "" : folderName + "  |  "
        let countText = itemCount.map { uiText("{0} items", "\($0)") } ?? uiText("Counting items...")
        let summary = prefix + paneStatus + "  |  " + countText
        let total = folderBytes.map { "  |  " + uiText("File total: {0}", Format.bytes($0)) } ?? ""
        let selection: String
        if selectionCount > 0 {
            if let selectionBytes, selectionBytes > 0 {
                selection = "  |  " + uiText("{0} selected · {1}", "\(selectionCount)", Format.bytes(selectionBytes))
            } else {
                selection = "  |  " + uiText("{0} selected", "\(selectionCount)")
            }
        } else {
            selection = ""
        }
        let full = summary + total + selection
        let compact = total.isEmpty ? nil : (summary + selection)
        return StatusBarSegmentState(folderName: folderName, fullText: full, compactText: compact, secondaryText: availableCapacityText)
    }

    /// Builds a Windows-parity SFTP remote status bar summary with search scope & index state.
    static func remote(paneNumber: Int, isConnected: Bool, displayPath: String, itemCount: Int,
                       selectionCount: Int = 0, statusMessage: String = "",
                       searchScopeStatus: String = "") -> StatusBarSegmentState {
        let paneLabel = uiText("Pane {0}", "\(paneNumber)")
        guard isConnected else {
            let text = paneLabel + "  |  " + (statusMessage.isEmpty ? displayPath : statusMessage)
            return StatusBarSegmentState(folderName: "", fullText: text, compactText: nil, secondaryText: "")
        }
        let count = uiText("{0} items", "\(itemCount)")
        let selected = selectionCount > 0 ? "  |  " + uiText("{0} selected", "\(selectionCount)") : ""
        let connection = statusMessage.isEmpty ? uiText("Connected") : statusMessage
        let scope = searchScopeStatus.isEmpty ? "" : "  |  " + searchScopeStatus
        let full = paneLabel + " · " + connection + "  |  " + count + selected + scope
        let compact = paneLabel + " · " + connection + (selected.isEmpty ? "  |  " + count : selected) + scope
        return StatusBarSegmentState(folderName: paneLabel, fullText: full, compactText: compact, secondaryText: "")
    }

    /// Formats the SFTP search scope status segment matching Windows `ExplorerPane.IndexStatus`.
    static func formatSearchScope(alias: String, currentPath: String, inTrash: Bool,
                                  searchRoots: [String], isPathInScope: Bool,
                                  catalog: SftpCatalogStatus) -> String {
        let scope = searchRoots.joined(separator: ", ")
        let notice = formatIndexNotice(catalog: catalog)
        if !isPathInScope || inTrash {
            let base = uiText("Outside search scope: {0}", scope)
            return notice == nil ? base : "\(base) · \(notice!)"
        }
        if let notice {
            return "\(notice) · \(scope)"
        }
        return uiText("Search: {0} · {1:N0} indexed", scope, "\(catalog.count)")
    }

    static func formatIndexNotice(catalog: SftpCatalogStatus) -> String? {
        if catalog.isBuilding {
            return catalog.scanned == 0
                ? uiText("Building search index...")
                : uiText("Indexing · {0:N0} items", "\(catalog.scanned)")
        }
        if let failure = catalog.failure, !failure.isEmpty {
            return uiText("Search failed: {0}", failure)
        }
        if catalog.unreadableCount > 0 || catalog.limitReached {
            var note = uiText("Partial index · {0:N0} items", "\(catalog.count)")
            if catalog.unreadableCount > 0 {
                note += " · " + uiText("{0:N0} unreadable", "\(catalog.unreadableCount)")
            }
            if catalog.limitReached {
                note += " · " + MacShortcutText.adapt(uiText("Limit reached. Narrow search folders (Ctrl+K)."))
            }
            return note
        }
        return nil
    }
}

/// Themed pane status bar matching Windows `PaneStatusLabel`:
/// highlights the leading folder/pane name in a midpoint text/muted color, automatically switches
/// to `compactText` when narrow, and preserves full backward compatibility with `update(primary:secondary:)`.
@MainActor
final class StatusBarView: NSView {
    var paneNumber = 1 { didSet { setAccessibilityIdentifier(AccessibilityID.status(paneNumber)) } }

    private var folderName = ""
    private var primaryText = ""
    private var compactText: String?
    private var secondaryText = ""
    private var settingsObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityIdentifier(AccessibilityID.status(paneNumber))
        setAccessibilityRole(.staticText)
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Metrics.statusBarHeight) }

    /// Backward-compatible API used by Wave 1 `PaneController`.
    func update(primary: String, secondary: String) {
        folderName = ""
        primaryText = primary
        compactText = nil
        secondaryText = secondary
        refreshAccessibilityAndTooltip()
        needsDisplay = true
    }

    /// Windows-parity structured update supporting highlighted folder/pane prefix, compact fallback,
    /// server connection status, and SFTP search scope status.
    func update(_ state: StatusBarSegmentState) {
        folderName = state.folderName
        primaryText = state.fullText
        compactText = state.compactText
        secondaryText = state.secondaryText
        refreshAccessibilityAndTooltip()
        needsDisplay = true
    }

    private func refreshAccessibilityAndTooltip() {
        let combined = secondaryText.isEmpty ? primaryText : "\(primaryText)  |  \(secondaryText)"
        toolTip = combined
        setAccessibilityLabel(combined)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.surface.setFill()
        bounds.intersection(dirtyRect).fill()

        // Top hairline separator matching Windows card status strip.
        Palette.border.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).intersection(dirtyRect).fill()

        let font = Typography.status
        let mutedColor = Palette.muted
        let folderColor = ChromeStyle.blend(Palette.text, Palette.muted, fraction: 0.5)
        let padX: CGFloat = 9
        let availableTotal = max(0, bounds.width - padX * 2)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail

        var secondaryWidth: CGFloat = 0
        if !secondaryText.isEmpty {
            let measured = (secondaryText as NSString).size(withAttributes: [.font: font]).width
            secondaryWidth = min(ceil(measured) + 4, availableTotal * 0.42)
            let secAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: mutedColor,
                .paragraphStyle: {
                    let p = NSMutableParagraphStyle()
                    p.alignment = .right
                    p.lineBreakMode = .byTruncatingTail
                    return p
                }()
            ]
            let secHeight = ceil(font.ascender - font.descender + 2)
            let secRect = NSRect(
                x: bounds.width - padX - secondaryWidth,
                y: (bounds.height - secHeight) / 2,
                width: secondaryWidth,
                height: secHeight
            )
            (secondaryText as NSString).draw(in: secRect, withAttributes: secAttrs)
        }

        let primaryAvailable = max(0, availableTotal - (secondaryWidth > 0 ? secondaryWidth + 10 : 0))
        guard primaryAvailable > 4, !primaryText.isEmpty else { return }

        let fullWidth = (primaryText as NSString).size(withAttributes: [.font: font]).width
        let caption: String
        if let compactText, fullWidth > primaryAvailable {
            caption = compactText
        } else {
            caption = primaryText
        }

        let textHeight = ceil(font.ascender - font.descender + 2)
        let y = (bounds.height - textHeight) / 2

        if !folderName.isEmpty && caption.hasPrefix(folderName) {
            let folderMeasured = (folderName as NSString).size(withAttributes: [.font: font]).width
            let folderWidth = min(primaryAvailable * 0.5, ceil(folderMeasured) + 1)
            let folderRect = NSRect(x: padX, y: y, width: folderWidth, height: textHeight)
            (folderName as NSString).draw(in: folderRect, withAttributes: [
                .font: font,
                .foregroundColor: folderColor,
                .paragraphStyle: paragraph
            ])
            let remainder = String(caption.dropFirst(folderName.count))
            let restRect = NSRect(x: padX + folderWidth, y: y, width: max(0, primaryAvailable - folderWidth), height: textHeight)
            (remainder as NSString).draw(in: restRect, withAttributes: [
                .font: font,
                .foregroundColor: mutedColor,
                .paragraphStyle: paragraph
            ])
        } else {
            let rect = NSRect(x: padX, y: y, width: primaryAvailable, height: textHeight)
            (caption as NSString).draw(in: rect, withAttributes: [
                .font: font,
                .foregroundColor: mutedColor,
                .paragraphStyle: paragraph
            ])
        }
    }
}
