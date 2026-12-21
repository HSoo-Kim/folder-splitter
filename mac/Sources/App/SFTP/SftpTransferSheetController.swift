import AppKit

// Modal confirmation, progress, and conflict resolution sheets for SFTP transfers
// matching Windows `SftpTransferDialog.cs` 1:1.

// MARK: - Custom Themed Progress Bar

@MainActor
final class SftpTransferProgressBar: NSView {
    private var percentage: Int?
    private var isIndeterminate = false
    private var animationTimer: Timer?
    private var animationStart: CFTimeInterval = 0
    private var phase: Double = 0

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 12) }

    init(accessibilityLabel: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 12))
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(accessibilityLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        animationTimer?.invalidate()
    }

    func setProgress(_ value: Int?, indeterminate: Bool) {
        percentage = value.map { min(max($0, 0), 100) }
        isIndeterminate = indeterminate
        setAccessibilityValue(percentage.map { NSNumber(value: $0) })
        updateTimer()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTimer()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateTimer()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateTimer()
    }

    private func updateTimer() {
        let shouldAnimate = window != nil && !isHiddenOrHasHiddenAncestor && isIndeterminate && !Motion.reduceMotion
        if !shouldAnimate {
            animationTimer?.invalidate()
            animationTimer = nil
            phase = 0
            needsDisplay = true
            return
        }
        guard animationTimer == nil else { return }
        animationStart = CACurrentMediaTime()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let elapsed = (CACurrentMediaTime() - self.animationStart).truncatingRemainder(dividingBy: 1.4)
                self.phase = elapsed / 1.4
                self.needsDisplay = true
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    override func draw(_ dirtyRect: NSRect) {
        let barHeight: CGFloat = 6
        let track = NSRect(x: 0, y: (bounds.height - barHeight) / 2, width: bounds.width, height: barHeight)
        guard track.width > 0 else { return }

        let radius = barHeight / 2
        let trackPath = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
        Palette.border.setFill()
        trackPath.fill()

        NSGraphicsContext.saveGraphicsState()
        trackPath.addClip()

        if isIndeterminate {
            if Motion.reduceMotion || animationTimer == nil {
                Palette.accent.setFill()
                NSRect(x: track.minX + track.width / 3, y: track.minY, width: track.width / 3, height: track.height).fill()
            } else {
                let eased = phase * phase * (3 - 2 * phase)
                let bandW = max(28, track.width / 3)
                let left = (track.width + bandW) * CGFloat(eased) - bandW
                let band = NSRect(x: left, y: track.minY, width: bandW, height: track.height)
                if let gradient = NSGradient(colorsAndLocations:
                    (Palette.border, 0.0),
                    (Palette.accent, 0.5),
                    (Palette.border, 1.0)
                ) {
                    gradient.draw(in: band, angle: 0)
                }
            }
        } else if let value = percentage, value > 0 {
            let filledW = track.width * CGFloat(value) / 100.0
            if filledW > 0 {
                Palette.accent.setFill()
                NSRect(x: track.minX, y: track.minY, width: filledW, height: track.height).fill()
            }
        }

        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Conflict Resolution Sheet

@MainActor
final class SftpConflictSheetController: NSWindowController {
    private let conflict: SftpConflictInfo
    private let totalCount: Int
    private let allowApplyRemaining: Bool

    private var resolution = SftpConflictResolution(choice: .cancel, applyToRemaining: false)

    private var headerLabel: NSTextField!
    private var messageLabel: NSTextField!
    private var incomingCard: SftpThemedView?
    private var incomingTitleLabel: NSTextField?
    private var incomingDetailLabel: NSTextField?
    private var incomingNewerPill: NSTextField?
    private var existingTitleLabel: NSTextField?
    private var existingDetailLabel: NSTextField?
    private var existingNewerPill: NSTextField?
    private var applyRemainingCheckBox: NSButton?
    private var policyNoteLabel: NSTextField!
    private var keepBothButton: NSButton!
    private var skipButton: NSButton?
    private var replaceButton: NSButton?
    private var cancelButton: NSButton!
    private var settingsObserver: NSObjectProtocol?

    static func resolve(
        _ conflict: SftpConflictInfo,
        totalCount: Int,
        allowApplyRemaining: Bool,
        in window: NSWindow?
    ) async -> SftpConflictResolution {
        let controller = SftpConflictSheetController(
            conflict: conflict,
            totalCount: totalCount,
            allowApplyRemaining: allowApplyRemaining
        )
        guard let sheet = controller.window else {
            return SftpConflictResolution(choice: .cancel, applyToRemaining: false)
        }
        _ = await SftpSheetTheme.presentModal(sheet, in: window)
        return controller.resolution
    }

    init(conflict: SftpConflictInfo, totalCount: Int, allowApplyRemaining: Bool) {
        self.conflict = conflict
        self.totalCount = max(1, totalCount)
        self.allowApplyRemaining = allowApplyRemaining && conflict.remainingCount > 0

        let title = uiText("An item with that name already exists.")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 280),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("SftpConflictDialog")
        window.setAccessibilityLabel(title)
        super.init(window: window)
        buildContent()
        applyTheme()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applyTheme() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    private func buildContent() {
        guard let window, let root = window.contentView else { return }

        let positionPrefix = totalCount > 1 ? "\(conflict.index + 1) / \(totalCount)   " : ""
        headerLabel = SftpSheetTheme.makeLabel(positionPrefix + conflict.name, font: Typography.title(15), color: Palette.text, wrapping: true)

        var stackViews: [NSView] = [headerLabel]

        // Incoming vs Existing comparison card with whole-second SFTP v3 Newer badge
        if let incoming = conflict.incoming, let existing = conflict.existing {
            let incomingSec = Int64(incoming.modifiedUTC.timeIntervalSince1970)
            let existingSec = Int64(existing.modifiedUTC.timeIntervalSince1970)
            let incomingNewer = incomingSec > existingSec
            let existingNewer = existingSec > incomingSec

            let card = SftpThemedView()
            card.cornerRadius = Metrics.smallRadius
            card.borderWidth = 1
            incomingCard = card

            func makeVersionRow(
                caption: String,
                stamp: SftpVersionStamp,
                isNewer: Bool
            ) -> (NSStackView, NSTextField, NSTextField, NSTextField?) {
                let title = SftpSheetTheme.makeLabel(caption, font: Typography.sectionHeader, color: Palette.muted)
                let detailStr = "\(Format.bytes(max(0, stamp.size))) · \(SftpUIFormat.fullDateTime(stamp.modifiedUTC))"
                let detail = SftpSheetTheme.makeLabel(detailStr, font: Typography.listSecondary(.small), color: Palette.text, wrapping: true)

                var topRowViews: [NSView] = [title]
                var pill: NSTextField?
                if isNewer {
                    let badge = NSTextField(labelWithString: " \(uiText("Newer")) ")
                    badge.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
                    badge.wantsLayer = true
                    badge.layer?.cornerRadius = 4
                    badge.setAccessibilityLabel(uiText("Newer"))
                    pill = badge
                    topRowViews.append(badge)
                }
                topRowViews.append(NSView())
                let topRow = NSStackView(views: topRowViews)
                topRow.orientation = .horizontal
                topRow.spacing = Metrics.xs
                topRow.alignment = .centerY

                let col = NSStackView(views: [topRow, detail])
                col.orientation = .vertical
                col.alignment = .leading
                col.spacing = 2
                detail.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
                return (col, title, detail, pill)
            }

            let inLabel = tr("Incoming", "원본 파일", "传入", "転送元")
            let exLabel = tr("Existing", "기존 파일", "已有", "既存")
            let (inRow, inT, inD, inPill) = makeVersionRow(caption: inLabel, stamp: incoming, isNewer: incomingNewer)
            let (exRow, exT, exD, exPill) = makeVersionRow(caption: exLabel, stamp: existing, isNewer: existingNewer)
            incomingTitleLabel = inT
            incomingDetailLabel = inD
            incomingNewerPill = inPill
            existingTitleLabel = exT
            existingDetailLabel = exD
            existingNewerPill = exPill

            let cardStack = NSStackView(views: [inRow, exRow])
            cardStack.orientation = .vertical
            cardStack.alignment = .leading
            cardStack.spacing = Metrics.s
            cardStack.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(cardStack)
            NSLayoutConstraint.activate([
                cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
                inRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
                exRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor)
            ])
            stackViews.append(card)
        }

        let bodyMessage: String
        if let backupName = conflict.backupName,
           let incoming = conflict.incoming,
           let existing = conflict.existing {
            func describe(_ stamp: SftpVersionStamp, other: SftpVersionStamp) -> String {
                let newer = Int64(stamp.modifiedUTC.timeIntervalSince1970) > Int64(other.modifiedUTC.timeIntervalSince1970)
                return Format.bytes(max(0, stamp.size)) + " · " + SftpUIFormat.fullDateTime(stamp.modifiedUTC)
                    + (newer ? " · " + uiText("Newer") : "")
            }
            bodyMessage = uiText(
                "Incoming: {0}\nExisting: {1}\n\nBack up and replace: save the old file as {2}.\nKeep both: save the new file as {3}.",
                describe(incoming, other: existing),
                describe(existing, other: incoming),
                backupName,
                conflict.alternativeName
            )
        } else {
            bodyMessage = uiText(
                "{0} already exists. Keep both to save the incoming item as {1}.",
                conflict.name,
                conflict.alternativeName
            )
        }

        messageLabel = SftpSheetTheme.makeLabel(bodyMessage, font: Typography.list(.medium), color: Palette.text, wrapping: true)
        stackViews.append(messageLabel)

        if allowApplyRemaining {
            let checkbox = NSButton(
                checkboxWithTitle: uiText("Apply Keep both or Skip to remaining file conflicts"),
                target: self,
                action: #selector(applyRemainingChanged(_:))
            )
            checkbox.font = Typography.list(.medium)
            checkbox.setAccessibilityIdentifier("TransferApplyRemaining")
            applyRemainingCheckBox = checkbox
            stackViews.append(checkbox)
        }

        policyNoteLabel = SftpSheetTheme.makeLabel(
            uiText("Originals are kept. You will be asked before any replacement."),
            font: Typography.list(.small),
            color: Palette.muted,
            wrapping: true
        )
        stackViews.append(policyNoteLabel)

        // Buttons: [Back up and replace (files only)] [Keep both] [Skip this item (when >1)] [Cancel transfer]
        cancelButton = SftpSheetTheme.makeButton(uiText("Cancel transfer"), target: self, action: #selector(cancelTransfer(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("TransferCancelConflict")

        keepBothButton = SftpSheetTheme.makeButton(uiText("Keep both"), target: self, action: #selector(keepBoth(_:)), tone: .primary)
        keepBothButton.keyEquivalent = "\r"
        keepBothButton.setAccessibilityIdentifier("TransferKeepBoth")

        var buttonViews: [NSView] = [NSView()]
        if conflict.isFileReplaceable {
            let replace = SftpSheetTheme.makeButton(uiText("Back up and replace"), target: self, action: #selector(backupAndReplace(_:)))
            replace.setAccessibilityIdentifier("TransferReplace")
            replaceButton = replace
            buttonViews.append(replace)
        }
        if totalCount > 1 || conflict.remainingCount > 0 {
            let skip = SftpSheetTheme.makeButton(uiText("Skip this item"), target: self, action: #selector(skipItem(_:)))
            skip.setAccessibilityIdentifier("TransferSkip")
            skipButton = skip
            buttonViews.append(skip)
        }
        buttonViews.append(cancelButton)
        buttonViews.append(keepBothButton)

        let buttons = NSStackView(views: buttonViews)
        buttons.orientation = .horizontal
        buttons.spacing = Metrics.s
        buttons.alignment = .centerY
        stackViews.append(buttons)

        let stack = NSStackView(views: stackViews)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Metrics.s
        stack.setCustomSpacing(Metrics.m, after: policyNoteLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalToConstant: 492),
            headerLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            policyNoteLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        incomingCard?.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        window.initialFirstResponder = keepBothButton
        window.layoutIfNeeded()
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        headerLabel.textColor = Palette.text
        messageLabel.textColor = Palette.text
        policyNoteLabel.textColor = Palette.muted
        incomingCard?.fillColor = Palette.surface
        incomingCard?.borderColor = Palette.border
        incomingTitleLabel?.textColor = Palette.muted
        incomingDetailLabel?.textColor = Palette.text
        existingTitleLabel?.textColor = Palette.muted
        existingDetailLabel?.textColor = Palette.text
        for pill in [incomingNewerPill, existingNewerPill].compactMap({ $0 }) {
            pill.textColor = Palette.accent
            pill.layer?.backgroundColor = Palette.selected.cgColor
        }
        SftpSheetTheme.styleButton(keepBothButton, tone: .primary)
    }

    @objc private func applyRemainingChanged(_ sender: Any?) {
        let checked = applyRemainingCheckBox?.state == .on
        replaceButton?.isEnabled = !checked
        policyNoteLabel.stringValue = uiText(
            checked ? "Only individual files can be replaced."
                : "Originals are kept. You will be asked before any replacement."
        )
    }

    @objc private func keepBoth(_ sender: Any?) {
        resolution = SftpConflictResolution(
            choice: .keepBoth,
            applyToRemaining: applyRemainingCheckBox?.state == .on
        )
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    @objc private func skipItem(_ sender: Any?) {
        resolution = SftpConflictResolution(
            choice: .skip,
            applyToRemaining: applyRemainingCheckBox?.state == .on
        )
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    @objc private func backupAndReplace(_ sender: Any?) {
        guard applyRemainingCheckBox?.state != .on else { return }
        resolution = SftpConflictResolution(choice: .backupAndReplace, applyToRemaining: false)
        SftpSheetTheme.dismiss(window, response: .OK)
    }

    @objc private func cancelTransfer(_ sender: Any?) {
        resolution = SftpConflictResolution(choice: .cancel, applyToRemaining: false)
        SftpSheetTheme.dismiss(window, response: .cancel)
    }
}

// MARK: - Main Transfer Sheet Controller

@MainActor
final class SftpTransferSheetController: NSWindowController, NSWindowDelegate {
    private enum Phase { case confirm, running, cancelling, finished }

    private let initialRequest: SftpTransferRequest
    private let targetPaneNumber: Int?
    private let initialSizeEstimate: Int64?
    private weak var workspace: (any SftpWorkspaceProviding)?

    private var phase: Phase = .confirm
    private var remainingPaths: [String]
    private var cumulativeTransferred = 0
    private var cumulativeSkipped = 0
    private var latestKnownTotalItems = 0
    private var anyCreatedDestinationFolder = false
    private var startedCopyTime: CFTimeInterval?
    private var appliedRemainingChoice: SftpConflictChoice?
    private var resultIsError = false
    private var transferTask: Task<Void, Never>?
    private var finalSummary = SftpTransferSummary()
    private var settingsObserver: NSObjectProtocol?

    // UI Elements
    private let summaryCard = SftpThemedView()
    private var fromKeyLabel: NSTextField!
    private var fromEndpointLabel: NSTextField!
    private var fromPathLabel: NSTextField!
    private var toKeyLabel: NSTextField!
    private var toEndpointLabel: NSTextField!
    private var toPathLabel: NSTextField!
    private var itemsKeyLabel: NSTextField!
    private var itemsValueLabel: NSTextField!
    private var policyLabel: NSTextField!

    private let progressStack = NSStackView()
    private var statusLabel: NSTextField!
    private var progressBar: SftpTransferProgressBar!
    private var detailLabel: NSTextField!
    private var rateLabel: NSTextField!

    private let resultStack = NSStackView()
    private var resultMessageLabel: NSTextField!
    private var partialNoteLabel: NSTextField!

    private var actionButton: NSButton!
    private var retryButton: NSButton!
    private var cancelButton: NSButton!
    private var closeButton: NSButton!

    static func present(
        request: SftpTransferRequest,
        targetPane: Int? = nil,
        sizeEstimate: Int64? = nil,
        workspace: (any SftpWorkspaceProviding)? = nil,
        in window: NSWindow,
        onComplete: ((SftpTransferSummary) -> Void)? = nil
    ) {
        let controller = SftpTransferSheetController(
            request: request,
            targetPane: targetPane,
            sizeEstimate: sizeEstimate,
            workspace: workspace ?? AppServices.shared?.sftp
        )
        guard let sheet = controller.window else { return }
        SftpSheetTheme.applyAppearance(to: sheet)
        window.beginSheet(sheet) { [controller] _ in
            onComplete?(controller.finalSummary)
        }
        controller.estimateLocalSizeIfNeeded()
    }

    static func run(
        request: SftpTransferRequest,
        targetPane: Int? = nil,
        sizeEstimate: Int64? = nil,
        workspace: (any SftpWorkspaceProviding)? = nil,
        in window: NSWindow?
    ) async -> SftpTransferSummary {
        let controller = SftpTransferSheetController(
            request: request,
            targetPane: targetPane,
            sizeEstimate: sizeEstimate,
            workspace: workspace ?? AppServices.shared?.sftp
        )
        guard let sheet = controller.window else { return SftpTransferSummary(cancelled: true) }
        controller.estimateLocalSizeIfNeeded()
        _ = await SftpSheetTheme.presentModal(sheet, in: window)
        return controller.finalSummary
    }

    init(
        request: SftpTransferRequest,
        targetPane: Int? = nil,
        sizeEstimate: Int64? = nil,
        workspace: (any SftpWorkspaceProviding)? = nil
    ) {
        self.initialRequest = request
        self.targetPaneNumber = targetPane
        self.initialSizeEstimate = sizeEstimate
        self.workspace = workspace ?? AppServices.shared?.sftp
        self.remainingPaths = request.sourcePaths

        let title = Self.title(for: request)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 516, height: 248),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.setAccessibilityIdentifier("SftpTransferDialog")
        window.setAccessibilityLabel(title)
        super.init(window: window)
        window.delegate = self

        buildContent()
        applyTheme()

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applyTheme() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        transferTask?.cancel()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    // MARK: - Build UI

    private func buildContent() {
        guard let window, let root = window.contentView else { return }

        summaryCard.cornerRadius = Metrics.smallRadius
        summaryCard.borderWidth = 1

        let sourceEndpoint = Self.endpointLabel(alias: initialRequest.sourceAlias)
        let sourceSummary = Self.sourcePathSummary(sourceAlias: initialRequest.sourceAlias, paths: initialRequest.sourcePaths)
        let sourceTooltip = initialRequest.sourcePaths.count <= 1
            ? sourceSummary
            : initialRequest.sourcePaths.prefix(20).joined(separator: "\n") + (initialRequest.sourcePaths.count > 20 ? "\n…" : "")

        var destEndpoint = Self.endpointLabel(alias: initialRequest.destinationAlias)
        if let pane = targetPaneNumber {
            destEndpoint += " · " + uiText("Pane {0}", String(pane))
        }
        var targetPath = initialRequest.destinationDirectory
        if initialRequest.sourcePaths.count == 1, let only = initialRequest.sourcePaths.first {
            let leaf = initialRequest.sourceAlias == nil
                ? URL(fileURLWithPath: only).lastPathComponent
                : SftpPath.leaf(only)
            if !leaf.isEmpty {
                if initialRequest.destinationAlias == nil {
                    targetPath = URL(fileURLWithPath: initialRequest.destinationDirectory)
                        .appendingPathComponent(leaf).path
                } else {
                    targetPath = (try? SftpPath.join(initialRequest.destinationDirectory, leaf)) ?? initialRequest.destinationDirectory
                }
            }
        }

        var itemsText = initialRequest.sourcePaths.count == 1
            ? uiText("1 item")
            : uiText("{0} items", String(initialRequest.sourcePaths.count))
        if let bytes = initialSizeEstimate {
            itemsText += " · " + Format.bytes(max(0, bytes))
        }

        fromKeyLabel = SftpSheetTheme.makeLabel(uiText("From"), color: Palette.muted)
        fromEndpointLabel = SftpSheetTheme.makeLabel(sourceEndpoint, font: NSFont.systemFont(ofSize: 13, weight: .semibold), color: Palette.text, wrapping: true)
        fromEndpointLabel.setAccessibilityIdentifier("TransferFromEndpoint")
        fromPathLabel = SftpSheetTheme.makeLabel(SftpUIFormat.compactPath(sourceSummary, maxChars: 62), color: Palette.text, wrapping: true)
        fromPathLabel.maximumNumberOfLines = 4
        fromPathLabel.toolTip = sourceTooltip
        fromPathLabel.setAccessibilityIdentifier("TransferFromPath")

        toKeyLabel = SftpSheetTheme.makeLabel(uiText("To"), color: Palette.muted)
        toEndpointLabel = SftpSheetTheme.makeLabel(destEndpoint, font: NSFont.systemFont(ofSize: 13, weight: .semibold), color: Palette.text, wrapping: true)
        toEndpointLabel.setAccessibilityIdentifier("TransferToEndpoint")
        toPathLabel = SftpSheetTheme.makeLabel(SftpUIFormat.compactPath(targetPath, maxChars: 62), color: Palette.text, wrapping: true)
        toPathLabel.maximumNumberOfLines = 4
        toPathLabel.toolTip = targetPath
        toPathLabel.setAccessibilityIdentifier("TransferToPath")

        itemsKeyLabel = SftpSheetTheme.makeLabel(uiText("Items"), color: Palette.muted)
        itemsValueLabel = SftpSheetTheme.makeLabel(itemsText, color: Palette.text, wrapping: true)
        itemsValueLabel.setAccessibilityIdentifier("TransferItems")

        let fromCol = NSStackView(views: [fromEndpointLabel, fromPathLabel])
        fromCol.orientation = .vertical
        fromCol.alignment = .leading
        fromCol.spacing = 2
        let toCol = NSStackView(views: [toEndpointLabel, toPathLabel])
        toCol.orientation = .vertical
        toCol.alignment = .leading
        toCol.spacing = 2

        let cardGrid = NSGridView(views: [
            [fromKeyLabel, fromCol],
            [toKeyLabel, toCol],
            [itemsKeyLabel, itemsValueLabel]
        ])
        cardGrid.rowSpacing = Metrics.s
        cardGrid.columnSpacing = 14
        cardGrid.column(at: 0).xPlacement = .leading
        cardGrid.column(at: 1).xPlacement = .fill
        cardGrid.rowAlignment = .firstBaseline
        cardGrid.translatesAutoresizingMaskIntoConstraints = false
        summaryCard.addSubview(cardGrid)
        NSLayoutConstraint.activate([
            cardGrid.leadingAnchor.constraint(equalTo: summaryCard.leadingAnchor, constant: 12),
            cardGrid.trailingAnchor.constraint(equalTo: summaryCard.trailingAnchor, constant: -12),
            cardGrid.topAnchor.constraint(equalTo: summaryCard.topAnchor, constant: 10),
            cardGrid.bottomAnchor.constraint(equalTo: summaryCard.bottomAnchor, constant: -10),
            fromEndpointLabel.widthAnchor.constraint(lessThanOrEqualTo: fromCol.widthAnchor),
            fromPathLabel.widthAnchor.constraint(lessThanOrEqualTo: fromCol.widthAnchor),
            toEndpointLabel.widthAnchor.constraint(lessThanOrEqualTo: toCol.widthAnchor),
            toPathLabel.widthAnchor.constraint(lessThanOrEqualTo: toCol.widthAnchor)
        ])

        policyLabel = SftpSheetTheme.makeLabel(
            uiText("Originals are kept. You will be asked before any replacement."),
            font: Typography.list(.small),
            color: Palette.muted,
            wrapping: true
        )
        policyLabel.setAccessibilityIdentifier("TransferPolicyNote")

        // Progress panel (hidden during confirm)
        statusLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.medium), color: Palette.text)
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.setAccessibilityIdentifier("TransferStatus")

        progressBar = SftpTransferProgressBar(accessibilityLabel: uiText("Transfer progress"))
        progressBar.setAccessibilityIdentifier("TransferProgressBar")

        detailLabel = SftpSheetTheme.makeLabel("", font: Typography.listSecondary(.small), color: Palette.muted)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setAccessibilityIdentifier("TransferDetail")

        rateLabel = SftpSheetTheme.makeLabel("", font: Typography.listSecondary(.small), color: Palette.muted)
        rateLabel.isHidden = true
        rateLabel.setAccessibilityIdentifier("TransferRate")

        progressStack.orientation = .vertical
        progressStack.alignment = .leading
        progressStack.spacing = 4
        progressStack.addArrangedSubview(statusLabel)
        progressStack.addArrangedSubview(progressBar)
        progressStack.addArrangedSubview(detailLabel)
        progressStack.addArrangedSubview(rateLabel)
        progressStack.isHidden = true

        // Result / error panel (hidden initially)
        resultMessageLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.medium), color: Palette.errorText, wrapping: true)
        resultMessageLabel.setAccessibilityIdentifier("TransferErrorMessage")
        partialNoteLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.small), color: Palette.muted, wrapping: true)
        partialNoteLabel.isHidden = true
        partialNoteLabel.setAccessibilityIdentifier("TransferPartialNote")

        resultStack.orientation = .vertical
        resultStack.alignment = .leading
        resultStack.spacing = 6
        resultStack.addArrangedSubview(resultMessageLabel)
        resultStack.addArrangedSubview(partialNoteLabel)
        resultStack.isHidden = true

        // Action buttons
        let copyActionTitle = Self.actionButtonTitle(for: initialRequest)
        actionButton = SftpSheetTheme.makeButton(copyActionTitle, target: self, action: #selector(startTransferClicked(_:)), tone: .primary)
        actionButton.keyEquivalent = "\r"
        actionButton.toolTip = targetPath
        actionButton.setAccessibilityIdentifier("TransferCopy")

        retryButton = SftpSheetTheme.makeButton(uiText("Retry"), target: self, action: #selector(retryClicked(_:)), tone: .primary)
        retryButton.isHidden = true
        retryButton.setAccessibilityIdentifier("TransferRetry")

        cancelButton = SftpSheetTheme.makeButton(uiText("Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityIdentifier("TransferCancel")

        closeButton = SftpSheetTheme.makeButton(uiText("Close"), target: self, action: #selector(closeClicked(_:)))
        closeButton.isHidden = true
        closeButton.setAccessibilityIdentifier("TransferClose")

        let buttons = NSStackView(views: [NSView(), cancelButton, closeButton, retryButton, actionButton])
        buttons.orientation = .horizontal
        buttons.spacing = Metrics.s
        buttons.alignment = .centerY

        let rootStack = NSStackView(views: [summaryCard, policyLabel, progressStack, resultStack, buttons])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = Metrics.m
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            rootStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            rootStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            rootStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            rootStack.widthAnchor.constraint(equalToConstant: 480),
            summaryCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            policyLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            progressStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: progressStack.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: progressStack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: progressStack.widthAnchor),
            rateLabel.widthAnchor.constraint(equalTo: progressStack.widthAnchor),
            resultStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            resultMessageLabel.widthAnchor.constraint(equalTo: resultStack.widthAnchor),
            partialNoteLabel.widthAnchor.constraint(equalTo: resultStack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])

        window.initialFirstResponder = actionButton
        window.layoutIfNeeded()
    }

    private func applyTheme() {
        guard let window else { return }
        SftpSheetTheme.applyAppearance(to: window)
        summaryCard.fillColor = Palette.surface
        summaryCard.borderColor = Palette.border
        for muted in [fromKeyLabel, toKeyLabel, itemsKeyLabel, policyLabel, detailLabel, rateLabel, partialNoteLabel] {
            muted?.textColor = Palette.muted
        }
        for primary in [fromEndpointLabel, fromPathLabel, toEndpointLabel, toPathLabel, itemsValueLabel, statusLabel] {
            primary?.textColor = Palette.text
        }
        progressBar.needsDisplay = true
        resultMessageLabel.textColor = resultIsError ? Palette.errorText : Palette.text
        SftpSheetTheme.styleButton(actionButton, tone: .primary)
        SftpSheetTheme.styleButton(retryButton, tone: .primary)
    }

    private func estimateLocalSizeIfNeeded() {
        guard initialRequest.sourceAlias == nil, initialSizeEstimate == nil else { return }
        let paths = initialRequest.sourcePaths
        Task { @MainActor [weak self] in
            let computed: Int64? = await Task.detached(priority: .utility) {
                var total: Int64 = 0
                let fm = FileManager.default
                for path in paths {
                    guard let attrs = try? fm.attributesOfItem(atPath: path),
                          let type = attrs[.type] as? FileAttributeType,
                          type == .typeRegular,
                          let size = (attrs[.size] as? NSNumber)?.int64Value,
                          size >= 0 else {
                        return nil
                    }
                    let (sum, overflow) = total.addingReportingOverflow(size)
                    if overflow { return nil }
                    total = sum
                }
                return total
            }.value
            guard let self, self.phase == .confirm, let computed else { return }
            let countText = paths.count == 1 ? uiText("1 item") : uiText("{0} items", String(paths.count))
            self.itemsValueLabel.stringValue = countText + " · " + Format.bytes(computed)
        }
    }

    // MARK: - Transfer Execution

    @objc private func startTransferClicked(_ sender: Any?) {
        runTransfer()
    }

    @objc private func retryClicked(_ sender: Any?) {
        runTransfer()
    }

    private func runTransfer() {
        guard phase == .confirm || phase == .finished else { return }
        guard let workspace else {
            showResult(
                message: uiText("The server connection was closed."),
                isError: true,
                canRetry: false,
                succeededWithSkips: false
            )
            return
        }

        phase = .running
        startedCopyTime = nil
        actionButton.isHidden = true
        retryButton.isHidden = true
        closeButton.isHidden = true
        cancelButton.isHidden = false
        cancelButton.isEnabled = true
        cancelButton.keyEquivalent = "\u{1b}"
        resultStack.isHidden = true
        progressStack.isHidden = false
        statusLabel.stringValue = uiText("Preparing transfer...")
        detailLabel.stringValue = uiText("Checking files and folders...")
        rateLabel.isHidden = true
        progressBar.setProgress(nil, indeterminate: true)
        window?.makeFirstResponder(cancelButton)

        let batchRequest = SftpTransferRequest(
            sourceAlias: initialRequest.sourceAlias,
            sourcePaths: remainingPaths,
            destinationAlias: initialRequest.destinationAlias,
            destinationDirectory: initialRequest.destinationDirectory,
            direction: initialRequest.direction
        )

        let totalOriginal = initialRequest.sourcePaths.count
        transferTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let summary = await workspace.transfer(
                batchRequest,
                progress: { [weak self] update in
                    Task { @MainActor [weak self] in
                        self?.applyProgress(update)
                    }
                },
                resolveConflict: { [weak self] conflict in
                    guard let self else {
                        return SftpConflictResolution(choice: .cancel, applyToRemaining: false)
                    }
                    if let remembered = self.appliedRemainingChoice, conflict.isFileReplaceable {
                        return SftpConflictResolution(choice: remembered, applyToRemaining: true)
                    }
                    let choice = await SftpConflictSheetController.resolve(
                        conflict,
                        totalCount: totalOriginal,
                        allowApplyRemaining: self.appliedRemainingChoice == nil,
                        in: self.window
                    )
                    if choice.applyToRemaining && (choice.choice == .keepBoth || choice.choice == .skip) {
                        self.appliedRemainingChoice = choice.choice
                    }
                    return choice
                }
            )
            self.handleTransferCompletion(summary)
        }
    }

    private func applyProgress(_ update: SftpTransferProgress) {
        guard phase == .running else { return }
        if update.isScanning {
            statusLabel.stringValue = update.currentName.isEmpty ? uiText("Preparing transfer...") : update.currentName
            detailLabel.stringValue = uiText("Checking files and folders...")
            rateLabel.isHidden = true
            progressBar.setProgress(nil, indeterminate: true)
            return
        }

        statusLabel.stringValue = update.currentName
        let pct = update.percentage
        progressBar.setProgress(pct, indeterminate: false)

        let shownDone = cumulativeTransferred + update.completedItems
        let shownTotal = cumulativeTransferred + update.totalItems
        if shownTotal > 0 { latestKnownTotalItems = max(latestKnownTotalItems, shownTotal) }
        let itemsPart = shownTotal > 0 ? uiText("{0} of {1} items", String(shownDone), String(shownTotal)) : ""

        if let totalBytes = update.totalBytes, totalBytes > 0 {
            let bytesPart = uiText(
                "{0} / {1} ({2}%)",
                Format.bytes(max(0, update.bytesTransferred)),
                Format.bytes(totalBytes),
                String(pct ?? 0)
            )
            detailLabel.stringValue = itemsPart.isEmpty ? bytesPart : "\(bytesPart)  ·  \(itemsPart)"

            if startedCopyTime == nil {
                startedCopyTime = CACurrentMediaTime()
                let count = remainingPaths.count == 1 ? uiText("1 item") : uiText("{0} items", String(remainingPaths.count))
                itemsValueLabel.stringValue = count + " · " + Format.bytes(totalBytes)
            }
            if let started = startedCopyTime {
                let elapsed = CACurrentMediaTime() - started
                if elapsed >= 0.5 && update.bytesTransferred > 0 && update.bytesTransferred < totalBytes {
                    let rate = Double(update.bytesTransferred) / elapsed
                    let remainingSec = Double(totalBytes - update.bytesTransferred) / max(1, rate)
                    let remainingText: String
                    if remainingSec <= 1 {
                        remainingText = uiText("1 second")
                    } else if remainingSec < 60 {
                        remainingText = uiText("{0} seconds", String(Int(ceil(remainingSec))))
                    } else if remainingSec <= 60 {
                        remainingText = uiText("1 minute")
                    } else {
                        remainingText = uiText("{0} minutes", String(Int(ceil(remainingSec / 60.0))))
                    }
                    rateLabel.stringValue = uiText(
                        "{0}/s · about {1} remaining",
                        Format.bytes(Int64(max(1, rate))),
                        remainingText
                    )
                    rateLabel.isHidden = false
                } else {
                    rateLabel.isHidden = true
                }
            }
        } else {
            detailLabel.stringValue = itemsPart
            rateLabel.isHidden = true
        }
    }

    private func handleTransferCompletion(_ summary: SftpTransferSummary) {
        transferTask = nil
        cumulativeTransferred += summary.transferredCount
        cumulativeSkipped += summary.skippedCount
        anyCreatedDestinationFolder = anyCreatedDestinationFolder || summary.createdDestinationFolder

        var aggregated = summary
        aggregated.transferredCount = cumulativeTransferred
        aggregated.skippedCount = cumulativeSkipped
        aggregated.createdDestinationFolder = anyCreatedDestinationFolder
        finalSummary = aggregated

        if let destAlias = initialRequest.destinationAlias,
           (cumulativeTransferred > 0 || anyCreatedDestinationFolder) {
            workspace?.checkFolder(alias: destAlias, path: initialRequest.destinationDirectory, changed: true)
        }

        if summary.succeeded {
            if cumulativeSkipped > 0 {
                showResult(
                    message: uiText("Transferred {0} · Skipped {1}", String(cumulativeTransferred), String(cumulativeSkipped)),
                    isError: false,
                    canRetry: false,
                    succeededWithSkips: true
                )
            } else {
                phase = .finished
                SftpSheetTheme.dismiss(window, response: .OK)
            }
            return
        }

        if summary.cancelled || phase == .cancelling {
            if cumulativeTransferred == 0 && !anyCreatedDestinationFolder {
                phase = .finished
                SftpSheetTheme.dismiss(window, response: .cancel)
                return
            }
            showResult(
                message: uiText("Transfer cancelled."),
                isError: false,
                canRetry: false,
                succeededWithSkips: false
            )
            return
        }

        if !summary.retryablePaths.isEmpty {
            remainingPaths = summary.retryablePaths
        }
        let canRetry = !summary.retryablePaths.isEmpty && !summary.nonRetryableFailure
        var message = Self.localizedErrorMessage(summary.errorMessage)
        if !summary.backupPaths.isEmpty {
            let backupList = summary.backupPaths.map { uiText("Backup: {0}", $0) }.joined(separator: "\n")
            message += "\n" + backupList + "\n\n" + uiText("To save a separate copy, transfer again and choose Keep both.")
        }
        showResult(message: message, isError: true, canRetry: canRetry, succeededWithSkips: false)
    }

    private func showResult(message: String, isError: Bool, canRetry: Bool, succeededWithSkips: Bool) {
        phase = .finished
        resultIsError = isError
        progressStack.isHidden = true
        progressBar.setProgress(nil, indeterminate: false)
        resultStack.isHidden = false
        resultMessageLabel.stringValue = message
        resultMessageLabel.textColor = isError ? Palette.errorText : Palette.text
        resultMessageLabel.setAccessibilityLabel(message)

        if succeededWithSkips {
            partialNoteLabel.isHidden = true
        } else if cumulativeTransferred > 0 && latestKnownTotalItems > 0 {
            partialNoteLabel.stringValue = uiText(
                "{0} of {1} items were already copied. Original files were not changed.",
                String(cumulativeTransferred),
                String(latestKnownTotalItems)
            )
            partialNoteLabel.isHidden = false
        } else if anyCreatedDestinationFolder {
            partialNoteLabel.stringValue = uiText("A destination folder was created before the transfer stopped. Original files were not changed.")
            partialNoteLabel.isHidden = false
        } else {
            partialNoteLabel.isHidden = true
        }

        actionButton.isHidden = true
        cancelButton.isHidden = true
        closeButton.isHidden = false
        closeButton.isEnabled = true
        closeButton.tag = succeededWithSkips ? 1 : 0
        retryButton.isHidden = !canRetry
        retryButton.isEnabled = canRetry

        if canRetry {
            retryButton.keyEquivalent = "\r"
            closeButton.keyEquivalent = "\u{1b}"
            window?.makeFirstResponder(retryButton)
        } else {
            retryButton.keyEquivalent = ""
            closeButton.keyEquivalent = "\r"
            window?.makeFirstResponder(closeButton)
        }
    }

    @objc private func cancelClicked(_ sender: Any?) {
        switch phase {
        case .confirm:
            finalSummary = SftpTransferSummary(cancelled: true)
            SftpSheetTheme.dismiss(window, response: .cancel)
        case .running:
            beginCancelling()
        case .cancelling, .finished:
            break
        }
    }

    private func beginCancelling() {
        phase = .cancelling
        cancelButton.isEnabled = false
        statusLabel.stringValue = uiText("Cancelling and cleaning up...")
        detailLabel.stringValue = ""
        rateLabel.isHidden = true
        progressBar.setProgress(nil, indeterminate: true)
        transferTask?.cancel()
        if let src = initialRequest.sourceAlias {
            workspace?.cancelPendingOperation(alias: src)
        }
        if let dst = initialRequest.destinationAlias {
            workspace?.cancelPendingOperation(alias: dst)
        }
    }

    @objc private func closeClicked(_ sender: Any?) {
        guard phase == .finished else { return }
        SftpSheetTheme.dismiss(window, response: closeButton.tag == 1 ? .OK : .cancel)
    }

    override func cancelOperation(_ sender: Any?) {
        switch phase {
        case .confirm, .running:
            cancelClicked(sender)
        case .finished:
            closeClicked(sender)
        case .cancelling:
            break
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        switch phase {
        case .running:
            beginCancelling()
            return false
        case .cancelling:
            return false
        case .confirm, .finished:
            return true
        }
    }

    // MARK: - Formatting Helpers

    private static func title(for request: SftpTransferRequest) -> String {
        switch request.direction {
        case .upload: return uiText("Upload")
        case .download: return uiText("Download")
        case .serverToServer: return uiText("Copy between servers")
        case .sameServerCopy: return uiText("Copy")
        }
    }

    private static func endpointLabel(alias: String?) -> String {
        if let alias { return uiText("Server · {0}", alias) }
        return uiText("Local")
    }

    private static func actionButtonTitle(for request: SftpTransferRequest) -> String {
        let folder = request.destinationAlias == nil
            ? URL(fileURLWithPath: request.destinationDirectory).lastPathComponent
            : SftpPath.leaf(request.destinationDirectory)
        guard let destAlias = request.destinationAlias else {
            if !folder.isEmpty && folder.count < 21 {
                return uiText("Download to local · {0}", folder)
            }
            return uiText("Download to local")
        }
        var target = destAlias
        if !folder.isEmpty && destAlias.count + folder.count <= 24 {
            target += " · " + folder
        }
        return uiText(request.sourceAlias == nil ? "Upload to {0}" : "Copy to {0}", target)
    }

    private static func sourcePathSummary(sourceAlias: String?, paths: [String]) -> String {
        guard let first = paths.first else { return "" }
        if paths.count == 1 { return first }
        let names = paths.prefix(3).map { path in
            sourceAlias == nil ? URL(fileURLWithPath: path).lastPathComponent : SftpPath.leaf(path)
        }.joined(separator: " · ") + (paths.count > 3 ? " …" : "")

        func parentOf(_ path: String) -> String {
            sourceAlias == nil
                ? URL(fileURLWithPath: path).deletingLastPathComponent().path
                : SftpPath.parent(path)
        }
        let commonParent = parentOf(first)
        let sameParent = paths.allSatisfy { parentOf($0) == commonParent }
        if sameParent {
            return commonParent + "\n" + names
        }
        return paths.prefix(3).joined(separator: "\n") + (paths.count > 3 ? " …" : "")
    }

    private static func localizedErrorMessage(_ raw: String?) -> String {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return uiText("Transfer failed")
        }
        switch raw {
        case "An item with that name already exists.":
            return uiText("An item with that name already exists.")
        case "The file changed. Check both files again.":
            return uiText("The file changed. Check both files again.")
        case "Symbolic links are not supported.", "Symbolic links and reparse points are not supported.":
            return uiText("Remote links are not copied. Select regular files or folders.")
        case "Cannot copy into the server trash.":
            return uiText("Cannot copy into the server trash.")
        default:
            return raw
        }
    }
}
