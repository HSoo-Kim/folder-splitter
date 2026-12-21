import AppKit

/// Exact port of Windows `CustomColorsDialog.cs`: builds a theme from background and accent seeds
/// using `PaletteGenerator.generate(accent:background:)` with live preview and WCAG contrast notes.
@MainActor
final class CustomColorsSheetController: NSWindowController {
    private enum PickerTarget {
        case background
        case accent
    }

    private var accent: RGBColor
    private var background: RGBColor
    private let recentColors: [CustomColorPair]
    private let onApply: (() -> Void)?

    private var swatchButtons: [CustomColorSwatchButton] = []
    private var currentBackgroundSwatch: CustomColorSwatchButton!
    private var currentAccentSwatch: CustomColorSwatchButton!
    private let previewView = PalettePreviewView()
    private let contrastNoteLabel = NSTextField(wrappingLabelWithString: "")
    private var activePickerTarget: PickerTarget?
    private var openedColorPanel = false

    static func present(in window: NSWindow, onApply: (() -> Void)? = nil) {
        let controller = CustomColorsSheetController(onApply: onApply)
        guard let sheet = controller.window else { return }
        window.beginSheet(sheet) { [controller] _ in
            controller.tearDownColorPanel()
        }
    }

    init(onApply: (() -> Void)? = nil) {
        let settings = SettingsStore.shared.settings
        let currentPalette = Palette.current
        self.accent = settings.customAccentHex.flatMap(RGBColor.init(hex:)) ?? currentPalette.accent
        self.background = settings.customBackgroundHex.flatMap(RGBColor.init(hex:)) ?? currentPalette.canvas
        self.recentColors = Array(settings.recentCustomColors.prefix(CustomColorPair.recentLimit))
        self.onApply = onApply

        let height: CGFloat = recentColors.isEmpty ? 468 : 532
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 648, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = uiText("Custom colors")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildUI()
        refreshSelectionAndPreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = Palette.canvas.cgColor

        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = Metrics.m
        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.l),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.l),
            container.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.l),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.l)
        ])

        if !recentColors.isEmpty {
            container.addArrangedSubview(makeSectionLabel(uiText("Recent combinations")))
            let recentRow = makeSwatchRow()
            for pair in recentColors {
                guard let bg = RGBColor(hex: pair.background), let ac = RGBColor(hex: pair.accent) else { continue }
                let button = CustomColorSwatchButton(color: ac, isAccent: true, pairBackground: bg)
                button.toolTip = "\(uiText("Recent combinations")) \(bg.hexString) / \(ac.hexString)"
                button.setAccessibilityLabel(button.toolTip)
                button.onClick = { [weak self] in self?.pick(accent: ac, background: bg) }
                swatchButtons.append(button)
                recentRow.addArrangedSubview(button)
            }
            container.addArrangedSubview(recentRow)
        }

        // Background color row first (sets light/dark polarity), matching Windows CustomColorsDialog.
        let (bgRow, bgCurrent) = makeColorRow(
            title: uiText("Background color"),
            isAccent: false,
            choices: ThemeCatalog.backgroundSwatches
        )
        currentBackgroundSwatch = bgCurrent
        container.addArrangedSubview(makeSectionLabel(uiText("Background color")))
        container.addArrangedSubview(bgRow)

        let (acRow, acCurrent) = makeColorRow(
            title: uiText("Accent color"),
            isAccent: true,
            choices: ThemeCatalog.accentSwatches
        )
        currentAccentSwatch = acCurrent
        container.addArrangedSubview(makeSectionLabel(uiText("Accent color")))
        container.addArrangedSubview(acRow)

        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.setAccessibilityLabel(uiText("Custom colors"))
        container.addArrangedSubview(previewView)
        NSLayoutConstraint.activate([
            previewView.widthAnchor.constraint(greaterThanOrEqualToConstant: 600),
            previewView.heightAnchor.constraint(equalToConstant: 220),
            previewView.widthAnchor.constraint(equalTo: container.widthAnchor)
        ])

        contrastNoteLabel.font = Typography.list(.small)
        contrastNoteLabel.textColor = Palette.muted
        contrastNoteLabel.maximumNumberOfLines = 2
        contrastNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addArrangedSubview(contrastNoteLabel)
        contrastNoteLabel.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

        let cancelButton = NSButton(title: uiText("Cancel"), target: self, action: #selector(cancel(_:)))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.font = Typography.list(.medium)

        let applyButton = NSButton(title: uiText("Apply"), target: self, action: #selector(apply(_:)))
        applyButton.bezelStyle = .rounded
        applyButton.keyEquivalent = "\r"
        applyButton.font = Typography.list(.medium)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spacer, cancelButton, applyButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = Metrics.s
        footer.translatesAutoresizingMaskIntoConstraints = false
        container.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

        root.layoutSubtreeIfNeeded()
        let fit = container.fittingSize
        window.setContentSize(NSSize(width: max(648, ceil(fit.width) + Metrics.l * 2),
                                     height: max(window.contentLayoutRect.height, ceil(fit.height) + Metrics.l * 2)))
    }

    private func makeSectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.list(.medium)
        label.textColor = Palette.text
        return label
    }

    private func makeSwatchRow() -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        return row
    }

    private func makeColorRow(
        title: String,
        isAccent: Bool,
        choices: [RGBColor]
    ) -> (NSStackView, CustomColorSwatchButton) {
        let row = makeSwatchRow()
        for choice in choices {
            let button = CustomColorSwatchButton(color: choice, isAccent: isAccent)
            button.toolTip = "\(title) \(choice.hexString)"
            button.setAccessibilityLabel(button.toolTip)
            button.onClick = { [weak self] in
                if isAccent { self?.pick(accent: choice, background: nil) }
                else { self?.pick(accent: nil, background: choice) }
            }
            swatchButtons.append(button)
            row.addArrangedSubview(button)
        }

        let current = CustomColorSwatchButton(color: isAccent ? accent : background, isAccent: isAccent)
        current.isHidden = true
        current.onClick = { [weak self] in
            guard let self else { return }
            if isAccent { self.pick(accent: current.swatchColor, background: nil) }
            else { self.pick(accent: nil, background: current.swatchColor) }
        }
        swatchButtons.append(current)
        row.addArrangedSubview(current)

        let moreButton = NSButton(
            title: uiText("More colors…"),
            target: self,
            action: isAccent ? #selector(openAccentColorPanel(_:)) : #selector(openBackgroundColorPanel(_:))
        )
        moreButton.bezelStyle = .rounded
        moreButton.font = Typography.list(.medium)
        moreButton.setAccessibilityLabel("\(title) \(uiText("More colors…"))")
        row.addArrangedSubview(moreButton)
        row.setCustomSpacing(Metrics.s, after: current)
        return (row, current)
    }

    private func pick(accent newAccent: RGBColor?, background newBackground: RGBColor?) {
        if let newAccent { accent = newAccent }
        if let newBackground { background = newBackground }
        refreshSelectionAndPreview()
    }

    private func refreshSelectionAndPreview() {
        let generated = PaletteGenerator.generate(accent: accent, background: background)
        previewView.palette = generated

        updateCurrentSwatch(currentBackgroundSwatch, color: background, presets: ThemeCatalog.backgroundSwatches, title: uiText("Background color"))
        updateCurrentSwatch(currentAccentSwatch, color: accent, presets: ThemeCatalog.accentSwatches, title: uiText("Accent color"))

        for swatch in swatchButtons {
            if let pairBg = swatch.pairBackground {
                swatch.isSelectedSwatch = pairBg == background && swatch.swatchColor == accent
            } else {
                swatch.isSelectedSwatch = swatch.swatchColor == (swatch.isAccent ? accent : background)
            }
            swatch.setAccessibilityValue(swatch.isSelectedSwatch ? uiText("Selected") : "")
            swatch.needsDisplay = true
        }

        let adjusted = generated.canvas != background || generated.accent != accent
        if adjusted {
            var details: [String] = []
            if generated.canvas != background {
                details.append("\(uiText("Background color")): \(background.hexString) → \(generated.canvas.hexString)")
            }
            if generated.accent != accent {
                details.append("\(uiText("Accent color")): \(accent.hexString) → \(generated.accent.hexString)")
            }
            contrastNoteLabel.stringValue = "\(uiText("Colors are adjusted so text stays easy to read.")) (\(details.joined(separator: ", ")))"
        } else {
            contrastNoteLabel.stringValue = uiText("Colors are adjusted so text stays easy to read.")
        }
    }

    private func updateCurrentSwatch(
        _ swatch: CustomColorSwatchButton,
        color: RGBColor,
        presets: [RGBColor],
        title: String
    ) {
        swatch.swatchColor = color
        swatch.toolTip = "\(title) \(color.hexString)"
        swatch.setAccessibilityLabel(swatch.toolTip)
        swatch.isHidden = presets.contains(color)
    }

    @objc private func openBackgroundColorPanel(_ sender: Any?) {
        openColorPanel(for: .background, initial: background)
    }

    @objc private func openAccentColorPanel(_ sender: Any?) {
        openColorPanel(for: .accent, initial: accent)
    }

    private func openColorPanel(for target: PickerTarget, initial: RGBColor) {
        activePickerTarget = target
        openedColorPanel = true
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = NSColor(rgb: initial)
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        panel.orderFront(self)
    }

    @objc private func colorPanelChanged(_ sender: NSColorPanel) {
        guard let target = activePickerTarget, let rgb = sender.color.rgbColor else { return }
        switch target {
        case .background:
            if rgb != background { pick(accent: nil, background: rgb) }
        case .accent:
            if rgb != accent { pick(accent: rgb, background: nil) }
        }
    }

    private func tearDownColorPanel() {
        guard openedColorPanel else { return }
        openedColorPanel = false
        activePickerTarget = nil
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.orderOut(nil)
    }

    @objc private func apply(_ sender: Any?) {
        let chosenAccent = accent
        let chosenBackground = background
        SettingsStore.shared.update { settings in
            settings.themeID = ThemeCatalog.customID
            settings.customAccentHex = chosenAccent.hexString
            settings.customBackgroundHex = chosenBackground.hexString
            settings.recentCustomColors = CustomColorPair.remember(
                settings.recentCustomColors,
                background: chosenBackground,
                accent: chosenAccent
            )
            // Keep macOS appearance aligned with the custom palette's polarity.
            let generated = PaletteGenerator.generate(accent: chosenAccent, background: chosenBackground)
            settings.appearance = generated.isDark ? .dark : .light
        }
        tearDownColorPanel()
        closeSheet(response: .OK)
        onApply?()
    }

    @objc private func cancel(_ sender: Any?) {
        tearDownColorPanel()
        closeSheet(response: .cancel)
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

@MainActor
private final class CustomColorSwatchButton: NSButton {
    var swatchColor: RGBColor
    let isAccent: Bool
    let pairBackground: RGBColor?
    var isSelectedSwatch = false
    var onClick: (() -> Void)?

    init(color: RGBColor, isAccent: Bool, pairBackground: RGBColor? = nil) {
        self.swatchColor = color
        self.isAccent = isAccent
        self.pairBackground = pairBackground
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        target = self
        action = #selector(clicked(_:))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 32),
            heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @objc private func clicked(_ sender: Any?) {
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let circleRect = bounds.insetBy(dx: 5, dy: 5)
        let center = NSPoint(x: circleRect.midX, y: circleRect.midY)
        let radius = min(circleRect.width, circleRect.height) / 2

        if let bg = pairBackground {
            // Left semicircle = background, right semicircle = accent (matches Windows FillPie).
            let leftHalf = NSBezierPath()
            leftHalf.move(to: center)
            leftHalf.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 270, clockwise: false)
            leftHalf.close()
            NSColor(rgb: bg).setFill()
            leftHalf.fill()

            let rightHalf = NSBezierPath()
            rightHalf.move(to: center)
            rightHalf.appendArc(withCenter: center, radius: radius, startAngle: 270, endAngle: 90, clockwise: false)
            rightHalf.close()
            NSColor(rgb: swatchColor).setFill()
            rightHalf.fill()
        } else {
            NSColor(rgb: swatchColor).setFill()
            NSBezierPath(ovalIn: circleRect).fill()
        }

        Palette.muted.setStroke()
        let edge = NSBezierPath(ovalIn: circleRect)
        edge.lineWidth = 1
        edge.stroke()

        if isSelectedSwatch {
            let ringRect = circleRect.insetBy(dx: -3, dy: -3)
            Palette.accent.setStroke()
            let ring = NSBezierPath(ovalIn: ringRect)
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}

/// Live 600×220 mini-window preview drawing themed sidebar, toolbar, tabs, active pane border,
/// list rows, selection, hover, link accent, and error badge in real time.
@MainActor
final class PalettePreviewView: NSView {
    var palette: ThemePalette = Palette.current {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 600, height: 220) }

    override func draw(_ dirtyRect: NSRect) {
        let colors = palette
        let canvasColor = NSColor(rgb: colors.canvas)
        let surfaceColor = NSColor(rgb: colors.surface)
        let listColor = NSColor(rgb: colors.listBackground)
        let sidebarColor = NSColor(rgb: colors.sidebar)
        let borderColor = NSColor(rgb: colors.border)
        let textColor = NSColor(rgb: colors.text)
        let mutedColor = NSColor(rgb: colors.muted)
        let accentColor = NSColor(rgb: colors.accent)
        let selectedColor = NSColor(rgb: colors.selected)
        let hoverColor = NSColor(rgb: colors.hover)
        let errorColor = NSColor(rgb: colors.errorText)

        let outerRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: Metrics.mediumRadius, yRadius: Metrics.mediumRadius)
        canvasColor.setFill()
        outerPath.fill()

        NSGraphicsContext.saveGraphicsState()
        outerPath.addClip()

        let topHeight: CGFloat = 34
        let sidebarWidth: CGFloat = 146
        let inset: CGFloat = 10
        let rowHeight: CGFloat = 26

        // Sidebar backdrop
        let sidebarRect = NSRect(x: 0, y: topHeight, width: sidebarWidth, height: bounds.height - topHeight)
        sidebarColor.setFill()
        sidebarRect.fill()

        // Top toolbar / tab strip separator & mini tabs
        let topSeparator = NSRect(x: 0, y: topHeight - 1, width: bounds.width, height: 1)
        borderColor.setFill()
        topSeparator.fill()

        let sidebarSeparator = NSRect(x: sidebarWidth - 1, y: topHeight, width: 1, height: bounds.height - topHeight)
        borderColor.setFill()
        sidebarSeparator.fill()

        drawText(uiText("Custom colors"), in: NSRect(x: inset, y: 0, width: sidebarWidth - inset * 2, height: topHeight),
                 color: textColor, font: NSFont.systemFont(ofSize: 12, weight: .semibold))

        // Mini active tab + inactive tab in top bar
        let activeTabRect = NSRect(x: sidebarWidth + inset, y: 6, width: 120, height: 22)
        let activeTabPath = NSBezierPath(roundedRect: activeTabRect, xRadius: 5, yRadius: 5)
        surfaceColor.setFill()
        activeTabPath.fill()
        borderColor.setStroke()
        activeTabPath.lineWidth = 1
        activeTabPath.stroke()
        drawText(uiText("Documents"), in: activeTabRect.insetBy(dx: 8, dy: 0), color: textColor,
                 font: NSFont.systemFont(ofSize: 11, weight: .medium))

        let inactiveTabRect = NSRect(x: activeTabRect.maxX + 6, y: 6, width: 112, height: 22)
        let inactiveTabPath = NSBezierPath(roundedRect: inactiveTabRect, xRadius: 5, yRadius: 5)
        hoverColor.setFill()
        inactiveTabPath.fill()
        drawText(uiText("Downloads"), in: inactiveTabRect.insetBy(dx: 8, dy: 0), color: mutedColor,
                 font: NSFont.systemFont(ofSize: 11, weight: .regular))

        // Sidebar rows
        let sidebarSelected = NSRect(x: 8, y: topHeight + 8, width: sidebarWidth - 16, height: rowHeight)
        let selectedPill = NSBezierPath(roundedRect: sidebarSelected, xRadius: 5, yRadius: 5)
        selectedColor.setFill()
        selectedPill.fill()
        drawText(uiText("Favorites"), in: sidebarSelected.insetBy(dx: 8, dy: 0), color: accentColor,
                 font: NSFont.systemFont(ofSize: 12, weight: .medium))

        let sidebarSecond = NSRect(x: 16, y: sidebarSelected.maxY + 4, width: sidebarWidth - 24, height: rowHeight)
        drawText(uiText("Folder tree"), in: sidebarSecond, color: mutedColor, font: NSFont.systemFont(ofSize: 12))

        let sidebarThird = NSRect(x: 16, y: sidebarSecond.maxY + 2, width: sidebarWidth - 24, height: rowHeight)
        drawText(uiText("Server"), in: sidebarThird, color: mutedColor, font: NSFont.systemFont(ofSize: 12))

        // Active pane file card
        let cardRect = NSRect(
            x: sidebarWidth + inset,
            y: topHeight + 8,
            width: bounds.width - sidebarWidth - inset * 2,
            height: bounds.height - topHeight - 16
        )
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 6, yRadius: 6)
        listColor.setFill()
        cardPath.fill()

        // Column header inside card
        let headerRect = NSRect(x: cardRect.minX + 10, y: cardRect.minY + 4, width: cardRect.width - 20, height: 22)
        drawText(uiText("Name"), in: NSRect(x: headerRect.minX, y: headerRect.minY, width: headerRect.width * 0.6, height: headerRect.height),
                 color: mutedColor, font: NSFont.systemFont(ofSize: 11, weight: .medium))
        drawText(uiText("Size"), in: NSRect(x: headerRect.minX + headerRect.width * 0.6, y: headerRect.minY, width: headerRect.width * 0.4, height: headerRect.height),
                 color: mutedColor, font: NSFont.systemFont(ofSize: 11, weight: .medium))
        borderColor.setFill()
        NSRect(x: cardRect.minX + 1, y: headerRect.maxY + 2, width: cardRect.width - 2, height: 1).fill()

        // File rows
        let firstRow = NSRect(x: cardRect.minX + 6, y: headerRect.maxY + 6, width: cardRect.width - 12, height: rowHeight)
        drawRow(firstRow, name: uiText("Documents"), detail: uiText("Folder"), textColor: textColor, mutedColor: mutedColor)

        let secondRow = NSRect(x: firstRow.minX, y: firstRow.maxY + 1, width: firstRow.width, height: rowHeight)
        selectedColor.setFill()
        NSBezierPath(roundedRect: secondRow, xRadius: 4, yRadius: 4).fill()
        drawRow(secondRow, name: "Project.txt", detail: "12 KB", textColor: textColor, mutedColor: mutedColor)

        let thirdRow = NSRect(x: firstRow.minX, y: secondRow.maxY + 1, width: firstRow.width, height: rowHeight)
        hoverColor.setFill()
        NSBezierPath(roundedRect: thirdRow, xRadius: 4, yRadius: 4).fill()
        drawRow(thirdRow, name: "Notes.txt", detail: "4 KB", textColor: textColor, mutedColor: mutedColor)

        // Bottom link + error badge
        let bottomRow = NSRect(x: cardRect.minX + 12, y: cardRect.maxY - 28, width: cardRect.width - 24, height: 22)
        drawText(uiText("Open in new tab"), in: NSRect(x: bottomRow.minX, y: bottomRow.minY, width: bottomRow.width * 0.6, height: bottomRow.height),
                 color: accentColor, font: NSFont.systemFont(ofSize: 11, weight: .medium))

        let badgeTitle = uiText("Error")
        let badgeFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let badgeWidth = max(56, (badgeTitle as NSString).size(withAttributes: [.font: badgeFont]).width + 16)
        let badgeRect = NSRect(x: bottomRow.maxX - badgeWidth, y: bottomRow.minY + 2, width: badgeWidth, height: 18)
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 4, yRadius: 4)
        errorColor.withAlphaComponent(0.14).setFill()
        badgePath.fill()
        errorColor.withAlphaComponent(0.55).setStroke()
        badgePath.lineWidth = 1
        badgePath.stroke()
        drawText(badgeTitle, in: badgeRect, color: errorColor, font: badgeFont, alignment: .center)

        // Active pane border around card
        accentColor.setStroke()
        cardPath.lineWidth = 2
        cardPath.stroke()

        NSGraphicsContext.restoreGraphicsState()

        // Outer border
        borderColor.setStroke()
        outerPath.lineWidth = 1
        outerPath.stroke()
    }

    private func drawRow(_ rect: NSRect, name: String, detail: String, textColor: NSColor, mutedColor: NSColor) {
        let font = Self.resolvedFont(size: 12)
        let nameRect = NSRect(x: rect.minX + 8, y: rect.minY, width: rect.width * 0.6 - 8, height: rect.height)
        let detailRect = NSRect(x: rect.minX + rect.width * 0.6, y: rect.minY, width: rect.width * 0.4 - 8, height: rect.height)
        drawText(name, in: nameRect, color: textColor, font: font)
        drawText(detail, in: detailRect, color: mutedColor, font: font)
    }

    private static func resolvedFont(size pt: CGFloat) -> NSFont {
        if let family = SettingsStore.shared.settings.fontFamily, !family.isEmpty,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: pt) {
            return font
        }
        return Typography.list(.small)
    }

    private func drawText(
        _ string: String,
        in rect: NSRect,
        color: NSColor,
        font: NSFont,
        alignment: NSTextAlignment = .left
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        let size = (string as NSString).size(withAttributes: attrs)
        let y = rect.minY + max(0, (rect.height - size.height) / 2)
        let drawRect = NSRect(x: rect.minX, y: y, width: rect.width, height: size.height)
        (string as NSString).draw(in: drawRect, withAttributes: attrs)
    }
}
