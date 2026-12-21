import AppKit

@MainActor
protocol PaneLayoutViewDelegate: AnyObject {
    func paneLayoutView(_ view: PaneLayoutView, viewFor pane: UUID) -> NSView
    /// `animated`: the divider was released past a limit (or double-clicked) and should spring into place.
    func paneLayoutView(_ view: PaneLayoutView, didChangeRatio ratio: Double, at path: [Int], animated: Bool)
    /// Whether a tab may be dropped on `pane` in `zone` (edges need room for another pane).
    func paneLayoutView(_ view: PaneLayoutView, canAccept payload: TabDragPayload, on pane: UUID, zone: DockZone) -> Bool
    func paneLayoutView(_ view: PaneLayoutView, accept payload: TabDragPayload, on pane: UUID, zone: DockZone) -> Bool
    func paneLayoutView(_ view: PaneLayoutView, canAcceptGroup payload: TabGroupDragPayload, on pane: UUID, zone: DockZone) -> Bool
    func paneLayoutView(_ view: PaneLayoutView, acceptGroup payload: TabGroupDragPayload, on pane: UUID, zone: DockZone) -> Bool
}

extension PaneLayoutViewDelegate {
    func paneLayoutView(_ view: PaneLayoutView, canAcceptGroup payload: TabGroupDragPayload, on pane: UUID, zone: DockZone) -> Bool { false }
    func paneLayoutView(_ view: PaneLayoutView, acceptGroup payload: TabGroupDragPayload, on pane: UUID, zone: DockZone) -> Bool { false }
}

/// Lays out up to four rounded pane cards from a `PaneLayoutTree` over a themed `Palette.canvas`
/// surface, with 6pt split gaps, 2pt active pane border, double-click divider equalize, and
/// tab/tab-group dock overlays matching Windows `TabDockOverlay.cs`.
@MainActor
final class PaneLayoutView: NSView {
    weak var delegate: PaneLayoutViewDelegate?
    private(set) var tree: PaneLayoutTree?
    private(set) var activePaneID: UUID?
    /// Rounded card containers, one per visible pane; the pane's own view sits inside at full size.
    private var containers: [UUID: PaneContainer] = [:]
    private var dividers: [DividerView] = []
    private let overlay = DockOverlayView(frame: .zero)
    private var overlayPane: UUID?
    private var dragRatioOverride: (path: [Int], ratio: Double)?
    private var settingsObserver: NSObjectProtocol?

    static let minimumPaneSize = NSSize(width: 220, height: 140)
    static let cardGap: CGFloat = 6
    static let cardInset: CGFloat = 6

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.folderSplitterTab, .folderSplitterTabGroup])
        overlay.isHidden = true
        addSubview(overlay)
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTheme() }
        }
        refreshTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.canvas.setFill()
        bounds.intersection(dirtyRect).fill()
    }

    func setActivePane(_ id: UUID?) {
        activePaneID = id
        let multiPane = (tree?.panes.count ?? 1) > 1
        for (paneID, container) in containers {
            container.isActiveCard = multiPane && paneID == id
        }
    }

    func refreshTheme() {
        let multiPane = (tree?.panes.count ?? 1) > 1
        for (paneID, container) in containers {
            container.isActiveCard = multiPane && paneID == activePaneID
            container.applyTheme()
        }
        for divider in dividers { divider.needsDisplay = true }
        needsDisplay = true
    }

    // MARK: Applying a tree

    func apply(_ newTree: PaneLayoutTree, animated: Bool) {
        let oldTree = tree
        let contentBounds = cardArea(in: bounds)
        let oldFrames = oldTree.map { frames(for: $0, in: contentBounds) } ?? [:]
        tree = newTree
        let newFrames = frames(for: newTree, in: contentBounds)
        let newPanes = Set(newTree.panes)
        let animate = animated && window != nil && !bounds.isEmpty
        let multiPane = newTree.panes.count > 1

        // Panes leaving: collapse toward their far edge and fade, then remove.
        for (id, container) in containers where !newPanes.contains(id) {
            containers[id] = nil
            guard animate, let old = oldTree, let frame = oldFrames[id] else {
                container.removeFromSuperview()
                continue
            }
            let collapsed = Self.collapsed(frame, edge: Self.farEdge(of: id, in: old))
            Motion.animate({
                container.animator().frame = collapsed
                container.animator().alphaValue = 0
            }, completion: { container.removeFromSuperview() })
        }

        // Panes entering start collapsed at their far edge.
        for id in newTree.panes where containers[id] == nil {
            let container = PaneContainer(frame: .zero)
            if let delegate {
                let content = delegate.paneLayoutView(self, viewFor: id)
                content.removeFromSuperview()
                content.translatesAutoresizingMaskIntoConstraints = true
                content.autoresizingMask = []
                container.setContentView(content)
            }
            containers[id] = container
            addSubview(container, positioned: .below, relativeTo: dividers.first)
            if animate, let frame = newFrames[id] {
                container.frame = Self.collapsed(frame, edge: Self.farEdge(of: id, in: newTree))
                container.alphaValue = 0
            } else {
                container.frame = newFrames[id] ?? .zero
            }
        }

        for (id, container) in containers {
            container.isActiveCard = multiPane && id == activePaneID
            container.applyTheme()
        }

        rebuildDividers()
        layoutContents(newFrames)
        if animate {
            Motion.animate({
                for (id, frame) in newFrames {
                    containers[id]?.animator().frame = frame
                    containers[id]?.animator().alphaValue = 1
                }
            })
        } else {
            for (id, frame) in newFrames {
                containers[id]?.frame = frame
                containers[id]?.alphaValue = 1
            }
        }
        layoutDividers(for: newTree)
    }

    /// Re-parents the pane's view (after a pane controller rebuilt it).
    func reloadContent(for pane: UUID) {
        guard let container = containers[pane], let delegate else { return }
        let content = delegate.paneLayoutView(self, viewFor: pane)
        content.translatesAutoresizingMaskIntoConstraints = true
        container.setContentView(content)
    }

    func frame(of pane: UUID) -> NSRect? { containers[pane]?.frame }

    private func cardArea(in rect: NSRect) -> NSRect {
        let inset = Self.cardInset
        guard rect.width > inset * 2 + 40, rect.height > inset * 2 + 40 else { return rect }
        return rect.insetBy(dx: inset, dy: inset)
    }

    override func layout() {
        super.layout()
        guard let tree else { return }
        let target = frames(for: tree, in: cardArea(in: bounds))
        for (id, frame) in target { containers[id]?.frame = frame }
        layoutContents(target)
        layoutDividers(for: tree)
        if let overlayPane, let frame = target[overlayPane] { overlay.frame = frame }
    }

    private func layoutContents(_ frames: [UUID: NSRect]) {
        for (id, _) in frames {
            containers[id]?.layoutContent()
        }
    }

    // MARK: Geometry

    private func frames(for tree: PaneLayoutTree, in rect: NSRect) -> [UUID: NSRect] {
        var result: [UUID: NSRect] = [:]
        walk(tree, rect: rect, path: []) { node, rect, _ in
            if case .pane(let id) = node { result[id] = rect.integral }
        }
        return result
    }

    /// Visits every node with its rectangle and child path.
    private func walk(_ node: PaneLayoutTree, rect: NSRect, path: [Int],
                      _ visit: (PaneLayoutTree, NSRect, [Int]) -> Void) {
        visit(node, rect, path)
        guard case .split(let vertical, let storedRatio, let first, let second) = node else { return }
        let ratio = dragRatioOverride.flatMap { $0.path == path ? $0.ratio : nil } ?? storedRatio
        let (a, b) = Self.divide(rect, vertical: vertical, ratio: ratio)
        walk(first, rect: a, path: path + [0], visit)
        walk(second, rect: b, path: path + [1], visit)
    }

    private static func divide(_ rect: NSRect, vertical: Bool, ratio: Double) -> (NSRect, NSRect) {
        let gap = Self.cardGap
        if vertical {
            let firstWidth = ((rect.width - gap) * ratio).rounded()
            return (NSRect(x: rect.minX, y: rect.minY, width: firstWidth, height: rect.height),
                    NSRect(x: rect.minX + firstWidth + gap, y: rect.minY, width: rect.width - firstWidth - gap, height: rect.height))
        }
        let firstHeight = ((rect.height - gap) * ratio).rounded()
        return (NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: firstHeight),
                NSRect(x: rect.minX, y: rect.minY + firstHeight + gap, width: rect.width, height: rect.height - firstHeight - gap))
    }

    /// The edge of the pane farthest from its sibling: where it grows from and shrinks back to.
    private static func farEdge(of pane: UUID, in tree: PaneLayoutTree) -> SplitEdge {
        func search(_ node: PaneLayoutTree) -> SplitEdge? {
            guard case .split(let vertical, _, let first, let second) = node else { return nil }
            if first.panes.contains(pane) {
                if case .pane = first { return vertical ? .left : .top }
                return search(first)
            }
            if second.panes.contains(pane) {
                if case .pane = second { return vertical ? .right : .bottom }
                return search(second)
            }
            return nil
        }
        return search(tree) ?? .right
    }

    private static func collapsed(_ frame: NSRect, edge: SplitEdge) -> NSRect {
        switch edge {
        case .left: return NSRect(x: frame.minX, y: frame.minY, width: 0, height: frame.height)
        case .right: return NSRect(x: frame.maxX, y: frame.minY, width: 0, height: frame.height)
        case .top: return NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 0)
        case .bottom: return NSRect(x: frame.minX, y: frame.maxY, width: frame.width, height: 0)
        }
    }

    // MARK: Dividers

    private func rebuildDividers() {
        dividers.forEach { $0.removeFromSuperview() }
        dividers = []
        guard let tree else { return }
        walk(tree, rect: cardArea(in: bounds), path: []) { node, _, path in
            guard case .split(let vertical, _, _, _) = node else { return }
            let divider = DividerView(path: path, vertical: vertical)
            divider.owner = self
            dividers.append(divider)
            addSubview(divider)
        }
    }

    private func layoutDividers(for tree: PaneLayoutTree) {
        var rects: [[Int]: NSRect] = [:]
        walk(tree, rect: cardArea(in: bounds), path: []) { node, rect, path in
            guard case .split(let vertical, let storedRatio, _, _) = node else { return }
            let ratio = dragRatioOverride.flatMap { $0.path == path ? $0.ratio : nil } ?? storedRatio
            let (a, _) = Self.divide(rect, vertical: vertical, ratio: ratio)
            rects[path] = vertical
                ? NSRect(x: a.maxX, y: rect.minY, width: Self.cardGap, height: rect.height)
                : NSRect(x: rect.minX, y: a.maxY, width: rect.width, height: Self.cardGap)
        }
        for divider in dividers {
            guard let line = rects[divider.path] else { continue }
            divider.frame = divider.vertical ? line.insetBy(dx: -1, dy: 0) : line.insetBy(dx: 0, dy: -1)
        }
    }

    /// Rectangle a split occupies and its stored ratio.
    fileprivate func splitInfo(at path: [Int]) -> (rect: NSRect, vertical: Bool, ratio: Double)? {
        guard let tree else { return nil }
        var found: (NSRect, Bool, Double)?
        walk(tree, rect: cardArea(in: bounds), path: []) { node, rect, nodePath in
            if nodePath == path, case .split(let vertical, let ratio, _, _) = node { found = (rect, vertical, ratio) }
        }
        return found
    }

    fileprivate func dividerDragged(path: [Int], ratio: Double) {
        dragRatioOverride = (path, ratio)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    fileprivate func dividerReleased(path: [Int], ratio: Double, settle: Double) {
        dragRatioOverride = nil
        delegate?.paneLayoutView(self, didChangeRatio: settle, at: path, animated: abs(settle - ratio) > 0.0005)
    }

    /// Allowed ratio range so neither side gets smaller than the minimum pane size.
    fileprivate func ratioLimits(rect: NSRect, vertical: Bool) -> ClosedRange<Double> {
        let length = vertical ? rect.width : rect.height
        let minimum = vertical ? Self.minimumPaneSize.width : Self.minimumPaneSize.height
        guard length > 0 else { return 0.15...0.85 }
        let low = max(0.15, Double(minimum / length))
        let high = min(0.85, 1 - Double(minimum / length))
        return low <= high ? low...high : 0.5...0.5
    }

    // MARK: Tab & Tab Group drops (dock overlay)

    private enum DockDropItem {
        case tab(TabDragPayload)
        case group(TabGroupDragPayload)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { hideOverlay() }
    override func draggingEnded(_ sender: NSDraggingInfo) { hideOverlay() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { hideOverlay() }
        guard let (item, pane, zone) = dropTarget(sender) else { return false }
        switch item {
        case .tab(let payload):
            return delegate?.paneLayoutView(self, accept: payload, on: pane, zone: zone) ?? false
        case .group(let payload):
            return delegate?.paneLayoutView(self, acceptGroup: payload, on: pane, zone: zone) ?? false
        }
    }

    private func updateDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let (_, pane, zone) = dropTarget(sender), let frame = containers[pane]?.frame else {
            hideOverlay()
            return []
        }
        addSubview(overlay, positioned: .above, relativeTo: nil)
        overlayPane = pane
        overlay.frame = frame
        overlay.isHidden = false
        overlay.show(zone, animated: true)
        return .move
    }

    private func hideOverlay() {
        guard overlayPane != nil else { return }
        overlay.hide(animated: true)
        overlayPane = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.overlayPane == nil else { return }
            self.overlay.isHidden = true
        }
    }

    private func dropTarget(_ sender: NSDraggingInfo) -> (DockDropItem, UUID, DockZone)? {
        let pb = sender.draggingPasteboard
        let item: DockDropItem
        if let data = pb.data(forType: .folderSplitterTabGroup),
           let payload = try? JSONDecoder().decode(TabGroupDragPayload.self, from: data) {
            item = .group(payload)
        } else if let data = pb.data(forType: .folderSplitterTab),
                  let payload = try? JSONDecoder().decode(TabDragPayload.self, from: data) {
            item = .tab(payload)
        } else {
            return nil
        }
        let point = convert(sender.draggingLocation, from: nil)
        guard let (pane, frame) = containers.first(where: { $0.value.frame.contains(point) }).map({ ($0.key, $0.value.frame) })
        else { return nil }
        overlay.frame = frame
        var zone = overlay.zone(at: overlay.convert(point, from: self))
        func allowed(_ z: DockZone) -> Bool {
            switch item {
            case .tab(let payload):
                return delegate?.paneLayoutView(self, canAccept: payload, on: pane, zone: z) == true
            case .group(let payload):
                return delegate?.paneLayoutView(self, canAcceptGroup: payload, on: pane, zone: z) == true
            }
        }
        if !allowed(zone) {
            zone = .center
            guard allowed(zone) else { return nil }
        }
        return (item, pane, zone)
    }
}

/// Rounded card container for one pane (`CornerRadius = 8`, 2px active highlight border on
/// multi-pane layouts, subtle shadow on `Palette.canvas`).
@MainActor
private final class PaneContainer: NSView {
    private let clipView = NSView()
    var isActiveCard = false { didSet { if isActiveCard != oldValue { applyTheme() } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Metrics.mediumRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        layer?.shadowOpacity = 0.08
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -1)

        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = Metrics.mediumRadius
        clipView.layer?.cornerCurve = .continuous
        clipView.layer?.masksToBounds = true
        addSubview(clipView)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var isFlipped: Bool { true }

    func setContentView(_ view: NSView) {
        clipView.subviews.forEach { $0.removeFromSuperview() }
        clipView.addSubview(view)
        layoutContent()
    }

    func layoutContent() {
        let inset: CGFloat = isActiveCard ? 2 : 1
        let inner = bounds.insetBy(dx: inset, dy: inset)
        clipView.frame = inner.width > 0 && inner.height > 0 ? inner : bounds
        clipView.layer?.cornerRadius = max(0, Metrics.mediumRadius - inset)
        clipView.subviews.first?.frame = clipView.bounds
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    func applyTheme() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let activeColor = Palette.paneHighlight(SettingsStore.shared.settings.paneHighlight)
            layer?.backgroundColor = Palette.surface.cgColor
            layer?.borderColor = (isActiveCard ? activeColor : Palette.border).cgColor
            layer?.borderWidth = isActiveCard ? 2 : 1
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = Palette.current.isDark ? 0.24 : 0.08
        }
        layoutContent()
    }
}

/// A 6-pt themed split divider between pane cards. Drag tracks 1:1 from the grab offset, resists
/// past the minimum pane size, and springs back on release. Double-click evens the split.
@MainActor
private final class DividerView: NSView {
    let path: [Int]
    let vertical: Bool
    weak var owner: PaneLayoutView?
    private var grabOffset: CGFloat = 0
    private var liveRatio: Double = 0.5
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init(path: [Int], vertical: Bool) {
        self.path = path
        self.vertical = vertical
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(tr("Pane divider", "영역 구분선", "窗格分隔线", "ペイン区切り線"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard pressed || hovered else { return }
        let thickness: CGFloat = pressed ? 3 : 2
        let pill = vertical
            ? NSRect(x: bounds.midX - thickness / 2, y: bounds.minY + 12, width: thickness, height: max(0, bounds.height - 24))
            : NSRect(x: bounds.minX + 12, y: bounds.midY - thickness / 2, width: max(0, bounds.width - 24), height: thickness)
        (pressed ? Palette.accent : Palette.muted.withAlphaComponent(0.5)).setFill()
        NSBezierPath(roundedRect: pill, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }

    /// Dividers drag even in a background window, like other split views.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        guard let owner, let info = owner.splitInfo(at: path) else { return }
        if event.clickCount == 2 {
            owner.dividerReleased(path: path, ratio: info.ratio, settle: equalRatio())
            return
        }
        pressed = true
        let point = owner.convert(event.locationInWindow, from: nil)
        let center = vertical ? frame.midX : frame.midY
        grabOffset = (vertical ? point.x : point.y) - center
        liveRatio = info.ratio
    }

    override func mouseDragged(with event: NSEvent) {
        guard let owner, let info = owner.splitInfo(at: path) else { return }
        let point = owner.convert(event.locationInWindow, from: nil)
        let length = (vertical ? info.rect.width : info.rect.height) - PaneLayoutView.cardGap
        guard length > 0 else { return }
        let position = (vertical ? point.x - info.rect.minX : point.y - info.rect.minY) - grabOffset
        let raw = Double(position / length)
        let limits = owner.ratioLimits(rect: info.rect, vertical: vertical)
        let ratio: Double
        if raw < limits.lowerBound {
            let over = CGFloat(limits.lowerBound - raw) * length
            ratio = limits.lowerBound - Double(Motion.rubberband(over, dimension: length) / length)
        } else if raw > limits.upperBound {
            let over = CGFloat(raw - limits.upperBound) * length
            ratio = limits.upperBound + Double(Motion.rubberband(over, dimension: length) / length)
        } else {
            ratio = raw
        }
        liveRatio = ratio
        owner.dividerDragged(path: path, ratio: ratio)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        guard let owner, let info = owner.splitInfo(at: path) else { return }
        let limits = owner.ratioLimits(rect: info.rect, vertical: vertical)
        let settled = min(max(liveRatio, limits.lowerBound), limits.upperBound)
        owner.dividerReleased(path: path, ratio: liveRatio, settle: settled)
    }

    /// Even split by leaf count, so three columns become thirds.
    private func equalRatio() -> Double {
        guard let owner, let tree = owner.tree else { return 0.5 }
        var node = tree
        for step in path {
            guard case .split(_, _, let first, let second) = node else { return 0.5 }
            node = step == 0 ? first : second
        }
        guard case .split(let vertical, _, let first, let second) = node else { return 0.5 }
        func leaves(_ n: PaneLayoutTree) -> Int {
            guard case .split(let v, _, let a, let b) = n else { return 1 }
            return v == vertical ? leaves(a) + leaves(b) : max(leaves(a), leaves(b))
        }
        let a = Double(leaves(first)), b = Double(leaves(second))
        return a / (a + b)
    }
}
