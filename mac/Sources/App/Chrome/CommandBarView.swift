import AppKit

/// Snapshot driving `CommandBarView` (local folder command bar, matching Windows `ExplorerPane.Commands.cs`).
struct CommandBarState: Equatable {
    var hasView: Bool = true
    var selectionCount: Int = 0
    var canPaste: Bool = true
    var archiveURL: URL? = nil
    var sortKey: SortKey = .name
    var sortAscending: Bool = true
    var groupBy: GroupBy = .none
    var viewMode: ViewMode = .list
    var filterText: String = ""
    var canCompare: Bool = true
    var canUndoClose: Bool = false
    var canRedoClose: Bool = false
    var isDetailsPaneShown: Bool = false
}

@MainActor
protocol CommandBarViewDelegate: AnyObject {
    func commandBarWillExecuteFileAction(_ bar: CommandBarView)
    func commandBarDidRequestNewFolder(_ bar: CommandBarView)
    func commandBarDidRequestCut(_ bar: CommandBarView)
    func commandBarDidRequestCopy(_ bar: CommandBarView)
    func commandBarDidRequestPaste(_ bar: CommandBarView)
    func commandBarDidRequestRename(_ bar: CommandBarView)
    func commandBarDidRequestDelete(_ bar: CommandBarView)
    func commandBar(_ bar: CommandBarView, didSelectSortKey key: SortKey, ascending: Bool)
    func commandBar(_ bar: CommandBarView, didSelectGroupBy groupBy: GroupBy)
    func commandBar(_ bar: CommandBarView, didSelectViewMode mode: ViewMode)
    func commandBarDidRequestExtractArchive(_ bar: CommandBarView)
    func commandBarDidRequestCompare(_ bar: CommandBarView)
    func commandBar(_ bar: CommandBarView, didChangeFilter text: String)
    func commandBarDidCommitFilter(_ bar: CommandBarView)
    func commandBarDidRequestUndoClose(_ bar: CommandBarView)
    func commandBarDidRequestRedoClose(_ bar: CommandBarView)
    func commandBarDidToggleHiddenItems(_ bar: CommandBarView)
    func commandBarDidToggleFileExtensions(_ bar: CommandBarView)
    func commandBarDidToggleDetailsPane(_ bar: CommandBarView)
    func commandBarDidToggleCommandBar(_ bar: CommandBarView)
    func commandBar(_ bar: CommandBarView, didChangeDetailsAppearance verticalSeparators: Bool, rowDensity: RowDensity, highlightSortedColumn: Bool)
    func commandBar(_ bar: CommandBarView, didSelectActivePaneColor color: PaneHighlight)
}

extension CommandBarViewDelegate {
    func commandBarWillExecuteFileAction(_ bar: CommandBarView) {}

    private func prepareFileAction(_ bar: CommandBarView) {
        if let window = bar.window, window.firstResponder is NSText {
            window.makeFirstResponder(nil)
        }
        commandBarWillExecuteFileAction(bar)
    }

    func commandBarDidRequestNewFolder(_ bar: CommandBarView) {
        prepareFileAction(bar)
        NSApp.sendAction(#selector(FileCommands.newFolder(_:)), to: nil, from: bar)
    }
    func commandBarDidRequestCut(_ bar: CommandBarView) {
        prepareFileAction(bar)
        NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: bar)
    }
    func commandBarDidRequestCopy(_ bar: CommandBarView) {
        prepareFileAction(bar)
        NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: bar)
    }
    func commandBarDidRequestPaste(_ bar: CommandBarView) {
        prepareFileAction(bar)
        NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: bar)
    }
    func commandBarDidRequestRename(_ bar: CommandBarView) {
        prepareFileAction(bar)
        NSApp.sendAction(#selector(FileCommands.renameSelection(_:)), to: nil, from: bar)
    }
    func commandBarDidRequestDelete(_ bar: CommandBarView) {
        prepareFileAction(bar)
        NSApp.sendAction(#selector(FileCommands.moveToTrash(_:)), to: nil, from: bar)
    }
    func commandBar(_ bar: CommandBarView, didSelectSortKey key: SortKey, ascending: Bool) {}
    func commandBar(_ bar: CommandBarView, didSelectGroupBy groupBy: GroupBy) {}
    func commandBar(_ bar: CommandBarView, didSelectViewMode mode: ViewMode) {}
    func commandBarDidRequestExtractArchive(_ bar: CommandBarView) {
        prepareFileAction(bar)
        NSApp.sendAction(#selector(FileCommands.extractArchive(_:)), to: nil, from: bar)
    }
    func commandBarDidRequestCompare(_ bar: CommandBarView) { NSApp.sendAction(#selector(PaneCommands.comparePanes(_:)), to: nil, from: bar) }
    func commandBar(_ bar: CommandBarView, didChangeFilter text: String) {}
    func commandBarDidCommitFilter(_ bar: CommandBarView) {}
    func commandBarDidRequestUndoClose(_ bar: CommandBarView) { NSApp.sendAction(#selector(PaneCommands.undoClosedTabInPane(_:)), to: nil, from: bar) }
    func commandBarDidRequestRedoClose(_ bar: CommandBarView) { NSApp.sendAction(#selector(PaneCommands.redoClosedTabInPane(_:)), to: nil, from: bar) }
    func commandBarDidToggleHiddenItems(_ bar: CommandBarView) { SettingsStore.shared.update { $0.showHiddenFiles.toggle() } }
    func commandBarDidToggleFileExtensions(_ bar: CommandBarView) { SettingsStore.shared.update { $0.showAllExtensions.toggle() } }
    func commandBarDidToggleDetailsPane(_ bar: CommandBarView) {
        SettingsStore.shared.update {
            if $0.showPreview && $0.showPreviewDetails {
                $0.showPreview = false
            } else {
                $0.showPreview = true
                $0.showPreviewDetails = true
            }
        }
    }
    func commandBarDidToggleCommandBar(_ bar: CommandBarView) { SettingsStore.shared.update { $0.showCommandBar.toggle() } }
    func commandBar(_ bar: CommandBarView, didChangeDetailsAppearance verticalSeparators: Bool, rowDensity: RowDensity, highlightSortedColumn: Bool) {
        SettingsStore.shared.update {
            $0.showVerticalSeparators = verticalSeparators
            $0.rowDensity = rowDensity
            $0.highlightSortedColumn = highlightSortedColumn
        }
    }
    func commandBar(_ bar: CommandBarView, didSelectActivePaneColor color: PaneHighlight) {
        SettingsStore.shared.update { $0.paneHighlight = color }
    }
}

/// Local pane command bar matching Windows `ExplorerPane.Commands.cs`:
/// - Left pill run 1: `New folder`, `Cut`, `Copy`, `Paste`, `Rename`, `Delete`
/// - Left pill run 2: `Sort ▾`, `View ▾` (all 8 `ViewMode` presets + hidden/extensions + all-panes appearance & active color)
/// - Contextual `[Extract all]` (only when an archive is selected/browsed; compacts to icon when narrow)
/// - Right: `[Compare ⇄]`, `[Filter]` rounded field (collapsing to magnifier popover when narrow), `[Undo close]` `[Redo close]`.
@MainActor
final class CommandBarView: NSView {
    weak var delegate: CommandBarViewDelegate?
    var paneNumber = 1 {
        didSet {
            setAccessibilityIdentifier(AccessibilityID.commandBar(paneNumber))
            filterBox.setAccessibilityIdentifier(AccessibilityID.filter(paneNumber))
        }
    }

    private(set) var state = CommandBarState()

    private let newFolderButton = ChromeStripButton(symbol: "folder.badge.plus")
    private let cutButton = ChromeStripButton(symbol: "scissors")
    private let copyButton = ChromeStripButton(symbol: "doc.on.doc")
    private let pasteButton = ChromeStripButton(symbol: "doc.on.clipboard")
    private let renameButton = ChromeStripButton(symbol: "pencil")
    private let deleteButton = ChromeStripButton(symbol: "trash")

    private let sortButton = ChromeStripButton(symbol: "arrow.up.arrow.down", showsDropDownArrow: true)
    private let viewButton = ChromeStripButton(symbol: "eye", showsDropDownArrow: true)
    private let extractButton = ChromeExtractButton()

    private let overflowButton = ChromeStripButton(symbol: "chevron.right.2")
    private let compareButton = ChromeStripButton(symbol: "arrow.left.arrow.right")
    private let filterBox = ChromeFilterField()
    private let filterTrigger = ChromeStripButton(symbol: "magnifyingglass")
    private let undoClose = CloseHistoryButtonView(clockwise: false)
    private let redoClose = CloseHistoryButtonView(clockwise: true)

    private var leftRun1Rect: NSRect = .zero
    private var leftRun2Rect: NSRect = .zero
    private var rightRunRect: NSRect = .zero
    private var overflowedActions: [() -> NSMenuItem] = []
    private weak var activeFilterPopover: FilterPopoverController?
    private var settingsObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let allSubviews: [NSView] = [
            newFolderButton, cutButton, copyButton, pasteButton, renameButton, deleteButton,
            sortButton, viewButton, extractButton, overflowButton,
            compareButton, filterBox, filterTrigger, undoClose, redoClose
        ]
        for sub in allSubviews { addSubview(sub) }

        newFolderButton.onPress = { [weak self] in guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestNewFolder(self) }
        cutButton.onPress = { [weak self] in guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestCut(self) }
        copyButton.onPress = { [weak self] in guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestCopy(self) }
        pasteButton.onPress = { [weak self] in guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestPaste(self) }
        renameButton.onPress = { [weak self] in guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestRename(self) }
        deleteButton.onPress = { [weak self] in guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestDelete(self) }

        sortButton.onPress = { [weak self] in self?.showSortMenu() }
        viewButton.onPress = { [weak self] in self?.showViewMenu() }
        extractButton.onPress = { [weak self] in guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestExtractArchive(self) }
        overflowButton.onPress = { [weak self] in self?.showOverflowMenu() }

        compareButton.onPress = { [weak self] in guard let self else { return }; self.delegate?.commandBarDidRequestCompare(self) }
        filterTrigger.onPress = { [weak self] in self?.presentFilterPopover() }
        undoClose.onPress = { [weak self] in guard let self else { return }; self.delegate?.commandBarDidRequestUndoClose(self) }
        redoClose.onPress = { [weak self] in guard let self else { return }; self.delegate?.commandBarDidRequestRedoClose(self) }

        filterBox.onChange = { [weak self] text in
            guard let self else { return }
            self.state.filterText = text
            self.delegate?.commandBar(self, didChangeFilter: text)
        }
        filterBox.onCommit = { [weak self] in
            guard let self else { return }
            self.delegate?.commandBarDidCommitFilter(self)
        }

        extractButton.isHidden = true
        overflowButton.isHidden = true
        filterTrigger.isHidden = true

        setAccessibilityRole(.toolbar)
        setAccessibilityIdentifier(AccessibilityID.commandBar(paneNumber))
        filterBox.setAccessibilityIdentifier(AccessibilityID.filter(paneNumber))

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshLocalization()
                self?.needsDisplay = true
                for sub in self?.subviews ?? [] { sub.needsDisplay = true }
            }
        }
        refreshLocalization()
        apply(state)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Metrics.commandBarHeight) }

    func apply(_ newState: CommandBarState) {
        let archiveChanged = (state.archiveURL == nil) != (newState.archiveURL == nil)
        state = newState
        let hasView = newState.hasView
        let hasSel = hasView && newState.selectionCount > 0

        newFolderButton.isEnabled = hasView
        cutButton.isEnabled = hasSel
        copyButton.isEnabled = hasSel
        pasteButton.isEnabled = hasView && newState.canPaste
        renameButton.isEnabled = hasSel
        deleteButton.isEnabled = hasSel
        sortButton.isEnabled = hasView
        viewButton.isEnabled = true
        extractButton.isHidden = newState.archiveURL == nil
        extractButton.isEnabled = hasView && newState.archiveURL != nil
        compareButton.isEnabled = newState.canCompare
        filterBox.isEnabled = hasView
        filterTrigger.isEnabled = hasView
        undoClose.isEnabled = newState.canUndoClose
        redoClose.isEnabled = newState.canRedoClose

        if filterBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != newState.filterText.trimmingCharacters(in: .whitespacesAndNewlines) {
            filterBox.setTextSilently(newState.filterText)
        }

        if archiveChanged { needsLayout = true }
        needsDisplay = true
    }

    /// Focuses the inline filter box, or opens the filter popover when the pane is too narrow.
    func focusFilter() {
        guard state.hasView else { return }
        if !filterBox.isHidden {
            filterBox.focusAndSelectAll()
        } else {
            presentFilterPopover()
        }
    }

    private func resignTextFocusIfNeeded() {
        if let window, window.firstResponder is NSText {
            window.makeFirstResponder(nil)
        }
    }

    private func refreshLocalization() {
        newFolderButton.toolTip = MacShortcutText.adapt("\(uiText("New folder")) (⇧⌘N)")
        newFolderButton.setAccessibilityLabel(uiText("New folder"))
        cutButton.toolTip = MacShortcutText.adapt("\(uiText("Cut")) (⌘X)")
        cutButton.setAccessibilityLabel(uiText("Cut"))
        copyButton.toolTip = MacShortcutText.adapt("\(uiText("Copy")) (⌘C)")
        copyButton.setAccessibilityLabel(uiText("Copy"))
        pasteButton.toolTip = MacShortcutText.adapt("\(uiText("Paste")) (⌘V)")
        pasteButton.setAccessibilityLabel(uiText("Paste"))
        renameButton.toolTip = MacShortcutText.adapt("\(uiText("Rename")) (F2)")
        renameButton.setAccessibilityLabel(uiText("Rename"))
        deleteButton.toolTip = MacShortcutText.adapt("\(uiText("Delete")) (⌘⌫)")
        deleteButton.setAccessibilityLabel(uiText("Delete"))
        sortButton.toolTip = MacShortcutText.adapt(uiText("Sort"))
        sortButton.setAccessibilityLabel(uiText("Sort"))
        viewButton.toolTip = MacShortcutText.adapt(uiText("View"))
        viewButton.setAccessibilityLabel(uiText("View"))
        extractButton.title = uiText("Extract all")
        extractButton.toolTip = MacShortcutText.adapt(uiText("Extract all"))
        extractButton.setAccessibilityLabel(uiText("Extract all"))
        compareButton.toolTip = MacShortcutText.adapt(uiText("Compare with the other pane"))
        compareButton.setAccessibilityLabel(uiText("Compare with the other pane"))
        filterTrigger.toolTip = MacShortcutText.adapt(uiText("Filter this folder (Ctrl+F)"))
        filterTrigger.setAccessibilityLabel(uiText("Filter this folder"))
        filterBox.toolTip = MacShortcutText.adapt(uiText("Filter this folder (Ctrl+F)"))
        filterBox.updatePlaceholder(narrow: filterBox.bounds.width < 125, isRemote: false)
        undoClose.toolTip = MacShortcutText.adapt(uiText("Undo tab close in this pane"))
        undoClose.setAccessibilityLabel(uiText("Undo tab close in this pane"))
        redoClose.toolTip = MacShortcutText.adapt(uiText("Redo tab close in this pane"))
        redoClose.setAccessibilityLabel(uiText("Redo tab close in this pane"))
        needsLayout = true
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let h: CGFloat = 24
        let y: CGFloat = floor((bounds.height - h) / 2)
        let padX: CGFloat = 6
        let iconW: CGFloat = 26
        let dropW: CGFloat = 34
        let gap: CGFloat = 6

        // Right-side fixed buttons: [Undo] [Redo] and [Compare]
        var rightX = bounds.width - padX
        redoClose.frame = NSRect(x: rightX - 24, y: y, width: 24, height: h)
        rightX -= 24
        undoClose.frame = NSRect(x: rightX - 24, y: y, width: 24, height: h)
        let historyMinX = undoClose.frame.minX
        rightRunRect = NSRect(x: historyMinX, y: y, width: redoClose.frame.maxX - historyMinX, height: h)
        rightX = historyMinX - gap

        // Measure left buttons.
        let fileButtons: [(ChromeStripButton, () -> NSMenuItem)] = [
            (newFolderButton, { [weak self] in
                guard let self else { return NSMenuItem() }
                return self.makeOverflowItem(uiText("New folder"), enabled: self.newFolderButton.isEnabled) { [weak self] in
                    guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestNewFolder(self)
                }
            }),
            (cutButton, { [weak self] in
                guard let self else { return NSMenuItem() }
                return self.makeOverflowItem(uiText("Cut"), enabled: self.cutButton.isEnabled) { [weak self] in
                    guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestCut(self)
                }
            }),
            (copyButton, { [weak self] in
                guard let self else { return NSMenuItem() }
                return self.makeOverflowItem(uiText("Copy"), enabled: self.copyButton.isEnabled) { [weak self] in
                    guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestCopy(self)
                }
            }),
            (pasteButton, { [weak self] in
                guard let self else { return NSMenuItem() }
                return self.makeOverflowItem(uiText("Paste"), enabled: self.pasteButton.isEnabled) { [weak self] in
                    guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestPaste(self)
                }
            }),
            (renameButton, { [weak self] in
                guard let self else { return NSMenuItem() }
                return self.makeOverflowItem(uiText("Rename"), enabled: self.renameButton.isEnabled) { [weak self] in
                    guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestRename(self)
                }
            }),
            (deleteButton, { [weak self] in
                guard let self else { return NSMenuItem() }
                return self.makeOverflowItem(uiText("Delete"), enabled: self.deleteButton.isEnabled) { [weak self] in
                    guard let self else { return }; self.resignTextFocusIfNeeded(); self.delegate?.commandBarDidRequestDelete(self)
                }
            })
        ]

        // Reserve Compare + minimum filter trigger on the right.
        let compareW = iconW
        let triggerW = iconW

        var x = padX
        overflowedActions = []
        let minRightReserve = compareW + triggerW + gap * 2
        let leftBudget = max(0, rightX - minRightReserve - x)

        // Fit Run 1 (file actions) + Run 2 (Sort, View) + optional Extract.
        let run1FullW = CGFloat(fileButtons.count) * iconW
        let run2FullW = dropW * 2
        let showExtract = state.archiveURL != nil

        var run1MaxX = x
        var run1Count = 0
        for (idx, pair) in fileButtons.enumerated() {
            let needed = (x - padX) + iconW + (idx < fileButtons.count - 1 ? 22 : 0) + gap + run2FullW
            if needed <= leftBudget || idx == 0 {
                pair.0.isHidden = false
                pair.0.frame = NSRect(x: x, y: y, width: iconW, height: h)
                x += iconW
                run1MaxX = x
                run1Count += 1
            } else {
                pair.0.isHidden = true
                overflowedActions.append(pair.1)
            }
        }
        leftRun1Rect = run1Count > 0 ? NSRect(x: padX, y: y, width: run1MaxX - padX, height: h) : .zero
        _ = run1FullW

        x += gap
        let run2Start = x
        sortButton.isHidden = false
        sortButton.frame = NSRect(x: x, y: y, width: dropW, height: h)
        x += dropW
        viewButton.isHidden = false
        viewButton.frame = NSRect(x: x, y: y, width: dropW, height: h)
        x += dropW

        var run2End = x
        if showExtract {
            extractButton.isHidden = false
            let roomForExtract = max(0, rightX - compareW - triggerW - gap * 2 - x - 80)
            let extractW = extractButton.preferredWidth(forAvailable: roomForExtract)
            extractButton.frame = NSRect(x: x, y: y, width: extractW, height: h)
            x += extractW
            run2End = x
        } else {
            extractButton.isHidden = true
        }
        leftRun2Rect = NSRect(x: run2Start, y: y, width: run2End - run2Start, height: h)

        if !overflowedActions.isEmpty {
            overflowButton.isHidden = false
            overflowButton.frame = NSRect(x: x + 4, y: y, width: 22, height: h)
            x = overflowButton.frame.maxX
        } else {
            overflowButton.isHidden = true
        }

        // Right-side Filter + Compare
        let remainingForFilterAndCompare = rightX - x - gap
        let roomForFilter = remainingForFilterAndCompare - compareW - gap
        if roomForFilter >= 70 {
            let filterW = min(220, roomForFilter)
            filterBox.isHidden = false
            filterTrigger.isHidden = true
            filterBox.frame = NSRect(x: rightX - filterW, y: y, width: filterW, height: h)
            filterBox.updatePlaceholder(narrow: filterW < 125, isRemote: false)
            compareButton.frame = NSRect(x: filterBox.frame.minX - gap - compareW, y: y, width: compareW, height: h)
        } else {
            filterBox.isHidden = true
            filterTrigger.isHidden = false
            filterTrigger.frame = NSRect(x: rightX - triggerW, y: y, width: triggerW, height: h)
            compareButton.frame = NSRect(x: filterTrigger.frame.minX - 2 - compareW, y: y, width: compareW, height: h)
        }
        needsDisplay = true
    }

    private func makeOverflowItem(_ title: String, enabled: Bool, action: @escaping () -> Void) -> NSMenuItem {
        let item = ChromeMenuItem(title: title, handler: action)
        item.isEnabled = enabled
        return item
    }

    private func showOverflowMenu() {
        let menu = NSMenu()
        for builder in overflowedActions { menu.addItem(builder()) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: overflowButton.bounds.maxY + 2), in: overflowButton)
    }

    // MARK: - Sort & View Menus (Exact Windows Parity)

    private func showSortMenu() {
        let menu = Self.buildSortMenu(
            currentKey: state.sortKey,
            ascending: state.sortAscending,
            groupBy: state.groupBy,
            onSort: { [weak self] key, asc in
                guard let self else { return }
                self.delegate?.commandBar(self, didSelectSortKey: key, ascending: asc)
            },
            onGroupBy: { [weak self] group in
                guard let self else { return }
                self.delegate?.commandBar(self, didSelectGroupBy: group)
            }
        )
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sortButton.bounds.maxY + 2), in: sortButton)
    }

    private func showViewMenu() {
        let settings = SettingsStore.shared.settings
        let menu = Self.buildViewMenu(
            hasView: state.hasView,
            currentViewMode: state.viewMode,
            isDetailsPaneShown: state.isDetailsPaneShown || (settings.showPreview && settings.showPreviewDetails),
            onViewMode: { [weak self] mode in
                guard let self else { return }
                self.delegate?.commandBar(self, didSelectViewMode: mode)
            },
            onToggleHidden: { [weak self] in
                guard let self else { return }
                self.delegate?.commandBarDidToggleHiddenItems(self)
            },
            onToggleExtensions: { [weak self] in
                guard let self else { return }
                self.delegate?.commandBarDidToggleFileExtensions(self)
            },
            onToggleDetailsPane: { [weak self] in
                guard let self else { return }
                self.delegate?.commandBarDidToggleDetailsPane(self)
            },
            onToggleCommandBar: { [weak self] in
                guard let self else { return }
                self.delegate?.commandBarDidToggleCommandBar(self)
            },
            onDetailsAppearance: { [weak self] sep, density, highlight in
                guard let self else { return }
                self.delegate?.commandBar(self, didChangeDetailsAppearance: sep, rowDensity: density, highlightSortedColumn: highlight)
            },
            onActivePaneColor: { [weak self] color in
                guard let self else { return }
                self.delegate?.commandBar(self, didSelectActivePaneColor: color)
            }
        )
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: viewButton.bounds.maxY + 2), in: viewButton)
    }

    /// Reusable Sort menu builder shared with Pane Options (`⚙`).
    static func buildSortMenu(currentKey: SortKey, ascending: Bool, groupBy: GroupBy,
                              onSort: @escaping (SortKey, Bool) -> Void,
                              onGroupBy: @escaping (GroupBy) -> Void) -> NSMenu {
        let menu = NSMenu()
        ChromeStyle.addSectionHeader(uiText("This pane"), to: menu)
        let keys: [(SortKey, String)] = [
            (.name, "Name"),
            (.modified, "Date modified"),
            (.kind, "Type"),
            (.size, "Size")
        ]
        for (key, labelKey) in keys {
            let item = ChromeMenuItem(title: uiText(labelKey)) { onSort(key, ascending) }
            item.state = currentKey == key ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let ascItem = ChromeMenuItem(title: uiText("Ascending")) { onSort(currentKey, true) }
        ascItem.state = ascending ? .on : .off
        menu.addItem(ascItem)
        let descItem = ChromeMenuItem(title: uiText("Descending")) { onSort(currentKey, false) }
        descItem.state = !ascending ? .on : .off
        menu.addItem(descItem)
        menu.addItem(.separator())
        for group in GroupBy.allCases {
            let item = ChromeMenuItem(title: group.title) { onGroupBy(group) }
            item.state = groupBy == group ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// Reusable View menu builder (all 8 `ViewMode` presets + hidden/extensions + All panes + Active pane color).
    static func buildViewMenu(hasView: Bool, currentViewMode: ViewMode, isDetailsPaneShown: Bool,
                              onViewMode: @escaping (ViewMode) -> Void,
                              onToggleHidden: @escaping () -> Void,
                              onToggleExtensions: @escaping () -> Void,
                              onToggleDetailsPane: @escaping () -> Void,
                              onToggleCommandBar: @escaping () -> Void,
                              onDetailsAppearance: @escaping (Bool, RowDensity, Bool) -> Void,
                              onActivePaneColor: @escaping (PaneHighlight) -> Void) -> NSMenu {
        let settings = SettingsStore.shared.settings
        let menu = NSMenu()
        ChromeStyle.addSectionHeader(uiText("This pane"), to: menu)

        let presets: [(ViewMode, String)] = [
            (.extraLargeIcons, "Extra large icons"),
            (.largeIcons, "Large icons"),
            (.mediumIcons, "Medium icons"),
            (.smallIcons, "Small icons"),
            (.compactList, "List"),
            (.list, "Details"),
            (.tiles, "Tiles"),
            (.content, "Content")
        ]
        for (mode, labelKey) in presets {
            let item = ChromeMenuItem(title: uiText(labelKey)) { onViewMode(mode) }
            item.isEnabled = hasView
            let isChecked = currentViewMode == mode || (mode == .mediumIcons && currentViewMode == .icons)
            item.state = isChecked ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        ChromeStyle.addSectionHeader(tr("Folder options", "폴더 옵션", "文件夹选项", "フォルダーオプション"), to: menu)
        let hidden = ChromeMenuItem(title: uiText("Show hidden items"), handler: onToggleHidden)
        hidden.state = settings.showHiddenFiles ? .on : .off
        menu.addItem(hidden)
        let extensions = ChromeMenuItem(title: uiText("Show file name extensions"), handler: onToggleExtensions)
        extensions.state = settings.showAllExtensions ? .on : .off
        menu.addItem(extensions)

        menu.addItem(.separator())
        ChromeStyle.addSectionHeader(uiText("All panes"), to: menu)
        let details = ChromeMenuItem(title: uiText("Details pane"), handler: onToggleDetailsPane)
        details.state = isDetailsPaneShown ? .on : .off
        menu.addItem(details)
        let commandBar = ChromeMenuItem(title: uiText("Show command bar"), handler: onToggleCommandBar)
        commandBar.state = settings.showCommandBar ? .on : .off
        menu.addItem(commandBar)
        let separators = ChromeMenuItem(title: uiText("Vertical separators")) {
            onDetailsAppearance(!settings.showVerticalSeparators, settings.rowDensity, settings.highlightSortedColumn)
        }
        separators.state = settings.showVerticalSeparators ? .on : .off
        menu.addItem(separators)
        let highlight = ChromeMenuItem(title: uiText("Highlight sorted column")) {
            onDetailsAppearance(settings.showVerticalSeparators, settings.rowDensity, !settings.highlightSortedColumn)
        }
        highlight.state = settings.highlightSortedColumn ? .on : .off
        menu.addItem(highlight)

        // Row spacing submenu
        let spacingMenu = NSMenu()
        for (density, labelKey) in [(RowDensity.compact, "Compact"), (RowDensity.comfortable, "Comfortable")] {
            let item = ChromeMenuItem(title: uiText(labelKey)) {
                onDetailsAppearance(settings.showVerticalSeparators, density, settings.highlightSortedColumn)
            }
            item.state = settings.rowDensity == density ? .on : .off
            spacingMenu.addItem(item)
        }
        let spacingItem = NSMenuItem(title: uiText("Row spacing"), action: nil, keyEquivalent: "")
        spacingItem.submenu = spacingMenu
        menu.addItem(spacingItem)

        // Active pane color submenu
        let colorMenu = NSMenu()
        let colorOptions: [(PaneHighlight, String)] = [
            (.accent, "Theme default"),
            (.blue, "Blue"),
            (.green, "Green"),
            (.amber, "Amber")
        ]
        for (choice, labelKey) in colorOptions {
            let item = ChromeMenuItem(title: uiText(labelKey)) { onActivePaneColor(choice) }
            item.state = settings.paneHighlight == choice ? .on : .off
            colorMenu.addItem(item)
        }
        let colorItem = NSMenuItem(title: uiText("Active pane color"), action: nil, keyEquivalent: "")
        colorItem.submenu = colorMenu
        menu.addItem(colorItem)

        return menu
    }

    // MARK: - Narrow Filter Popover

    private func presentFilterPopover() {
        activeFilterPopover?.close()
        let anchor = filterTrigger.isHidden ? self : filterTrigger
        activeFilterPopover = FilterPopoverController.show(
            of: anchor,
            initialText: state.filterText,
            placeholder: uiText("Filter this folder"),
            onTextChange: { [weak self] text in
                guard let self else { return }
                self.state.filterText = text
                self.filterBox.setTextSilently(text)
                self.delegate?.commandBar(self, didChangeFilter: text)
            },
            onCommit: { [weak self] in
                guard let self else { return }
                self.delegate?.commandBarDidCommitFilter(self)
            },
            onCancel: { [weak self] in
                guard let self else { return }
                self.delegate?.commandBarDidCommitFilter(self)
            }
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Palette.surface.setFill()
        bounds.intersection(dirtyRect).fill()

        for rect in [leftRun1Rect, leftRun2Rect, rightRunRect] where rect.width > 4 {
            ChromeStyle.drawPillRun(in: rect)
        }
        if !compareButton.isHidden {
            let compareContainer = filterBox.isHidden
                ? compareButton.frame.union(filterTrigger.frame)
                : compareButton.frame
            ChromeStyle.drawPillRun(in: compareContainer)
        }

        // Bottom hairline separating command bar from file list.
        Palette.border.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }
}

// MARK: - Shared Internal Chrome Command Bar Controls (used by CommandBarView & ServerCommandBarView)

@MainActor
final class ChromeStripButton: NSView {
    var symbol: String { didSet { if symbol != oldValue { needsDisplay = true } } }
    var title: String = "" { didSet { if title != oldValue { needsDisplay = true } } }
    var showsDropDownArrow: Bool
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    var isChecked = false { didSet { if isChecked != oldValue { needsDisplay = true } } }
    var onPress: (() -> Void)?

    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    init(symbol: String, title: String = "", showsDropDownArrow: Bool = false) {
        self.symbol = symbol
        self.title = title
        self.showsDropDownArrow = showsDropDownArrow
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func preferredWidth(minWidth: CGFloat = 26) -> CGFloat {
        var width: CGFloat = 12
        if !symbol.isEmpty { width += 16 }
        if !title.isEmpty {
            width += ceil((title as NSString).size(withAttributes: [.font: Typography.tabTitle]).width) + (symbol.isEmpty ? 4 : 6)
        }
        if showsDropDownArrow { width += 10 }
        return max(minWidth, width)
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
        ChromeStyle.drawButtonWash(in: bounds, hovered: hovered, pressed: pressed, selected: isChecked, enabled: isEnabled, radius: Metrics.smallRadius)
        let color: NSColor = !isEnabled ? Palette.muted.withAlphaComponent(0.5) : (isChecked ? Palette.accent : Palette.text)
        let arrowSpace: CGFloat = showsDropDownArrow ? 11 : 0
        let contentRect = NSRect(x: 4, y: 0, width: max(0, bounds.width - 8 - arrowSpace), height: bounds.height)

        if !title.isEmpty && !symbol.isEmpty {
            ChromeStyle.drawSymbol(symbol, in: NSRect(x: contentRect.minX, y: 0, width: 16, height: bounds.height), pointSize: 11.5, weight: .regular, color: color)
            let font = Typography.tabTitle
            let textH = ceil(font.ascender - font.descender + 2)
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingTail
            (title as NSString).draw(
                in: NSRect(x: contentRect.minX + 18, y: (bounds.height - textH) / 2, width: max(0, contentRect.width - 18), height: textH),
                withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: p]
            )
        } else if !title.isEmpty {
            let font = Typography.tabTitle
            let textH = ceil(font.ascender - font.descender + 2)
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingTail
            p.alignment = .center
            (title as NSString).draw(
                in: NSRect(x: contentRect.minX, y: (bounds.height - textH) / 2, width: contentRect.width, height: textH),
                withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: p]
            )
        } else if !symbol.isEmpty {
            ChromeStyle.drawSymbol(symbol, in: contentRect, pointSize: 11.5, weight: .regular, color: color)
        }

        if showsDropDownArrow {
            ChromeStyle.drawSymbol("chevron.down", in: NSRect(x: bounds.width - 14, y: 0, width: 10, height: bounds.height), pointSize: 8.5, weight: .semibold, color: color)
        }
    }
}

/// Contextual `[Extract all]` button that compacts smoothly to icon-only when narrow (Windows `ExtractButton.Fit`).
@MainActor
private final class ChromeExtractButton: NSView {
    var title: String = "" { didSet { if title != oldValue { needsDisplay = true } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    var onPress: (() -> Void)?
    private var showLabel = true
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

    func preferredWidth(forAvailable room: CGFloat) -> CGFloat {
        let iconW: CGFloat = 26
        let labelW = ceil((title as NSString).size(withAttributes: [.font: Typography.tabTitle]).width) + 10
        showLabel = room >= iconW + labelW
        return showLabel ? (iconW + labelW) : iconW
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
    override func accessibilityPerformPress() -> Bool { guard isEnabled else { return false }; onPress?(); return true }

    override func draw(_ dirtyRect: NSRect) {
        ChromeStyle.drawButtonWash(in: bounds, hovered: hovered, pressed: pressed, selected: false, enabled: isEnabled, radius: Metrics.smallRadius)
        let color = isEnabled ? Palette.text : Palette.muted
        let iconRect = NSRect(x: 0, y: 0, width: showLabel ? 24 : bounds.width, height: bounds.height)
        ChromeStyle.drawSymbol("archivebox", in: iconRect, pointSize: 11.5, weight: .regular, color: color)
        if showLabel && bounds.width > 30 {
            let font = Typography.tabTitle
            let textH = ceil(font.ascender - font.descender + 2)
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingTail
            (title as NSString).draw(
                in: NSRect(x: 24, y: (bounds.height - textH) / 2, width: max(0, bounds.width - 30), height: textH),
                withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: p]
            )
        }
    }
}

/// Rounded themed filter search box shared by `CommandBarView` and `ServerCommandBarView`.
@MainActor
final class ChromeFilterField: NSView, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onCommit: (() -> Void)?
    var isEnabled = true {
        didSet {
            field.isEnabled = isEnabled
            clearButton.isEnabled = isEnabled
            needsDisplay = true
        }
    }

    var stringValue: String { (field.currentEditor() as? NSTextView)?.string ?? field.stringValue }

    private let field = NSTextField()
    private let clearButton = NSButton()
    private var debounceTask: Task<Void, Never>?
    private var isFocused = false { didSet { if isFocused != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Typography.tabTitle
        field.textColor = Palette.text
        field.delegate = self
        addSubview(field)

        clearButton.title = ""
        clearButton.isBordered = false
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill",
                                    accessibilityDescription: tr("Clear", "지우기", "清除", "クリア"))
        clearButton.contentTintColor = Palette.muted
        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        clearButton.isHidden = true
        addSubview(clearButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { debounceTask?.cancel() }

    func setTextSilently(_ text: String) {
        debounceTask?.cancel()
        field.stringValue = text
        clearButton.isHidden = text.isEmpty
    }

    func updatePlaceholder(narrow: Bool, isRemote: Bool) {
        let placeholder = isRemote ? uiText("Search folder") : uiText(narrow ? "Filter" : "Filter this folder")
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: Typography.tabTitle, .foregroundColor: Palette.muted]
        )
        field.textColor = Palette.text
        clearButton.contentTintColor = Palette.muted
    }

    func focusAndSelectAll() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        isFocused = true
    }

    override func layout() {
        super.layout()
        let showClear = !stringValue.isEmpty
        clearButton.isHidden = !showClear
        let rightPad: CGFloat = showClear ? 22 : 6
        clearButton.frame = NSRect(x: bounds.width - 20, y: (bounds.height - 14) / 2, width: 14, height: 14)
        let fieldH: CGFloat = 17
        field.frame = NSRect(x: 24, y: (bounds.height - fieldH) / 2, width: max(0, bounds.width - 24 - rightPad), height: fieldH)
    }

    override func draw(_ dirtyRect: NSRect) {
        ChromeStyle.drawInputField(in: bounds, focused: isFocused, radius: 7)
        ChromeStyle.drawSymbol("magnifyingglass", in: NSRect(x: 5, y: 0, width: 16, height: bounds.height), pointSize: 10.5, weight: .regular, color: Palette.muted)
    }

    func controlTextDidBeginEditing(_ obj: Notification) { isFocused = true }
    func controlTextDidEndEditing(_ obj: Notification) { isFocused = false }

    func controlTextDidChange(_ obj: Notification) {
        let value = stringValue
        clearButton.isHidden = value.isEmpty
        needsLayout = true
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.onChange?(self.stringValue)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            debounceTask?.cancel()
            field.stringValue = ""
            clearButton.isHidden = true
            needsLayout = true
            onChange?("")
            onCommit?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            debounceTask?.cancel()
            onChange?(stringValue)
            onCommit?()
            return true
        }
        return false
    }

    @objc private func clearClicked() {
        debounceTask?.cancel()
        field.stringValue = ""
        clearButton.isHidden = true
        needsLayout = true
        onChange?("")
        onCommit?()
    }
}

/// Popover filter dialog shown when the pane is too narrow to show the inline filter field.
@MainActor
final class ChromeFilterPopoverController: NSViewController, NSTextFieldDelegate {
    private let initialText: String
    private let placeholder: String
    private let onApply: (String) -> Void
    private let onCancel: () -> Void
    private let input = NSTextField()

    init(initialText: String, placeholder: String, onApply: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.initialText = initialText
        self.placeholder = placeholder
        self.onApply = onApply
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 78))
        root.wantsLayer = true
        root.layer?.backgroundColor = Palette.surface.cgColor

        input.stringValue = initialText
        input.placeholderString = placeholder
        input.font = Typography.address
        input.delegate = self
        input.frame = NSRect(x: 12, y: 42, width: 256, height: 24)
        root.addSubview(input)

        let applyButton = NSButton(title: uiText("Apply"), target: self, action: #selector(applyClicked))
        applyButton.bezelStyle = .push
        applyButton.keyEquivalent = "\r"
        applyButton.frame = NSRect(x: 196, y: 10, width: 72, height: 24)
        root.addSubview(applyButton)

        let cancelButton = NSButton(title: uiText("Cancel"), target: self, action: #selector(cancelClicked))
        cancelButton.bezelStyle = .push
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: 118, y: 10, width: 72, height: 24)
        root.addSubview(cancelButton)

        preferredContentSize = root.frame.size
        view = root
    }

    func focusField() {
        view.window?.makeFirstResponder(input)
        input.currentEditor()?.selectAll(nil)
    }

    @objc private func applyClicked() {
        let value = (input.currentEditor() as? NSTextView)?.string ?? input.stringValue
        onApply(value)
    }

    @objc private func cancelClicked() { onCancel() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { applyClicked(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancelClicked(); return true }
        return false
    }
}
