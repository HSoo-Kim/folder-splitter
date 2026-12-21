import AppKit
import PDFKit

private final class PagedPDFView: PDFView {
    var onPageDelta: ((Int) -> Void)?
    private var wheelAccumulator: CGFloat = 0
    private var lastWheelTime: TimeInterval = 0

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 116, 123: // PageUp, LeftArrow
            onPageDelta?(-1)
            return
        case 121, 124: // PageDown, RightArrow
            onPageDelta?(1)
            return
        default:
            super.keyDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // Discrete mouse wheel notches step one page immediately; smooth trackpad scrolls
        // accumulate past a comfortable threshold so one gesture advances predictably.
        let now = event.timestamp
        if now - lastWheelTime > 0.35 { wheelAccumulator = 0 }
        lastWheelTime = now

        if !event.hasPreciseScrollingDeltas {
            if event.deltaY < 0 { onPageDelta?(1) }
            else if event.deltaY > 0 { onPageDelta?(-1) }
            return
        }
        // Ignore momentum phase so a single flick doesn't fly across dozens of pages.
        if event.momentumPhase != [] { return }
        wheelAccumulator += event.scrollingDeltaY
        let threshold: CGFloat = 44
        if wheelAccumulator <= -threshold {
            wheelAccumulator = 0
            onPageDelta?(1)
        } else if wheelAccumulator >= threshold {
            wheelAccumulator = 0
            onPageDelta?(-1)
        }
    }
}

/// Native PDFKit preview with explicit `[Previous page]`, `N / Total`, `[Next page]` navigation bar,
/// plus mouse wheel and `PgUp`/`PgDn` paging — 1:1 parity with Windows `PdfPreview.cs`.
@MainActor final class PDFPreviewContainerView: NSView {
    private let pdfView = PagedPDFView()
    private let navBar = NSView()
    private let navSeparator = NSView()
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let pageLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private var pageObserver: NSObjectProtocol?
    private var loadTask: Task<PDFDocument?, Never>?
    private var loadGeneration = 0

    var pageCount: Int { pdfView.document?.pageCount ?? 0 }
    var currentPageIndex: Int {
        guard let document = pdfView.document, let page = pdfView.currentPage else { return -1 }
        return document.index(for: page)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityLabel(tr("PDF preview", "PDF 미리보기", "PDF 预览", "PDF プレビュー"))

        pdfView.autoScales = true
        pdfView.displayMode = .singlePage
        pdfView.displaysPageBreaks = false
        pdfView.displayDirection = .vertical
        pdfView.onPageDelta = { [weak self] delta in self?.stepPage(by: delta) }

        navBar.wantsLayer = true
        navSeparator.wantsLayer = true

        configureNavButton(previousButton, symbol: "chevron.left", action: #selector(previousPageClicked))
        configureNavButton(nextButton, symbol: "chevron.right", action: #selector(nextPageClicked))
        nextButton.imagePosition = .imageTrailing

        pageLabel.font = Typography.status
        pageLabel.alignment = .center
        pageLabel.setAccessibilityLabel(tr("PDF page number", "PDF 페이지 번호", "PDF 页码", "PDF ページ番号"))

        statusLabel.alignment = .center
        statusLabel.font = Typography.list(SettingsStore.shared.settings.textSize)
        statusLabel.isHidden = true

        for child in [pdfView, statusLabel, navSeparator, navBar] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        for child in [previousButton, pageLabel, nextButton] {
            child.translatesAutoresizingMaskIntoConstraints = false
            navBar.addSubview(child)
        }

        NSLayoutConstraint.activate([
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pdfView.bottomAnchor.constraint(equalTo: navSeparator.topAnchor),

            statusLabel.centerXAnchor.constraint(equalTo: pdfView.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: pdfView.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),

            navSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            navSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            navSeparator.bottomAnchor.constraint(equalTo: navBar.topAnchor),
            navSeparator.heightAnchor.constraint(equalToConstant: 1),

            navBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            navBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            navBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            navBar.heightAnchor.constraint(equalToConstant: 32),

            previousButton.leadingAnchor.constraint(equalTo: navBar.leadingAnchor, constant: 8),
            previousButton.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            previousButton.heightAnchor.constraint(equalToConstant: 24),

            pageLabel.centerXAnchor.constraint(equalTo: navBar.centerXAnchor),
            pageLabel.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            pageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: previousButton.trailingAnchor, constant: 8),
            pageLabel.trailingAnchor.constraint(lessThanOrEqualTo: nextButton.leadingAnchor, constant: -8),

            nextButton.trailingAnchor.constraint(equalTo: navBar.trailingAnchor, constant: -8),
            nextButton.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            nextButton.heightAnchor.constraint(equalToConstant: 24),
        ])

        pageObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged,
            object: pdfView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateNavigation() }
        }

        applyThemeAndLanguage()
        updateNavigation()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        loadTask?.cancel()
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
    }

    private func configureNavButton(_ button: NSButton, symbol: String, action: Selector) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        button.target = self
        button.action = action
    }

    func load(url: URL, onFailure: (() -> Void)? = nil) {
        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()
        pdfView.document = nil
        pdfView.isHidden = true
        statusLabel.stringValue = uiText("Loading preview...")
        statusLabel.isHidden = false
        updateNavigation()

        let task = Task.detached(priority: .userInitiated) { () -> PDFDocument? in
            guard !Task.isCancelled else { return nil }
            return PDFDocument(url: url)
        }
        loadTask = task
        Task { [weak self] in
            let document = await task.value
            guard let self, generation == self.loadGeneration, !task.isCancelled else { return }
            guard let document, document.pageCount > 0 else {
                self.pdfView.isHidden = true
                self.statusLabel.stringValue = uiText("Could not show a preview of this file.")
                self.statusLabel.isHidden = false
                self.updateNavigation()
                onFailure?()
                return
            }
            self.statusLabel.isHidden = true
            self.pdfView.isHidden = false
            self.pdfView.document = document
            if let firstPage = document.page(at: 0) {
                self.pdfView.go(to: firstPage)
            }
            self.pdfView.autoScales = true
            self.updateNavigation()
        }
    }

    func unload() {
        loadGeneration += 1
        loadTask?.cancel()
        loadTask = nil
        pdfView.document = nil
        updateNavigation()
    }

    func stepPage(by delta: Int) {
        guard let document = pdfView.document, document.pageCount > 0 else { return }
        let current = max(0, currentPageIndex)
        let target = min(max(current + delta, 0), document.pageCount - 1)
        guard target != current, let page = document.page(at: target) else { return }
        pdfView.go(to: page)
        updateNavigation()
    }

    @objc private func previousPageClicked() { stepPage(by: -1) }
    @objc private func nextPageClicked() { stepPage(by: 1) }

    func updateNavigation() {
        let total = pageCount
        let current = total > 0 ? max(1, currentPageIndex + 1) : 0
        pageLabel.stringValue = total == 0 ? "" : "\(current) / \(total)"
        previousButton.isEnabled = current > 1
        nextButton.isEnabled = current > 0 && current < total
        applyButtonColors()
    }

    func applyThemeAndLanguage() {
        let prevTitle = uiText("Previous page")
        let nextTitle = uiText("Next page")
        previousButton.title = prevTitle
        previousButton.setAccessibilityLabel(prevTitle)
        previousButton.toolTip = prevTitle
        nextButton.title = nextTitle
        nextButton.setAccessibilityLabel(nextTitle)
        nextButton.toolTip = nextTitle

        layer?.backgroundColor = Palette.canvas.cgColor
        pdfView.backgroundColor = Palette.canvas
        navBar.layer?.backgroundColor = Palette.canvas.cgColor
        navSeparator.layer?.backgroundColor = Palette.border.cgColor
        pageLabel.textColor = Palette.text
        statusLabel.textColor = Palette.muted
        statusLabel.font = Typography.list(SettingsStore.shared.settings.textSize)
        applyButtonColors()
    }

    private func applyButtonColors() {
        for button in [previousButton, nextButton] {
            let color = button.isEnabled ? Palette.text : Palette.muted.withAlphaComponent(0.5)
            button.contentTintColor = color
            button.attributedTitle = NSAttributedString(
                string: button.title,
                attributes: [
                    .foregroundColor: color,
                    .font: Typography.tabTitle
                ]
            )
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyThemeAndLanguage()
    }
}
