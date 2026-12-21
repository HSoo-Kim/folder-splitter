import AppKit

enum DockZone: Equatable { case center, edge(SplitEdge) }

/// Full-pane drop preview overlay matching Windows `TabDockOverlay.cs`, themed with
/// `Palette.accent` / `Palette.selected` / `Palette.errorText` and 4-language localized labels.
@MainActor
final class DockOverlayView: NSView {
    private let highlight = NSView()
    private let label = NSTextField(labelWithString: "")
    private var currentZone: DockZone = .center
    private var isAllowed = true
    private var customLabel: String?
    private var groupColor: TabGroupColor?
    private var visibilityGeneration = UUID()
    private var settingsObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true

        highlight.wantsLayer = true
        highlight.layer?.cornerRadius = Metrics.largeRadius
        highlight.layer?.cornerCurve = .continuous
        addSubview(highlight)

        label.font = Typography.title(15)
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        highlight.addSubview(label)

        setAccessibilityIdentifier(AccessibilityID.dockOverlay)
        setAccessibilityRole(.group)

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isHidden else { return }
                self.applyThemeColors()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func zone(at point: NSPoint) -> DockZone {
        guard bounds.width > 0, bounds.height > 0 else { return .center }
        let x = (point.x - bounds.minX) / bounds.width
        let y = (point.y - bounds.minY) / bounds.height
        let distances: [(CGFloat, SplitEdge)] = [
            (x, .left),
            (1 - x, .right),
            (isFlipped ? y : 1 - y, .top),
            (isFlipped ? 1 - y : y, .bottom)
        ]
        if let nearest = distances.min(by: { $0.0 < $1.0 }), nearest.0 < 0.28 {
            return .edge(nearest.1)
        }
        return .center
    }

    /// Backward-compatible entrypoint used by `PaneLayoutView`.
    func show(_ zone: DockZone, animated: Bool) {
        show(zone, allowed: true, customLabel: nil, groupColor: nil, animated: animated)
    }

    /// Rich Windows-parity presentation with optional allowed flag, custom label, or tab-group tint.
    func show(_ zone: DockZone, allowed: Bool, customLabel: String? = nil, groupColor: TabGroupColor? = nil, animated: Bool) {
        let wasHidden = isHidden
        visibilityGeneration = UUID()
        currentZone = zone
        isAllowed = allowed
        self.customLabel = customLabel
        self.groupColor = groupColor
        isHidden = false

        let caption = customLabel ?? defaultLabel(for: zone)
        label.stringValue = caption
        setAccessibilityLabel(caption)
        applyThemeColors()

        let target = zoneRect(zone)
        if animated && !Motion.reduceMotion && !wasHidden {
            Motion.animate(response: Motion.quickResponse) { self.highlight.animator().frame = target }
        } else {
            highlight.frame = target
        }
        layoutLabel()

        if animated, let layer {
            if wasHidden { alphaValue = 0 }
            Motion.animate(response: Motion.quickResponse) { self.animator().alphaValue = 1 }
            if wasHidden && !Motion.reduceMotion {
                layer.setValue(0.98, forKeyPath: "transform.scale")
                Motion.spring(layer, keyPath: "transform.scale", to: 1, response: Motion.quickResponse)
            }
        } else {
            alphaValue = 1
        }
    }

    func hide(animated: Bool) {
        guard !isHidden else { return }
        let generation = UUID()
        visibilityGeneration = generation
        if animated {
            Motion.animate(response: Motion.quickResponse, {
                self.animator().alphaValue = 0
            }, completion: { [weak self] in
                guard let self, self.visibilityGeneration == generation else { return }
                self.isHidden = true
            })
            if let layer, !Motion.reduceMotion {
                Motion.spring(layer, keyPath: "transform.scale", to: 0.98)
            }
        } else {
            isHidden = true
            alphaValue = 0
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if !isHidden { applyThemeColors() }
    }

    override func layout() {
        super.layout()
        highlight.frame = zoneRect(currentZone)
        layoutLabel()
    }

    private func defaultLabel(for zone: DockZone) -> String {
        switch zone {
        case .center:
            return tr("Move to pane", "영역으로 이동", "移至窗格", "ペインへ移動")
        case .edge(.left):
            return uiText("Split left")
        case .edge(.right):
            return uiText("Split right")
        case .edge(.top):
            return uiText("Split top")
        case .edge(.bottom):
            return uiText("Split bottom")
        }
    }

    private func applyThemeColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accentColor: NSColor
            let fillColor: NSColor
            let textColor: NSColor
            if !isAllowed {
                accentColor = Palette.errorText
                fillColor = Palette.errorText.withAlphaComponent(Motion.reduceTransparency ? 0.92 : 0.16)
                textColor = Palette.errorText
            } else if let groupColor {
                let swatch = Palette.tabGroupColors(groupColor)
                accentColor = swatch.fill
                fillColor = swatch.pill.withAlphaComponent(Motion.reduceTransparency ? 0.94 : 0.84)
                textColor = swatch.text
            } else {
                accentColor = Palette.accent
                fillColor = Palette.selected.withAlphaComponent(Motion.reduceTransparency ? 0.95 : 0.84)
                textColor = Palette.accent
            }
            highlight.layer?.borderWidth = Motion.increaseContrast ? 3 : 2.5
            highlight.layer?.borderColor = accentColor.cgColor
            highlight.layer?.backgroundColor = fillColor.cgColor
            label.textColor = textColor
        }
    }

    private func layoutLabel() {
        let pad: CGFloat = 12
        let width = max(0, highlight.bounds.width - pad * 2)
        let measured = label.sizeThatFits(NSSize(width: width, height: 60))
        let height = min(highlight.bounds.height - 16, max(22, ceil(measured.height)))
        label.frame = NSRect(x: pad, y: (highlight.bounds.height - height) / 2, width: width, height: height)
    }

    private func zoneRect(_ zone: DockZone) -> NSRect {
        var rect = bounds.insetBy(dx: 8, dy: 8)
        switch zone {
        case .center:
            rect = rect.insetBy(dx: rect.width * 0.16, dy: rect.height * 0.16)
        case .edge(.left):
            rect.size.width *= 0.5
        case .edge(.right):
            rect.origin.x += rect.width * 0.5
            rect.size.width *= 0.5
        case .edge(.top):
            rect.origin.y += isFlipped ? 0 : rect.height * 0.5
            rect.size.height *= 0.5
        case .edge(.bottom):
            rect.origin.y += isFlipped ? rect.height * 0.5 : 0
            rect.size.height *= 0.5
        }
        return rect
    }
}
