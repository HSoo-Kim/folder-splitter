import AppKit

/// Renders deterministic 20×20 dual-rack server badges matching Windows `Theme.ServerIcons`
/// (`SftpSite.cs` / `Theme.cs`), plus small palette swatches and shared Chrome menu helpers.
@MainActor
enum ServerIconRenderer {
    private static var cache: [Int: NSImage] = [:]

    /// Returns a deterministic 20×20 (or scaled `size × size`) dual-rack server icon tinted
    /// in `Palette.serverBadgeColor(for: alias)`.
    static func icon(for alias: String, size: CGFloat = 20) -> NSImage {
        let slot = ServerBadgePalette.slot(for: alias)
        let base: NSImage
        if let cached = cache[slot] {
            base = cached
        } else {
            let rendered = renderDualRack(color: Palette.serverBadgeColor(for: alias))
            cache[slot] = rendered
            base = rendered
        }
        if abs(size - 20) < 0.01 {
            return base
        }
        let copy = (base.copy() as? NSImage) ?? base
        copy.size = NSSize(width: size, height: size)
        return copy
    }

    /// Exact port of Windows `Theme.ServerIcon(Color)`:
    /// 20×20 canvas, two rounded 18×6 rack blades at y=3 and y=11 (radius 2),
    /// each with a 2×2 white status LED at (4, y+2) and a horizontal white vent line from x=11 to 16.
    static func renderDualRack(color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { _ in
            NSGraphicsContext.current?.shouldAntialias = true
            color.setFill()
            for y in [CGFloat(3), CGFloat(11)] {
                let blade = NSBezierPath(roundedRect: NSRect(x: 1, y: y, width: 18, height: 6), xRadius: 2, yRadius: 2)
                color.setFill()
                blade.fill()

                NSColor.white.setFill()
                let led = NSBezierPath(ovalIn: NSRect(x: 4, y: y + 2, width: 2, height: 2))
                led.fill()

                NSColor.white.setStroke()
                let vent = NSBezierPath()
                vent.lineWidth = 1
                vent.move(to: NSPoint(x: 11, y: y + 3.5))
                vent.line(to: NSPoint(x: 16, y: y + 3.5))
                vent.stroke()
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Circular 14×14 theme swatch dot (canvas left half + accent right half with border ring).
    static func themeDot(for themeID: String, size: CGFloat = 14) -> NSImage {
        let isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let palette = ThemeCatalog.palette(for: themeID, systemIsDark: isDark)
        let canvas = NSColor(rgb: palette.canvas)
        let accent = NSColor(rgb: palette.accent)
        let border = NSColor(rgb: palette.border)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            NSGraphicsContext.current?.shouldAntialias = true
            let circleRect = rect.insetBy(dx: 1, dy: 1)
            let circle = NSBezierPath(ovalIn: circleRect)
            NSGraphicsContext.saveGraphicsState()
            circle.addClip()
            canvas.setFill()
            NSRect(x: circleRect.minX, y: circleRect.minY, width: circleRect.width * 0.5, height: circleRect.height).fill()
            accent.setFill()
            NSRect(x: circleRect.midX, y: circleRect.minY, width: circleRect.width * 0.5, height: circleRect.height).fill()
            NSGraphicsContext.restoreGraphicsState()
            border.setStroke()
            circle.lineWidth = 1
            circle.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// 24×16 split custom color swatch (left half background, right half accent, muted border)
    /// matching Windows `MainForm.CreateCustomColorSwatch`.
    static func customColorSwatch(background: RGBColor, accent: RGBColor) -> NSImage {
        let width: CGFloat = 24
        let height: CGFloat = 16
        let bgColor = NSColor(rgb: background)
        let acColor = NSColor(rgb: accent)
        let borderColor = Palette.muted
        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
            NSGraphicsContext.current?.shouldAntialias = true
            let outer = NSRect(x: 0.5, y: 0.5, width: width - 1, height: height - 1)
            let path = NSBezierPath(roundedRect: outer, xRadius: 2.5, yRadius: 2.5)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            bgColor.setFill()
            NSRect(x: 0, y: 0, width: width / 2, height: height).fill()
            acColor.setFill()
            NSRect(x: width / 2, y: 0, width: width - width / 2, height: height).fill()
            NSGraphicsContext.restoreGraphicsState()
            borderColor.setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Colored 10×10 dot for tab group menus.
    static func groupDot(for color: TabGroupColor, size: CGFloat = 10) -> NSImage {
        let fill = Palette.tabGroupColors(color).fill
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            NSGraphicsContext.current?.shouldAntialias = true
            fill.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Shared Chrome closure-backed menu item so `App/Chrome` type-checks standalone without `App/Main`.
@MainActor
final class ChromeMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @objc private func invoke() { handler() }
}

/// Shared Chrome drawing helpers matching Windows `Theme.cs` geometry and color roles.
@MainActor
enum ChromeStyle {
    static func blend(_ a: NSColor, _ b: NSColor, fraction: CGFloat = 0.5) -> NSColor {
        let ca = a.usingColorSpace(.sRGB) ?? a
        let cb = b.usingColorSpace(.sRGB) ?? b
        let t = min(max(fraction, 0), 1)
        return NSColor(
            srgbRed: ca.redComponent + (cb.redComponent - ca.redComponent) * t,
            green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * t,
            blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * t,
            alpha: ca.alphaComponent + (cb.alphaComponent - ca.alphaComponent) * t
        )
    }

    /// Draws a quiet rounded pill container around a group of adjacent controls (`Surface` + 1px `Border`).
    static func drawPillRun(in rect: NSRect, radius: CGFloat = 7) {
        guard rect.width > 2, rect.height > 2 else { return }
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        Palette.surface.setFill()
        path.fill()
        Palette.border.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    /// Draws hover/pressed/selected wash inside a button frame.
    static func drawButtonWash(in bounds: NSRect, hovered: Bool, pressed: Bool, selected: Bool, enabled: Bool, radius: CGFloat = 5) {
        guard enabled && (hovered || pressed || selected) else { return }
        let inset = bounds.insetBy(dx: 2, dy: 2)
        guard inset.width > 1, inset.height > 1 else { return }
        let path = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)
        let fill: NSColor = pressed ? Palette.pressed : (selected ? Palette.selected : Palette.hover)
        fill.setFill()
        path.fill()
        if hovered && !pressed {
            Palette.border.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }

    /// Draws the rounded input field frame (address bar or filter box).
    static func drawInputField(in bounds: NSRect, focused: Bool, error: Bool = false, radius: CGFloat = 7) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        Palette.surface.setFill()
        path.fill()
        let strokeColor: NSColor
        if error {
            strokeColor = Palette.errorText
        } else if focused {
            strokeColor = Palette.accent
        } else {
            strokeColor = blend(Palette.border, Palette.muted)
        }
        strokeColor.setStroke()
        path.lineWidth = (focused || Motion.increaseContrast) ? 1.5 : 1.0
        path.stroke()
    }

    /// Draws Windows-style 2px accent drop target outline inside `bounds`.
    static func drawDropOutline(in bounds: NSRect, color: NSColor? = nil, radius: CGFloat = 6) {
        let rect = bounds.insetBy(dx: 2, dy: 2)
        guard rect.width > 2, rect.height > 2 else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        (color ?? Palette.accent).setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    /// Draws a crisp tinted SF Symbol centered in `rect`.
    static func drawSymbol(_ name: String, in rect: NSRect, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = image.size
        let drawRect = NSRect(
            x: rect.minX + (rect.width - size.width) / 2,
            y: rect.minY + (rect.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
        image.draw(in: drawRect)
    }

    /// Draws the Windows `Theme.PaintGroupFolder` vector folder glyph in `rect`.
    static func drawGroupFolder(in rect: NSRect, color: TabGroupColor) {
        let colors = Palette.tabGroupColors(color)
        let x = rect.minX
        let y = rect.minY
        let w = rect.width - 1
        let h = rect.height - 1
        guard w > 2, h > 2 else { return }

        let folder = NSBezierPath()
        folder.move(to: NSPoint(x: x, y: y + h * 0.2))
        folder.line(to: NSPoint(x: x + w * 0.36, y: y + h * 0.2))
        folder.line(to: NSPoint(x: x + w * 0.48, y: y + h * 0.38))
        folder.line(to: NSPoint(x: x + w, y: y + h * 0.38))
        folder.line(to: NSPoint(x: x + w, y: y + h))
        folder.line(to: NSPoint(x: x, y: y + h))
        folder.close()
        colors.hover.setFill()
        folder.fill()

        colors.fill.setStroke()
        let strokeWidth = max(1, rect.width / 16)
        folder.lineWidth = strokeWidth
        folder.stroke()

        let crease = NSBezierPath()
        crease.lineWidth = strokeWidth
        crease.move(to: NSPoint(x: x, y: y + h * 0.48))
        crease.line(to: NSPoint(x: x + w, y: y + h * 0.48))
        crease.stroke()
    }

    /// Adds a muted section title item to an `NSMenu` (matching Windows `ToolStripLabel` headers).
    static func addSectionHeader(_ title: String, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: Typography.sectionHeader, .foregroundColor: Palette.muted]
        )
        menu.addItem(item)
    }
}
