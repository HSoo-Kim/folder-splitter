import AppKit

/// The window's bottom line, as in the Windows app: the version on the left (with the update
/// link when a newer release exists) and the author on the right.
@MainActor
final class WindowFooterView: NSView {
    static let height: CGFloat = 22
    static let authorURL = URL(string: "https://github.com/HSoo-Kim")!

    private let version = FooterLinkButton()
    private let author = FooterLinkButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        author.setText("Made by HSoo-Kim (github.com/HSoo-Kim)", clickable: true)
        author.toolTip = "github.com/HSoo-Kim"
        author.setAccessibilityLabel("Made by HSoo-Kim")
        author.onPress = { NSWorkspace.shared.open(Self.authorURL) }
        version.onPress = { Task { await UpdateController.shared.install() } }
        for view in [version, author] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        version.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        author.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        NSLayoutConstraint.activate([
            version.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.m),
            version.centerYAnchor.constraint(equalTo: centerYAnchor),
            author.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.m),
            author.centerYAnchor.constraint(equalTo: centerYAnchor),
            author.leadingAnchor.constraint(greaterThanOrEqualTo: version.trailingAnchor, constant: Metrics.l),
        ])
        setAccessibilityElement(false)
        render()
        NotificationCenter.default.addObserver(self, selector: #selector(stateChanged), name: .updateStateDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stateChanged), name: .settingsDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.canvas.setFill()
        bounds.intersection(dirtyRect).fill()
        Palette.border.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }

    @objc private func stateChanged() {
        render()
        needsDisplay = true
    }

    private func render() {
        author.setText("Made by HSoo-Kim (github.com/HSoo-Kim)", clickable: true)
        let updates = UpdateController.shared
        let current = "v\(updates.current)"
        switch (updates.phase, updates.available) {
        case (.installing(let progress), let release?):
            let percent = progress.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
            version.setText(current, extra: tr("Updating to \(release.version)…",
                                               "\(release.version)(으)로 업데이트하는 중…",
                                               "正在更新到 \(release.version)…",
                                               "\(release.version) へアップデート中…") + percent, clickable: false)
        case (.installed, let release?):
            version.setText(current, extra: tr("Updated to \(release.version)",
                                               "\(release.version)(으)로 업데이트됨",
                                               "已更新到 \(release.version)",
                                               "\(release.version) にアップデート済み"), clickable: false)
        case (.idle, let release?):
            let autoInstall = SettingsStore.shared.settings.autoInstallUpdates && updates.canInstallAvailable
            let action = autoInstall ? uiText("Update") : tr("Download", "다운로드", "下载", "ダウンロード")
            version.setText(current, extra: tr("New version \(release.version) available · \(action)",
                                               "새로운 버전 \(release.version) 사용 가능 · \(action)",
                                               "发现新版本 \(release.version) · \(action)",
                                               "新しいバージョン \(release.version) が利用可能 · \(action)"), clickable: true)
        default:
            version.setText(current, clickable: false)
        }
    }
}

/// A borderless text control in secondary text. When clickable it shows the pointing hand, and
/// an `extra` part is drawn in the link colour (the author line is clickable as a whole).
@MainActor
private final class FooterLinkButton: NSButton {
    var onPress: (() -> Void)?
    private var clickable = false

    init() {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(pressed)
        lineBreakMode = .byTruncatingTail
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setText(_ text: String, extra: String? = nil, clickable: Bool) {
        let font = Typography.status
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: Palette.muted])
        if let extra {
            result.append(NSAttributedString(string: "   ", attributes: [.font: font]))
            result.append(NSAttributedString(string: extra, attributes: [
                .font: font, .foregroundColor: clickable ? Palette.accent : Palette.muted,
            ]))
        }
        attributedTitle = result
        self.clickable = clickable
        setAccessibilityLabel(result.string)
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        if clickable { addCursorRect(bounds, cursor: .pointingHand) }
    }

    @objc private func pressed() {
        if clickable { onPress?() }
    }
}

/// Non-blocking card in the bottom-right of the window offering the new version, like the
/// Windows app's notice. Displays up to 3 localized `UpdateSummary` bullets when present.
@MainActor
final class UpdateNoticeView: NSView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let bulletsStack = NSStackView()
    private let later = NSButton()
    private let update = NSButton()
    private var lastRelease: ReleaseInfo?
    private var lastCurrent: AppVersion?
    private var lastInstallable = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Metrics.largeRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = Motion.increaseContrast ? 1.5 : 1.0
        shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -3)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
            return shadow
        }()

        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 12)
        bulletsStack.orientation = .vertical
        bulletsStack.alignment = .leading
        bulletsStack.spacing = 2
        bulletsStack.isHidden = true

        later.title = tr("Later", "나중에", "稍后", "後で")
        later.bezelStyle = .push
        later.target = self
        later.action = #selector(laterPressed)
        update.bezelStyle = .push
        update.target = self
        update.action = #selector(updatePressed)
        update.keyEquivalent = ""   // non-modal: Return stays with the file list
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        let text = NSStackView(views: [title, detail, bulletsStack])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        let buttons = NSStackView(views: [later, update])
        buttons.spacing = Metrics.s
        for view in [icon, text, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 360),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.m),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.m),
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Metrics.m),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.m),
            text.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.m),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: icon.bottomAnchor, constant: Metrics.m),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: text.bottomAnchor, constant: Metrics.m),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.m),
            buttons.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.m),
        ])
        applyTheme()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .settingsDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    @objc private func settingsChanged() {
        applyTheme()
        if let release = lastRelease, let current = lastCurrent {
            configure(release, current: current, installable: lastInstallable)
        }
    }

    private func applyTheme() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.surface.cgColor
            layer?.borderColor = Palette.border.cgColor
            title.textColor = Palette.text
            detail.textColor = Palette.muted
            update.bezelColor = Palette.accent
            for view in bulletsStack.arrangedSubviews {
                (view as? NSTextField)?.textColor = Palette.text
            }
        }
    }

    func configure(_ release: ReleaseInfo, current: AppVersion, installable: Bool) {
        lastRelease = release
        lastCurrent = current
        lastInstallable = installable
        title.stringValue = tr("Folder Splitter \(release.version) is available",
                               "Folder Splitter \(release.version)을(를) 사용할 수 있습니다",
                               "Folder Splitter \(release.version) 已发布",
                               "Folder Splitter \(release.version) が利用可能です")
        detail.stringValue = tr("You have \(current).",
                                "현재 버전은 \(current)입니다.",
                                "当前版本为 \(current)。",
                                "現在のバージョンは \(current) です。")
        let bullets = release.bullets(for: Loc.resolvedLanguage).prefix(3)
        bulletsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for bullet in bullets {
            let line = NSTextField(wrappingLabelWithString: "• \(bullet)")
            line.font = Typography.list(.small)
            line.textColor = Palette.text
            bulletsStack.addArrangedSubview(line)
        }
        bulletsStack.isHidden = bullets.isEmpty

        let willAutoInstall = installable && SettingsStore.shared.settings.autoInstallUpdates
        later.title = tr("Later", "나중에", "稍后", "後で")
        update.title = willAutoInstall ? uiText("Update") : tr("Download", "다운로드", "下载", "ダウンロード")
        update.toolTip = willAutoInstall
            ? tr("Download, verify and install, then reopen Folder Splitter",
                 "다운로드하고 검증한 뒤 설치하고 Folder Splitter를 다시 엽니다",
                 "下载、校验并安装，然后重新打开 Folder Splitter",
                 "ダウンロード・検証・インストール後に Folder Splitter を再起動します")
            : tr("Open the release page", "릴리스 페이지를 엽니다", "打开发布页面", "リリースページを開きます")
        setAccessibilityLabel(title.stringValue)
        applyTheme()
    }

    @objc private func laterPressed() { UpdateController.shared.dismissNotice() }
    @objc private func updatePressed() { Task { await UpdateController.shared.install() } }
}
