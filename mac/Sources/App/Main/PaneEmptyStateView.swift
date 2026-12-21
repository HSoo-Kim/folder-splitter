import AppKit

/// Shown in a pane with no tabs or on a blank tab: says where you are and offers the places
/// you are most likely to want, so an empty pane is never a dead end.
@MainActor
final class PaneEmptyStateView: NSView {
    var onOpen: ((URL) -> Void)?

    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(wrappingLabelWithString: "")
    private let places = NSStackView()
    private var lastBlankTab = false
    private var settingsObserver: NSObjectProtocol?

    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        symbol.symbolConfiguration = .init(pointSize: 30, weight: .light)
        title.font = Typography.title(15)
        title.alignment = .center
        subtitle.font = Typography.list(.small)
        subtitle.alignment = .center
        places.orientation = .vertical
        places.alignment = .leading
        places.spacing = 2

        let stack = NSStackView(views: [symbol, title, subtitle, places])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Metrics.s
        stack.setCustomSpacing(Metrics.l, after: subtitle)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // In a short pane the stack drops the place list first, then the symbol, instead of
        // spilling over the address row.
        stack.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 500), for: places)
        stack.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 700), for: symbol)
        stack.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 800), for: subtitle)
        stack.setClippingResistancePriority(.defaultLow, for: .vertical)
        addSubview(stack)
        let centered = stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -Metrics.l)
        centered.priority = .defaultLow
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            centered,
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: Metrics.m),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -Metrics.m),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -Metrics.xl * 2),
            subtitle.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
        ])
        applyTheme()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyTheme()
                if !self.isHidden { self.reload(blankTab: self.lastBlankTab) }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.listBackground.setFill()
        bounds.intersection(dirtyRect).fill()
    }

    private func applyTheme() {
        symbol.contentTintColor = Palette.muted
        title.textColor = Palette.text
        subtitle.textColor = Palette.muted
        subtitle.font = Typography.list(.small)
        for view in places.arrangedSubviews {
            (view as? PlaceButton)?.applyTheme()
        }
        needsDisplay = true
    }

    func reload(blankTab: Bool) {
        lastBlankTab = blankTab
        symbol.image = NSImage(systemSymbolName: blankTab ? "magnifyingglass" : "rectangle.dashed", accessibilityDescription: nil)
        title.stringValue = blankTab
            ? uiText("New tab")
            : tr("Empty Pane", "빈 영역", "空白窗格", "空のペイン")
        subtitle.stringValue = blankTab
            ? tr("Type a folder path or part of a name above, or choose a place below.",
                 "위에 폴더 경로나 이름 일부를 입력하거나 아래에서 위치를 선택하십시오.",
                 "在上方输入文件夹路径或部分名称，或在下方选择一个位置。",
                 "上にフォルダーパスや名前の一部を入力するか、下から場所を選んでください。")
            : tr("Drag a tab here, type a path above, or choose a place below.",
                 "탭을 여기로 드래그하거나, 위에 경로를 입력하거나, 아래에서 위치를 선택하십시오.",
                 "将标签页拖到此处，在上方输入路径，或在下方选择一个位置。",
                 "タブをここにドラッグするか、上にパスを入力するか、下から場所を選んでください。")
        places.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var seen = Set<String>()
        let recent = AppServices.shared.history.recentFolders
        let favorites = AppServices.shared.favorites.favorites
        for url in (recent + favorites) {
            let key = LocationURL.sftpPath(from: url)?.canonicalKey ?? PathText.nfc(url.standardizedFileURL.path).lowercased()
            guard seen.insert(key).inserted else { continue }
            places.addArrangedSubview(PlaceButton(url: url) { [weak self] in self?.onOpen?(url) })
            if places.arrangedSubviews.count == 6 { break }
        }
        places.isHidden = places.arrangedSubviews.isEmpty
        applyTheme()
    }
}

/// A borderless row button: folder or server icon + name, themed with `Palette.current`.
@MainActor
private final class PlaceButton: NSButton {
    private let handler: () -> Void
    private let labelText: String

    init(url: URL, handler: @escaping () -> Void) {
        self.handler = handler
        self.labelText = TabState.quickName(of: url)
        super.init(frame: .zero)
        toolTip = LocationURL.abbreviated(url)
        let icon: NSImage
        if let remote = LocationURL.sftpPath(from: url) {
            icon = ServerIconRenderer.icon(for: remote.alias, size: 16)
        } else {
            let folderIcon = NSWorkspace.shared.icon(for: .folder)
            folderIcon.size = NSSize(width: 16, height: 16)
            icon = folderIcon
        }
        image = icon
        imagePosition = .imageLeading
        isBordered = false
        bezelStyle = .recessed
        showsBorderOnlyWhileMouseInside = true
        target = self
        action = #selector(open)
        setButtonType(.momentaryPushIn)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func applyTheme() {
        attributedTitle = NSAttributedString(
            string: labelText,
            attributes: [.font: Typography.list(.medium), .foregroundColor: Palette.text]
        )
    }

    @objc private func open() { handler() }
}
