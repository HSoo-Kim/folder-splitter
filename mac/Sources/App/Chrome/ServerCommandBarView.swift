import AppKit

/// Actions triggered by `ServerCommandBarView` (matching Windows `ExplorerPane.Servers.cs` + `ExplorerPane.ServerFiles.cs`).
enum ServerCommandAction: Equatable {
    case uploadFiles
    case uploadFolder
    case downloadToTarget
    case downloadToLocalFolder
    case restoreBatch
    case backToTrash
    case openSelection(newTab: Bool)
    case editAsText
    case newFolder
    case cut
    case copy
    case paste
    case copyPath
    case rename
    case moveToTrash
    case deletePermanently
    case undoDeletion
    case openFolderTrash
    case cancelPending
    case includeFolderInSearch
    case toggleDotfiles
    case refresh
}

/// Snapshot driving `ServerCommandBarView`.
struct ServerCommandBarState: Equatable {
    var alias: String = ""
    var remotePath: String = "/"
    var isConnected: Bool = false
    var inTrash: Bool = false
    var atTrashRoot: Bool = false
    var hasTrash: Bool = false
    var canRestoreBatch: Bool = false
    var hasSelection: Bool = false
    var hasTransferableSelection: Bool = false
    var selectionCount: Int = 0
    var selectedEntry: SftpEntry? = nil
    var selectedEditKind: SftpEditAppKind = .none
    var canEditSelectedAsText: Bool = false
    var canPurgeSelection: Bool = false
    var canPaste: Bool = false
    var canUndoDeletion: Bool = false
    var hasPendingChange: Bool = false
    var isPathInSearchScope: Bool = true
    var showDotfiles: Bool = false
    /// Target pane number (1–4) for cross-pane download/copy; 0 when no other pane is open.
    var copyTargetPane: Int = 0
    /// Target server alias when copying server-to-server; nil when target pane is local.
    var copyTargetAlias: String? = nil
    /// Target folder path shown in tooltip and compact folder label.
    var copyTargetPath: String = ""
    var filterText: String = ""
    var canUndoClose: Bool = false
    var canRedoClose: Bool = false
    var canCompare: Bool? = nil
}

@MainActor
protocol ServerCommandBarViewDelegate: AnyObject {
    func serverCommandBar(_ bar: ServerCommandBarView, didTrigger action: ServerCommandAction)
    func serverCommandBarDidRequestCompare(_ bar: ServerCommandBarView)
    func serverCommandBar(_ bar: ServerCommandBarView, didChangeFilter text: String)
    func serverCommandBarDidCommitFilter(_ bar: ServerCommandBarView)
    func serverCommandBarDidRequestUndoClose(_ bar: ServerCommandBarView)
    func serverCommandBarDidRequestRedoClose(_ bar: ServerCommandBarView)
}

extension ServerCommandBarViewDelegate {
    func serverCommandBar(_ bar: ServerCommandBarView, didTrigger action: ServerCommandAction) {}
    func serverCommandBarDidRequestCompare(_ bar: ServerCommandBarView) {
        NSApp.sendAction(#selector(PaneCommands.comparePanes(_:)), to: nil, from: bar)
    }
    func serverCommandBar(_ bar: ServerCommandBarView, didChangeFilter text: String) {}
    func serverCommandBarDidCommitFilter(_ bar: ServerCommandBarView) {}
    func serverCommandBarDidRequestUndoClose(_ bar: ServerCommandBarView) {
        NSApp.sendAction(#selector(PaneCommands.undoClosedTabInPane(_:)), to: nil, from: bar)
    }
    func serverCommandBarDidRequestRedoClose(_ bar: ServerCommandBarView) {
        NSApp.sendAction(#selector(PaneCommands.redoClosedTabInPane(_:)), to: nil, from: bar)
    }
}

/// Remote SFTP command bar matching Windows `ExplorerPane.Servers.cs` & `ExplorerPane.ServerFiles.cs`:
/// - Normal folder:
///   - `[↑ Upload ▾]` (Upload files… / Upload a folder…)
///   - `[↓ Download to local · {folder} / → Copy to {alias} · pane N ▾]` (Download to a local folder…)
///   - `[… Server file actions]`
/// - Trash mode:
///   - Replaces Upload with `[Restore batch]` (at trash root) or `[Back to trash]` (inside a batch)
/// - Compact labels when width < 360px
/// - Right-aligned `[Filter]` (collapsing to magnifier popover when narrow) + per-pane `[Undo/Redo close]`.
@MainActor
final class ServerCommandBarView: NSView {
    weak var delegate: ServerCommandBarViewDelegate?
    var paneNumber = 1 {
        didSet {
            setAccessibilityIdentifier(AccessibilityID.commandBar(paneNumber))
            filterBox.setAccessibilityIdentifier(AccessibilityID.filter(paneNumber))
        }
    }

    private(set) var state = ServerCommandBarState()
    private var explicitCanCompare: Bool?
    /// Enables or disables the Compare (`⇄`) button. Defaults to `state.isConnected && state.copyTargetPane > 0`
    /// unless overridden explicitly via this property or `ServerCommandBarState.canCompare`.
    var canCompare: Bool {
        get { explicitCanCompare ?? (state.canCompare ?? (state.isConnected && state.copyTargetPane > 0)) }
        set {
            explicitCanCompare = newValue
            compareButton.isEnabled = state.isConnected && newValue
        }
    }

    private let uploadButton = ChromeSplitButton()
    private let restoreButton = ChromeStripButton(symbol: "")
    private let downloadButton = ChromeSplitButton()
    private let actionsButton = ChromeStripButton(symbol: "ellipsis")
    private let compareButton = ChromeStripButton(symbol: "arrow.left.arrow.right")
    private let filterBox = ChromeFilterField()
    private let filterTrigger = ChromeStripButton(symbol: "magnifyingglass")
    private let undoClose = CloseHistoryButtonView(clockwise: false)
    private let redoClose = CloseHistoryButtonView(clockwise: true)

    private var leftRunRect: NSRect = .zero
    private var rightRunRect: NSRect = .zero
    private weak var activeFilterPopover: FilterPopoverController?
    private var settingsObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view in [uploadButton, restoreButton, downloadButton, actionsButton, compareButton, filterBox, filterTrigger, undoClose, redoClose] as [NSView] {
            addSubview(view)
        }

        uploadButton.onPrimaryPress = { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBar(self, didTrigger: .uploadFiles)
        }
        uploadButton.onDropDownPress = { [weak self] in self?.showUploadMenu() }

        restoreButton.onPress = { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBar(self, didTrigger: self.state.atTrashRoot ? .restoreBatch : .backToTrash)
        }

        downloadButton.onPrimaryPress = { [weak self] in
            guard let self else { return }
            let action: ServerCommandAction = self.state.copyTargetPane == 0 ? .downloadToLocalFolder : .downloadToTarget
            self.delegate?.serverCommandBar(self, didTrigger: action)
        }
        downloadButton.onDropDownPress = { [weak self] in self?.showDownloadMenu() }

        actionsButton.onPress = { [weak self] in self?.showServerActionsMenu() }
        compareButton.onPress = { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBarDidRequestCompare(self)
        }
        filterTrigger.onPress = { [weak self] in self?.presentFilterPopover() }

        filterBox.onChange = { [weak self] text in
            guard let self else { return }
            self.state.filterText = text
            self.delegate?.serverCommandBar(self, didChangeFilter: text)
        }
        filterBox.onCommit = { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBarDidCommitFilter(self)
        }

        undoClose.onPress = { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBarDidRequestUndoClose(self)
        }
        redoClose.onPress = { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBarDidRequestRedoClose(self)
        }

        restoreButton.isHidden = true
        filterTrigger.isHidden = true

        setAccessibilityRole(.toolbar)
        setAccessibilityIdentifier(AccessibilityID.commandBar(paneNumber))
        filterBox.setAccessibilityIdentifier(AccessibilityID.filter(paneNumber))

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshLabelsAndTooltips()
                self?.needsLayout = true
                self?.needsDisplay = true
                for sub in self?.subviews ?? [] { sub.needsDisplay = true }
            }
        }
        apply(state)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Metrics.commandBarHeight) }

    func apply(_ newState: ServerCommandBarState) {
        state = newState
        let connected = newState.isConnected
        let inTrash = newState.inTrash

        uploadButton.isHidden = inTrash
        uploadButton.isEnabled = connected && !inTrash

        restoreButton.isHidden = !inTrash
        restoreButton.isEnabled = connected && inTrash && (!newState.atTrashRoot || newState.canRestoreBatch)

        downloadButton.isEnabled = connected && newState.hasTransferableSelection
        actionsButton.isEnabled = connected
        if let stateCanCompare = newState.canCompare {
            explicitCanCompare = stateCanCompare
        }
        compareButton.isEnabled = connected && canCompare
        filterBox.isEnabled = connected
        filterTrigger.isEnabled = connected
        undoClose.isEnabled = newState.canUndoClose
        redoClose.isEnabled = newState.canRedoClose

        if filterBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != newState.filterText.trimmingCharacters(in: .whitespacesAndNewlines) {
            filterBox.setTextSilently(newState.filterText)
        }

        refreshLabelsAndTooltips()
        needsLayout = true
        needsDisplay = true
    }

    func focusFilter() {
        guard state.isConnected else { return }
        if !filterBox.isHidden {
            filterBox.focusAndSelectAll()
        } else {
            presentFilterPopover()
        }
    }

    private func refreshLabelsAndTooltips() {
        let displayPath = "sftp://\(state.alias)\(state.remotePath)"
        uploadButton.toolTip = "\(uiText("Upload files..."))\n\(displayPath)"
        uploadButton.setAccessibilityLabel(uiText("Upload"))

        let restoreTitle = uiText(state.atTrashRoot ? "Restore batch" : "Back to trash")
        restoreButton.title = restoreTitle
        let restoreTip = uiText(state.atTrashRoot ? "Restore to original folder" : "Back to trash")
        restoreButton.toolTip = restoreTip
        restoreButton.setAccessibilityLabel(restoreTip)

        let fullDownloadLabel = fullOutgoingLabel(compact: false)
        downloadButton.setAccessibilityLabel(fullDownloadLabel)
        if state.hasSelection && !state.hasTransferableSelection {
            downloadButton.toolTip = uiText("Remote links are not copied. Select regular files or folders.")
        } else if state.copyTargetPane == 0 {
            downloadButton.toolTip = uiText("Download to a local folder...")
        } else {
            downloadButton.toolTip = "\(fullDownloadLabel) (⌃⌥C)\n\(state.copyTargetPath)"
        }

        actionsButton.toolTip = MacShortcutText.adapt(uiText("Server file actions"))
        actionsButton.setAccessibilityLabel(uiText("Server file actions"))

        compareButton.toolTip = MacShortcutText.adapt(uiText("Compare with the other pane"))
        compareButton.setAccessibilityLabel(uiText("Compare with the other pane"))

        filterTrigger.toolTip = MacShortcutText.adapt(uiText("Filter this folder (Ctrl+F)"))
        filterTrigger.setAccessibilityLabel(uiText("Filter this folder"))
        filterBox.toolTip = MacShortcutText.adapt(uiText("Filter this folder (Ctrl+F)"))
        filterBox.updatePlaceholder(narrow: false, isRemote: true)

        undoClose.toolTip = MacShortcutText.adapt(uiText("Undo tab close in this pane"))
        undoClose.setAccessibilityLabel(uiText("Undo tab close in this pane"))
        redoClose.toolTip = MacShortcutText.adapt(uiText("Redo tab close in this pane"))
        redoClose.setAccessibilityLabel(uiText("Redo tab close in this pane"))
    }

    private func targetFolderLeaf() -> String {
        guard state.copyTargetPane > 0, state.copyTargetAlias == nil, !state.copyTargetPath.isEmpty else { return "" }
        let trimmed = state.copyTargetPath.hasSuffix("/") && state.copyTargetPath.count > 1
            ? String(state.copyTargetPath.dropLast()) : state.copyTargetPath
        return (trimmed as NSString).lastPathComponent
    }

    private func fullOutgoingLabel(compact: Bool) -> String {
        let pane = state.copyTargetPane
        if pane == 0 { return uiText("Download to local") }
        if let alias = state.copyTargetAlias {
            return uiText("Copy to {0} · pane {1}", alias, "\(pane)")
        }
        let folder = targetFolderLeaf()
        if !folder.isEmpty {
            return compact ? uiText("Download to pane {0}", folder) : uiText("Download to local · {0}", folder)
        }
        return uiText("Download to local pane {0}", "\(pane)")
    }

    // MARK: - Responsive Layout (Exact Windows `FitTransfers` Compact Rules < 360px)

    override func layout() {
        super.layout()
        let h: CGFloat = 24
        let y: CGFloat = floor((bounds.height - h) / 2)
        let padX: CGFloat = 6
        let gap: CGFloat = 6
        let compact = bounds.width < 360
        let dropArrowW: CGFloat = compact ? 15 : 20
        uploadButton.dropDownWidth = dropArrowW
        downloadButton.dropDownWidth = dropArrowW

        // Right-side Undo/Redo close history buttons.
        var rightX = bounds.width - padX
        redoClose.frame = NSRect(x: rightX - 24, y: y, width: 24, height: h)
        rightX -= 24
        undoClose.frame = NSRect(x: rightX - 24, y: y, width: 24, height: h)
        rightRunRect = NSRect(x: undoClose.frame.minX, y: y, width: redoClose.frame.maxX - undoClose.frame.minX, height: h)
        rightX = undoClose.frame.minX - gap

        // Compute dynamic incoming/outgoing text fitting `room`, matching Windows `FitTransfers`.
        let font = Typography.tabTitle
        func measure(_ s: String) -> CGFloat {
            ceil((s as NSString).size(withAttributes: [.font: font]).width)
        }

        let actionsW: CGFloat = 26
        let compareW: CGFloat = 26
        let minTriggerW: CGFloat = 26
        let fixedChrome: CGFloat = (compact ? 81 : 103) + actionsW + compareW + minTriggerW + rightRunRect.width + padX * 2 + gap
        let textRoom = max(0, bounds.width - fixedChrome)

        let upPrefix = compact ? "↑" : "↑ "
        let downPrefix = state.copyTargetAlias == nil ? (compact ? "↓" : "↓ ") : (compact ? "→" : "→ ")
        let arrowsW = measure(upPrefix + downPrefix)
        let labelRoom = max(0, textRoom - arrowsW)

        var incoming: String
        if state.inTrash {
            incoming = uiText(state.atTrashRoot ? "Restore batch" : "Back to trash")
        } else {
            incoming = uiText("Upload to {0}", state.alias)
        }
        var outgoing = fullOutgoingLabel(compact: compact)

        if measure(incoming) + measure(outgoing) > labelRoom {
            if state.copyTargetPane == 0 {
                outgoing = uiText("Download")
            } else if state.copyTargetAlias == nil {
                outgoing = uiText("Download to pane {0}", "\(state.copyTargetPane)")
            } else {
                outgoing = uiText("To pane {0}", "\(state.copyTargetPane)")
            }
        }
        downloadButton.title = downPrefix + outgoing

        if !state.inTrash {
            if measure(incoming) + measure(outgoing) > labelRoom {
                incoming = uiText("Upload")
            } else if state.remotePath != "/" {
                let leaf = SftpPath.leaf(state.remotePath)
                let separator = compact ? "·" : " · "
                let withFolder = uiText("Upload to {0}", "\(state.alias)\(separator)\(leaf)")
                if measure(withFolder) + measure(outgoing) <= labelRoom {
                    incoming = withFolder
                }
            }
            uploadButton.title = upPrefix + incoming
        } else {
            restoreButton.title = incoming
        }

        // Lay out left run: [Upload/Restore] [Download] […]
        var x = padX
        let maxLeftEnd = max(padX + 60, rightX - minTriggerW - compareW - gap * 2)

        if state.inTrash {
            let w = min(restoreButton.preferredWidth(minWidth: 44), max(28, (maxLeftEnd - x - actionsW - 36)))
            restoreButton.frame = NSRect(x: x, y: y, width: w, height: h)
            x += w + 4
        } else {
            let w = min(uploadButton.preferredWidth, max(36, (maxLeftEnd - x - actionsW) * 0.48))
            uploadButton.frame = NSRect(x: x, y: y, width: w, height: h)
            x += w + 4
        }

        let remainingForDownload = max(28, maxLeftEnd - x - actionsW - 4)
        let dlW = min(downloadButton.preferredWidth, remainingForDownload)
        downloadButton.frame = NSRect(x: x, y: y, width: dlW, height: h)
        x += dlW + 2

        actionsButton.frame = NSRect(x: x, y: y, width: actionsW, height: h)
        x += actionsW
        leftRunRect = NSRect(x: padX, y: y, width: x - padX, height: h)

        // Compare + Filter box vs magnifier trigger (collapses below 84pt matching Windows `FitFilter`).
        let roomForFilter = rightX - x - gap - compareW - gap
        if roomForFilter >= 84 {
            let filterW = min(220, roomForFilter)
            filterBox.isHidden = false
            filterTrigger.isHidden = true
            filterBox.frame = NSRect(x: rightX - filterW, y: y, width: filterW, height: h)
            compareButton.frame = NSRect(x: filterBox.frame.minX - gap - compareW, y: y, width: compareW, height: h)
        } else {
            filterBox.isHidden = true
            filterTrigger.isHidden = false
            filterTrigger.frame = NSRect(x: rightX - minTriggerW, y: y, width: minTriggerW, height: h)
            compareButton.frame = NSRect(x: filterTrigger.frame.minX - 2 - compareW, y: y, width: compareW, height: h)
        }
        needsDisplay = true
    }

    // MARK: - Menus (Exact Windows `PopulateServerMenu` Parity)

    private func showUploadMenu() {
        let menu = NSMenu()
        let files = ChromeMenuItem(title: uiText("Upload files...")) { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBar(self, didTrigger: .uploadFiles)
        }
        files.isEnabled = state.isConnected && !state.inTrash
        menu.addItem(files)

        let folder = ChromeMenuItem(title: uiText("Upload a folder...")) { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBar(self, didTrigger: .uploadFolder)
        }
        folder.isEnabled = state.isConnected && !state.inTrash
        menu.addItem(folder)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: uploadButton.bounds.maxY + 2), in: uploadButton)
    }

    private func showDownloadMenu() {
        let menu = NSMenu()
        let item = ChromeMenuItem(title: uiText("Download to a local folder...")) { [weak self] in
            guard let self else { return }
            self.delegate?.serverCommandBar(self, didTrigger: .downloadToLocalFolder)
        }
        item.isEnabled = state.isConnected && state.hasTransferableSelection
        menu.addItem(item)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: downloadButton.bounds.maxY + 2), in: downloadButton)
    }

    private func showServerActionsMenu() {
        guard state.isConnected else { return }
        let menu = buildServerActionsMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: actionsButton.bounds.maxY + 2), in: actionsButton)
    }

    func buildServerActionsMenu() -> NSMenu {
        let menu = NSMenu()
        let canMutate = !state.hasPendingChange
        let selected = state.hasTransferableSelection
        let single = selected && state.selectionCount == 1

        func addItem(_ key: String, keyEquivalent: String = "", modifiers: NSEvent.ModifierFlags = [],
                     enabled: Bool = true, checked: Bool = false, action: ServerCommandAction) {
            let item = ChromeMenuItem(title: uiText(key), keyEquivalent: keyEquivalent) { [weak self] in
                guard let self else { return }
                self.delegate?.serverCommandBar(self, didTrigger: action)
            }
            item.keyEquivalentModifierMask = modifiers
            item.isEnabled = enabled
            item.state = checked ? .on : .off
            menu.addItem(item)
        }

        if state.canRestoreBatch && state.atTrashRoot {
            addItem("Restore to original folder", enabled: canMutate, action: .restoreBatch)
        }

        if single, let entry = state.selectedEntry {
            if entry.isDirectory {
                addItem("Open", enabled: true, action: .openSelection(newTab: false))
                addItem("Open in new tab", enabled: true, action: .openSelection(newTab: true))
            } else if !state.inTrash {
                let openKey = state.selectedEditKind == .none ? "Open" : "Open locally with Auto Save"
                addItem(openKey, enabled: true, action: .openSelection(newTab: false))
                if state.canEditSelectedAsText {
                    addItem("Edit as text here", enabled: canMutate, action: .editAsText)
                }
            }
        }

        if state.hasSelection {
            addItem("Download to a local folder...", enabled: selected, action: .downloadToLocalFolder)
            menu.addItem(.separator())
        }

        if !state.inTrash {
            addItem("New folder", keyEquivalent: "n", modifiers: [.command, .shift], enabled: canMutate, action: .newFolder)
            addItem("Cut", keyEquivalent: "x", modifiers: [.command], enabled: selected && canMutate, action: .cut)
        }
        addItem("Copy", keyEquivalent: "c", modifiers: [.command], enabled: selected && canMutate, action: .copy)
        if !state.inTrash {
            addItem("Paste", keyEquivalent: "v", modifiers: [.command], enabled: state.canPaste && canMutate, action: .paste)
        }
        addItem("Copy path", keyEquivalent: "c", modifiers: [.command, .shift], enabled: true, action: .copyPath)

        if !state.inTrash {
            addItem("Rename", enabled: single && canMutate, action: .rename)
            addItem("Move to server trash", enabled: selected && canMutate, action: .moveToTrash)
        }
        addItem("Delete permanently...", enabled: selected && state.canPurgeSelection && canMutate, action: .deletePermanently)

        menu.addItem(.separator())

        if !state.inTrash {
            if state.canUndoDeletion {
                addItem("Undo deletion", keyEquivalent: "z", modifiers: [.command], enabled: canMutate, action: .undoDeletion)
            }
            addItem("Open this folder's trash", enabled: state.hasTrash, action: .openFolderTrash)
        }
        if state.hasPendingChange {
            addItem("Cancel", enabled: true, action: .cancelPending)
        }
        if !state.hasSelection && !state.inTrash && !state.isPathInSearchScope {
            let key = state.remotePath == "/" ? "Include entire server in search" : "Include current folder in search"
            addItem(key, enabled: true, action: .includeFolderInSearch)
        }
        if !state.inTrash {
            addItem("Show hidden server items", keyEquivalent: ".", modifiers: [.control, .shift],
                    enabled: true, checked: state.showDotfiles, action: .toggleDotfiles)
        }
        addItem("Refresh", enabled: true, action: .refresh)
        return menu
    }

    private func presentFilterPopover() {
        activeFilterPopover?.close()
        let anchor = filterTrigger.isHidden ? self : filterTrigger
        activeFilterPopover = FilterPopoverController.show(
            of: anchor,
            initialText: state.filterText,
            placeholder: uiText("Search folder"),
            onTextChange: { [weak self] text in
                guard let self else { return }
                self.state.filterText = text
                self.filterBox.setTextSilently(text)
                self.delegate?.serverCommandBar(self, didChangeFilter: text)
            },
            onCommit: { [weak self] in
                guard let self else { return }
                self.delegate?.serverCommandBarDidCommitFilter(self)
            },
            onCancel: { [weak self] in
                guard let self else { return }
                self.delegate?.serverCommandBarDidCommitFilter(self)
            }
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Palette.surface.setFill()
        bounds.intersection(dirtyRect).fill()

        for rect in [leftRunRect, rightRunRect] where rect.width > 4 {
            ChromeStyle.drawPillRun(in: rect)
        }
        if !compareButton.isHidden {
            let compareContainer = filterBox.isHidden
                ? compareButton.frame.union(filterTrigger.frame)
                : compareButton.frame
            ChromeStyle.drawPillRun(in: compareContainer)
        }

        Palette.border.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }
}

/// Split action button matching Windows `ToolStripSplitButton` (`[Primary action | ▾]`).
@MainActor
private final class ChromeSplitButton: NSView {
    var title: String = "" { didSet { if title != oldValue { needsDisplay = true } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    var dropDownWidth: CGFloat = 20 { didSet { if dropDownWidth != oldValue { needsDisplay = true } } }
    var onPrimaryPress: (() -> Void)?
    var onDropDownPress: (() -> Void)?

    private var hoverZone: Zone = .none { didSet { if hoverZone != oldValue { needsDisplay = true } } }
    private var pressZone: Zone = .none { didSet { if pressZone != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    private enum Zone { case none, primary, dropdown }

    var preferredWidth: CGFloat {
        let textW = ceil((title as NSString).size(withAttributes: [.font: Typography.tabTitle]).width)
        return max(52, textW + 14 + dropDownWidth)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func zone(at point: NSPoint) -> Zone {
        guard bounds.contains(point) else { return .none }
        return point.x >= bounds.width - dropDownWidth ? .dropdown : .primary
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hoverZone = zone(at: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { hoverZone = zone(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hoverZone = .none; pressZone = .none }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        let started = zone(at: convert(event.locationInWindow, from: nil))
        guard started != .none else { return }
        pressZone = started
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let current = zone(at: convert(next.locationInWindow, from: nil))
            hoverZone = current
            if next.type == .leftMouseUp {
                pressZone = .none
                if isEnabled && current == started {
                    if started == .dropdown { onDropDownPress?() }
                    else if started == .primary { onPrimaryPress?() }
                }
                return
            }
        }
        pressZone = .none
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPrimaryPress?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let splitX = max(16, bounds.width - dropDownWidth)
        let primaryRect = NSRect(x: 0, y: 0, width: splitX, height: bounds.height)
        let arrowRect = NSRect(x: splitX, y: 0, width: bounds.width - splitX, height: bounds.height)

        if hoverZone == .primary || pressZone == .primary {
            ChromeStyle.drawButtonWash(in: primaryRect, hovered: hoverZone == .primary, pressed: pressZone == .primary, selected: false, enabled: isEnabled, radius: Metrics.smallRadius)
        }
        if hoverZone == .dropdown || pressZone == .dropdown {
            ChromeStyle.drawButtonWash(in: arrowRect, hovered: hoverZone == .dropdown, pressed: pressZone == .dropdown, selected: false, enabled: isEnabled, radius: Metrics.smallRadius)
        }

        let fg = isEnabled ? Palette.text : Palette.muted
        let font = Typography.tabTitle
        let textH = ceil(font.ascender - font.descender + 2)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(
            in: NSRect(x: 6, y: (bounds.height - textH) / 2, width: max(0, splitX - 10), height: textH),
            withAttributes: [.font: font, .foregroundColor: fg, .paragraphStyle: p]
        )

        // Vertical divider between primary label and dropdown arrow.
        Palette.border.setFill()
        NSRect(x: splitX, y: 4, width: 1, height: max(0, bounds.height - 8)).fill()

        ChromeStyle.drawSymbol("chevron.down", in: arrowRect, pointSize: 8.5, weight: .semibold, color: fg)
    }
}
