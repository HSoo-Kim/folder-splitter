import AppKit

struct TabBarItem: Equatable {
    let id: UUID
    var title: String
    var icon: NSImage?
    var toolTip: String?
    var isBlank: Bool
    var isPinned: Bool
    var groupID: UUID?
    var isRemote: Bool
    var serverAlias: String?

    init(id: UUID, title: String, icon: NSImage? = nil, toolTip: String? = nil,
         isBlank: Bool = false, isPinned: Bool = false, groupID: UUID? = nil,
         isRemote: Bool = false, serverAlias: String? = nil) {
        self.id = id
        self.title = title
        self.icon = icon
        self.toolTip = toolTip
        self.isBlank = isBlank
        self.isPinned = isPinned
        self.groupID = groupID
        self.isRemote = isRemote
        self.serverAlias = serverAlias
    }
}

@MainActor
protocol TabBarViewDelegate: AnyObject {
    // Existing Wave 1 required methods (kept 100% source-compatible).
    func tabBar(_ bar: TabBarView, didSelect id: UUID)
    func tabBar(_ bar: TabBarView, didClose id: UUID)
    func tabBarDidRequestNewTab(_ bar: TabBarView)
    func tabBar(_ bar: TabBarView, didMove id: UUID, to index: Int)
    func tabBar(_ bar: TabBarView, menuFor id: UUID) -> NSMenu?
    func tabBar(_ bar: TabBarView, acceptTab payload: TabDragPayload, at index: Int) -> Bool
    func tabBar(_ bar: TabBarView, validateFiles urls: [URL], onto id: UUID, operation: NSDragOperation) -> NSDragOperation
    func tabBar(_ bar: TabBarView, acceptFiles urls: [URL], onto id: UUID, operation: NSDragOperation) -> Bool
    func tabBar(_ bar: TabBarView, didTearOff id: UUID, at screenPoint: NSPoint)
    func tabBarDidRequestReopenClosedTab(_ bar: TabBarView)
    /// The pane's own × (shown only while the window has more than one pane).
    func tabBarDidRequestClosePane(_ bar: TabBarView)

    // Wave 2 / Wave 3 parity methods (all have default implementations below).
    func tabBar(_ bar: TabBarView, didChangeSelection selectedIDs: [UUID], active: UUID?)
    func tabBar(_ bar: TabBarView, didCloseMultiple ids: [UUID])
    func tabBar(_ bar: TabBarView, didSetPinned pinned: Bool, for ids: [UUID])
    func tabBar(_ bar: TabBarView, didToggleGroupCollapse groupID: UUID)
    func tabBar(_ bar: TabBarView, didRenameGroup groupID: UUID, to name: String)
    func tabBar(_ bar: TabBarView, didSetGroupColor color: TabGroupColor, for groupID: UUID)
    func tabBar(_ bar: TabBarView, didRequestNewTabInGroup groupID: UUID)
    func tabBar(_ bar: TabBarView, didRequestMoveGroup groupID: UUID, toPane paneNumber: Int)
    func tabBar(_ bar: TabBarView, moveGroupDisabledReason groupID: UUID, toPane paneNumber: Int) -> String?
    func tabBar(_ bar: TabBarView, didRequestMoveGroupToNewWindow groupID: UUID)
    func tabBar(_ bar: TabBarView, didRequestToggleSaveGroup groupID: UUID)
    func tabBar(_ bar: TabBarView, didRequestCloseGroup groupID: UUID, deleteSaved: Bool)
    func tabBar(_ bar: TabBarView, didRequestUngroup groupID: UUID)
    func tabBar(_ bar: TabBarView, didMove ids: [UUID], to index: Int, joinGroup groupID: UUID?)
    func tabBar(_ bar: TabBarView, acceptTab payload: TabDragPayload, at index: Int, joinGroup groupID: UUID?) -> Bool
    func tabBar(_ bar: TabBarView, didReorderGroup groupID: UUID, to index: Int)
    func tabBar(_ bar: TabBarView, didTearOff ids: [UUID], at screenPoint: NSPoint)
    func tabBar(_ bar: TabBarView, didTearOffGroup groupID: UUID, at screenPoint: NSPoint)
    func tabBar(_ bar: TabBarView, acceptGroup payload: TabGroupDragPayload, at index: Int) -> Bool
    func tabBar(_ bar: TabBarView, validateNewTabDrop urls: [URL], at index: Int, joinGroup groupID: UUID?) -> Bool
    func tabBar(_ bar: TabBarView, acceptNewTabDrop urls: [URL], at index: Int, joinGroup groupID: UUID?) -> Bool
    func tabBarDidRequestUndoCloseTab(_ bar: TabBarView)
    func tabBarDidRequestRedoCloseTab(_ bar: TabBarView)
    func tabBarDidRequestFocusList(_ bar: TabBarView)
}

extension TabBarViewDelegate {
    func tabBar(_ bar: TabBarView, didChangeSelection selectedIDs: [UUID], active: UUID?) {}
    func tabBar(_ bar: TabBarView, didCloseMultiple ids: [UUID]) {
        for id in ids { tabBar(bar, didClose: id) }
    }
    func tabBar(_ bar: TabBarView, didSetPinned pinned: Bool, for ids: [UUID]) {}
    func tabBar(_ bar: TabBarView, didToggleGroupCollapse groupID: UUID) {}
    func tabBar(_ bar: TabBarView, didRenameGroup groupID: UUID, to name: String) {}
    func tabBar(_ bar: TabBarView, didSetGroupColor color: TabGroupColor, for groupID: UUID) {}
    func tabBar(_ bar: TabBarView, didRequestNewTabInGroup groupID: UUID) {}
    func tabBar(_ bar: TabBarView, didRequestMoveGroup groupID: UUID, toPane paneNumber: Int) {}
    func tabBar(_ bar: TabBarView, moveGroupDisabledReason groupID: UUID, toPane paneNumber: Int) -> String? { nil }
    func tabBar(_ bar: TabBarView, didRequestMoveGroupToNewWindow groupID: UUID) {}
    func tabBar(_ bar: TabBarView, didRequestToggleSaveGroup groupID: UUID) {}
    func tabBar(_ bar: TabBarView, didRequestCloseGroup groupID: UUID, deleteSaved: Bool) {}
    func tabBar(_ bar: TabBarView, didRequestUngroup groupID: UUID) {}
    func tabBar(_ bar: TabBarView, didMove ids: [UUID], to index: Int, joinGroup groupID: UUID?) {
        if let first = ids.first {
            let destination = bar.items.firstIndex(where: { $0.id == first }).map { index > $0 ? index - 1 : index } ?? index
            tabBar(bar, didMove: first, to: destination)
        }
    }
    func tabBar(_ bar: TabBarView, acceptTab payload: TabDragPayload, at index: Int, joinGroup groupID: UUID?) -> Bool {
        tabBar(bar, acceptTab: payload, at: index)
    }
    func tabBar(_ bar: TabBarView, didReorderGroup groupID: UUID, to index: Int) {}
    func tabBar(_ bar: TabBarView, didTearOff ids: [UUID], at screenPoint: NSPoint) {
        if let first = ids.first { tabBar(bar, didTearOff: first, at: screenPoint) }
    }
    func tabBar(_ bar: TabBarView, didTearOffGroup groupID: UUID, at screenPoint: NSPoint) {}
    func tabBar(_ bar: TabBarView, acceptGroup payload: TabGroupDragPayload, at index: Int) -> Bool { false }
    func tabBar(_ bar: TabBarView, validateNewTabDrop urls: [URL], at index: Int, joinGroup groupID: UUID?) -> Bool { false }
    func tabBar(_ bar: TabBarView, acceptNewTabDrop urls: [URL], at index: Int, joinGroup groupID: UUID?) -> Bool { false }
    func tabBarDidRequestUndoCloseTab(_ bar: TabBarView) { tabBarDidRequestReopenClosedTab(bar) }
    func tabBarDidRequestRedoCloseTab(_ bar: TabBarView) {}
    func tabBarDidRequestFocusList(_ bar: TabBarView) {
        if let selected = bar.selected {
            tabBar(bar, didSelect: selected)
        } else if let next = bar.nextValidKeyView {
            bar.window?.makeFirstResponder(next)
        } else {
            bar.window?.makeFirstResponder(bar.superview)
        }
    }
}

/// Tab strip matching Windows Folder Splitter v0.10.1 (`ExplorerPane.cs`, `ExplorerPane.GroupLayout.cs`,
/// `ExplorerPane.TabGroups.cs`, `ExplorerPane.TabSelection.cs`, `ExplorerPane.GroupDropDwell.cs`,
/// `ExplorerPane.FolderTabDrop.cs`, `ExplorerPane.OpenInTab.cs`):
/// - Equal-width regular tabs (max 32/pane, 90–240pt; single tab up to 320pt)
/// - Front-locked pinned tabs shrinking 180pt → 110pt → 54pt compact icon+pin with clickable unpin
/// - Tab Groups with rounded `TabGroupChipView` pills, 3pt/6pt underlines, right-click `GroupEditorMenu`,
///   and `GroupCloseDialog` confirmation
/// - `⌘`/`⇧`-click multi-select + `Esc` clear
/// - Vertical & horizontal non-wrapping mouse-wheel tab switching
/// - 300ms group drop dwell progress + dashed `+` ghost slot + `+N` badge on collapsed chips
/// - Dual-zone file drops (middle half >=6pt from edge drops INTO tab folder; outer edges/gaps/`+` open new tabs)
///   + 600ms hover activation on inactive tabs
/// - Per-pane Undo & Redo close history buttons + full theme palette painting.
@MainActor
final class TabBarView: NSView, NSDraggingSource {
    static let maxTabsPerPane = 32
    static let groupJoinDwellMilliseconds: Double = 300
    static let hoverActivateMilliseconds: UInt64 = 600
    private static let regularFloorWidth: CGFloat = 90
    private static let pinnedFloorWidth: CGFloat = 110

    weak var delegate: TabBarViewDelegate?
    var paneID = UUID()
    var paneNumber = 1 {
        didSet {
            setAccessibilityIdentifier(AccessibilityID.tabBar(paneNumber))
            closePane.setAccessibilityIdentifier(AccessibilityID.closePane(paneNumber))
        }
    }

    /// Backward-compatible alias for `canUndoCloseTab`.
    var canReopenClosedTab: Bool {
        get { canUndoCloseTab }
        set { canUndoCloseTab = newValue }
    }
    var canUndoCloseTab = false { didSet { undoClose.isEnabled = canUndoCloseTab } }
    var canRedoCloseTab = false { didSet { redoClose.isEnabled = canRedoCloseTab } }
    /// Set `false` when the host displays per-pane Undo/Redo on `CommandBarView` instead.
    var showsCloseHistoryButtons = true { didSet { updateActionVisibility(); needsLayout = true } }
    /// Shows the pane's close button at the trailing end of the bar.
    var canClosePane = false { didSet { closePane.isHidden = !canClosePane; needsLayout = true } }
    var isActivePane = false { didSet { updateAppearance() } }

    private(set) var items: [TabBarItem] = []
    private(set) var groups: [TabBarGroupInfo] = []
    private var groupMap: [UUID: TabBarGroupInfo] = [:]
    private(set) var selected: UUID?
    private(set) var selectedIDs: Set<UUID> = []
    private var selectionAnchor: UUID?

    private var cells: [UUID: ChromeTabCell] = [:]
    private var chips: [UUID: TabGroupChipView] = [:]

    private let add = TabStripIconButton(symbol: "plus", pointSize: 12)
    private let overflow = TabStripIconButton(symbol: "chevron.down", pointSize: 10.5)
    private let undoClose = CloseHistoryButtonView(clockwise: false)
    private let redoClose = CloseHistoryButtonView(clockwise: true)
    private let closePane = TabStripIconButton(symbol: "xmark", pointSize: 10.5)
    private let accent = NSView()
    private let feedbackOverlay = GroupDropFeedbackOverlay()

    private enum StripEntry: Hashable {
        case chip(UUID)
        case tab(UUID)
    }

    private var visibleEntries: [StripEntry] = []
    private var visibleTabIDs: [UUID] = []
    private var firstVisibleUnpinnedIndex = 0
    private var keyboardFocusedEntry: StripEntry?
    private var isKeyboardFocused = false

    // Drag & reorder state
    private var draggedTabIDs: [UUID] = []
    private var draggedPrimaryID: UUID?
    private var draggedGroupID: UUID?
    private var grabOffset: CGFloat = 0
    private var preDragEntryFrames: [StripEntry: NSRect] = [:]

    // Drop feedback + 300ms group drop dwell state
    private var dropInsertionIndex: Int?
    private var dropJoinGroupID: UUID?
    private var dropAllowed = true
    private var dropIncomingCount = 1
    private var dropMarkerX: CGFloat?
    private var folderDropTargetID: UUID?

    private var dwellGroupID: UUID?
    private var dwellCollapsed = false
    private var dwellArmed = false
    private var dwellStartedAt: TimeInterval = 0
    private var dwellTimer: Timer?
    private var dwellProgressTimer: Timer?
    private var lastDragScreenPoint: NSPoint = .zero

    // 600ms hover activation on inactive tab during file drag
    private var springTask: Task<Void, Never>?
    private var springID: UUID?

    // Wheel switching state
    private var scrollDistance: CGFloat = 0
    private var settingsObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        add.onPress = { [weak self] in
            guard let self else { return }
            self.delegate?.tabBarDidRequestNewTab(self)
        }
        overflow.onPress = { [weak self] in self?.showAllTabs() }
        undoClose.onPress = { [weak self] in
            guard let self else { return }
            self.delegate?.tabBarDidRequestUndoCloseTab(self)
        }
        redoClose.onPress = { [weak self] in
            guard let self else { return }
            self.delegate?.tabBarDidRequestRedoCloseTab(self)
        }
        closePane.onPress = { [weak self] in
            guard let self else { return }
            self.delegate?.tabBarDidRequestClosePane(self)
        }

        for view in [add, overflow, undoClose, redoClose, closePane] as [NSView] {
            addSubview(view)
        }
        undoClose.isEnabled = false
        redoClose.isEnabled = false
        overflow.isHidden = true
        closePane.isHidden = true
        closePane.setAccessibilityIdentifier(AccessibilityID.closePane(paneNumber))

        accent.wantsLayer = true
        addSubview(accent)

        feedbackOverlay.isHidden = true
        addSubview(feedbackOverlay)

        registerForDraggedTypes([.folderSplitterTab, .folderSplitterTabGroup, .folderSplitterRemoteItems, .fileURL])
        setAccessibilityRole(.tabGroup)
        setAccessibilityIdentifier(AccessibilityID.tabBar(paneNumber))

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateAppearance() }
        }
        refreshLocalization()
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        dwellTimer?.invalidate()
        dwellProgressTimer?.invalidate()
        springTask?.cancel()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Metrics.tabBarHeight) }

    // MARK: - Public Data API

    /// Backward-compatible Wave 1 API.
    func setItems(_ items: [TabBarItem], selected: UUID?, animated: Bool) {
        setItems(items, groups: groups, selected: selected, selectedIDs: nil, animated: animated)
    }

    /// Full Windows-parity API supporting pinned tabs, tab groups, and multi-selection.
    func setItems(_ items: [TabBarItem], groups: [TabBarGroupInfo], selected: UUID?,
                  selectedIDs: Set<UUID>? = nil, animated: Bool) {
        self.items = Array(items.prefix(Self.maxTabsPerPane))
        self.groups = groups
        self.groupMap = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        self.selected = selected

        let validIDs = Set(self.items.map(\.id))
        if let explicit = selectedIDs {
            self.selectedIDs = explicit.intersection(validIDs)
        } else {
            self.selectedIDs = self.selectedIDs.intersection(validIDs)
        }
        if let selected, validIDs.contains(selected) {
            if self.selectedIDs.isEmpty || selectedIDs == nil {
                self.selectedIDs = [selected]
            } else {
                self.selectedIDs.insert(selected)
            }
            if selectionAnchor == nil || !validIDs.contains(selectionAnchor!) {
                selectionAnchor = selected
            }
        } else {
            self.selectedIDs.removeAll()
            selectionAnchor = nil
        }

        // Remove stale tab cells.
        for id in Array(cells.keys) where !validIDs.contains(id) {
            guard let cell = cells.removeValue(forKey: id) else { continue }
            if animated && !Motion.reduceMotion {
                Motion.animate(response: Motion.quickResponse, {
                    cell.animator().alphaValue = 0
                    cell.animator().setFrameSize(NSSize(width: 0, height: cell.frame.height))
                }, completion: { cell.removeFromSuperview() })
            } else {
                cell.removeFromSuperview()
            }
        }

        // Remove stale group chips.
        let validGroups = Set(groups.map(\.id))
        for gid in Array(chips.keys) where !validGroups.contains(gid) {
            chips.removeValue(forKey: gid)?.removeFromSuperview()
        }

        // Update or create group chips.
        for group in groups {
            let memberTitles = self.items.filter { !$0.isPinned && $0.groupID == group.id }.map(\.title)
            var enriched = group
            if enriched.tabCount == 0 { enriched.tabCount = memberTitles.count }
            if enriched.memberTitles.isEmpty { enriched.memberTitles = memberTitles }
            self.groupMap[group.id] = enriched

            let chip: TabGroupChipView
            if let existing = chips[group.id] {
                chip = existing
                chip.group = enriched
            } else {
                chip = TabGroupChipView(group: enriched)
                let gid = group.id
                chip.onToggleCollapse = { [weak self] in
                    guard let self else { return }
                    self.delegate?.tabBar(self, didToggleGroupCollapse: gid)
                }
                chip.onShowMenu = { [weak self, weak chip] _ in
                    guard let self, let chip else { return }
                    self.presentGroupEditor(for: gid, anchoredTo: chip)
                }
                chip.onStartDrag = { [weak self, weak chip] event in
                    guard let self, let chip else { return }
                    self.beginGroupDrag(groupID: gid, chip: chip, event: event)
                }
                chips[group.id] = chip
                addSubview(chip, positioned: .below, relativeTo: accent)
            }
        }

        // Update or create tab cells.
        for item in self.items {
            let cell: ChromeTabCell
            if let existing = cells[item.id] {
                cell = existing
            } else {
                cell = ChromeTabCell(item: item)
                cell.bar = self
                cells[item.id] = cell
                addSubview(cell, positioned: .below, relativeTo: accent)
                cell.frame = NSRect(x: 4, y: 4, width: 0, height: Metrics.tabHeight)
            }
            cell.item = item
            cell.selected = item.id == selected
            cell.multiSelected = self.selectedIDs.count > 1 && self.selectedIDs.contains(item.id)
            cell.groupColor = item.isPinned ? nil : item.groupID.flatMap { self.groupMap[$0]?.color }
            cell.groupLabel = item.isPinned ? nil : item.groupID.flatMap { self.groupMap[$0]?.displayName }
            cell.alphaValue = isActivePane ? 1 : 0.84
        }

        positionTabs(animated: animated)
    }

    func clearMultiSelection() {
        guard selectedIDs.count > 1 else { return }
        if let selected {
            selectedIDs = [selected]
            selectionAnchor = selected
        } else {
            selectedIDs.removeAll()
            selectionAnchor = nil
        }
        syncMultiSelectionAppearance()
        delegate?.tabBar(self, didChangeSelection: orderedSelectedIDs, active: selected)
    }

    private var orderedSelectedIDs: [UUID] {
        items.map(\.id).filter { selectedIDs.contains($0) || $0 == selected }
    }

    private var pinnedCount: Int {
        var count = 0
        for item in items where item.isPinned { count += 1 }
        return count
    }

    // MARK: - Group Editor Menu

    func presentGroupEditor(for groupID: UUID, anchoredTo view: NSView? = nil) {
        guard let info = groupMap[groupID] else { return }
        let anchor = view ?? chips[groupID] ?? self
        let actions = GroupEditorActions(
            onRename: { [weak self] newName in
                guard let self else { return }
                self.delegate?.tabBar(self, didRenameGroup: groupID, to: newName)
            },
            onSelectColor: { [weak self] color in
                guard let self else { return }
                self.delegate?.tabBar(self, didSetGroupColor: color, for: groupID)
            },
            onNewTabInGroup: { [weak self] in
                guard let self else { return }
                self.delegate?.tabBar(self, didRequestNewTabInGroup: groupID)
            },
            onMoveToNewWindow: { [weak self] in
                guard let self else { return }
                self.delegate?.tabBar(self, didRequestMoveGroupToNewWindow: groupID)
            },
            onMoveToPane: { [weak self] targetPane in
                guard let self else { return }
                self.delegate?.tabBar(self, didRequestMoveGroup: groupID, toPane: targetPane)
            },
            moveDisabledReason: { [weak self] targetPane in
                guard let self else { return nil }
                return self.delegate?.tabBar(self, moveGroupDisabledReason: groupID, toPane: targetPane)
            },
            onToggleCollapse: { [weak self] in
                guard let self else { return }
                self.delegate?.tabBar(self, didToggleGroupCollapse: groupID)
            },
            onToggleSave: { [weak self] in
                guard let self else { return }
                self.delegate?.tabBar(self, didRequestToggleSaveGroup: groupID)
            },
            onCloseGroup: { [weak self] editedName in
                guard let self else { return }
                if editedName != info.name {
                    self.delegate?.tabBar(self, didRenameGroup: groupID, to: editedName)
                }
                self.delegate?.tabBar(self, didRequestCloseGroup: groupID, deleteSaved: false)
            },
            onUngroup: { [weak self] in
                guard let self else { return }
                self.delegate?.tabBar(self, didRequestUngroup: groupID)
            },
            onDeleteGroup: { [weak self] editedName in
                guard let self else { return }
                if editedName != info.name {
                    self.delegate?.tabBar(self, didRenameGroup: groupID, to: editedName)
                }
                self.delegate?.tabBar(self, didRequestCloseGroup: groupID, deleteSaved: true)
            }
        )
        GroupEditorMenu.show(for: info, currentPaneNumber: paneNumber, relativeTo: anchor.bounds, of: anchor, actions: actions)
    }

    // MARK: - Layout (Exact Windows Equal-Width + Pinned Shrink + Group Chip Windowing)

    override func layout() {
        super.layout()
        positionTabs(animated: false)
        feedbackOverlay.frame = bounds
    }

    private func updateActionVisibility() {
        undoClose.isHidden = !showsCloseHistoryButtons
        redoClose.isHidden = !showsCloseHistoryButtons
    }

    private func positionTabs(animated: Bool) {
        let topPad: CGFloat = 4
        let tabY: CGFloat = topPad
        let tabH: CGFloat = max(20, bounds.height - topPad)
        let actionSize: CGFloat = 24
        let actionY: CGFloat = max(2, (bounds.height - actionSize) / 2)

        let closePaneSpace: CGFloat = canClosePane ? (actionSize + 6) : 0
        let historySpace: CGFloat = showsCloseHistoryButtons ? (actionSize * 2 + 6) : 0
        let addSpace: CGFloat = actionSize + 6
        let overflowWidth: CGFloat = actionSize + 2
        let trailingReserved = closePaneSpace + historySpace + addSpace + 8
        let totalAvailable = max(0, bounds.width - trailingReserved - 6)

        // Separate pinned tabs (strictly front) and unpinned strip entries (group chips + expanded tabs).
        let pinnedItems = items.filter(\.isPinned)
        let unpinnedItems = items.filter { !$0.isPinned }

        var entries: [StripEntry] = []
        var naturalWidths: [CGFloat] = []
        var minWidths: [CGFloat] = []
        var anyCollapsed = false
        var previousGroup: UUID?

        let singleUngrouped = pinnedItems.isEmpty && groups.isEmpty && unpinnedItems.count == 1
        let regularMax: CGFloat = singleUngrouped ? Metrics.tabSingleMaxWidth : Metrics.tabMaxWidth

        for item in unpinnedItems {
            if let gid = item.groupID, gid != previousGroup, let group = groupMap[gid], let chip = chips[gid] {
                entries.append(.chip(gid))
                naturalWidths.append(chip.preferredWidth)
                minWidths.append(chip.minimumLabelWidth)
                if group.isCollapsed { anyCollapsed = true }
            }
            if let gid = item.groupID, groupMap[gid]?.isCollapsed == true {
                cells[item.id]?.isHidden = true
            } else {
                entries.append(.tab(item.id))
                naturalWidths.append(regularMax)
                minWidths.append(Self.regularFloorWidth)
            }
            previousGroup = item.groupID
        }

        // 1. Pinned tab widths: binary search smooth shrink 180 -> 110 floor -> 54 compact icon+pin.
        let pinChrome: CGFloat = 54
        let pinNatural: [CGFloat] = pinnedItems.map { item in
            let tw = ceil((item.title as NSString).size(withAttributes: [.font: Typography.tabTitle]).width)
            return min(tw + pinChrome, Metrics.pinnedTabMaxWidth)
        }
        let pinNaturalSum = pinNatural.reduce(0, +)
        let unpinnedNaturalSum = naturalWidths.reduce(0, +)
        let showListInitial = anyCollapsed
        var pinBudget = min(pinNaturalSum, max(min(pinNaturalSum, CGFloat(pinnedItems.count) * Self.pinnedFloorWidth),
                                               totalAvailable - unpinnedNaturalSum - (showListInitial ? overflowWidth : 0)))
        let normalWindow: CGFloat = entries.isEmpty ? 0 : (Self.regularFloorWidth + overflowWidth + 2)
        if pinBudget + normalWindow > totalAvailable {
            pinBudget = max(0, totalAvailable - normalWindow)
        }
        pinBudget = min(pinBudget, max(0, totalAvailable))

        var lowPin: CGFloat = 0
        var highPin: CGFloat = Metrics.pinnedTabMaxWidth
        for _ in 0..<12 {
            let mid = floor((lowPin + highPin + 1) / 2)
            let used = pinNatural.reduce(CGFloat(0)) { $0 + min($1, mid) }
            if used <= pinBudget { lowPin = mid } else { highPin = mid - 1 }
        }

        var x: CGFloat = 6
        var shownEntries: [StripEntry] = []
        var shownTabIDs: [UUID] = []

        for (index, item) in pinnedItems.enumerated() {
            let w = min(pinNatural[index], max(lowPin, 42))
            let clampedW = min(w, max(24, totalAvailable - (x - 6)))
            guard let cell = cells[item.id] else { continue }
            cell.isHidden = false
            cell.isCompactPinned = clampedW <= Metrics.pinnedTabMinWidth + 2
            let target = NSRect(x: x, y: tabY, width: max(1, clampedW - 2), height: tabH)
            if draggedPrimaryID != item.id {
                setFrame(cell, to: target, animated: animated)
            }
            shownEntries.append(.tab(item.id))
            shownTabIDs.append(item.id)
            x += clampedW
        }

        let pinnedUsed = x - 6
        let remainingAfterPins = max(0, totalAvailable - pinnedUsed)
        var showOverflow = anyCollapsed
        var room = max(0, remainingAfterPins - (showOverflow ? overflowWidth : 0))
        let totalMin = minWidths.reduce(0, +)
        let isOverflowing = totalMin > room
        if isOverflowing && !showOverflow {
            showOverflow = true
            room = max(0, remainingAfterPins - overflowWidth)
        }

        // At narrow widths keep a chip and active tab usable side by side.
        if let chipMin = zip(entries, minWidths).compactMap({ entry, mw -> CGFloat? in
            if case .chip = entry { return mw }
            return nil
        }).min() {
            let compactTab = min(Self.regularFloorWidth, max(44, room - chipMin - 2))
            for i in entries.indices {
                if case .tab = entries[i] { minWidths[i] = compactTab }
            }
        }

        // Compute visible slice [first..<end] of unpinned entries.
        let count = entries.count
        var first = 0
        var end = count
        var widths = naturalWidths

        func windowMinWidth(_ a: Int, _ b: Int) -> CGFloat {
            guard a < b else { return 0 }
            var sum: CGFloat = 0
            for i in a..<b { sum += minWidths[i] }
            return sum
        }

        func fitWidths(_ a: Int, _ b: Int) {
            guard a < b else { return }
            // Equal-width tabs: binary search shared width cap, keeping chips within [min, natural]
            // and all regular tabs at the exact same width so close buttons never shift.
            var low: CGFloat = 0
            var high: CGFloat = 0
            for i in a..<b { high = max(high, naturalWidths[i]) }
            for _ in 0..<14 {
                let mid = (low + high) / 2
                var total: CGFloat = 0
                for i in a..<b {
                    total += min(max(mid, minWidths[i]), naturalWidths[i])
                }
                if total <= room { low = mid } else { high = mid }
            }
            for i in a..<b {
                widths[i] = floor(min(max(low, minWidths[i]), naturalWidths[i]))
            }
        }

        if isOverflowing && count > 0 {
            widths = minWidths
            first = min(max(firstVisibleUnpinnedIndex, 0), count - 1)
            let selectedEntryIdx = selected.flatMap { sel in
                entries.firstIndex { entry in
                    if case .tab(let id) = entry { return id == sel }
                    return false
                }
            } ?? -1
            if selectedEntryIdx >= 0 && selectedEntryIdx < first { first = selectedEntryIdx }
            if first > 0, case .chip = entries[first - 1], windowMinWidth(first - 1, first + 1) <= room { first -= 1 }
            end = first
            while end < count && (end == first || windowMinWidth(first, end + 1) <= room) { end += 1 }
            if selectedEntryIdx >= end {
                first = selectedEntryIdx
                end = first
                while end < count && (end == first || windowMinWidth(first, end + 1) <= room) { end += 1 }
                while first > 0 && windowMinWidth(first - 1, end) <= room { first -= 1 }
            }
            if first > 0, case .chip = entries[first - 1], windowMinWidth(first - 1, end) <= room { first -= 1 }
            while end < count && windowMinWidth(first, end + 1) <= room { end += 1 }
            while first > 0 && windowMinWidth(first - 1, end) <= room { first -= 1 }
            fitWidths(first, end)
            if end == first + 1 {
                widths[first] = min(widths[first], max(24, room))
            }
        } else if count > 0 {
            if naturalWidths.reduce(0, +) > room {
                fitWidths(0, count)
            } else if !entries.isEmpty {
                // Equal-width regular tabs up to regularMax (240 or 320 for single tab).
                let chipTotal = zip(entries, naturalWidths).reduce(CGFloat(0)) { sum, pair in
                    if case .chip = pair.0 { return sum + pair.1 }
                    return sum
                }
                let tabCount = entries.reduce(0) { count, entry in
                    if case .tab = entry { return count + 1 }
                    return count
                }
                if tabCount > 0 {
                    let perTab = floor(min(regularMax, max(Self.regularFloorWidth, (room - chipTotal) / CGFloat(tabCount))))
                    for i in entries.indices {
                        if case .tab = entries[i] { widths[i] = perTab }
                    }
                }
            }
        }
        firstVisibleUnpinnedIndex = first

        var visibleSet = Set<UUID>()
        var visibleChipSet = Set<UUID>()
        for i in first..<end {
            let entry = entries[i]
            let w = widths[i]
            switch entry {
            case .chip(let gid):
                visibleChipSet.insert(gid)
                shownEntries.append(entry)
                if let chip = chips[gid] {
                    chip.isHidden = false
                    let target = NSRect(x: x, y: tabY, width: max(20, w), height: tabH)
                    setFrame(chip, to: target, animated: animated)
                }
                x += w + 2
            case .tab(let id):
                visibleSet.insert(id)
                shownEntries.append(entry)
                shownTabIDs.append(id)
                if let cell = cells[id] {
                    cell.isHidden = false
                    cell.isCompactPinned = false
                    let target = NSRect(x: x, y: tabY, width: max(1, w - 2), height: tabH)
                    if draggedPrimaryID != id {
                        setFrame(cell, to: target, animated: animated)
                    }
                }
                x += w
            }
        }

        // Hide off-window items & update dividers (hide divider immediately before active tab).
        for (id, cell) in cells where !itemIsPinned(id) && !visibleSet.contains(id) {
            cell.isHidden = true
        }
        for (gid, chip) in chips where !visibleChipSet.contains(gid) {
            chip.isHidden = true
        }
        visibleEntries = shownEntries
        visibleTabIDs = shownTabIDs
        if isKeyboardFocused {
            ensureValidKeyboardFocus()
        }
        syncKeyboardFocusAppearance()

        for (idx, id) in visibleTabIDs.enumerated() {
            let nextIsSelected = idx + 1 < visibleTabIDs.count && visibleTabIDs[idx + 1] == selected
            cells[id]?.showsTrailingDivider = !nextIsSelected && id != selected
        }

        // Trailing action buttons: + (and ▾ when overflowing/collapsed), Undo/Redo close, Pane ×.
        var trailingRight = bounds.width - 4
        if canClosePane {
            closePane.frame = NSRect(x: max(0, trailingRight - actionSize), y: actionY, width: actionSize, height: actionSize)
            trailingRight -= (actionSize + 4)
        }
        if showsCloseHistoryButtons {
            redoClose.frame = NSRect(x: max(0, trailingRight - actionSize), y: actionY, width: actionSize, height: actionSize)
            trailingRight -= (actionSize + 2)
            undoClose.frame = NSRect(x: max(0, trailingRight - actionSize), y: actionY, width: actionSize, height: actionSize)
            trailingRight -= (actionSize + 4)
        }

        let maxAddX = max(4, trailingRight - actionSize - (showOverflow ? overflowWidth : 0))
        let addX = min(x + 4, maxAddX)
        add.frame = NSRect(x: addX, y: actionY, width: actionSize, height: actionSize)
        overflow.isHidden = !showOverflow
        overflow.frame = NSRect(x: add.frame.maxX + 2, y: actionY, width: actionSize, height: actionSize)
        accent.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.activePaneOutline)
        feedbackOverlay.frame = bounds
    }

    private func itemIsPinned(_ id: UUID) -> Bool {
        items.first(where: { $0.id == id })?.isPinned == true
    }

    private func setFrame(_ view: NSView, to target: NSRect, animated: Bool) {
        if animated && !Motion.reduceMotion {
            Motion.animate(response: Motion.quickResponse) { view.animator().frame = target }
        } else {
            view.frame = target
        }
    }

    private func refreshLocalization() {
        add.toolTip = MacShortcutText.adapt(uiText("New tab (Ctrl+T)"))
        add.setAccessibilityLabel(uiText("New tab"))
        overflow.toolTip = MacShortcutText.adapt(uiText("All tabs"))
        overflow.setAccessibilityLabel(uiText("All tabs"))
        undoClose.toolTip = MacShortcutText.adapt(uiText("Undo tab close in this pane"))
        undoClose.setAccessibilityLabel(uiText("Undo tab close in this pane"))
        redoClose.toolTip = MacShortcutText.adapt(uiText("Redo tab close in this pane"))
        redoClose.setAccessibilityLabel(uiText("Redo tab close in this pane"))
        closePane.toolTip = MacShortcutText.adapt(uiText("Close pane (Ctrl+W when empty)"))
        closePane.setAccessibilityLabel(tr("Close Pane", "영역 닫기", "关闭窗格", "ペインを閉じる"))
        setAccessibilityLabel(tr("Tabs", "탭", "标签页", "タブ"))
    }

    private func updateAppearance() {
        refreshLocalization()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            accent.layer?.backgroundColor = Palette.paneHighlight(SettingsStore.shared.settings.paneHighlight).cgColor
        }
        if let layer = accent.layer {
            Motion.fade(layer, to: isActivePane ? 1 : 0)
        }
        for cell in cells.values {
            cell.alphaValue = isActivePane ? 1 : 0.84
            cell.needsDisplay = true
        }
        for chip in chips.values { chip.needsDisplay = true }
        for view in [add, overflow, undoClose, redoClose, closePane] as [NSView] { view.needsDisplay = true }
        feedbackOverlay.needsDisplay = true
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.canvas.setFill()
        bounds.intersection(dirtyRect).fill()
        // Bottom hairline separating strip from header (raised active tab paints over it seamlessly).
        Palette.border.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }

    // MARK: - Overflow Dropdown ("All tabs", grouped under colored group headers)

    private func showAllTabs() {
        let menu = NSMenu()
        var previousGroup: UUID?
        for item in items where !item.isPinned {
            if let gid = item.groupID, gid != previousGroup, let group = groupMap[gid] {
                let header = NSMenuItem(title: group.displayName, action: nil, keyEquivalent: "")
                header.isEnabled = false
                let color = Palette.tabGroupColors(group.color).fill
                header.attributedTitle = NSAttributedString(
                    string: group.displayName,
                    attributes: [.font: Typography.sectionHeader, .foregroundColor: color]
                )
                header.image = ServerIconRenderer.groupDot(for: group.color)
                menu.addItem(header)
            }
            let title = item.groupID == nil ? item.title : "    \(item.title)"
            let entry = ChromeMenuItem(title: title) { [weak self] in
                guard let self else { return }
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                self.handleTabSelection(item.id, modifiers: flags)
            }
            entry.state = item.id == selected ? .on : .off
            entry.toolTip = item.toolTip ?? item.title
            if let icon = resolvedIcon(for: item) {
                let copy = (icon.copy() as? NSImage) ?? icon
                copy.size = NSSize(width: 16, height: 16)
                entry.image = copy
            }
            menu.addItem(entry)
            previousGroup = item.groupID
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: overflow.bounds.maxY + 2), in: overflow)
    }

    fileprivate func resolvedIcon(for item: TabBarItem) -> NSImage? {
        if let icon = item.icon { return icon }
        if item.isRemote, let alias = item.serverAlias, !alias.isEmpty {
            return ServerIconRenderer.icon(for: alias, size: 16)
        }
        return NSImage(systemSymbolName: item.isBlank ? "square.dashed" : "folder", accessibilityDescription: nil)
    }

    // MARK: - Selection, Multi-Select (⌘ / ⇧ / Esc), Pinning & Closing

    fileprivate func select(_ id: UUID) {
        handleTabSelection(id, modifiers: [])
    }

    fileprivate func handleTabSelection(_ id: UUID, modifiers: NSEvent.ModifierFlags) {
        guard let targetIdx = items.firstIndex(where: { $0.id == id }) else { return }
        if modifiers.contains(.shift) {
            let anchorID = selectionAnchor ?? selected ?? id
            let anchorIdx = items.firstIndex(where: { $0.id == anchorID }) ?? targetIdx
            let lo = min(anchorIdx, targetIdx)
            let hi = max(anchorIdx, targetIdx)
            selectedIDs.removeAll()
            for i in lo...hi {
                let candidate = items[i]
                if let gid = candidate.groupID, groupMap[gid]?.isCollapsed == true { continue }
                selectedIDs.insert(candidate.id)
            }
            selectedIDs.insert(id)
            selected = id
            syncMultiSelectionAppearance()
            delegate?.tabBar(self, didChangeSelection: orderedSelectedIDs, active: id)
            delegate?.tabBar(self, didSelect: id)
        } else if modifiers.contains(.command) {
            selectionAnchor = id
            if selectedIDs.contains(id) {
                if id != selected {
                    selectedIDs.remove(id)
                    syncMultiSelectionAppearance()
                    delegate?.tabBar(self, didChangeSelection: orderedSelectedIDs, active: selected)
                }
            } else {
                selectedIDs.insert(id)
                if let current = selected { selectedIDs.insert(current) }
                selected = id
                syncMultiSelectionAppearance()
                delegate?.tabBar(self, didChangeSelection: orderedSelectedIDs, active: id)
                delegate?.tabBar(self, didSelect: id)
            }
        } else {
            selectedIDs = [id]
            selectionAnchor = id
            selected = id
            keyboardFocusedEntry = .tab(id)
            syncMultiSelectionAppearance()
            delegate?.tabBar(self, didChangeSelection: [id], active: id)
            delegate?.tabBar(self, didSelect: id)
        }
    }

    private func syncMultiSelectionAppearance() {
        let showMulti = selectedIDs.count > 1
        for item in items {
            guard let cell = cells[item.id] else { continue }
            cell.selected = item.id == selected
            cell.multiSelected = showMulti && selectedIDs.contains(item.id)
        }
    }

    fileprivate func close(_ id: UUID) {
        if selectedIDs.count > 1 && selectedIDs.contains(id) {
            delegate?.tabBar(self, didCloseMultiple: orderedSelectedIDs)
        } else {
            delegate?.tabBar(self, didClose: id)
        }
    }

    fileprivate func unpin(_ id: UUID) {
        delegate?.tabBar(self, didSetPinned: false, for: [id])
    }

    fileprivate func menu(_ id: UUID) -> NSMenu? {
        delegate?.tabBar(self, menuFor: id)
    }

    // MARK: - Keyboard Tab-Strip Navigation (⌃⇧F6, ←/→, Enter/Space, Shift+F10 / Context / ⌃Enter, Esc)

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isKeyboardFocused = true
            ensureValidKeyboardFocus()
            syncKeyboardFocusAppearance()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            isKeyboardFocused = false
            syncKeyboardFocusAppearance()
        }
        return resigned
    }

    private func ensureValidKeyboardFocus() {
        if let current = keyboardFocusedEntry, visibleEntries.contains(current) { return }
        if let selected {
            if visibleEntries.contains(.tab(selected)) {
                keyboardFocusedEntry = .tab(selected)
                return
            }
            if let gid = items.first(where: { $0.id == selected })?.groupID,
               visibleEntries.contains(.chip(gid)) {
                keyboardFocusedEntry = .chip(gid)
                return
            }
        }
        keyboardFocusedEntry = visibleEntries.first
    }

    private func syncKeyboardFocusAppearance() {
        let activeEntry = isKeyboardFocused ? keyboardFocusedEntry : nil
        for (id, cell) in cells {
            cell.isKeyboardFocused = (activeEntry == .tab(id))
        }
        for (gid, chip) in chips {
            chip.isKeyboardFocused = (activeEntry == .chip(gid))
        }
    }

    private func moveKeyboardFocus(by delta: Int) {
        guard !visibleEntries.isEmpty else { return }
        ensureValidKeyboardFocus()
        let count = visibleEntries.count
        let currentIdx = keyboardFocusedEntry.flatMap { visibleEntries.firstIndex(of: $0) } ?? 0
        let nextIdx = ((currentIdx + delta) % count + count) % count
        keyboardFocusedEntry = visibleEntries[nextIdx]
        isKeyboardFocused = true
        syncKeyboardFocusAppearance()
        announceKeyboardFocus()
    }

    private func announceKeyboardFocus() {
        guard let focused = keyboardFocusedEntry else { return }
        let target: NSView?
        switch focused {
        case .tab(let id): target = cells[id]
        case .chip(let gid): target = chips[gid]
        }
        if let target {
            NSAccessibility.post(element: target, notification: .focusedUIElementChanged)
        }
    }

    private func activateFocusedEntry() {
        ensureValidKeyboardFocus()
        guard let focused = keyboardFocusedEntry else { return }
        switch focused {
        case .tab(let id):
            select(id)
        case .chip(let gid):
            delegate?.tabBar(self, didToggleGroupCollapse: gid)
        }
    }

    private func showMenuForFocusedEntry() {
        ensureValidKeyboardFocus()
        guard let focused = keyboardFocusedEntry else { return }
        switch focused {
        case .chip(let gid):
            presentGroupEditor(for: gid, anchoredTo: chips[gid])
        case .tab(let id):
            guard let cell = cells[id], let menu = delegate?.tabBar(self, menuFor: id) else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 4, y: cell.bounds.maxY + 2), in: cell)
        }
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first.map { Int($0.value) }

        if event.keyCode == 53 { // Esc: clear multi-selection or return focus to file list
            if selectedIDs.count > 1 {
                clearMultiSelection()
            } else {
                delegate?.tabBarDidRequestFocusList(self)
            }
            return
        }

        // Shift+F10, Context Menu / Apps key, or ⌃Enter opens tab context menu / GroupEditorMenu
        let isContextMenuKey = ((event.keyCode == 109 || scalar == NSF10FunctionKey) && mods == .shift)
            || event.keyCode == 110 || scalar == NSMenuFunctionKey
            || ((event.keyCode == 36 || event.keyCode == 76) && mods == .control)
        if isContextMenuKey {
            showMenuForFocusedEntry()
            return
        }

        if mods.isEmpty {
            switch event.keyCode {
            case 123: // ←
                moveKeyboardFocus(by: -1)
                return
            case 124: // →
                moveKeyboardFocus(by: 1)
                return
            case 115: // Home
                if let first = visibleEntries.first {
                    keyboardFocusedEntry = first
                    isKeyboardFocused = true
                    syncKeyboardFocusAppearance()
                    announceKeyboardFocus()
                }
                return
            case 119: // End
                if let last = visibleEntries.last {
                    keyboardFocusedEntry = last
                    isKeyboardFocused = true
                    syncKeyboardFocusAppearance()
                    announceKeyboardFocus()
                }
                return
            case 36, 76, 49: // Return, Keypad Enter, Space
                activateFocusedEntry()
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if selectedIDs.count > 1 {
            clearMultiSelection()
        } else {
            delegate?.tabBarDidRequestFocusList(self)
        }
    }

    // MARK: - Mouse Wheel Tab Switching (Vertical & Horizontal, Non-Wrapping)

    override func scrollWheel(with event: NSEvent) {
        let visibleNonCollapsed = items.filter { item in
            guard !item.isPinned, let gid = item.groupID else { return true }
            return groupMap[gid]?.isCollapsed != true
        }
        guard !visibleNonCollapsed.isEmpty,
              let selected,
              let currentIdx = visibleNonCollapsed.firstIndex(where: { $0.id == selected }) else {
            super.scrollWheel(with: event)
            return
        }

        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let useHorizontal = abs(dx) >= abs(dy)
        let rawDelta = useHorizontal ? dx : dy
        guard rawDelta != 0 else { return }

        if event.phase == .began { scrollDistance = 0 }
        // Wheel up / tilt left selects previous (-1); wheel down / tilt right selects next (+1).
        // On macOS, positive scrollingDeltaY (non-natural) = wheel up -> previous (-1);
        // positive scrollingDeltaX = scroll left -> previous (-1).
        let signedDelta: CGFloat
        if event.isDirectionInvertedFromDevice {
            signedDelta = useHorizontal ? -rawDelta : rawDelta
        } else {
            signedDelta = -rawDelta
        }
        scrollDistance += signedDelta

        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 24 : 0.5
        if abs(scrollDistance) >= threshold {
            let step = scrollDistance > 0 ? 1 : -1
            let target = min(max(currentIdx + step, 0), visibleNonCollapsed.count - 1)
            scrollDistance = 0
            if target != currentIdx {
                select(visibleNonCollapsed[target].id)
            }
        }
    }

    // MARK: - Dragging Tabs & Group Chips

    private func capturePreDragEntryFrames() {
        var frames: [StripEntry: NSRect] = [:]
        for entry in visibleEntries {
            switch entry {
            case .chip(let gid):
                if let chip = chips[gid], !chip.isHidden { frames[entry] = chip.frame }
            case .tab(let id):
                if let cell = cells[id], !cell.isHidden { frames[entry] = cell.frame }
            }
        }
        preDragEntryFrames = frames
    }

    private func referenceFrame(for entry: StripEntry) -> NSRect? {
        if let snapshot = preDragEntryFrames[entry] { return snapshot }
        switch entry {
        case .chip(let gid):
            guard let chip = chips[gid], !chip.isHidden else { return nil }
            return chip.frame
        case .tab(let id):
            guard let cell = cells[id], !cell.isHidden else { return nil }
            return cell.frame
        }
    }

    fileprivate func track(_ cell: ChromeTabCell, event: NSEvent) {
        let id = cell.item.id
        let modifiers = event.modifierFlags
        let hadMultiSelection = selectedIDs.count > 1 && selectedIDs.contains(id)
        if !hadMultiSelection || modifiers.contains(.command) || modifiers.contains(.shift) {
            handleTabSelection(id, modifiers: modifiers)
        }
        guard let window else { return }

        let start = convert(event.locationInWindow, from: nil)
        grabOffset = start.x - cell.frame.minX
        var didDrag = false
        let movingIDs = (selectedIDs.count > 1 && selectedIDs.contains(id)) ? orderedSelectedIDs : [id]

        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp {
                let finalInsertion = dropInsertionIndex
                let finalJoinGroup = dropJoinGroupID
                let wasAllowed = dropAllowed
                clearDropFeedback()
                draggedPrimaryID = nil
                draggedTabIDs = []
                preDragEntryFrames = [:]
                if didDrag, let finalInsertion, wasAllowed {
                    let draggedItem = items.first(where: { $0.id == id })
                    let oldGroup = draggedItem?.groupID
                    let wasPinned = draggedItem?.isPinned == true
                    let crossedPinBoundary = (wasPinned && finalInsertion > pinnedCount) || (!wasPinned && finalInsertion < pinnedCount)
                    if movingIDs.count > 1 || finalJoinGroup != oldGroup || crossedPinBoundary {
                        delegate?.tabBar(self, didMove: movingIDs, to: finalInsertion, joinGroup: finalJoinGroup)
                    } else if let oldIdx = items.firstIndex(where: { $0.id == id }) {
                        let destination = finalInsertion > oldIdx ? finalInsertion - 1 : finalInsertion
                        if destination != oldIdx {
                            delegate?.tabBar(self, didMove: movingIDs, to: finalInsertion, joinGroup: finalJoinGroup)
                        }
                    }
                } else if !didDrag && hadMultiSelection && !modifiers.contains(.command) && !modifiers.contains(.shift) {
                    handleTabSelection(id, modifiers: [])
                }
                positionTabs(animated: didDrag)
                return
            }

            let point = convert(next.locationInWindow, from: nil)
            if !didDrag {
                if hypot(point.x - start.x, point.y - start.y) < 5 { continue }
                didDrag = true
                capturePreDragEntryFrames()
                draggedPrimaryID = id
                draggedTabIDs = movingIDs
                // Keep dragged cell visually above sibling tabs while gliding across the strip.
                addSubview(cell, positioned: .below, relativeTo: accent)
            }

            // Pulling vertically out of the tab bar starts an AppKit drag session for cross-pane / tear-off docking.
            if point.y < -12 || point.y > bounds.height + 12 {
                clearDropFeedback()
                beginExternalTabDrag(primaryCell: cell, movingIDs: movingIDs, event: next)
                return
            }

            let rawX = point.x - grabOffset
            let maximum = max(0, bounds.width - cell.frame.width)
            let resisted = rawX < 0
                ? Motion.rubberband(rawX, dimension: bounds.width)
                : (rawX > maximum ? maximum + Motion.rubberband(rawX - maximum, dimension: bounds.width) : rawX)
            cell.frame.origin.x = resisted

            let screenPt = window.convertPoint(toScreen: next.locationInWindow)
            updateStripInsertionPlan(atLocalPoint: point, screenPoint: screenPt, incomingCount: movingIDs.count,
                                     movingIDs: movingIDs, isGroupDrag: false, minIndex: 0)
        }
    }

    private func beginExternalTabDrag(primaryCell: ChromeTabCell, movingIDs: [UUID], event: NSEvent) {
        let extras = movingIDs.filter { $0 != primaryCell.item.id }
        let payload = TabDragPayload(
            windowNumber: window?.windowNumber ?? 0,
            paneID: paneID,
            tabID: primaryCell.item.id,
            additionalTabIDs: extras.isEmpty ? nil : extras
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        let writer = NSPasteboardItem()
        writer.setData(data, forType: .folderSplitterTab)
        let dragging = NSDraggingItem(pasteboardWriter: writer)
        let dragFrame = primaryCell.frame
        let image = snapshotImage(of: primaryCell)
        dragging.setDraggingFrame(dragFrame, contents: image)
        if let originalFrame = preDragEntryFrames[.tab(primaryCell.item.id)] {
            primaryCell.frame = originalFrame
        }
        draggedPrimaryID = primaryCell.item.id
        draggedTabIDs = movingIDs
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    private func beginGroupDrag(groupID: UUID, chip: TabGroupChipView, event: NSEvent) {
        let payload = TabGroupDragPayload(
            windowNumber: window?.windowNumber ?? 0,
            paneID: paneID,
            groupID: groupID
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        let writer = NSPasteboardItem()
        writer.setData(data, forType: .folderSplitterTabGroup)
        let dragging = NSDraggingItem(pasteboardWriter: writer)
        dragging.setDraggingFrame(chip.frame, contents: snapshotImage(of: chip))
        draggedGroupID = groupID
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    private func snapshotImage(of view: NSView) -> NSImage {
        let image = NSImage(size: view.bounds.size)
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .move }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let tabID = draggedPrimaryID
        let movingIDs = draggedTabIDs
        let groupID = draggedGroupID
        draggedPrimaryID = nil
        draggedTabIDs = []
        draggedGroupID = nil
        preDragEntryFrames = [:]
        clearDropFeedback()
        positionTabs(animated: true)

        guard operation.isEmpty,
              !NSApp.windows.contains(where: { $0.isVisible && $0.frame.contains(screenPoint) }) else { return }
        if let groupID {
            delegate?.tabBar(self, didTearOffGroup: groupID, at: screenPoint)
        } else if !movingIDs.isEmpty {
            delegate?.tabBar(self, didTearOff: movingIDs, at: screenPoint)
        } else if let tabID {
            delegate?.tabBar(self, didTearOff: [tabID], at: screenPoint)
        }
    }

    // MARK: - NSDraggingDestination (Tabs, Groups, Dual-Zone File Drops, 300ms Dwell, 600ms Hover)

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let point = convert(sender.draggingLocation, from: nil)
        let screenPoint = window?.convertPoint(toScreen: sender.draggingLocation) ?? sender.draggingLocation
        let pb = sender.draggingPasteboard

        // 1. Group chip drag
        if pb.data(forType: .folderSplitterTabGroup) != nil {
            cancelSpringLoad()
            clearFolderDropTarget()
            updateStripInsertionPlan(atLocalPoint: point, screenPoint: screenPoint, incomingCount: 1,
                                     movingIDs: [], isGroupDrag: true, minIndex: pinnedCount)
            return dropAllowed ? .move : []
        }

        // 2. Tab drag (single or multi-select)
        if let data = pb.data(forType: .folderSplitterTab),
           let payload = try? JSONDecoder().decode(TabDragPayload.self, from: data) {
            cancelSpringLoad()
            clearFolderDropTarget()
            let count = 1 + (payload.additionalTabIDs?.count ?? 0)
            let moving = payload.paneID == paneID ? ([payload.tabID] + (payload.additionalTabIDs ?? [])) : []
            updateStripInsertionPlan(atLocalPoint: point, screenPoint: screenPoint, incomingCount: count,
                                     movingIDs: moving, isGroupDrag: false, minIndex: 0)
            return dropAllowed ? .move : []
        }

        // 3. File / Folder / Remote Item drops — Dual-Zone (Windows ExplorerPane.FolderTabDrop + OpenInTab)
        let urls = FileDrop.readURLs(from: pb)
        guard !urls.isEmpty else {
            clearDropFeedback()
            return []
        }

        // Hovering any inactive tab for 600ms activates it so user can drop into its file list.
        if let hoveredCell = visibleTabIDs.compactMap({ cells[$0] }).first(where: { $0.frame.contains(point) }) {
            scheduleHoverActivation(for: hoveredCell.item.id)
        } else {
            cancelSpringLoad()
        }

        // Zone A: Middle half of a tab (at least 6pt from left & right edge) -> transfer INTO tab's folder!
        if let middleCell = folderDropCell(at: point) {
            clearStripDwellAndInsertion()
            let operation = delegate?.tabBar(self, validateFiles: urls, onto: middleCell.item.id, operation: sender.draggingSourceOperationMask) ?? []
            setFolderDropTarget(operation.isEmpty ? nil : middleCell.item.id)
            return operation
        }

        // Zone B: Outer quarters / gaps / empty strip / `+` button / group chips -> open dropped items as new tabs!
        clearFolderDropTarget()
        updateStripInsertionPlan(atLocalPoint: point, screenPoint: screenPoint, incomingCount: urls.count,
                                 movingIDs: [], isGroupDrag: false, minIndex: pinnedCount)
        let insertion = dropInsertionIndex ?? items.count
        let allowed = dropAllowed && (delegate?.tabBar(self, validateNewTabDrop: urls, at: insertion, joinGroup: dropJoinGroupID) ?? false)
        dropAllowed = allowed
        if !allowed {
            cancelDwellTimers()
            dropJoinGroupID = nil
            applyGroupJoinFeedback(groupID: nil, incomingCount: 0)
        }
        refreshFeedbackOverlay()
        return allowed ? .link : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        clearDropFeedback()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let insertion = dropInsertionIndex ?? items.count
        let joinGroup = dropJoinGroupID
        let targetFolderTab = folderDropTargetID
        defer { clearDropFeedback() }

        let pb = sender.draggingPasteboard
        if let data = pb.data(forType: .folderSplitterTabGroup),
           let payload = try? JSONDecoder().decode(TabGroupDragPayload.self, from: data) {
            if payload.paneID == paneID {
                delegate?.tabBar(self, didReorderGroup: payload.groupID, to: insertion)
                return true
            }
            return delegate?.tabBar(self, acceptGroup: payload, at: insertion) ?? false
        }

        if let data = pb.data(forType: .folderSplitterTab),
           let payload = try? JSONDecoder().decode(TabDragPayload.self, from: data) {
            return delegate?.tabBar(self, acceptTab: payload, at: insertion, joinGroup: joinGroup) ?? false
        }

        let urls = FileDrop.readURLs(from: pb)
        guard !urls.isEmpty else { return false }

        let point = convert(sender.draggingLocation, from: nil)
        if let middleCell = folderDropCell(at: point) ?? targetFolderTab.flatMap({ cells[$0] }) {
            return delegate?.tabBar(self, acceptFiles: urls, onto: middleCell.item.id, operation: sender.draggingSourceOperationMask) ?? false
        }
        return delegate?.tabBar(self, acceptNewTabDrop: urls, at: insertion, joinGroup: joinGroup) ?? false
    }

    /// Exact port of Windows `FolderDropTabAt`: middle half of a tab, at least 6pt from each edge.
    private func folderDropCell(at localPoint: NSPoint) -> ChromeTabCell? {
        for id in visibleTabIDs {
            guard let cell = cells[id], !cell.isHidden, cell.frame.contains(localPoint) else { continue }
            let edge = max(cell.frame.width / 4, 6)
            if localPoint.x >= cell.frame.minX + edge && localPoint.x < cell.frame.maxX - edge {
                return cell
            }
            return nil
        }
        return nil
    }

    private func setFolderDropTarget(_ id: UUID?) {
        guard folderDropTargetID != id else { return }
        if let old = folderDropTargetID { cells[old]?.isDropTarget = false }
        folderDropTargetID = id
        if let id { cells[id]?.isDropTarget = true }
    }

    private func clearFolderDropTarget() {
        setFolderDropTarget(nil)
    }

    // MARK: - 300ms Group Drop Dwell & Strip Insertion Planning

    private func updateStripInsertionPlan(atLocalPoint point: NSPoint, screenPoint: NSPoint,
                                          incomingCount: Int, movingIDs: [UUID],
                                          isGroupDrag: Bool, minIndex: Int) {
        lastDragScreenPoint = screenPoint
        dropIncomingCount = incomingCount
        var insertion = 0
        var joinGroup: UUID?
        var dwellCandidate: UUID?
        var collapsedCandidate = false

        entryLoop: for entry in visibleEntries {
            switch entry {
            case .chip(let gid):
                guard let chipFrame = referenceFrame(for: entry), let group = groupMap[gid] else { continue }
                let firstIdx = items.firstIndex(where: { !$0.isPinned && $0.groupID == gid }) ?? items.count
                let lastIdx = items.lastIndex(where: { !$0.isPinned && $0.groupID == gid }) ?? firstIdx
                if group.isCollapsed {
                    if point.x < chipFrame.midX {
                        joinGroup = nil
                        insertion = firstIdx
                        break entryLoop
                    }
                    if point.x <= chipFrame.maxX {
                        insertion = lastIdx + 1
                        dwellCandidate = gid
                        collapsedCandidate = true
                        break entryLoop
                    }
                    joinGroup = nil
                    insertion = lastIdx + 1
                } else {
                    if point.x < chipFrame.midX {
                        joinGroup = nil
                        insertion = firstIdx
                        break entryLoop
                    }
                    insertion = firstIdx
                    joinGroup = gid
                    if point.x <= chipFrame.maxX { break entryLoop }
                }

            case .tab(let id):
                guard let cellFrame = referenceFrame(for: entry),
                      let index = items.firstIndex(where: { $0.id == id }) else { continue }
                if point.x < cellFrame.midX {
                    insertion = index
                    break entryLoop
                }
                joinGroup = nil
                insertion = index + 1
                if point.x <= cellFrame.maxX { break entryLoop }
            }
        }

        // Check trailing half / gap right after the last member of an expanded group.
        if !collapsedCandidate && insertion > 0 && insertion <= items.count,
           !items[insertion - 1].isPinned,
           let endGID = items[insertion - 1].groupID,
           let endGroup = groupMap[endGID], !endGroup.isCollapsed,
           (insertion == items.count || items[insertion].groupID != endGID),
           let lastCellFrame = referenceFrame(for: .tab(items[insertion - 1].id)) {
            var gapEnd = add.frame.minX
            for entry in visibleEntries {
                if let f = referenceFrame(for: entry), f.minX >= lastCellFrame.maxX && f != lastCellFrame {
                    gapEnd = min(gapEnd, f.minX)
                }
            }
            if point.x >= lastCellFrame.midX && point.x < gapEnd {
                dwellCandidate = endGID
            }
        }

        // Implicit interior join when inserting strictly between two members of the same expanded group.
        if !isGroupDrag && joinGroup == nil && insertion > 0 && insertion < items.count,
           let beforeGID = items[insertion - 1].groupID, items[insertion].groupID == beforeGID,
           groupMap[beforeGID]?.isCollapsed != true {
            joinGroup = beforeGID
        }

        // Run 300ms dwell state machine for expanded end / collapsed chip.
        if !isGroupDrag {
            if let candidate = dwellCandidate {
                if canFitIntoGroup(candidate, incomingCount: incomingCount, movingIDs: movingIDs) {
                    if dwellGroupID != candidate || dwellCollapsed != collapsedCandidate {
                        cancelDwellTimers()
                        dwellGroupID = candidate
                        dwellCollapsed = collapsedCandidate
                        dwellArmed = false
                        dwellStartedAt = ProcessInfo.processInfo.systemUptime
                        startDwellTimers()
                    }
                    if dwellArmed { joinGroup = candidate }
                } else {
                    cancelDwellTimers()
                }
            } else {
                cancelDwellTimers()
            }
        } else {
            cancelDwellTimers()
            joinGroup = nil
            insertion = snapToGroupBoundary(insertion)
        }

        insertion = min(max(insertion, min(max(minIndex, 0), items.count)), items.count)

        let externalAddCount = movingIDs.isEmpty ? incomingCount : 0
        var allowed = items.count + externalAddCount <= Self.maxTabsPerPane
        if allowed, let gid = joinGroup {
            allowed = canFitIntoGroup(gid, incomingCount: incomingCount, movingIDs: movingIDs)
        }

        dropInsertionIndex = insertion
        dropJoinGroupID = allowed ? joinGroup : nil
        dropAllowed = allowed
        dropMarkerX = insertionX(for: insertion, joinGroup: dropJoinGroupID)

        applyGroupJoinFeedback(groupID: dropJoinGroupID, incomingCount: incomingCount)
        refreshFeedbackOverlay()
    }

    private func canFitIntoGroup(_ groupID: UUID, incomingCount: Int, movingIDs: [UUID]) -> Bool {
        let movingSet = Set(movingIDs)
        let remainingMembers = items.filter { !$0.isPinned && $0.groupID == groupID && !movingSet.contains($0.id) }.count
        if !movingSet.isEmpty && remainingMembers == 0 { return false }
        return remainingMembers + incomingCount <= SavedGroup.maxTabs
    }

    private func snapToGroupBoundary(_ index: Int) -> Int {
        let clamped = max(pinnedCount, index)
        guard clamped > 0, clamped < items.count,
              let gid = items[clamped - 1].groupID, items[clamped].groupID == gid else { return clamped }
        let first = items.firstIndex(where: { !$0.isPinned && $0.groupID == gid }) ?? clamped
        let end = (items.lastIndex(where: { !$0.isPinned && $0.groupID == gid }) ?? clamped) + 1
        return (clamped - first) <= (end - clamped) ? first : end
    }

    private func insertionX(for insertion: Int, joinGroup: UUID?) -> CGFloat {
        var fallback: CGFloat = 6
        for entry in visibleEntries {
            switch entry {
            case .chip(let gid):
                guard let chipFrame = referenceFrame(for: entry) else { continue }
                let first = items.firstIndex(where: { !$0.isPinned && $0.groupID == gid }) ?? items.count
                if insertion <= first {
                    return (insertion == first && joinGroup == gid) ? chipFrame.maxX : chipFrame.minX
                }
                let last = items.lastIndex(where: { !$0.isPinned && $0.groupID == gid }) ?? first
                if groupMap[gid]?.isCollapsed == true && insertion == last + 1 {
                    fallback = chipFrame.maxX
                }
            case .tab(let id):
                guard let cellFrame = referenceFrame(for: entry),
                      let index = items.firstIndex(where: { $0.id == id }) else { continue }
                if insertion <= index { return cellFrame.minX }
                fallback = cellFrame.maxX
            }
        }
        return min(fallback, add.frame.minX)
    }

    private func startDwellTimers() {
        dwellTimer?.invalidate()
        dwellProgressTimer?.invalidate()
        let dwellInterval = Self.groupJoinDwellMilliseconds / 1000.0
        let joinTimer = Timer(timeInterval: dwellInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dropAllowed, let gid = self.dwellGroupID else { return }
                self.dwellProgressTimer?.invalidate()
                self.dwellProgressTimer = nil
                self.dwellArmed = true
                self.dropJoinGroupID = gid
                self.applyGroupJoinFeedback(groupID: gid, incomingCount: self.dropIncomingCount)
                self.refreshFeedbackOverlay()
            }
        }
        RunLoop.main.add(joinTimer, forMode: .common)
        dwellTimer = joinTimer

        let progressTimer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dropAllowed, self.dwellGroupID != nil, !self.dwellArmed else {
                    self?.dwellProgressTimer?.invalidate()
                    self?.dwellProgressTimer = nil
                    return
                }
                self.refreshFeedbackOverlay()
            }
        }
        RunLoop.main.add(progressTimer, forMode: .common)
        dwellProgressTimer = progressTimer
    }

    private func cancelDwellTimers() {
        dwellTimer?.invalidate()
        dwellTimer = nil
        dwellProgressTimer?.invalidate()
        dwellProgressTimer = nil
        dwellGroupID = nil
        dwellCollapsed = false
        dwellArmed = false
    }

    private func applyGroupJoinFeedback(groupID: UUID?, incomingCount: Int) {
        for (gid, chip) in chips {
            chip.dropJoinArmed = (gid == groupID)
            chip.dropJoinCount = (gid == groupID) ? incomingCount : 0
        }
        for item in items {
            cells[item.id]?.dropJoinArmed = (groupID != nil && !item.isPinned && item.groupID == groupID)
        }
    }

    private func refreshFeedbackOverlay() {
        guard let markerX = dropMarkerX else {
            feedbackOverlay.isHidden = true
            return
        }
        let progress: CGFloat
        if let _ = dwellGroupID {
            if dwellArmed {
                progress = 1
            } else {
                let elapsed = (ProcessInfo.processInfo.systemUptime - dwellStartedAt) * 1000.0
                progress = CGFloat(min(max(elapsed / Self.groupJoinDwellMilliseconds, 0), 1))
            }
        } else {
            progress = 0
        }

        let dwellColor = dwellGroupID.flatMap { groupMap[$0]?.color }
        let joinColor = dropJoinGroupID.flatMap { groupMap[$0]?.color }
        var ghostRect: NSRect = .zero
        if let gid = dropJoinGroupID, groupMap[gid]?.isCollapsed != true {
            var ghostWidth: CGFloat = 110
            for item in items where !item.isPinned && item.groupID == gid {
                if let frame = referenceFrame(for: .tab(item.id)) { ghostWidth = frame.width }
            }
            let clampedX = min(max(markerX + 3, 6), max(6, add.frame.minX - ghostWidth))
            ghostRect = NSRect(x: clampedX, y: 4, width: max(36, min(ghostWidth, add.frame.minX - clampedX)), height: max(18, bounds.height - 8))
        }

        feedbackOverlay.configure(
            markerX: markerX,
            allowed: dropAllowed,
            joinGroupColor: joinColor,
            dwellGroupColor: dwellColor,
            dwellProgress: progress,
            ghostSlot: ghostRect
        )
        feedbackOverlay.isHidden = false
    }

    private func clearStripDwellAndInsertion() {
        cancelDwellTimers()
        dropInsertionIndex = nil
        dropJoinGroupID = nil
        dropAllowed = true
        dropMarkerX = nil
        applyGroupJoinFeedback(groupID: nil, incomingCount: 0)
        feedbackOverlay.isHidden = true
    }

    private func scheduleHoverActivation(for id: UUID) {
        guard id != selected else { cancelSpringLoad(); return }
        guard springID != id else { return }
        cancelSpringLoad()
        springID = id
        springTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.hoverActivateMilliseconds))
            guard !Task.isCancelled, let self else { return }
            self.select(id)
        }
    }

    private func cancelSpringLoad() {
        springTask?.cancel()
        springTask = nil
        springID = nil
    }

    private func clearDropFeedback() {
        cancelSpringLoad()
        clearFolderDropTarget()
        clearStripDwellAndInsertion()
    }
}

// MARK: - Group Drop Feedback Overlay (Marker + 300ms Vertical Dwell Fill + Dashed "+" Ghost Slot)

@MainActor
private final class GroupDropFeedbackOverlay: NSView {
    private var markerX: CGFloat = 0
    private var allowed = true
    private var joinGroupColor: TabGroupColor?
    private var dwellGroupColor: TabGroupColor?
    private var dwellProgress: CGFloat = 0
    private var ghostSlot: NSRect = .zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(markerX: CGFloat, allowed: Bool, joinGroupColor: TabGroupColor?,
                   dwellGroupColor: TabGroupColor?, dwellProgress: CGFloat, ghostSlot: NSRect) {
        self.markerX = markerX
        self.allowed = allowed
        self.joinGroupColor = joinGroupColor
        self.dwellGroupColor = dwellGroupColor
        self.dwellProgress = dwellProgress
        self.ghostSlot = ghostSlot
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let markerColor: NSColor
        if !allowed {
            markerColor = Palette.errorText
        } else if let joinGroupColor {
            markerColor = Palette.tabGroupColors(joinGroupColor).fill
        } else {
            markerColor = Palette.accent
        }

        // Dashed "+" ghost slot when joining an expanded group.
        if let joinGroupColor, ghostSlot.width > 6, ghostSlot.height > 6 {
            let swatch = Palette.tabGroupColors(joinGroupColor)
            let slotPath = NSBezierPath(roundedRect: ghostSlot.insetBy(dx: 1, dy: 1), xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius)
            swatch.hover.setFill()
            slotPath.fill()

            swatch.fill.setStroke()
            slotPath.lineWidth = 1.8
            let dash: [CGFloat] = [4, 3]
            slotPath.setLineDash(dash, count: dash.count, phase: 0)
            slotPath.stroke()

            let cx = ghostSlot.midX
            let cy = ghostSlot.midY
            let r = max(4, ghostSlot.height / 5.5)
            let plus = NSBezierPath()
            plus.lineWidth = 1.8
            plus.lineCapStyle = .round
            plus.move(to: NSPoint(x: cx - r, y: cy))
            plus.line(to: NSPoint(x: cx + r, y: cy))
            plus.move(to: NSPoint(x: cx, y: cy - r))
            plus.line(to: NSPoint(x: cx, y: cy + r))
            swatch.text.setStroke()
            plus.stroke()
        }

        // Insertion bar.
        let markerRect = NSRect(x: markerX - 1.5, y: 3, width: 3, height: max(4, bounds.height - 6))
        markerColor.setFill()
        NSBezierPath(roundedRect: markerRect, xRadius: 1.5, yRadius: 1.5).fill()

        // 300ms vertical dwell fill rising from bottom to top before armed.
        if joinGroupColor == nil, let dwellGroupColor, dwellProgress > 0 {
            let fillHeight = max(2, markerRect.height * dwellProgress)
            let progressRect = NSRect(x: markerRect.minX, y: markerRect.maxY - fillHeight, width: 6, height: fillHeight)
            Palette.tabGroupColors(dwellGroupColor).fill.setFill()
            NSBezierPath(roundedRect: progressRect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

// MARK: - Tab Cell (Active Raised Surface, Pinned Compact Mode, 3px/6px Group Underline, Multi-Select, Drop Outline)

@MainActor
private final class ChromeTabCell: NSView {
    weak var bar: TabBarView?
    var item: TabBarItem { didSet { refresh() } }
    var selected = false { didSet { if selected != oldValue { refresh() } } }
    var multiSelected = false { didSet { if multiSelected != oldValue { needsDisplay = true } } }
    var isCompactPinned = false { didSet { if isCompactPinned != oldValue { needsLayout = true; needsDisplay = true } } }
    var groupColor: TabGroupColor? { didSet { if groupColor != oldValue { needsDisplay = true } } }
    var groupLabel: String? { didSet { if groupLabel != oldValue { refreshAccessibility() } } }
    var dropJoinArmed = false { didSet { if dropJoinArmed != oldValue { needsDisplay = true } } }
    var isDropTarget = false { didSet { if isDropTarget != oldValue { needsDisplay = true } } }
    var isKeyboardFocused = false { didSet { if isKeyboardFocused != oldValue { needsDisplay = true } } }
    var showsTrailingDivider = true { didSet { if showsTrailingDivider != oldValue { needsDisplay = true } } }

    private let title = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let closeButton = TabCloseButton()
    private let pinButton = TabPinButton()
    private var hovered = false { didSet { if hovered != oldValue { needsLayout = true; needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(item: TabBarItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        title.lineBreakMode = .byTruncatingTail
        addSubview(title)
        addSubview(icon)

        closeButton.target = self
        closeButton.action = #selector(closeTab)
        closeButton.setAccessibilityLabel(uiText("Close tab"))
        closeButton.toolTip = MacShortcutText.adapt(uiText("Close current tab (Ctrl+W)"))
        addSubview(closeButton)

        pinButton.onPress = { [weak self] in
            guard let self else { return }
            self.bar?.unpin(self.item.id)
        }
        pinButton.toolTip = MacShortcutText.adapt(uiText("Unpin tab"))
        pinButton.setAccessibilityLabel(uiText("Unpin tab"))
        addSubview(pinButton)

        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: uiText("Close tab"), target: self, selector: #selector(accessibilityClose))
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func refresh() {
        title.stringValue = item.title
        title.font = selected ? Typography.tabTitleSelected : Typography.tabTitle
        title.textColor = (selected || multiSelected) ? Palette.text : Palette.muted
        icon.image = bar?.resolvedIcon(for: item)
            ?? item.icon
            ?? (item.isRemote && item.serverAlias != nil
                ? ServerIconRenderer.icon(for: item.serverAlias!, size: 16)
                : NSImage(systemSymbolName: item.isBlank ? "square.dashed" : "folder", accessibilityDescription: nil))

        let baseTip = item.toolTip ?? item.title
        if item.isPinned {
            toolTip = baseTip
        } else {
            let hint = MacShortcutText.adapt(uiText(selected ? "Close current tab (Ctrl+W)" : "Select this tab, then close with Ctrl+W"))
            toolTip = "\(baseTip)\n\(hint)"
        }
        pinButton.toolTip = MacShortcutText.adapt(uiText("Unpin tab"))
        closeButton.toolTip = MacShortcutText.adapt(uiText("Close current tab (Ctrl+W)"))
        refreshAccessibility()
        needsLayout = true
        needsDisplay = true
    }

    private func refreshAccessibility() {
        let accessible: String
        if item.isPinned {
            accessible = uiText("Pinned tab: {0}", item.title)
        } else if let groupLabel {
            accessible = uiText("Folder tab: {0}, group: {1}", item.title, groupLabel)
        } else {
            accessible = item.title
        }
        setAccessibilityLabel(accessible)
        setAccessibilityValue(selected ? 1 : 0)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 7
        if selected {
            // Raised tab merging into header surface below (Windows FlatRenderer.PaintTab parity).
            let body = NSRect(x: 0.5, y: 0.5, width: max(0, bounds.width - 1), height: bounds.height + radius)
            let path = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
            NSGraphicsContext.saveGraphicsState()
            bounds.clip()
            Palette.surface.setFill()
            path.fill()
            Palette.border.setStroke()
            path.lineWidth = Motion.increaseContrast ? 1.5 : 1.0
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()
        } else if multiSelected {
            let rect = NSRect(x: 1, y: 3, width: max(0, bounds.width - 2), height: max(0, bounds.height - 6))
            let path = NSBezierPath(roundedRect: rect, xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius)
            ChromeStyle.blend(Palette.selected, Palette.canvas, fraction: 0.5).setFill()
            path.fill()
            ChromeStyle.blend(Palette.accent, Palette.border, fraction: 0.5).setStroke()
            path.lineWidth = 1
            path.stroke()
        } else if hovered {
            let rect = NSRect(x: 1, y: 3, width: max(0, bounds.width - 2), height: max(0, bounds.height - 6))
            let path = NSBezierPath(roundedRect: rect, xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius)
            Palette.hover.setFill()
            path.fill()
        } else if showsTrailingDivider {
            let inset = bounds.height * 0.25
            Palette.border.setFill()
            NSRect(x: bounds.width - 1, y: inset, width: 1, height: max(0, bounds.height - inset * 2)).fill()
        }

        // Colored bottom underline for unpinned tab group members: 3pt normal, 6pt + top shine when dropJoinArmed.
        if !item.isPinned, let groupColor, bounds.width > 0, bounds.height > 0 {
            let swatch = Palette.tabGroupColors(groupColor)
            let thickness: CGFloat = min(bounds.height, dropJoinArmed ? 6 : 3)
            swatch.fill.setFill()
            NSRect(x: 0, y: bounds.height - thickness, width: bounds.width, height: thickness).fill()
            if dropJoinArmed && thickness > 2 {
                swatch.text.setFill()
                NSRect(x: 0, y: bounds.height - thickness, width: bounds.width, height: max(1, thickness / 4)).fill()
            }
        }

        // Accent outline when files are hovering the middle drop zone of this tab.
        if isDropTarget {
            ChromeStyle.drawDropOutline(in: bounds, radius: Metrics.smallRadius)
        }

        // Crisp focus ring when this tab has keyboard tab-strip focus (⌃⇧F6).
        if isKeyboardFocused {
            let ringRect = bounds.insetBy(dx: 1.5, dy: 2)
            if ringRect.width > 2, ringRect.height > 2 {
                let ring = NSBezierPath(roundedRect: ringRect, xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius)
                Palette.accent.setStroke()
                ring.lineWidth = Motion.increaseContrast ? 2.5 : 2.0
                ring.stroke()
            }
        }
    }

    private static let alwaysCloseWidth: CGFloat = 96

    override func layout() {
        super.layout()
        let midY = (bounds.height - 16) / 2
        icon.frame = NSRect(x: 7, y: midY, width: 16, height: 16)

        if item.isPinned {
            closeButton.isHidden = true
            pinButton.isHidden = false
            pinButton.isProminent = selected || hovered
            pinButton.frame = NSRect(x: max(22, bounds.width - 24), y: (bounds.height - 18) / 2, width: 20, height: 18)
            if isCompactPinned || bounds.width <= Metrics.pinnedTabMinWidth + 2 {
                title.isHidden = true
            } else {
                title.isHidden = false
                title.frame = NSRect(x: 26, y: (bounds.height - 16) / 2, width: max(0, pinButton.frame.minX - 28), height: 16)
            }
            return
        }

        pinButton.isHidden = true
        title.isHidden = false
        let showsClose = selected || hovered || bounds.width >= Self.alwaysCloseWidth
        closeButton.isHidden = !showsClose
        closeButton.isProminent = selected
        closeButton.frame = NSRect(x: bounds.width - 22, y: (bounds.height - 18) / 2, width: 18, height: 18)
        let trailing: CGFloat = showsClose ? 25 : 8
        title.frame = NSRect(x: 27, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 27 - trailing), height: 16)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !closeButton.isHidden && closeButton.frame.contains(pt) { return }
        if !pinButton.isHidden && pinButton.frame.contains(pt) { return }
        bar?.track(self, event: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { bar?.close(item.id) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        bar?.menu(item.id)
    }

    override func accessibilityPerformPress() -> Bool {
        bar?.select(item.id)
        return true
    }

    @objc private func closeTab() { bar?.close(item.id) }
    @objc private func accessibilityClose() -> Bool { bar?.close(item.id); return true }
}

/// The "×" of a tab, themed with `Palette`.
@MainActor
private final class TabCloseButton: NSButton {
    var isProminent = false { didSet { if isProminent != oldValue { needsDisplay = true } } }
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted || hovering {
            (isHighlighted ? Palette.pressed : Palette.hover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius).fill()
        }
        let color = (isProminent || hovering) ? Palette.text : Palette.muted
        ChromeStyle.drawSymbol("xmark", in: bounds, pointSize: 8.5, weight: .bold, color: color)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var isHidden: Bool { didSet { if isHidden { hovering = false } } }
}

/// Clickable pin button shown on pinned tabs to unpin them (matches Windows `FolderTabButton.PaintPin`).
@MainActor
private final class TabPinButton: NSView {
    var isProminent = false { didSet { if isProminent != oldValue { needsDisplay = true } } }
    var onPress: (() -> Void)?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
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
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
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
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }

    override func draw(_ dirtyRect: NSRect) {
        ChromeStyle.drawButtonWash(in: bounds, hovered: hovered, pressed: pressed, selected: false, enabled: true, radius: Metrics.smallRadius)
        let color = (isProminent || hovered) ? Palette.text : Palette.muted
        ChromeStyle.drawSymbol("pin.fill", in: bounds, pointSize: 10, weight: .regular, color: color)
    }
}

/// Small themed icon button for `+`, `▾`, and pane `×` in `TabBarView`.
@MainActor
private final class TabStripIconButton: NSView {
    private let symbol: String
    private let pointSize: CGFloat
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    var onPress: (() -> Void)?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(symbol: String, pointSize: CGFloat) {
        self.symbol = symbol
        self.pointSize = pointSize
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
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        pressed = true
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let pt = convert(next.locationInWindow, from: nil)
            hovered = bounds.contains(pt)
            if next.type == .leftMouseUp {
                let inside = bounds.contains(pt)
                pressed = false
                if isEnabled && inside { onPress?() }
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
        let color = isEnabled ? (hovered ? Palette.text : Palette.muted) : Palette.border
        ChromeStyle.drawSymbol(symbol, in: bounds, pointSize: pointSize, weight: .medium, color: color)
    }
}
