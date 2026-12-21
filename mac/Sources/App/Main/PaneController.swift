import AppKit

/// Runtime metadata for one tab group inside a pane.
struct PaneTabGroup: Equatable {
    let id: UUID
    var name: String
    var color: TabGroupColor
    var savedID: UUID?
    var isCollapsed: Bool
}

/// One pane: its tab bar (pinned tabs, tab groups, multi-select), navigation + address/search
/// header, local or SFTP command bar, the selected tab's local `FileListViewController` or remote
/// `SftpBrowserViewController`, and the structured status bar.
@MainActor
final class PaneController: NSViewController, PaneCommands, FileListHost, SftpBrowserHost,
                            NSMenuItemValidation, CommandBarViewDelegate, ServerCommandBarViewDelegate {
    static let tabLimit = 32

    let id: UUID
    weak var windowController: MainWindowController?
    var number = 1 { didSet { applyNumber() } }
    private(set) var tabs: [TabState] = []
    private(set) var tabGroups: [PaneTabGroup] = []
    private(set) var selectedTabID: UUID?
    private(set) var selectedTabIDs: Set<UUID> = []
    var isActive = false { didSet { if isActive != oldValue { applyActive() } } }
    /// Whether the tab bar shows this pane's × (the window has more than one pane).
    var canClose = false { didSet { tabBar.canClosePane = canClose } }

    let tabBar = TabBarView(frame: .zero)
    private let header = PaneHeaderView()
    private let navigation = NavigationButtonsView(frame: .zero)
    let addressBar = AddressBarView(frame: .zero)
    private let commandBarHost = NSView()
    private let commandBar = CommandBarView(frame: .zero)
    private let serverCommandBar = ServerCommandBarView(frame: .zero)
    private let content = NSView()
    private let statusBar = StatusBarView(frame: .zero)
    private let emptyState = PaneEmptyStateView()

    private var commandBarHeight: NSLayoutConstraint?
    private var statusHeight: NSLayoutConstraint?
    private weak var activeFilterPopover: FilterPopoverController?
    private var comparisonColumnsEnabled = false
    private var isSyncingSavedGroups = false
    private var isApplyingTabNavigation = false
    private var transientStatus: String?
    private var transientStatusWork: DispatchWorkItem?
    private var availableBytes: [String: (bytes: Int64?, checkedAt: TimeInterval)] = [:]
    private var capacityLoads = Set<String>()
    private static let capacityQueue = DispatchQueue(label: "FolderSplitter.available-capacity", qos: .utility)
    private var iconLoads: Set<UUID> = []
    private var observers: [NSObjectProtocol] = []

    init(id: UUID = UUID(), snapshot: PaneSnapshot? = nil) {
        self.id = id
        super.init(nibName: nil, bundle: nil)
        if let snapshot {
            tabs = snapshot.tabs.prefix(Self.tabLimit).map { TabState(snapshot: $0) }
            for group in snapshot.tabGroups {
                guard group.count > 0, group.start >= 0, group.start < tabs.count else { continue }
                let end = min(group.start + group.count, tabs.count)
                var assigned = 0
                for idx in group.start..<end where !tabs[idx].isPinned {
                    tabs[idx].groupID = group.id
                    assigned += 1
                }
                if assigned > 0 {
                    tabGroups.append(PaneTabGroup(id: group.id, name: group.name, color: group.color,
                                                  savedID: group.savedID, isCollapsed: group.isCollapsed))
                }
            }
            normalizeTabOrderAndGroups()
            let index = min(max(snapshot.selectedTab, 0), max(tabs.count - 1, 0))
            selectedTabID = tabs.isEmpty ? nil : tabs[index].id
            if let selectedTabID { selectedTabIDs = [selectedTabID] }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        transientStatusWork?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    var snapshot: PaneSnapshot {
        var groupSnapshots: [TabGroupSnapshot] = []
        for group in tabGroups {
            guard let start = tabs.firstIndex(where: { !$0.isPinned && $0.groupID == group.id }) else { continue }
            var count = 0
            while start + count < tabs.count,
                  !tabs[start + count].isPinned,
                  tabs[start + count].groupID == group.id {
                count += 1
            }
            if count > 0 {
                groupSnapshots.append(TabGroupSnapshot(id: group.id, name: group.name, color: group.color,
                                                       savedID: group.savedID, isCollapsed: group.isCollapsed,
                                                       start: start, count: count))
            }
        }
        return PaneSnapshot(id: id, tabs: tabs.map(\.snapshot), selectedTab: selectedIndex ?? 0,
                            tabGroups: groupSnapshots)
    }

    var selectedTab: TabState? { tabs.first { $0.id == selectedTabID } }
    private var selectedIndex: Int? { tabs.firstIndex { $0.id == selectedTabID } }
    var currentFolder: URL? { selectedTab?.folder }
    var isShowingRemoteTab: Bool { selectedTab?.isRemote == true }
    var currentList: FileListViewController? { isShowingRemoteTab ? nil : selectedTab?.list }
    var currentSftpBrowser: SftpBrowserViewController? { isShowingRemoteTab ? selectedTab?.sftpBrowser : nil }
    var selectedURLs: [URL] {
        if let browser = currentSftpBrowser { return browser.selectedURLs }
        return currentList?.selectedURLs ?? []
    }
    var openFolders: [URL] { tabs.compactMap(\.folder) }
    var openLocalFolders: [URL] { tabs.compactMap { $0.folder.flatMap { LocationURL.isLocal($0) ? $0 : nil } } }
    var pinnedCount: Int { tabs.prefix(while: \.isPinned).count }

    private static func isComparableLocation(_ url: URL?) -> Bool {
        guard let url else { return false }
        return LocationURL.isLocal(url) || LocationURL.isSFTP(url)
    }

    // MARK: View

    override func loadView() {
        let root = PaneRootView()
        root.onMouseDown = { [weak self] in self?.activate() }
        root.wantsLayer = true
        view = root

        tabBar.paneID = id
        tabBar.delegate = self

        navigation.onBack = { [weak self] in self?.goBack(nil) }
        navigation.onForward = { [weak self] in self?.goForward(nil) }
        navigation.onUp = { [weak self] in self?.goToEnclosingFolder(nil) }
        navigation.onChooseFolder = { [weak self] in self?.chooseFolder(nil) }
        navigation.onRefresh = { [weak self] in self?.refreshActiveView() }
        navigation.backMenu = { [weak self] in self?.historyMenu(forward: false) }
        navigation.forwardMenu = { [weak self] in self?.historyMenu(forward: true) }
        navigation.paneOptionsMenu = { [weak self] in self?.buildPaneOptionsMenu() }

        addressBar.delegate = self
        addressBar.search = AppServices.shared?.search
        addressBar.sftpWorkspace = AppServices.shared?.sftp

        commandBar.delegate = self
        serverCommandBar.delegate = self
        serverCommandBar.isHidden = true

        emptyState.onOpen = { [weak self] url in self?.open(url, disposition: .current) }

        // Content first so chrome strips stay visually above scroll views.
        for sub in [content, statusBar, commandBarHost, header, tabBar] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(sub)
        }
        for sub in [navigation, addressBar] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(sub)
        }
        for sub in [commandBar, serverCommandBar] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            commandBarHost.addSubview(sub)
        }
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(emptyState)

        let addressMin = addressBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 100)
        addressMin.priority = .defaultHigh
        let cmdHeight = commandBarHost.heightAnchor.constraint(equalToConstant: Metrics.commandBarHeight)
        commandBarHeight = cmdHeight
        let status = statusBar.heightAnchor.constraint(equalToConstant: Metrics.statusBarHeight)
        statusHeight = status

        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: root.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: Metrics.tabBarHeight),

            header.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Metrics.addressBarHeight + Metrics.s),

            navigation.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: Metrics.s),
            navigation.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            addressBar.leadingAnchor.constraint(equalTo: navigation.trailingAnchor, constant: Metrics.xs),
            yielding(addressBar.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -Metrics.s)),
            addressBar.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            addressBar.heightAnchor.constraint(equalToConstant: Metrics.addressBarHeight),
            addressMin,

            commandBarHost.topAnchor.constraint(equalTo: header.bottomAnchor),
            commandBarHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            commandBarHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            cmdHeight,

            commandBar.topAnchor.constraint(equalTo: commandBarHost.topAnchor),
            commandBar.leadingAnchor.constraint(equalTo: commandBarHost.leadingAnchor),
            commandBar.trailingAnchor.constraint(equalTo: commandBarHost.trailingAnchor),
            commandBar.bottomAnchor.constraint(equalTo: commandBarHost.bottomAnchor),

            serverCommandBar.topAnchor.constraint(equalTo: commandBarHost.topAnchor),
            serverCommandBar.leadingAnchor.constraint(equalTo: commandBarHost.leadingAnchor),
            serverCommandBar.trailingAnchor.constraint(equalTo: commandBarHost.trailingAnchor),
            serverCommandBar.bottomAnchor.constraint(equalTo: commandBarHost.bottomAnchor),

            content.topAnchor.constraint(equalTo: commandBarHost.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            emptyState.topAnchor.constraint(equalTo: content.topAnchor),
            emptyState.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            emptyState.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            emptyState.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            yielding(statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor)),
            status,
        ])

        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        applyNumber()
        applySettings()
        installObservers()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        refreshTabs(animated: false)
        showSelectedTab()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        navigation.adaptToContainerWidth(view.bounds.width)
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .settingsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applySettings()
                self.refreshCommandBars()
                self.updateStatus()
                self.refreshTabs(animated: false)
                self.header.needsDisplay = true
            }
        })
        observers.append(nc.addObserver(forName: .savedGroupsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFromSavedGroupStore() }
        })
        for name in [Notification.Name.sftpStateDidChange, .sftpCatalogDidChange, .sftpProfilesDidChange] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.addressBar.refreshSourceBadge()
                    if self.isShowingRemoteTab {
                        self.refreshCommandBars()
                        self.updateStatus()
                        self.refreshTabs(animated: false)
                    }
                }
            })
        }
    }

    private func yielding(_ constraint: NSLayoutConstraint) -> NSLayoutConstraint {
        constraint.priority = NSLayoutConstraint.Priority(999)
        return constraint
    }

    private func applyNumber() {
        guard isViewLoaded else { return }
        view.setAccessibilityIdentifier(AccessibilityID.pane(number))
        view.setAccessibilityLabel(uiText("Pane {0}", "\(number)"))
        tabBar.paneNumber = number
        addressBar.paneNumber = number
        commandBar.paneNumber = number
        serverCommandBar.paneNumber = number
        statusBar.paneNumber = number
        for tab in tabs {
            tab.list?.paneNumber = number
            tab.sftpBrowser?.paneNumber = number
        }
    }

    private func applyActive() {
        guard isViewLoaded else { return }
        tabBar.isActivePane = isActive
        for tab in tabs {
            let active = isActive && tab.id == selectedTabID
            tab.list?.isActive = active
            tab.sftpBrowser?.isActive = active
        }
    }

    private func applySettings() {
        let settings = SettingsStore.shared.settings
        statusBar.isHidden = !settings.showStatusBar
        statusHeight?.constant = settings.showStatusBar ? Metrics.statusBarHeight : 0
        updateCommandBarVisibility()
        header.needsDisplay = true
    }

    private func updateCommandBarVisibility() {
        guard isViewLoaded else { return }
        let settings = SettingsStore.shared.settings
        let remote = isShowingRemoteTab
        let showBar = remote || settings.showCommandBar
        commandBarHost.isHidden = !showBar
        commandBarHeight?.constant = showBar ? Metrics.commandBarHeight : 0
        commandBar.isHidden = remote || !settings.showCommandBar
        serverCommandBar.isHidden = !remote
        // Per-pane Undo/Redo lives on the command bar when visible, and falls back to the tab strip when hidden.
        tabBar.showsCloseHistoryButtons = !showBar
    }

    /// Enables or disables the 3-column comparison layout (Name / Size / Date modified) across all
    /// local tabs in this pane (auto-triggered when any visible pane shows an `sftp://` tab).
    func setComparisonColumnsEnabled(_ enabled: Bool) {
        guard comparisonColumnsEnabled != enabled else { return }
        comparisonColumnsEnabled = enabled
        for tab in tabs {
            tab.list?.setComparisonColumnsEnabled(enabled)
        }
    }

    // MARK: Tabs & Groups

    @discardableResult
    func addTab(folder: URL?, selecting: [URL] = [], activate: Bool = true, at index: Int? = nil,
                id: UUID = UUID(), history: TabSnapshot? = nil, groupID: UUID? = nil,
                expandGroup: Bool = true) -> TabState? {
        guard tabs.count < Self.tabLimit else {
            windowController?.showNotice(tr("A pane can hold up to 32 tabs.", "한 영역에서 탭을 최대 32개까지 열 수 있습니다.",
                                            "每个窗格最多可打开 32 个标签页。", "1 つのペインには最大 32 個のタブを開けます。"))
            NSSound.beep()
            return nil
        }
        let validGroup = groupID.flatMap { gid in tabGroups.contains { $0.id == gid } ? gid : nil }
        if let validGroup, !canAddToGroup(validGroup, adding: 1) {
            showGroupFullNotice()
            return nil
        }
        let tab = history.map { TabState(snapshot: $0, groupID: validGroup) }
            ?? TabState(id: id, folder: folder, groupID: validGroup)

        let rawPos: Int
        if let index {
            rawPos = index
        } else if let validGroup, let lastMember = tabs.lastIndex(where: { !$0.isPinned && $0.groupID == validGroup }) {
            rawPos = lastMember + 1
        } else {
            rawPos = selectedIndex.map { $0 + 1 } ?? tabs.count
        }
        let minPos = tab.isPinned ? 0 : pinnedCount
        let maxPos = tab.isPinned ? pinnedCount : tabs.count
        let position = min(max(rawPos, minPos), maxPos)
        tabs.insert(tab, at: position)
        let targetCollapsed = validGroup.flatMap { gid in tabGroups.first { $0.id == gid }?.isCollapsed } ?? false
        if let validGroup, expandGroup {
            expandGroupIfNeeded(validGroup)
        }
        normalizeTabOrderAndGroups()
        syncLinkedSavedGroups()

        let shouldSelect = (activate && !(targetCollapsed && !expandGroup)) || selectedTabID == nil
        if shouldSelect {
            selectedTabID = tab.id
            selectedTabIDs = [tab.id]
            refreshTabs(animated: true)
            showSelectedTab(selecting: selecting)
            if tab.isBlank { addressBar.beginEditing() }
        } else {
            refreshTabs(animated: true)
        }
        if let folder = tab.folder, history == nil, !LocationURL.isVirtual(folder) {
            AppServices.shared?.history.recordVisit(folder)
        }
        windowController?.paneDidChange(self)
        return tab
    }

    /// Removes and returns a tab (for moving it to another pane or window).
    func detachTab(_ tabID: UUID) -> (tab: TabState, index: Int)? {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return nil }
        let tab = tabs.remove(at: index)
        tab.detachControllers()
        selectedTabIDs.remove(tabID)
        pruneEmptyGroups()
        syncLinkedSavedGroups()
        if selectedTabID == tabID {
            selectedTabID = nextVisibleTabID(around: index)
            if let selectedTabID { selectedTabIDs = [selectedTabID] } else { selectedTabIDs.removeAll() }
            showSelectedTab()
        }
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
        return (tab, index)
    }

    /// Removes and returns multiple tabs in display order.
    func detachTabs(_ tabIDs: [UUID]) -> [TabState] {
        let idSet = Set(tabIDs)
        guard !idSet.isEmpty else { return [] }
        let firstRemoved = tabs.firstIndex(where: { idSet.contains($0.id) }) ?? 0
        var removed: [TabState] = []
        tabs.removeAll { tab in
            guard idSet.contains(tab.id) else { return false }
            tab.detachControllers()
            removed.append(tab)
            return true
        }
        selectedTabIDs.subtract(idSet)
        pruneEmptyGroups()
        syncLinkedSavedGroups()
        if let active = selectedTabID, idSet.contains(active) {
            selectedTabID = nextVisibleTabID(around: firstRemoved)
            if let selectedTabID { selectedTabIDs = [selectedTabID] } else { selectedTabIDs.removeAll() }
            showSelectedTab()
        }
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
        return removed
    }

    /// Removes and returns an entire group with all of its tabs.
    func detachGroup(_ groupID: UUID) -> (group: PaneTabGroup, tabs: [TabState])? {
        guard let groupIndex = tabGroups.firstIndex(where: { $0.id == groupID }) else { return nil }
        let group = tabGroups.remove(at: groupIndex)
        let memberIDs = tabs.filter { !$0.isPinned && $0.groupID == groupID }.map(\.id)
        let firstRemoved = tabs.firstIndex(where: { !$0.isPinned && $0.groupID == groupID }) ?? 0
        var removed: [TabState] = []
        tabs.removeAll { tab in
            guard !tab.isPinned && tab.groupID == groupID else { return false }
            tab.detachControllers()
            removed.append(tab)
            return true
        }
        selectedTabIDs.subtract(memberIDs)
        if let active = selectedTabID, memberIDs.contains(active) {
            selectedTabID = nextVisibleTabID(around: firstRemoved)
            if let selectedTabID { selectedTabIDs = [selectedTabID] } else { selectedTabIDs.removeAll() }
            showSelectedTab()
        }
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
        return (group, removed)
    }

    /// Inserts an existing tab (moved from elsewhere) and selects it.
    func insert(_ tab: TabState, at index: Int?, joinGroup groupID: UUID? = nil) {
        insert([tab], at: index, joinGroup: groupID)
    }

    /// Inserts one or more moved tabs at `index` (optionally joining `groupID`).
    func insert(_ incoming: [TabState], at index: Int?, joinGroup groupID: UUID? = nil) {
        guard !incoming.isEmpty else { return }
        guard tabs.count + incoming.count <= Self.tabLimit else {
            windowController?.showNotice(tr("A pane can hold up to 32 tabs.", "한 영역에서 탭을 최대 32개까지 열 수 있습니다.",
                                            "每个窗格最多可打开 32 个标签页。", "1 つのペインには最大 32 個のタブを開けます。"))
            NSSound.beep()
            return
        }
        var validGroup = groupID.flatMap { gid in tabGroups.contains { $0.id == gid } ? gid : nil }
        if let gid = validGroup, !canAddToGroup(gid, adding: incoming.count) {
            showGroupFullNotice()
            validGroup = nil
        }
        let oldPinnedCount = pinnedCount
        let dropIndex = min(max(index ?? tabs.count, 0), tabs.count)
        let joiningCollapsed = validGroup.flatMap { gid in tabGroups.first { $0.id == gid }?.isCollapsed } ?? false
        for tab in incoming {
            tab.detachControllers()
            if validGroup != nil {
                tab.isPinned = false
                tab.groupID = validGroup
            } else {
                tab.isPinned = tab.isPinned || dropIndex < oldPinnedCount
                tab.groupID = nil
            }
        }
        tabs.insert(contentsOf: incoming, at: dropIndex)
        normalizeTabOrderAndGroups()
        syncLinkedSavedGroups()
        if !joiningCollapsed || selectedTabID == nil {
            selectedTabID = incoming[0].id
            selectedTabIDs = Set(incoming.map(\.id))
            refreshTabs(animated: true)
            showSelectedTab()
        } else {
            refreshTabs(animated: true)
        }
        windowController?.paneDidChange(self)
    }

    /// Inserts a complete moved or restored tab group and its tabs at `index`.
    @discardableResult
    func insertGroup(_ group: PaneTabGroup, tabs incoming: [TabState], at index: Int? = nil,
                     selectingMember: Int = 0) -> Bool {
        guard !incoming.isEmpty else { return false }
        guard incoming.count <= SavedGroup.maxTabs else {
            showGroupFullNotice()
            return false
        }
        guard tabs.count + incoming.count <= Self.tabLimit else {
            windowController?.showNotice(tr("A pane can hold up to 32 tabs.", "한 영역에서 탭을 최대 32개까지 열 수 있습니다.",
                                            "每个窗格最多可打开 32 个标签页。", "1 つのペインには最大 32 個のタブを開けます。"))
            NSSound.beep()
            return false
        }
        let assignedID = tabGroups.contains { $0.id == group.id } ? UUID() : group.id
        var storedGroup = group
        if assignedID != group.id {
            storedGroup = PaneTabGroup(id: assignedID, name: group.name, color: group.color,
                                       savedID: group.savedID, isCollapsed: group.isCollapsed)
        }
        for tab in incoming {
            tab.detachControllers()
            tab.isPinned = false
            tab.groupID = storedGroup.id
        }
        let minPos = pinnedCount
        let targetIndex = min(max(index ?? tabs.count, minPos), tabs.count)
        tabs.insert(contentsOf: incoming, at: targetIndex)
        tabGroups.append(storedGroup)
        normalizeTabOrderAndGroups()
        syncLinkedSavedGroups()
        let pick = min(max(selectingMember, 0), incoming.count - 1)
        selectedTabID = incoming[pick].id
        selectedTabIDs = [incoming[pick].id]
        refreshTabs(animated: true)
        showSelectedTab()
        windowController?.paneDidChange(self)
        return true
    }

    func hasSavedGroup(id savedGroupID: UUID) -> Bool {
        tabGroups.contains { $0.savedID == savedGroupID }
    }

    func tabGroupID(forSavedID savedGroupID: UUID) -> UUID? {
        tabGroups.first { $0.savedID == savedGroupID }?.id
    }

    /// Focuses an already-open group linked to `savedGroupID` if present in this pane.
    @discardableResult
    func focusSavedGroup(id savedGroupID: UUID) -> Bool {
        guard let groupIndex = tabGroups.firstIndex(where: { $0.savedID == savedGroupID }) else { return false }
        let gid = tabGroups[groupIndex].id
        tabGroups[groupIndex].isCollapsed = false
        if let first = tabs.first(where: { !$0.isPinned && $0.groupID == gid }) {
            selectTab(first.id)
            return true
        }
        return false
    }

    /// Opens a `SavedGroup` as a (linked or unlinked) tab group in this pane.
    func openSavedGroup(_ saved: SavedGroup, linked: Bool = true) {
        if linked && focusSavedGroup(id: saved.id) { return }
        let urls = Array(saved.paths.compactMap { LocationURL.parse($0, isDirectory: true) }.prefix(SavedGroup.maxTabs))
        guard !urls.isEmpty else { return }
        guard tabs.count + urls.count <= Self.tabLimit else {
            windowController?.showNotice(tr("A pane can hold up to 32 tabs.", "한 영역에서 탭을 최대 32개까지 열 수 있습니다.",
                                            "每个窗格最多可打开 32 个标签页。", "1 つのペインには最大 32 個のタブを開けます。"))
            NSSound.beep()
            return
        }
        let group = PaneTabGroup(id: UUID(), name: saved.name, color: saved.color,
                                 savedID: linked ? saved.id : nil, isCollapsed: false)
        let newTabs = urls.map { TabState(folder: $0, groupID: group.id) }
        insertGroup(group, tabs: newTabs, at: tabs.count, selectingMember: 0)
    }

    func selectTab(_ tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        if let gid = tab.groupID { expandGroupIfNeeded(gid) }
        guard selectedTabID != tabID else {
            refreshTabs(animated: false)
            return
        }
        selectedTabID = tabID
        selectedTabIDs = [tabID]
        refreshTabs(animated: false)
        showSelectedTab()
        windowController?.paneDidChange(self)
    }

    func closeTab(id tabID: UUID, recordHistory: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let tab = tabs[index]
        if recordHistory {
            windowController?.recordClosedTab(tab.snapshot, pane: id, index: index)
        }
        _ = detachTab(tabID)
        if tabs.isEmpty { view.window?.makeFirstResponder(view) }
    }

    func closeTabs(ids: [UUID], recordHistory: Bool = true) {
        let idSet = Set(ids)
        let indexed: [ClosedIndexedTab] = tabs.enumerated().compactMap { idx, tab in
            guard idSet.contains(tab.id), tab.folder != nil else { return nil }
            return ClosedIndexedTab(index: idx, tab: tab.snapshot)
        }
        if recordHistory {
            if indexed.count == 1 {
                windowController?.recordClosedTab(indexed[0].tab, pane: id, index: indexed[0].index)
            } else if indexed.count > 1 {
                windowController?.recordClosedTabsBatch(indexed, pane: id)
            }
        }
        _ = detachTabs(ids)
        if tabs.isEmpty { view.window?.makeFirstResponder(view) }
    }

    /// Re-closes tabs or groups during Redo Close History without pushing a new undo entry.
    func closeTabsWithoutHistory(ids: [UUID]) {
        _ = detachTabs(ids)
        if tabs.isEmpty { view.window?.makeFirstResponder(view) }
    }

    func closeGroupWithoutHistory(groupID: UUID, fallbackTabIDs: [UUID]) {
        if tabGroups.contains(where: { $0.id == groupID }) {
            _ = detachGroup(groupID)
        } else {
            _ = detachTabs(fallbackTabIDs)
        }
        if tabs.isEmpty { view.window?.makeFirstResponder(view) }
    }

    /// Reorders the active tab left or right by `delta` (`⌃⇧PgUp`/`PgDn`), pausing at group
    /// boundaries and allowing exit even at strip edges (matches Windows `ExplorerPane.TabReorder.cs:182`).
    func reorderActiveTab(by delta: Int) {
        guard delta != 0, let activeID = selectedTabID,
              let index = tabs.firstIndex(where: { $0.id == activeID }) else { return }
        let step = delta > 0 ? 1 : -1
        let tab = tabs[index]
        let adjacent = index + step

        // Leaving a group crosses its chip/underline boundary in place (even at index 0 or last).
        if !tab.isPinned, let currentGroup = tab.groupID,
           (!tabs.indices.contains(adjacent) || tabs[adjacent].isPinned || tabs[adjacent].groupID != currentGroup) {
            tab.groupID = nil
            normalizeTabOrderAndGroups()
            syncLinkedSavedGroups()
            refreshTabs(animated: true)
            windowController?.paneDidChange(self)
            return
        }

        guard tabs.indices.contains(adjacent) else { return }

        // Entering an adjacent group pauses at its boundary (joining it) rather than jumping past.
        if tab.groupID == nil, !tabs[adjacent].isPinned, let nextGroup = tabs[adjacent].groupID {
            guard canAddToGroup(nextGroup, adding: 1) else {
                showGroupFullNotice()
                return
            }
            tab.isPinned = false
            tab.groupID = nextGroup
            expandGroupIfNeeded(nextGroup)
        } else {
            guard tab.isPinned == tabs[adjacent].isPinned else { return }
            let moved = tabs.remove(at: index)
            tabs.insert(moved, at: adjacent)
        }

        normalizeTabOrderAndGroups()
        syncLinkedSavedGroups()
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
    }

    func groupMemberCount(_ groupID: UUID, excluding excludedIDs: Set<UUID> = []) -> Int {
        tabs.filter { !$0.isPinned && $0.groupID == groupID && !excludedIDs.contains($0.id) }.count
    }

    func canAddToGroup(_ groupID: UUID, adding count: Int, excluding excludedIDs: Set<UUID> = []) -> Bool {
        SessionValidation.canAddTabsToGroup(
            existingCount: groupMemberCount(groupID, excluding: excludedIDs),
            addingCount: count
        )
    }

    private func showGroupFullNotice() {
        windowController?.showNotice(uiText("A group holds up to 12 tabs."))
        NSSound.beep()
    }

    func focusTabBar() {
        activate()
        view.window?.makeFirstResponder(tabBar)
    }

    private func expandGroupIfNeeded(_ groupID: UUID) {
        if let idx = tabGroups.firstIndex(where: { $0.id == groupID }), tabGroups[idx].isCollapsed {
            tabGroups[idx].isCollapsed = false
        }
    }

    private func pruneEmptyGroups() {
        let used = Set(tabs.compactMap { $0.isPinned ? nil : $0.groupID })
        tabGroups.removeAll { !used.contains($0.id) }
    }

    /// Keeps pinned tabs front-locked and every group's members contiguous without splitting groups.
    private func normalizeTabOrderAndGroups() {
        for tab in tabs where tab.isPinned { tab.groupID = nil }
        let pinned = tabs.filter(\.isPinned)
        var unpinned = tabs.filter { !$0.isPinned }

        // Group each group's members contiguously at its first member's position.
        var orderedUnpinned: [TabState] = []
        var emittedGroups = Set<UUID>()
        for tab in unpinned {
            if let gid = tab.groupID, tabGroups.contains(where: { $0.id == gid }) {
                guard emittedGroups.insert(gid).inserted else { continue }
                let members = unpinned.filter { $0.groupID == gid }
                orderedUnpinned.append(contentsOf: members)
            } else {
                tab.groupID = nil
                orderedUnpinned.append(tab)
            }
        }
        unpinned = orderedUnpinned
        tabs = pinned + unpinned
        pruneEmptyGroups()
    }

    private func nextVisibleTabID(around index: Int) -> UUID? {
        guard !tabs.isEmpty else { return nil }
        let collapsed = Set(tabGroups.filter(\.isCollapsed).map(\.id))
        let visible = tabs.filter { $0.isPinned || $0.groupID.map { !collapsed.contains($0) } ?? true }
        if !visible.isEmpty {
            let clamped = min(max(index, 0), tabs.count - 1)
            if visible.contains(where: { $0.id == tabs[clamped].id }) { return tabs[clamped].id }
            return visible.first?.id
        }
        return tabs[min(max(index, 0), tabs.count - 1)].id
    }

    private func syncLinkedSavedGroups() {
        guard !isSyncingSavedGroups, let store = AppServices.shared?.savedGroups else { return }
        isSyncingSavedGroups = true
        defer { isSyncingSavedGroups = false }
        for group in tabGroups {
            guard let savedID = group.savedID, store.group(id: savedID) != nil else { continue }
            let paths = tabs
                .filter { !$0.isPinned && $0.groupID == group.id }
                .compactMap { $0.folder.map(LocationURL.serialize(_:)) }
            store.update(id: savedID, name: group.name, color: group.color, paths: paths.isEmpty ? nil : paths)
        }
    }

    private func syncFromSavedGroupStore() {
        guard !isSyncingSavedGroups, let store = AppServices.shared?.savedGroups else { return }
        var changed = false
        for idx in tabGroups.indices {
            guard let savedID = tabGroups[idx].savedID else { continue }
            if let saved = store.group(id: savedID) {
                if tabGroups[idx].name != saved.name || tabGroups[idx].color != saved.color {
                    tabGroups[idx].name = saved.name
                    tabGroups[idx].color = saved.color
                    changed = true
                }
            } else {
                tabGroups[idx].savedID = nil
                changed = true
            }
        }
        if changed {
            refreshTabs(animated: false)
            windowController?.paneDidChange(self)
        }
    }

    private func createGroup(with tabIDs: [UUID], name: String = "", color: TabGroupColor? = nil) {
        let idSet = Set(tabIDs)
        let candidates = tabs.filter { idSet.contains($0.id) }
        guard !candidates.isEmpty else { return }
        guard candidates.count <= SavedGroup.maxTabs else {
            showGroupFullNotice()
            return
        }
        let chosenColor = color ?? nextDefaultGroupColor()
        let group = PaneTabGroup(id: UUID(), name: name, color: chosenColor, savedID: nil, isCollapsed: false)
        for tab in candidates {
            tab.isPinned = false
            tab.groupID = group.id
        }
        tabGroups.append(group)
        normalizeTabOrderAndGroups()
        syncLinkedSavedGroups()
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
        tabBar.presentGroupEditor(for: group.id)
    }

    private func nextDefaultGroupColor() -> TabGroupColor {
        let used = Set(tabGroups.map(\.color))
        return TabGroupColor.allCases.first { !used.contains($0) } ?? .blue
    }

    private func refreshTabs(animated: Bool) {
        guard isViewLoaded else { return }
        let items = tabs.map { tab in
            TabBarItem(
                id: tab.id,
                title: tab.title,
                icon: tab.icon,
                toolTip: tab.folder.map { LocationURL.abbreviated($0) },
                isBlank: tab.isBlank,
                isPinned: tab.isPinned,
                groupID: tab.groupID,
                isRemote: tab.isRemote,
                serverAlias: tab.serverAlias
            )
        }
        let groupInfos = tabGroups.map { group -> TabBarGroupInfo in
            let members = tabs.filter { !$0.isPinned && $0.groupID == group.id }
            return TabBarGroupInfo(
                id: group.id,
                name: group.name,
                color: group.color,
                isCollapsed: group.isCollapsed,
                savedGroupID: group.savedID,
                tabCount: members.count,
                memberTitles: members.map(\.title)
            )
        }
        tabBar.setItems(items, groups: groupInfos, selected: selectedTabID,
                        selectedIDs: selectedTabIDs.isEmpty ? nil : selectedTabIDs,
                        animated: animated)
        refreshReopenState()
        for tab in tabs where tab.icon == nil || (!tab.isRemote && tab.resolvedTitle == nil) {
            loadIcon(for: tab)
        }
    }

    func refreshReopenState() {
        let canUndo = windowController?.canUndoClosedTab(in: id) ?? false
        let canRedo = windowController?.canRedoClosedTab(in: id) ?? false
        tabBar.canUndoCloseTab = canUndo
        tabBar.canRedoCloseTab = canRedo
        refreshCommandBars()
    }

    private func loadIcon(for tab: TabState) {
        guard let folder = tab.folder else { return }
        if RecentItemsReader.isRecentLocation(folder) {
            let icon = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
            icon?.size = NSSize(width: 16, height: 16)
            tab.icon = icon
            tab.resolvedTitle = uiText("Recent items")
            return
        }
        if let (_, innerPath) = ArchiveReader.parse(folder) {
            let symbol = innerPath.isEmpty ? "doc.zipper" : "folder"
            let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon?.size = NSSize(width: 16, height: 16)
            tab.icon = icon
            tab.resolvedTitle = ArchiveReader.displayName(of: folder)
            return
        }
        if let remote = LocationURL.sftpPath(from: folder) {
            tab.icon = ServerIconRenderer.icon(for: remote.alias, size: 16)
            return
        }
        guard !iconLoads.contains(tab.id) else { return }
        iconLoads.insert(tab.id)
        let path = folder.path
        let tabID = tab.id
        Task.detached(priority: .utility) {
            let icon = SendableImage(NSWorkspace.shared.icon(forFile: path))
            let title = TabState.displayName(of: URL(fileURLWithPath: path, isDirectory: true))
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.iconLoads.remove(tabID)
                guard let tab = self.tabs.first(where: { $0.id == tabID }),
                      !tab.isRemote, tab.folder?.path == path else { return }
                icon.image.size = NSSize(width: 16, height: 16)
                tab.icon = icon.image
                tab.resolvedTitle = title
                self.refreshTabs(animated: false)
                if tab.id == self.selectedTabID { self.windowController?.paneContentDidChange(self) }
            }
        }
    }

    // MARK: Tab Content Switching

    private func showSelectedTab(selecting: [URL] = []) {
        guard isViewLoaded else { return }
        for tab in tabs where tab.id != selectedTabID {
            tab.list?.view.isHidden = true
            tab.sftpBrowser?.view.isHidden = true
        }
        updateCommandBarVisibility()

        guard let tab = selectedTab, let folder = tab.folder else {
            emptyState.isHidden = false
            emptyState.reload(blankTab: selectedTab != nil)
            addressBar.url = nil
            navigation.isRemote = false
            navigation.canGoBack = false
            navigation.canGoForward = false
            navigation.canGoUp = false
            refreshCommandBars()
            updateStatus()
            windowController?.paneContentDidChange(self)
            return
        }

        emptyState.isHidden = true

        if let remote = tab.sftpLocation {
            if tab.list != nil {
                tab.list?.view.removeFromSuperview()
                tab.list?.removeFromParent()
                tab.list = nil
            }
            let selectName = selecting.first.flatMap { LocationURL.sftpPath(from: $0).map { SftpPath.leaf($0.path) } }
            let browser: SftpBrowserViewController
            if let existing = tab.sftpBrowser {
                browser = existing
                browser.view.isHidden = false
                if existing.location != remote {
                    isApplyingTabNavigation = true
                    existing.show(remote, selectName: selectName, remember: false)
                    isApplyingTabNavigation = false
                }
            } else {
                browser = SftpBrowserViewController(location: remote, workspace: AppServices.shared?.sftp, host: self)
                browser.paneNumber = number
                browser.showsIdentityStripWhenConnected = false
                tab.sftpBrowser = browser
                addChild(browser)
                browser.view.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(browser.view, positioned: .below, relativeTo: emptyState)
                NSLayoutConstraint.activate([
                    browser.view.topAnchor.constraint(equalTo: content.topAnchor),
                    browser.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                    browser.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                    browser.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                ])
            }
            browser.isActive = isActive
            addressBar.url = folder
            navigation.isRemote = true
            navigation.canGoBack = tab.canGoBack
            navigation.canGoForward = tab.canGoForward
            navigation.canGoUp = SftpPath.parent(remote.path) != remote.path
            refreshCommandBars()
            updateStatus()
            windowController?.paneContentDidChange(self)
            if isActive, view.window?.firstResponder is PaneRootView || view.window?.firstResponder === view.window {
                browser.focusFiles()
            }
            return
        }

        // Local folder tab
        if tab.sftpBrowser != nil {
            tab.sftpBrowser?.view.removeFromSuperview()
            tab.sftpBrowser?.removeFromParent()
            tab.sftpBrowser = nil
        }
        let list: FileListViewController
        if let existing = tab.list {
            list = existing
            list.view.isHidden = false
            list.setComparisonColumnsEnabled(comparisonColumnsEnabled)
            if list.folder != folder { list.show(folder, selecting: selecting) }
            else if !selecting.isEmpty { list.select(selecting) }
        } else {
            list = FileListViewController(host: self)
            list.paneNumber = number
            tab.list = list
            addChild(list)
            list.view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(list.view, positioned: .below, relativeTo: emptyState)
            NSLayoutConstraint.activate([
                list.view.topAnchor.constraint(equalTo: content.topAnchor),
                list.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                list.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                list.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            list.setComparisonColumnsEnabled(comparisonColumnsEnabled)
            list.show(folder, selecting: selecting)
        }
        list.isActive = isActive
        addressBar.url = folder
        navigation.isRemote = false
        navigation.canGoBack = tab.canGoBack
        navigation.canGoForward = tab.canGoForward
        if RecentItemsReader.isRecentLocation(folder) {
            navigation.canGoUp = false
        } else if ArchiveReader.isArchiveLocation(folder) {
            navigation.canGoUp = ArchiveReader.parent(of: folder) != nil
        } else {
            navigation.canGoUp = folder.path != "/"
        }
        refreshCommandBars()
        updateStatus()
        windowController?.paneContentDidChange(self)
        if isActive, view.window?.firstResponder is PaneRootView || view.window?.firstResponder === view.window {
            list.focus()
        }
    }

    // MARK: Command Bar State

    func refreshCommandBars() {
        guard isViewLoaded else { return }
        let canUndo = windowController?.canUndoClosedTab(in: id) ?? false
        let canRedo = windowController?.canRedoClosedTab(in: id) ?? false
        let settings = SettingsStore.shared.settings

        if let browser = currentSftpBrowser {
            let workspace = AppServices.shared?.sftp
            let other = windowController?.otherPane(of: self)
            var targetPane = 0
            var targetAlias: String? = nil
            var targetPath = ""
            if let other, let otherFolder = other.currentFolder {
                if let otherRemote = LocationURL.sftpPath(from: otherFolder),
                   let otherBrowser = other.currentSftpBrowser,
                   otherBrowser.canTransfer, !otherBrowser.inTrash {
                    targetPane = other.number
                    targetAlias = otherRemote.alias
                    targetPath = otherRemote.description
                } else if LocationURL.isLocal(otherFolder) {
                    targetPane = other.number
                    targetAlias = nil
                    targetPath = otherFolder.path
                }
            }
            let entry = browser.selectedEntry
            let editKind = entry.map { SftpUILocalAppClassifier.classify($0.name) } ?? .none
            let canEditText = entry.map { !$0.isDirectory && !$0.isLink && $0.size <= SftpUITextCodec.maxBytes } ?? false
            let state = ServerCommandBarState(
                alias: browser.location.alias,
                remotePath: browser.location.path,
                isConnected: browser.canTransfer,
                inTrash: browser.inTrash,
                atTrashRoot: browser.atTrashRoot,
                hasTrash: browser.hasTrash,
                canRestoreBatch: browser.trashBatch != nil,
                hasSelection: browser.hasSelection,
                hasTransferableSelection: browser.hasTransferableSelection,
                selectionCount: browser.selectionCount,
                selectedEntry: entry,
                selectedEditKind: editKind,
                canEditSelectedAsText: canEditText,
                canPurgeSelection: browser.canPurgeSelection,
                canPaste: SftpUIClipboard.shared.hasPasteableContent(),
                canUndoDeletion: workspace?.lastTrashBatch(alias: browser.location.alias, in: browser.location.path) != nil,
                hasPendingChange: browser.isPendingOperation,
                isPathInSearchScope: workspace?.isPathInSearchScope(alias: browser.location.alias, path: browser.location.path) ?? true,
                showDotfiles: workspace?.showDotfiles ?? settings.showServerDotfiles,
                copyTargetPane: targetPane,
                copyTargetAlias: targetAlias,
                copyTargetPath: targetPath,
                filterText: browser.filterText,
                canUndoClose: canUndo,
                canRedoClose: canRedo,
                canCompare: Self.isComparableLocation(currentFolder) && Self.isComparableLocation(otherPaneFolder)
            )
            serverCommandBar.apply(state)
            serverCommandBar.canCompare = Self.isComparableLocation(currentFolder) && Self.isComparableLocation(otherPaneFolder)
            return
        }

        let list = currentList
        let canPasteLocal: Bool = {
            if list?.isVirtualView == true { return false }
            let pb = NSPasteboard.general
            if pb.data(forType: .folderSplitterRemoteItems) != nil { return true }
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                return true
            }
            return false
        }()
        let localState = CommandBarState(
            hasView: list != nil,
            selectionCount: list?.selectedURLs.count ?? 0,
            canPaste: canPasteLocal,
            archiveURL: list?.selectedArchiveURL,
            sortKey: list?.viewSettings.sortKey ?? settings.defaultView.sortKey,
            sortAscending: list?.viewSettings.ascending ?? settings.defaultView.ascending,
            groupBy: list?.viewSettings.groupBy ?? settings.defaultView.groupBy,
            viewMode: list?.viewSettings.viewMode ?? settings.defaultView.viewMode,
            filterText: list?.filterText ?? "",
            canCompare: Self.isComparableLocation(currentFolder) && Self.isComparableLocation(otherPaneFolder),
            canUndoClose: canUndo,
            canRedoClose: canRedo,
            isDetailsPaneShown: settings.showPreview && settings.showPreviewDetails
        )
        commandBar.apply(localState)
    }

    // MARK: Navigation

    /// Shows `folder` in the selected tab (creating one in an empty pane).
    func navigate(to folder: URL, selecting: [URL] = []) {
        guard let tab = selectedTab else {
            addTab(folder: folder, selecting: selecting)
            return
        }
        tab.navigate(to: folder)
        if !LocationURL.isVirtual(folder) {
            AppServices.shared?.history.recordVisit(folder)
        }
        syncLinkedSavedGroups()
        refreshTabs(animated: false)
        showSelectedTab(selecting: selecting)
        windowController?.paneDidChange(self)
    }

    /// "Open in other pane" semantics: select a tab already showing the folder, else fill the
    /// selected blank tab, else add a tab.
    func show(_ folder: URL, selecting: [URL]) {
        let normalized = LocationURL.normalize(folder)
        if let existing = tabs.first(where: { $0.folder.map { LocationURL.sameLocation($0, normalized) } == true }) {
            selectTab(existing.id)
            if !selecting.isEmpty {
                existing.list?.select(selecting)
            }
        } else if let tab = selectedTab, tab.isBlank {
            navigate(to: normalized, selecting: selecting)
        } else {
            addTab(folder: normalized, selecting: selecting)
        }
    }

    func open(_ url: URL, disposition: OpenDisposition) {
        windowController?.open(url, disposition: disposition, from: self)
    }

    func activate() {
        windowController?.activatePane(self)
    }

    func focusList() {
        if let browser = currentSftpBrowser { browser.focusFiles() }
        else if let list = currentList { list.focus() }
        else if selectedTab?.isBlank ?? true { addressBar.beginEditing() }
    }

    private func refreshActiveView() {
        if let browser = currentSftpBrowser { browser.reload() }
        else { currentList?.reloadPreservingState() }
    }

    private func historyMenu(forward: Bool) -> NSMenu? {
        guard let tab = selectedTab else { return nil }
        let entries = forward ? Array(tab.forward.reversed()) : Array(tab.back.reversed())
        guard !entries.isEmpty else { return nil }
        let menu = NSMenu()
        for (offset, url) in entries.prefix(20).enumerated() {
            let item = NSMenuItem(title: TabState.quickName(of: url), action: #selector(jumpInHistory(_:)), keyEquivalent: "")
            item.target = self
            item.tag = (offset + 1) * (forward ? 1 : -1)
            item.toolTip = LocationURL.abbreviated(url)
            let icon: NSImage
            if let remote = LocationURL.sftpPath(from: url) {
                icon = ServerIconRenderer.icon(for: remote.alias, size: 16)
            } else {
                icon = NSWorkspace.shared.icon(for: .folder)
                icon.size = NSSize(width: 16, height: 16)
            }
            item.image = icon
            menu.addItem(item)
        }
        return menu
    }

    @objc private func jumpInHistory(_ sender: NSMenuItem) {
        guard let tab = selectedTab else { return }
        let previous = tab.folder
        let target = sender.tag > 0 ? tab.goForward(sender.tag) : tab.goBack(-sender.tag)
        guard let target else { return }
        refreshTabs(animated: false)
        showSelectedTab(selecting: selectionReturning(to: target, from: previous))
        windowController?.paneDidChange(self)
    }

    private func buildPaneOptionsMenu() -> NSMenu {
        let menu = NSMenu()
        let settings = SettingsStore.shared.settings

        if let browser = currentSftpBrowser {
            menu.addItem(ClosureMenuItem(title: uiText("SFTP servers") + "…") { [weak self] in
                self?.openSftpServers(nil)
            })
            menu.addItem(ClosureMenuItem(title: uiText("Add server...")) { [weak self] in
                self?.addSftpServer(nil)
            })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: uiText("Refresh")) { [weak browser] in
                browser?.reload()
            })
            let dots = ClosureMenuItem(title: uiText("Show hidden items")) { [weak self] in
                self?.toggleServerDotfiles(nil)
            }
            dots.state = settings.showServerDotfiles ? .on : .off
            menu.addItem(dots)

            if browser.canTransfer && browser.hasTrash && !browser.inTrash {
                menu.addItem(ClosureMenuItem(title: uiText("Open folder trash")) { [weak self] in
                    self?.openFolderTrash(nil)
                })
            }
            if browser.canTransfer && !browser.inTrash,
               let workspace = AppServices.shared?.sftp,
               !workspace.isPathInSearchScope(alias: browser.location.alias, path: browser.location.path) {
                menu.addItem(ClosureMenuItem(title: uiText(browser.location.path == "/"
                    ? "Include entire server in search"
                    : "Include current folder in search")) { [weak self] in
                    self?.includeFolderInServerSearch(nil)
                })
            }
            if Self.isComparableLocation(currentFolder) && Self.isComparableLocation(otherPaneFolder) {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(title: uiText("Compare with the other pane")) { [weak self] in
                    self?.comparePanes(nil)
                })
            }
        } else {
            let folder = currentFolder
            let list = currentList
            let isVirtual = list?.isVirtualView == true
            let isArchive = list?.isArchiveView == true
            let hasSelection = !(list?.selectedURLs.isEmpty ?? true)
            let otherFolder = otherPaneFolder
            let canTransferOther = hasSelection && Self.isComparableLocation(otherFolder)

            let refreshItem = ClosureMenuItem(title: uiText("Refresh")) { [weak self] in
                self?.refreshActiveView()
            }
            refreshItem.isEnabled = list != nil
            menu.addItem(refreshItem)

            menu.addItem(ClosureMenuItem(title: tr("Choose folder…", "폴더 선택…", "选择文件夹…", "フォルダーを選択…")) { [weak self] in
                self?.chooseFolder(nil)
            })

            let filterItem = ClosureMenuItem(title: uiText("Filter this folder")) { [weak self] in
                self?.focusFilter(nil)
            }
            filterItem.isEnabled = list != nil
            menu.addItem(filterItem)

            menu.addItem(.separator())

            let cmdToggle = ClosureMenuItem(title: uiText("Show command bar")) {
                SettingsStore.shared.update { $0.showCommandBar.toggle() }
            }
            cmdToggle.state = settings.showCommandBar ? .on : .off
            menu.addItem(cmdToggle)

            let sortItem = NSMenuItem(title: uiText("Sort"), action: nil, keyEquivalent: "")
            let vs = list?.viewSettings ?? settings.defaultView
            sortItem.submenu = CommandBarView.buildSortMenu(
                currentKey: vs.sortKey,
                ascending: vs.ascending,
                groupBy: vs.groupBy,
                onSort: { [weak self] key, asc in self?.applySort(key: key, ascending: asc) },
                onGroupBy: { [weak self] gb in self?.applyGroupBy(gb) }
            )
            menu.addItem(sortItem)

            let viewItem = NSMenuItem(title: uiText("View"), action: nil, keyEquivalent: "")
            viewItem.submenu = CommandBarView.buildViewMenu(
                hasView: list != nil,
                currentViewMode: vs.viewMode,
                isDetailsPaneShown: settings.showPreview && settings.showPreviewDetails,
                onViewMode: { [weak self] mode in self?.applyViewMode(mode) },
                onToggleHidden: { SettingsStore.shared.update { $0.showHiddenFiles.toggle() } },
                onToggleExtensions: { SettingsStore.shared.update { $0.showAllExtensions.toggle() } },
                onToggleDetailsPane: { [weak self] in self?.windowController?.toggleDetailsPane(nil) },
                onToggleCommandBar: { SettingsStore.shared.update { $0.showCommandBar.toggle() } },
                onDetailsAppearance: { sep, density, hl in
                    SettingsStore.shared.update {
                        $0.showVerticalSeparators = sep
                        $0.rowDensity = density
                        $0.highlightSortedColumn = hl
                    }
                },
                onActivePaneColor: { color in SettingsStore.shared.update { $0.paneHighlight = color } }
            )
            menu.addItem(viewItem)

            menu.addItem(.separator())

            let newFolderItem = ClosureMenuItem(title: uiText("New folder")) { [weak self] in
                guard let self else { return }
                self.activate()
                self.focusList()
                self.currentList?.newFolder(nil)
            }
            newFolderItem.isEnabled = list != nil && !isVirtual
            menu.addItem(newFolderItem)

            if list?.selectedArchiveURL != nil {
                menu.addItem(ClosureMenuItem(title: uiText("Extract all") + "…") { [weak self] in
                    guard let self else { return }
                    self.activate()
                    self.focusList()
                    self.currentList?.extractArchive(nil)
                })
            }

            let favItem = ClosureMenuItem(title: uiText("Add to favorites")) { [weak self] in
                self?.addToSidebar(nil)
            }
            favItem.isEnabled = folder.map(LocationURL.isLocal(_:)) == true
            menu.addItem(favItem)

            let copyFolderItem = ClosureMenuItem(title: tr("Copy folder path", "폴더 경로 복사", "复制文件夹路径", "フォルダーパスをコピー")) { [weak self] in
                guard let folder = self?.currentFolder else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(LocationURL.abbreviated(folder), forType: .string)
            }
            copyFolderItem.isEnabled = folder != nil
            menu.addItem(copyFolderItem)

            let copySelItem = ClosureMenuItem(title: tr("Copy selection path", "선택 항목 경로 복사", "复制所选路径", "選択項目のパスをコピー")) { [weak self] in
                self?.currentList?.copyPath(nil)
            }
            copySelItem.isEnabled = hasSelection
            menu.addItem(copySelItem)

            let finderItem = ClosureMenuItem(title: uiText("Show in Finder")) { [weak self] in
                guard let self, let folder = self.currentFolder else { return }
                if let (archive, _) = ArchiveReader.parse(folder) {
                    FinderBridge.reveal([archive])
                } else if LocationURL.isLocal(folder) {
                    FinderBridge.open(folder)
                }
            }
            finderItem.isEnabled = folder.map { LocationURL.isLocal($0) || ArchiveReader.isArchiveLocation($0) } == true
            menu.addItem(finderItem)

            let termItem = ClosureMenuItem(title: uiText("Open in Terminal")) { [weak self] in
                self?.currentList?.openTerminalHere(nil)
            }
            termItem.isEnabled = folder.map { LocationURL.isLocal($0) || ArchiveReader.isArchiveLocation($0) } == true
            menu.addItem(termItem)

            menu.addItem(.separator())

            let openOtherItem = ClosureMenuItem(title: tr("Open in Other Pane", "다른 영역에서 열기", "在其他窗格中打开", "他のペインで開く")) { [weak self] in
                self?.openFolderInOtherPane(nil)
            }
            openOtherItem.isEnabled = folder != nil
            menu.addItem(openOtherItem)

            let copyOtherItem = ClosureMenuItem(title: tr("Copy to Other Pane", "다른 영역으로 복사", "复制到其他窗格", "他のペインへコピー")) { [weak self] in
                self?.currentList?.copyToOtherPane(nil)
            }
            copyOtherItem.isEnabled = canTransferOther
            menu.addItem(copyOtherItem)

            let moveOtherItem = ClosureMenuItem(title: tr("Move to Other Pane", "다른 영역으로 이동", "移动到其他窗格", "他のペインへ移動")) { [weak self] in
                self?.currentList?.moveToOtherPane(nil)
            }
            moveOtherItem.isEnabled = canTransferOther && !isArchive
            menu.addItem(moveOtherItem)

            let compare = ClosureMenuItem(title: uiText("Compare with the other pane")) { [weak self] in
                self?.comparePanes(nil)
            }
            compare.isEnabled = Self.isComparableLocation(folder) && Self.isComparableLocation(otherFolder)
            menu.addItem(compare)

            menu.addItem(.separator())

            let undoCloseItem = ClosureMenuItem(title: uiText("Undo tab close in this pane")) { [weak self] in
                self?.undoClosedTabInPane(nil)
            }
            undoCloseItem.isEnabled = windowController?.canUndoClosedTab(in: id) ?? false
            menu.addItem(undoCloseItem)

            let redoCloseItem = ClosureMenuItem(title: uiText("Redo tab close in this pane")) { [weak self] in
                self?.redoClosedTabInPane(nil)
            }
            redoCloseItem.isEnabled = windowController?.canRedoClosedTab(in: id) ?? false
            menu.addItem(redoCloseItem)

            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: uiText("SFTP servers") + "…") { [weak self] in
                self?.openSftpServers(nil)
            })
            menu.addItem(ClosureMenuItem(title: uiText("Add server...")) { [weak self] in
                self?.addSftpServer(nil)
            })
        }

        if canClose {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: tr("Close Pane", "영역 닫기", "关闭窗格", "ペインを閉じる")) { [weak self] in
                guard let self else { return }
                self.windowController?.close(self)
            })
        }
        return menu
    }

    // MARK: Status line

    func showTransientStatus(_ message: String) {
        transientStatusWork?.cancel()
        transientStatus = message
        updateStatus()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.transientStatus = nil
            self.updateStatus()
        }
        transientStatusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    private func updateStatus() {
        guard isViewLoaded else { return }

        if let browser = currentSftpBrowser {
            let workspace = AppServices.shared?.sftp
            let alias = browser.location.alias
            let scopeStatus: String
            if browser.canTransfer, let workspace,
               let profile = workspace.profiles.first(where: { $0.alias.caseInsensitiveCompare(alias) == .orderedSame }),
               profile.indexEnabled {
                let roots = workspace.searchRoots(for: alias)
                let inScope = workspace.isPathInSearchScope(alias: alias, path: browser.location.path)
                let catalog = workspace.catalogStatus(for: alias)
                scopeStatus = StatusBarSegmentState.formatSearchScope(
                    alias: alias,
                    currentPath: browser.location.path,
                    inTrash: browser.inTrash,
                    searchRoots: roots,
                    isPathInScope: inScope,
                    catalog: catalog
                )
            } else {
                scopeStatus = ""
            }
            let statusMsg: String = {
                if let transientStatus, !transientStatus.isEmpty { return transientStatus }
                switch browser.viewState {
                case .connected: return uiText("Connected")
                case .busy: return uiText("Connecting...")
                case .expired: return uiText("Connection expired")
                case .disconnected: return uiText("Not connected")
                case .error(let msg): return msg
                }
            }()
            let state = StatusBarSegmentState.remote(
                paneNumber: number,
                isConnected: browser.canTransfer,
                displayPath: browser.displayPath,
                itemCount: browser.visibleItemCount,
                selectionCount: browser.selectionCount,
                statusMessage: statusMsg,
                searchScopeStatus: scopeStatus
            )
            statusBar.update(state)
            return
        }

        guard let list = currentList, let folder = currentFolder else {
            statusBar.update(primary: transientStatus ?? (selectedTab == nil ? tr("No tabs", "탭 없음", "无标签页", "タブなし") : ""), secondary: "")
            return
        }

        let itemCount: Int?
        let folderBytes: Int64?
        let statusOverride: String?
        switch list.loadState {
        case .idle, .loading:
            itemCount = nil
            folderBytes = nil
            statusOverride = transientStatus ?? tr("Loading…", "불러오는 중…", "正在加载…", "読み込み中…")
        case .failed(let reason):
            itemCount = 0
            folderBytes = nil
            statusOverride = transientStatus ?? reason
        case .loaded:
            itemCount = list.visibleItemCount
            folderBytes = list.folderFileBytes
            statusOverride = transientStatus
        }

        let availableText: String
        if LocationURL.isLocal(folder) {
            if let available = availableBytes[folder.path]?.bytes {
                availableText = tr("\(Format.bytes(available)) available", "\(Format.bytes(available)) 사용 가능",
                                   "可用 \(Format.bytes(available))", "\(Format.bytes(available)) 利用可能")
            } else {
                availableText = ""
            }
            loadAvailableCapacity(for: folder)
        } else {
            availableText = ""
        }

        let seg = StatusBarSegmentState.local(
            paneNumber: number,
            tabCount: tabs.count,
            folderName: selectedTab?.title ?? TabState.quickName(of: folder),
            itemCount: itemCount,
            folderBytes: folderBytes,
            selectionCount: list.selectedURLs.count,
            selectionBytes: list.selectionByteCount,
            statusOverride: statusOverride,
            availableCapacityText: availableText
        )
        statusBar.update(seg)
    }

    private func loadAvailableCapacity(for folder: URL) {
        guard LocationURL.isLocal(folder) else { return }
        let path = folder.path
        let now = ProcessInfo.processInfo.systemUptime
        guard !capacityLoads.contains(path),
              availableBytes[path].map({ now - $0.checkedAt >= 5 }) ?? true else { return }
        capacityLoads.insert(path)
        Self.capacityQueue.async { [weak self] in
            let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            let bytes = values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
            DispatchQueue.main.async {
                guard let self else { return }
                self.capacityLoads.remove(path)
                self.availableBytes[path] = (bytes, ProcessInfo.processInfo.systemUptime)
                if self.currentFolder?.path == path { self.updateStatus() }
            }
        }
    }

    // MARK: FileListHost

    func fileListDidActivate(_ list: NSViewController) { activate() }

    func fileListSelectionDidChange(_ list: NSViewController) {
        guard list === currentList else { return }
        refreshCommandBars()
        updateStatus()
        windowController?.paneSelectionDidChange(self)
    }

    func fileListContentDidChange(_ list: NSViewController) {
        guard list === currentList else { return }
        refreshCommandBars()
        updateStatus()
        windowController?.paneContentDidChange(self)
    }

    var otherPaneFolder: URL? { windowController?.otherPane(of: self)?.currentFolder }

    // MARK: SftpBrowserHost

    func sftpBrowserDidActivate(_ browser: SftpBrowserViewController) { activate() }

    func sftpBrowserSelectionDidChange(_ browser: SftpBrowserViewController) {
        guard browser === currentSftpBrowser else { return }
        refreshCommandBars()
        updateStatus()
        windowController?.paneSelectionDidChange(self)
    }

    func sftpBrowserContentDidChange(_ browser: SftpBrowserViewController) {
        guard browser === currentSftpBrowser else { return }
        if let tab = selectedTab, tab.sftpLocation != browser.location {
            tab.syncRemoteLocation(browser.location, recordHistory: !isApplyingTabNavigation)
            syncLinkedSavedGroups()
        }
        addressBar.url = browser.url
        navigation.isRemote = true
        navigation.canGoBack = selectedTab?.canGoBack ?? false
        navigation.canGoForward = selectedTab?.canGoForward ?? false
        navigation.canGoUp = browser.canGoUp
        refreshTabs(animated: false)
        refreshCommandBars()
        updateStatus()
        windowController?.paneContentDidChange(self)
    }

    func sftpBrowser(_ browser: SftpBrowserViewController, openNewTabAt location: SftpPath, activate: Bool) {
        guard let url = LocationURL.sftpURL(location) else { return }
        addTab(folder: url, activate: activate)
    }

    func sftpBrowser(_ browser: SftpBrowserViewController, requestTransferToOtherPane paths: [String]) -> Bool {
        guard !paths.isEmpty, let window = view.window else { return false }
        if let other = windowController?.otherPane(of: self), let otherFolder = other.currentFolder {
            if let destRemote = LocationURL.sftpPath(from: otherFolder),
               let otherBrowser = other.currentSftpBrowser,
               otherBrowser.canTransfer, !otherBrowser.inTrash {
                let sameServer = browser.location.alias.caseInsensitiveCompare(destRemote.alias) == .orderedSame
                let req = SftpTransferRequest(
                    sourceAlias: browser.location.alias,
                    sourcePaths: paths,
                    destinationAlias: destRemote.alias,
                    destinationDirectory: destRemote.path,
                    direction: sameServer ? .sameServerCopy : .serverToServer
                )
                UIHooks.presentSftpTransfer?(req, window, nil)
                return true
            }
            if LocationURL.isLocal(otherFolder) {
                let req = SftpTransferRequest(
                    sourceAlias: browser.location.alias,
                    sourcePaths: paths,
                    destinationAlias: nil,
                    destinationDirectory: otherFolder.standardizedFileURL.path,
                    direction: .download
                )
                UIHooks.presentSftpTransfer?(req, window, nil)
                return true
            }
        }
        return sftpBrowser(browser, requestDownload: paths)
    }

    func sftpBrowser(_ browser: SftpBrowserViewController, requestDownload paths: [String]) -> Bool {
        guard !paths.isEmpty, let window = view.window else { return false }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = uiText("Download")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let dest = panel.url else { return }
            let req = SftpTransferRequest(
                sourceAlias: browser.location.alias,
                sourcePaths: paths,
                destinationAlias: nil,
                destinationDirectory: dest.standardizedFileURL.path,
                direction: .download
            )
            UIHooks.presentSftpTransfer?(req, window, nil)
        }
        return true
    }

    func sftpBrowser(_ browser: SftpBrowserViewController, requestUpload localURLs: [URL], to directory: String) -> Bool {
        let localPaths = localURLs.filter(LocationURL.isLocal(_:)).map(\.standardizedFileURL.path)
        guard !localPaths.isEmpty, let window = view.window else { return false }
        let req = SftpTransferRequest(
            sourceAlias: nil,
            sourcePaths: localPaths,
            destinationAlias: browser.location.alias,
            destinationDirectory: directory,
            direction: .upload
        )
        UIHooks.presentSftpTransfer?(req, window, nil)
        return true
    }

    func sftpBrowser(_ browser: SftpBrowserViewController, requestRemoteTransfer request: SftpTransferRequest) -> Bool {
        guard let window = view.window else { return false }
        UIHooks.presentSftpTransfer?(request, window, nil)
        return true
    }

    func sftpBrowser(_ browser: SftpBrowserViewController, requestShowServersFor alias: String) {
        openSftpServers(nil)
    }

    func sftpBrowser(_ browser: SftpBrowserViewController, statusMessage message: String) {
        showTransientStatus(message)
    }

    // MARK: CommandBarViewDelegate

    func commandBarWillExecuteFileAction(_ bar: CommandBarView) {
        activate()
        if let window = view.window, window.firstResponder is NSText {
            window.makeFirstResponder(nil)
        }
        focusList()
    }

    func commandBar(_ bar: CommandBarView, didSelectSortKey key: SortKey, ascending: Bool) {
        applySort(key: key, ascending: ascending)
    }

    func commandBar(_ bar: CommandBarView, didSelectGroupBy groupBy: GroupBy) {
        applyGroupBy(groupBy)
    }

    func commandBar(_ bar: CommandBarView, didSelectViewMode mode: ViewMode) {
        applyViewMode(mode)
    }

    func commandBar(_ bar: CommandBarView, didChangeFilter text: String) {
        currentList?.filterText = text
        updateStatus()
    }

    func commandBarDidCommitFilter(_ bar: CommandBarView) {
        currentList?.focus()
    }

    func commandBarDidToggleDetailsPane(_ bar: CommandBarView) {
        windowController?.toggleDetailsPane(nil)
    }

    private func applySort(key: SortKey, ascending: Bool) {
        guard let list = currentList else { return }
        var vs = list.viewSettings
        vs.sortKey = key
        vs.ascending = ascending
        list.applyViewSettings(vs)
        refreshCommandBars()
    }

    private func applyGroupBy(_ groupBy: GroupBy) {
        guard let list = currentList else { return }
        var vs = list.viewSettings
        vs.groupBy = groupBy
        list.applyViewSettings(vs)
        refreshCommandBars()
    }

    private func applyViewMode(_ mode: ViewMode) {
        guard let list = currentList else { return }
        let item = NSMenuItem()
        item.representedObject = mode
        list.setViewModePreset(item)
        refreshCommandBars()
    }

    // MARK: ServerCommandBarViewDelegate

    func serverCommandBar(_ bar: ServerCommandBarView, didTrigger action: ServerCommandAction) {
        guard let browser = currentSftpBrowser else { return }
        switch action {
        case .uploadFiles:
            presentUploadPanel(for: browser, chooseDirectories: false)
        case .uploadFolder:
            presentUploadPanel(for: browser, chooseDirectories: true)
        case .downloadToTarget:
            let paths = browser.selectedPaths
            if !paths.isEmpty { _ = sftpBrowser(browser, requestTransferToOtherPane: paths) }
        case .downloadToLocalFolder:
            let paths = browser.selectedPaths
            if !paths.isEmpty { _ = sftpBrowser(browser, requestDownload: paths) }
        case .restoreBatch:
            browser.performServerAction(.restore)
        case .backToTrash:
            let marker = "/" + SftpPath.trashFolderName
            if let range = browser.location.path.range(of: marker) {
                let trashRoot = String(browser.location.path[..<range.upperBound])
                browser.load(path: trashRoot, selectName: nil, remember: true)
            } else {
                browser.goUp()
            }
        case .openSelection(let newTab):
            browser.openSelection(inNewTab: newTab)
        case .editAsText:
            browser.performServerAction(.editText)
        case .newFolder:
            browser.performServerAction(.newFolder)
        case .cut:
            browser.performServerAction(.cut)
        case .copy:
            browser.performServerAction(.copy)
        case .paste:
            browser.performServerAction(.paste)
        case .copyPath:
            browser.copyPath(nil)
        case .rename:
            browser.performServerAction(.rename)
        case .moveToTrash:
            browser.performServerAction(.trash)
        case .deletePermanently:
            browser.performServerAction(.delete)
        case .undoDeletion:
            browser.performServerAction(.undo)
        case .openFolderTrash:
            openFolderTrash(nil)
        case .cancelPending:
            browser.performServerAction(.cancel)
        case .includeFolderInSearch:
            includeFolderInServerSearch(nil)
        case .toggleDotfiles:
            toggleServerDotfiles(nil)
        case .refresh:
            browser.reload()
        }
    }

    func serverCommandBarDidRequestCompare(_ bar: ServerCommandBarView) {
        activate()
        comparePanes(nil)
    }

    func serverCommandBar(_ bar: ServerCommandBarView, didChangeFilter text: String) {
        currentSftpBrowser?.filterText = text
        updateStatus()
    }

    func serverCommandBarDidCommitFilter(_ bar: ServerCommandBarView) {
        currentSftpBrowser?.focusFiles()
    }

    private func presentUploadPanel(for browser: SftpBrowserViewController, chooseDirectories: Bool) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = !chooseDirectories
        panel.canChooseDirectories = chooseDirectories
        panel.allowsMultipleSelection = true
        panel.prompt = uiText("Upload")
        panel.beginSheetModal(for: window) { [weak self, weak browser] response in
            guard response == .OK, !panel.urls.isEmpty, let self, let browser else { return }
            _ = self.sftpBrowser(browser, requestUpload: panel.urls, to: browser.location.path)
        }
    }

    // MARK: PaneCommands

    @objc func newTab(_ sender: Any?) {
        addTab(folder: nil)
    }

    @objc func closeTab(_ sender: Any?) {
        if selectedTabIDs.count > 1 {
            closeTabs(ids: Array(selectedTabIDs))
        } else if let tabID = selectedTabID {
            closeTab(id: tabID)
        } else {
            windowController?.close(self)
        }
    }

    @objc func goBack(_ sender: Any?) {
        guard let tab = selectedTab, let previous = tab.folder, let target = tab.goBack() else { return }
        refreshTabs(animated: false)
        showSelectedTab(selecting: selectionReturning(to: target, from: previous))
        windowController?.paneDidChange(self)
    }

    @objc func goForward(_ sender: Any?) {
        guard let tab = selectedTab, tab.goForward() != nil else { return }
        refreshTabs(animated: false)
        showSelectedTab()
        windowController?.paneDidChange(self)
    }

    @objc func goToEnclosingFolder(_ sender: Any?) {
        if let browser = currentSftpBrowser {
            browser.goUp()
            return
        }
        guard let folder = currentFolder else { return }
        if RecentItemsReader.isRecentLocation(folder) { return }
        if let (archive, innerPath) = ArchiveReader.parse(folder),
           let parent = ArchiveReader.parent(of: folder) {
            let selectTarget: [URL] = innerPath.isEmpty ? [archive] : [folder]
            navigate(to: parent, selecting: selectTarget)
            return
        }
        guard folder.path != "/" else { return }
        navigate(to: folder.deletingLastPathComponent(), selecting: [folder])
    }

    @objc func goToStandardFolder(_ sender: Any?) {
        guard let tag = (sender as? NSMenuItem)?.tag, let place = StandardFolder(rawValue: tag), let url = place.url else { return }
        open(url, disposition: .current)
    }

    @objc func focusAddressBar(_ sender: Any?) {
        activate()
        addressBar.beginEditing()
    }

    @objc func focusFilter(_ sender: Any?) {
        activate()
        if isShowingRemoteTab {
            serverCommandBar.focusFilter()
            return
        }
        if !SettingsStore.shared.settings.showCommandBar {
            activeFilterPopover?.close()
            activeFilterPopover = FilterPopoverController.show(
                of: addressBar,
                preferredEdge: .maxY,
                initialText: currentList?.filterText ?? "",
                placeholder: uiText("Filter this folder"),
                onTextChange: { [weak self] text in
                    guard let self else { return }
                    self.currentList?.filterText = text
                    self.updateStatus()
                },
                onCommit: { [weak self] in
                    self?.focusList()
                },
                onCancel: { [weak self] in
                    self?.focusList()
                }
            )
            return
        }
        commandBar.focusFilter()
    }

    @objc func selectNextTab(_ sender: Any?) { cycleTab(1) }
    @objc func selectPreviousTab(_ sender: Any?) { cycleTab(-1) }

    private func cycleTab(_ step: Int) {
        let collapsed = Set(tabGroups.filter(\.isCollapsed).map(\.id))
        let visible = tabs.filter { $0.isPinned || $0.groupID.map { !collapsed.contains($0) } ?? true }
        guard visible.count > 1, let activeID = selectedTabID,
              let index = visible.firstIndex(where: { $0.id == activeID }) else { return }
        selectTab(visible[(index + step + visible.count) % visible.count].id)
        focusList()
    }

    @objc func addToSidebar(_ sender: Any?) {
        if isShowingRemoteTab {
            let targets: [URL]
            if let browser = currentSftpBrowser {
                let dirs = browser.selectedEntries.filter { $0.isDirectory && !$0.isLink }.compactMap { entry -> URL? in
                    guard let joined = try? SftpPath.join(browser.location.path, entry.name) else { return nil }
                    return LocationURL.sftpURL(alias: browser.location.alias, posixPath: joined)
                }
                targets = dirs.isEmpty ? (browser.url.map { [$0] } ?? []) : dirs
            } else {
                targets = currentFolder.map { [$0] } ?? []
            }
            for url in targets where !(AppServices.shared?.favorites.contains(url) ?? true) {
                AppServices.shared?.favorites.add(url, at: nil)
            }
            return
        }
        let folders = selectedURLs.filter { LocationURL.isLocal($0) && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let fallback: [URL] = currentFolder.flatMap { LocationURL.isLocal($0) ? [$0] : nil } ?? []
        let targets = folders.isEmpty ? fallback : folders
        for url in targets where !(AppServices.shared?.favorites.contains(url) ?? true) {
            AppServices.shared?.favorites.add(url, at: nil)
        }
    }

    @objc func openFolderInOtherPane(_ sender: Any?) {
        guard let folder = currentFolder else { return }
        windowController?.openInOtherPane(folder, selecting: [], from: self)
    }

    @objc func comparePanes(_ sender: Any?) {
        windowController?.compare(from: self)
    }

    @objc func openSftpServers(_ sender: Any?) {
        activate()
        let browser = currentSftpBrowser
        let context = SftpMenuContext(
            window: view.window,
            workspace: AppServices.shared?.sftp,
            activeBrowserLocation: browser?.location,
            activeBrowserCanTransfer: browser?.canTransfer ?? false,
            activeBrowserInTrash: browser?.inTrash ?? false,
            onOpenInNewTab: { [weak self] profile, rootPath in
                guard let self,
                      let url = LocationURL.sftpURL(alias: profile.alias, posixPath: rootPath)
                        ?? LocationURL.sftpURL(alias: profile.alias, posixPath: "/") else { return }
                self.addTab(folder: url, activate: true)
            },
            onSearchServer: { [weak self] alias in
                self?.activate()
                self?.addressBar.beginScopedServerSearch(alias: alias)
            }
        )
        SftpMenus.showAllServersMenu(context: context, relativeTo: header, at: NSPoint(x: 8, y: header.bounds.minY))
    }

    @objc func addSftpServer(_ sender: Any?) {
        guard let window = view.window else { return }
        UIHooks.presentSftpProfileEditor?(nil, window, nil)
    }

    @objc func toggleServerDotfiles(_ sender: Any?) {
        SettingsStore.shared.update { $0.showServerDotfiles.toggle() }
    }

    @objc func chooseFolder(_ sender: Any?) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentFolder.flatMap { LocationURL.isLocal($0) ? $0 : nil }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.navigate(to: url)
        }
    }

    @objc func undoClosedTabInPane(_ sender: Any?) {
        windowController?.undoClosedTab(in: self)
    }

    @objc func redoClosedTabInPane(_ sender: Any?) {
        windowController?.redoClosedTab(in: self)
    }

    @objc func newTabInGroup(_ sender: Any?) {
        guard let gid = selectedTab?.groupID else { return }
        addTab(folder: nil, activate: true, groupID: gid)
    }

    @objc func closeActiveGroup(_ sender: Any?) {
        guard let gid = selectedTab?.groupID else { return }
        closeGroup(gid, deleteSaved: false)
    }

    @objc func openFolderTrash(_ sender: Any?) {
        guard let browser = currentSftpBrowser, browser.canTransfer, browser.hasTrash, !browser.inTrash,
              let trashPath = try? SftpPath.join(browser.location.path, SftpPath.trashFolderName) else { return }
        browser.load(path: trashPath, selectName: nil, remember: true)
    }

    @objc func includeFolderInServerSearch(_ sender: Any?) {
        guard let browser = currentSftpBrowser, browser.canTransfer, !browser.inTrash,
              let workspace = AppServices.shared?.sftp else { return }
        do {
            try workspace.includeFolderInSearch(alias: browser.location.alias, path: browser.location.path)
            showTransientStatus(uiText("Search: {0} · {1:N0} indexed", browser.location.path,
                                       "\(workspace.catalogStatus(for: browser.location.alias).count)"))
            refreshCommandBars()
            updateStatus()
        } catch {
            windowController?.showNotice(uiText("Check search folders in server settings (Ctrl+K)."))
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)):
            return selectedTab?.canGoBack ?? false
        case #selector(goForward(_:)):
            return selectedTab?.canGoForward ?? false
        case #selector(goToEnclosingFolder(_:)):
            if let browser = currentSftpBrowser { return browser.canGoUp }
            guard let folder = currentFolder else { return false }
            if RecentItemsReader.isRecentLocation(folder) { return false }
            if ArchiveReader.isArchiveLocation(folder) { return ArchiveReader.parent(of: folder) != nil }
            return folder.path != "/"
        case #selector(goToStandardFolder(_:)):
            return StandardFolder(rawValue: item.tag)?.url != nil
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)):
            return tabs.count > 1
        case #selector(addToSidebar(_:)):
            if isShowingRemoteTab { return currentFolder != nil }
            if let folder = currentFolder, LocationURL.isLocal(folder) { return true }
            return selectedURLs.contains { LocationURL.isLocal($0) && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        case #selector(openFolderInOtherPane(_:)):
            return currentFolder != nil
        case #selector(comparePanes(_:)):
            return Self.isComparableLocation(currentFolder) && Self.isComparableLocation(otherPaneFolder)
        case #selector(closeTab(_:)):
            item.title = selectedTab == nil && (windowController?.visiblePaneCount ?? 1) > 1
                ? tr("Close Pane", "영역 닫기", "关闭窗格", "ペインを閉じる")
                : uiText("Close tab")
            return true
        case #selector(newTab(_:)):
            return tabs.count < Self.tabLimit
        case #selector(focusFilter(_:)):
            return currentList != nil || (currentSftpBrowser?.canTransfer == true)
        case #selector(toggleServerDotfiles(_:)):
            item.state = SettingsStore.shared.settings.showServerDotfiles ? .on : .off
            return true
        case #selector(undoClosedTabInPane(_:)):
            return windowController?.canUndoClosedTab(in: id) ?? false
        case #selector(redoClosedTabInPane(_:)):
            return windowController?.canRedoClosedTab(in: id) ?? false
        case #selector(newTabInGroup(_:)):
            guard let gid = selectedTab?.groupID else { return false }
            return tabs.count < Self.tabLimit && canAddToGroup(gid, adding: 1)
        case #selector(closeActiveGroup(_:)):
            return selectedTab?.groupID != nil
        case #selector(openFolderTrash(_:)):
            return currentSftpBrowser.map { $0.canTransfer && $0.hasTrash && !$0.inTrash } ?? false
        case #selector(includeFolderInServerSearch(_:)):
            guard let browser = currentSftpBrowser, browser.canTransfer, !browser.inTrash,
                  let workspace = AppServices.shared?.sftp else { return false }
            return !workspace.isPathInSearchScope(alias: browser.location.alias, path: browser.location.path)
        default:
            return true
        }
    }

    private func selectionReturning(to target: URL, from previous: URL?) -> [URL] {
        guard let previous else { return [] }
        if let (archive, innerPath) = ArchiveReader.parse(previous) {
            if LocationURL.isLocal(target),
               archive.deletingLastPathComponent().standardizedFileURL == target.standardizedFileURL {
                return [archive]
            }
            if let (targetArchive, targetInner) = ArchiveReader.parse(target),
               targetArchive == archive, !innerPath.isEmpty {
                let prefix = targetInner.isEmpty ? "" : targetInner + "/"
                if innerPath.hasPrefix(prefix) {
                    let rest = String(innerPath.dropFirst(prefix.count))
                    if let first = rest.split(separator: "/").first {
                        let childInner = targetInner.isEmpty ? String(first) : "\(targetInner)/\(first)"
                        return [ArchiveReader.archiveURL(file: archive, innerPath: childInner)]
                    }
                }
            }
            return []
        }
        if let targetRemote = LocationURL.sftpPath(from: target),
           let prevRemote = LocationURL.sftpPath(from: previous),
           targetRemote.alias.caseInsensitiveCompare(prevRemote.alias) == .orderedSame,
           prevRemote.path != targetRemote.path,
           SftpPath.parent(prevRemote.path) == targetRemote.path {
            return [previous]
        }
        guard LocationURL.isLocal(target), LocationURL.isLocal(previous),
              previous != target, PathText.isWithin(previous, target) else { return [] }
        return [childOf(target, toward: previous)]
    }

    private func childOf(_ folder: URL, toward descendant: URL) -> URL {
        let base = folder.standardizedFileURL.pathComponents
        let parts = descendant.standardizedFileURL.pathComponents
        guard parts.count > base.count else { return descendant }
        return folder.appendingPathComponent(parts[base.count])
    }

    private func closeGroup(_ groupID: UUID, deleteSaved: Bool) {
        guard let group = tabGroups.first(where: { $0.id == groupID }) else { return }
        let members = tabs.filter { !$0.isPinned && $0.groupID == groupID }
        guard !members.isEmpty else { return }
        guard GroupCloseDialog.confirm(groupName: group.name, tabCount: members.count,
                                       deleteSaved: deleteSaved, in: view.window) else { return }
        let start = tabs.firstIndex(where: { !$0.isPinned && $0.groupID == groupID }) ?? 0
        let selectedMember = members.firstIndex(where: { $0.id == selectedTabID }) ?? 0
        let groupSnapshot = TabGroupSnapshot(id: group.id, name: group.name, color: group.color,
                                             savedID: deleteSaved ? nil : group.savedID,
                                             isCollapsed: group.isCollapsed, start: start, count: members.count)
        if deleteSaved, let savedID = group.savedID {
            AppServices.shared?.savedGroups?.delete(id: savedID)
        }
        let snapshots = members.map(\.snapshot)
        windowController?.recordClosedGroup(groupSnapshot, tabs: snapshots, selectedMember: selectedMember, pane: id)
        _ = detachGroup(groupID)
        if tabs.isEmpty { view.window?.makeFirstResponder(view) }
    }
}

// MARK: - TabBarViewDelegate

extension PaneController: TabBarViewDelegate {
    func tabBar(_ bar: TabBarView, didSelect id: UUID) {
        activate()
        selectTab(id)
        focusList()
    }

    func tabBar(_ bar: TabBarView, didClose id: UUID) { closeTab(id: id) }

    func tabBarDidRequestNewTab(_ bar: TabBarView) {
        activate()
        addTab(folder: nil)
    }

    func tabBar(_ bar: TabBarView, didMove id: UUID, to index: Int) {
        tabBar(bar, didMove: [id], to: index, joinGroup: tabs.first(where: { $0.id == id })?.groupID)
    }

    func tabBar(_ bar: TabBarView, didChangeSelection selectedIDs: [UUID], active: UUID?) {
        selectedTabIDs = Set(selectedIDs)
        if let active, active != selectedTabID, tabs.contains(where: { $0.id == active }) {
            selectedTabID = active
            showSelectedTab()
            windowController?.paneDidChange(self)
        }
    }

    func tabBar(_ bar: TabBarView, didCloseMultiple ids: [UUID]) {
        closeTabs(ids: ids)
    }

    func tabBar(_ bar: TabBarView, didSetPinned pinned: Bool, for ids: [UUID]) {
        let idSet = Set(ids)
        for tab in tabs where idSet.contains(tab.id) {
            tab.isPinned = pinned
            if pinned { tab.groupID = nil }
        }
        normalizeTabOrderAndGroups()
        syncLinkedSavedGroups()
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
    }

    func tabBar(_ bar: TabBarView, didToggleGroupCollapse groupID: UUID) {
        guard let idx = tabGroups.firstIndex(where: { $0.id == groupID }) else { return }
        let willCollapse = !tabGroups[idx].isCollapsed
        if willCollapse {
            let collapsedAfter = Set(tabGroups.filter { $0.isCollapsed || $0.id == groupID }.map(\.id))
            let hasOtherVisible = tabs.contains { $0.isPinned || $0.groupID.map { !collapsedAfter.contains($0) } ?? true }
            if !hasOtherVisible {
                guard tabs.count < Self.tabLimit else {
                    windowController?.showNotice(tr("A pane can hold up to 32 tabs.", "한 영역에서 탭을 최대 32개까지 열 수 있습니다.",
                                                    "每个窗格最多可打开 32 个标签页。", "1 つのペインには最大 32 個のタブを開けます。"))
                    NSSound.beep()
                    return
                }
                tabGroups[idx].isCollapsed = true
                addTab(folder: nil, activate: true)
                return
            }
        }
        tabGroups[idx].isCollapsed = willCollapse
        if willCollapse,
           let active = selectedTab, !active.isPinned, active.groupID == groupID {
            if let fallback = nextVisibleTabID(around: selectedIndex ?? 0), fallback != active.id {
                selectedTabID = fallback
                selectedTabIDs = [fallback]
                showSelectedTab()
            }
        }
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
    }

    func tabBar(_ bar: TabBarView, didRenameGroup groupID: UUID, to name: String) {
        guard let idx = tabGroups.firstIndex(where: { $0.id == groupID }) else { return }
        tabGroups[idx].name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SavedGroup.maxNameLength))
        syncLinkedSavedGroups()
        refreshTabs(animated: false)
        windowController?.paneDidChange(self)
    }

    func tabBar(_ bar: TabBarView, didSetGroupColor color: TabGroupColor, for groupID: UUID) {
        guard let idx = tabGroups.firstIndex(where: { $0.id == groupID }) else { return }
        tabGroups[idx].color = color
        syncLinkedSavedGroups()
        refreshTabs(animated: false)
        windowController?.paneDidChange(self)
    }

    func tabBar(_ bar: TabBarView, didRequestNewTabInGroup groupID: UUID) {
        activate()
        addTab(folder: nil, activate: true, groupID: groupID)
    }

    func tabBar(_ bar: TabBarView, didRequestMoveGroup groupID: UUID, toPane paneNumber: Int) {
        windowController?.moveGroup(groupID, from: self, toPaneNumber: paneNumber)
    }

    func tabBar(_ bar: TabBarView, moveGroupDisabledReason groupID: UUID, toPane paneNumber: Int) -> String? {
        windowController?.moveGroupDisabledReason(groupID, from: self, toPaneNumber: paneNumber)
    }

    func tabBar(_ bar: TabBarView, didRequestMoveGroupToNewWindow groupID: UUID) {
        guard let detached = detachGroup(groupID), !detached.tabs.isEmpty else { return }
        let snap = TabGroupSnapshot(id: detached.group.id, name: detached.group.name, color: detached.group.color,
                                    savedID: detached.group.savedID, isCollapsed: false,
                                    start: 0, count: detached.tabs.count)
        (NSApp.delegate as? AppDelegate)?.openWindow(with: detached.tabs, group: snap)
    }

    func tabBar(_ bar: TabBarView, didRequestToggleSaveGroup groupID: UUID) {
        guard let idx = tabGroups.firstIndex(where: { $0.id == groupID }),
              let store = AppServices.shared?.savedGroups else { return }
        if let savedID = tabGroups[idx].savedID {
            store.delete(id: savedID)
            tabGroups[idx].savedID = nil
            refreshTabs(animated: false)
            windowController?.paneDidChange(self)
            return
        }
        let members = tabs.filter { !$0.isPinned && $0.groupID == groupID }
        let paths = members.compactMap { $0.folder.map(LocationURL.serialize(_:)) }
        let saved = SavedGroup(id: UUID(), name: tabGroups[idx].name, color: tabGroups[idx].color, paths: paths)
        do {
            try store.save(saved)
            tabGroups[idx].savedID = saved.id
            refreshTabs(animated: false)
            windowController?.paneDidChange(self)
        } catch {
            windowController?.showNotice(error.localizedDescription)
            NSSound.beep()
        }
    }

    func tabBar(_ bar: TabBarView, didRequestCloseGroup groupID: UUID, deleteSaved: Bool) {
        closeGroup(groupID, deleteSaved: deleteSaved)
    }

    func tabBar(_ bar: TabBarView, didRequestUngroup groupID: UUID) {
        for tab in tabs where tab.groupID == groupID { tab.groupID = nil }
        tabGroups.removeAll { $0.id == groupID }
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
    }

    func tabBar(_ bar: TabBarView, didMove ids: [UUID], to index: Int, joinGroup groupID: UUID?) {
        let idSet = Set(ids)
        guard !idSet.isEmpty else { return }
        let moving = tabs.filter { idSet.contains($0.id) }
        guard !moving.isEmpty else { return }

        let validGroup = groupID.flatMap { gid in tabGroups.contains { $0.id == gid } ? gid : nil }
        if let validGroup, !canAddToGroup(validGroup, adding: moving.count, excluding: idSet) {
            showGroupFullNotice()
            refreshTabs(animated: true)
            return
        }

        let oldPinnedCount = pinnedCount
        let allWerePinned = moving.allSatisfy(\.isPinned)
        let removedBefore = tabs.prefix(min(max(index, 0), tabs.count)).filter { idSet.contains($0.id) }.count
        tabs.removeAll { idSet.contains($0.id) }

        if let validGroup {
            for tab in moving {
                tab.isPinned = false
                tab.groupID = validGroup
            }
        } else {
            let unpinByDrag = allWerePinned && index > oldPinnedCount
            let pinByDrag = !allWerePinned && index < oldPinnedCount
            for tab in moving {
                if unpinByDrag {
                    tab.isPinned = false
                    tab.groupID = nil
                } else if pinByDrag {
                    tab.isPinned = true
                    tab.groupID = nil
                } else {
                    tab.groupID = nil
                }
            }
        }

        let adjusted = min(max(index - removedBefore, 0), tabs.count)
        tabs.insert(contentsOf: moving, at: adjusted)
        normalizeTabOrderAndGroups()

        // Keep collapsed groups collapsed on dwell-drop; if the active tab moved into one, switch away.
        if let validGroup,
           tabGroups.first(where: { $0.id == validGroup })?.isCollapsed == true,
           let active = selectedTab, !active.isPinned, active.groupID == validGroup {
            let collapsed = Set(tabGroups.filter(\.isCollapsed).map(\.id))
            let hasOtherVisible = tabs.contains { $0.isPinned || $0.groupID.map { !collapsed.contains($0) } ?? true }
            if hasOtherVisible, let fallback = nextVisibleTabID(around: adjusted), fallback != active.id {
                selectedTabID = fallback
                selectedTabIDs = [fallback]
                showSelectedTab()
            } else if !hasOtherVisible, tabs.count < Self.tabLimit {
                addTab(folder: nil, activate: true)
                return
            }
        }

        syncLinkedSavedGroups()
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
    }

    func tabBar(_ bar: TabBarView, acceptTab payload: TabDragPayload, at index: Int) -> Bool {
        windowController?.acceptTab(payload, into: self, at: index, joinGroup: nil) ?? false
    }

    func tabBar(_ bar: TabBarView, acceptTab payload: TabDragPayload, at index: Int, joinGroup groupID: UUID?) -> Bool {
        windowController?.acceptTab(payload, into: self, at: index, joinGroup: groupID) ?? false
    }

    func tabBar(_ bar: TabBarView, didReorderGroup groupID: UUID, to index: Int) {
        let members = tabs.filter { !$0.isPinned && $0.groupID == groupID }
        guard !members.isEmpty else { return }
        let memberIDs = Set(members.map(\.id))
        let removedBefore = tabs.prefix(min(max(index, 0), tabs.count)).filter { memberIDs.contains($0.id) }.count
        tabs.removeAll { memberIDs.contains($0.id) }
        let adjusted = min(max(index - removedBefore, pinnedCount), tabs.count)
        tabs.insert(contentsOf: members, at: adjusted)
        normalizeTabOrderAndGroups()
        refreshTabs(animated: true)
        windowController?.paneDidChange(self)
    }

    func tabBar(_ bar: TabBarView, didTearOffGroup groupID: UUID, at screenPoint: NSPoint) {
        guard let detached = detachGroup(groupID), !detached.tabs.isEmpty else { return }
        let snap = TabGroupSnapshot(id: detached.group.id, name: detached.group.name, color: detached.group.color,
                                    savedID: detached.group.savedID, isCollapsed: false,
                                    start: 0, count: detached.tabs.count)
        (NSApp.delegate as? AppDelegate)?.openWindow(with: detached.tabs, group: snap, at: screenPoint)
    }

    func tabBar(_ bar: TabBarView, acceptGroup payload: TabGroupDragPayload, at index: Int) -> Bool {
        windowController?.acceptGroup(payload, into: self, at: index) ?? false
    }

    func tabBar(_ bar: TabBarView, menuFor id: UUID) -> NSMenu? {
        guard let tab = tabs.first(where: { $0.id == id }) else { return nil }
        let targetIDs: [UUID] = (selectedTabIDs.count > 1 && selectedTabIDs.contains(id))
            ? tabs.map(\.id).filter { selectedTabIDs.contains($0) }
            : [id]
        let targetTabs = tabs.filter { targetIDs.contains($0.id) }
        let targetIDSet = Set(targetIDs)
        let multi = targetIDs.count > 1

        let menu = NSMenu()
        @discardableResult
        func add(_ title: String, enabled: Bool = true, toolTip: String? = nil, _ action: @escaping () -> Void) -> NSMenuItem {
            let item = ClosureMenuItem(title: title, action: action)
            item.isEnabled = enabled
            if let toolTip { item.toolTip = toolTip }
            menu.addItem(item)
            return item
        }

        // Top navigation items matching Windows ExplorerPane.cs:1244-1290
        add(uiText("New tab"), enabled: tabs.count < Self.tabLimit) { [weak self] in
            self?.activate()
            self?.addTab(folder: nil)
        }
        add(tr("Reopen closed tab", "닫은 탭 다시 열기", "重新打开关闭的标签页", "閉じたタブを開き直す"),
            enabled: windowController?.canUndoClosedTab(in: id) ?? false) { [weak self] in
            self?.undoClosedTabInPane(nil)
        }
        menu.addItem(.separator())

        // Pin / Unpin
        let allPinned = targetTabs.allSatisfy(\.isPinned)
        let pinTitle = multi
            ? (allPinned ? uiText("Unpin {0} tabs", "\(targetIDs.count)") : uiText("Pin {0} tabs", "\(targetIDs.count)"))
            : (allPinned ? uiText("Unpin tab") : uiText("Pin tab"))
        add(pinTitle) { [weak self] in
            guard let self else { return }
            self.tabBar(self.tabBar, didSetPinned: !allPinned, for: targetIDs)
        }

        // Tab groups (allowed on pinned tabs too — unpins first, matching Windows ExplorerPane.TabGroups.cs:46)
        let newGroupTitle = multi
            ? uiText("Add {0} tabs to new group", "\(targetIDs.count)")
            : uiText("Add tab to new group")
        let canCreateNewGroup = targetIDs.count <= SavedGroup.maxTabs
        add(newGroupTitle, enabled: canCreateNewGroup,
            toolTip: canCreateNewGroup ? nil : uiText("A group holds up to 12 tabs.")) { [weak self] in
            self?.createGroup(with: targetIDs)
        }

        let eligibleGroups = tabGroups.filter { group in
            !targetTabs.allSatisfy { !$0.isPinned && $0.groupID == group.id }
        }
        if !eligibleGroups.isEmpty {
            let groupMenu = NSMenu()
            for group in eligibleGroups {
                let fits = canAddToGroup(group.id, adding: targetIDs.count, excluding: targetIDSet)
                let gItem = ClosureMenuItem(title: group.name.isEmpty ? group.color.title : group.name) { [weak self] in
                    guard let self else { return }
                    guard self.canAddToGroup(group.id, adding: targetIDs.count, excluding: targetIDSet) else {
                        self.showGroupFullNotice()
                        return
                    }
                    for tid in targetIDs {
                        if let t = self.tabs.first(where: { $0.id == tid }) {
                            t.isPinned = false
                            t.groupID = group.id
                        }
                    }
                    self.expandGroupIfNeeded(group.id)
                    self.normalizeTabOrderAndGroups()
                    self.syncLinkedSavedGroups()
                    self.refreshTabs(animated: true)
                    self.windowController?.paneDidChange(self)
                }
                gItem.isEnabled = fits
                if !fits { gItem.toolTip = uiText("A group holds up to 12 tabs.") }
                gItem.image = ThemeSwatchDot.image(color: Palette.tabGroupColors(group.color).fill, size: 10)
                groupMenu.addItem(gItem)
            }
            let groupItem = NSMenuItem(title: multi
                ? uiText("Add {0} tabs to group", "\(targetIDs.count)")
                : uiText("Add tab to group"), action: nil, keyEquivalent: "")
            groupItem.submenu = groupMenu
            menu.addItem(groupItem)
        }

        if targetTabs.contains(where: { !$0.isPinned && $0.groupID != nil }) {
            add(uiText("Remove from group")) { [weak self] in
                guard let self else { return }
                for tid in targetIDs {
                    if let t = self.tabs.first(where: { $0.id == tid }) { t.groupID = nil }
                }
                self.normalizeTabOrderAndGroups()
                self.syncLinkedSavedGroups()
                self.refreshTabs(animated: true)
                self.windowController?.paneDidChange(self)
            }
        }

        menu.addItem(.separator())

        if !multi {
            let canDup = tabs.count < Self.tabLimit
                && (tab.groupID.map { canAddToGroup($0, adding: 1) } ?? true)
            add(uiText("Duplicate tab"), enabled: canDup,
                toolTip: (tab.groupID.map { !canAddToGroup($0, adding: 1) } ?? false) ? uiText("A group holds up to 12 tabs.") : nil) { [weak self] in
                guard let self else { return }
                let idx = (self.tabs.firstIndex { $0.id == id } ?? 0) + 1
                self.addTab(folder: tab.folder, at: idx, groupID: tab.groupID)
            }
        }

        if let folder = tab.folder, !multi {
            add(tr("Open in Other Pane", "다른 영역에서 열기", "在其他窗格中打开", "他のペインで開く")) { [weak self] in
                guard let self else { return }
                self.windowController?.openInOtherPane(folder, selecting: [], from: self)
            }
        }

        // Move tab(s) to pane 1–4 (also works on blank tabs)
        let movePaneMenu = NSMenu()
        for paneNum in 1...MainWindowController.maxPanes {
            let reason = windowController?.moveTabsDisabledReason(targetIDs, from: self, toPaneNumber: paneNum)
            let pItem = ClosureMenuItem(title: uiText("Pane {0}", "\(paneNum)")) { [weak self] in
                guard let self else { return }
                self.windowController?.moveTabs(targetIDs, from: self, toPaneNumber: paneNum)
            }
            pItem.isEnabled = reason == nil
            if let reason { pItem.toolTip = reason }
            movePaneMenu.addItem(pItem)
        }
        let movePaneTitle = multi
            ? tr("Move \(targetIDs.count) tabs to pane", "탭 \(targetIDs.count)개를 영역으로 이동", "将 \(targetIDs.count) 个标签页移至窗格", "\(targetIDs.count) 個のタブをペインへ移動")
            : tr("Move tab to pane", "탭을 영역으로 이동", "将标签页移至窗格", "タブをペインへ移動")
        let movePaneItem = NSMenuItem(title: movePaneTitle, action: nil, keyEquivalent: "")
        movePaneItem.submenu = movePaneMenu
        menu.addItem(movePaneItem)

        // Split Tab & Move to new window work on BOTH folder tabs and blank tabs!
        let canSplit = (windowController?.visiblePaneCount ?? 1) < MainWindowController.maxPanes
        let splitMenu = NSMenu()
        for (title, edge) in [
            (uiText("Split left"), SplitEdge.left),
            (uiText("Split right"), SplitEdge.right),
            (uiText("Split top"), SplitEdge.top),
            (uiText("Split bottom"), SplitEdge.bottom)
        ] {
            let sItem = ClosureMenuItem(title: title) { [weak self] in
                guard let self else { return }
                self.windowController?.moveTabs(targetIDs, from: self, toNewPaneAt: edge)
            }
            sItem.isEnabled = canSplit
            splitMenu.addItem(sItem)
        }
        let splitItem = NSMenuItem(title: tr("Split Tab", "탭 분할", "拆分标签页", "タブを分割"), action: nil, keyEquivalent: "")
        splitItem.submenu = splitMenu
        splitItem.isEnabled = canSplit
        menu.addItem(splitItem)

        add(uiText("Move to new window")) { [weak self] in
            guard let self else { return }
            let detached = self.detachTabs(targetIDs)
            if !detached.isEmpty {
                (NSApp.delegate as? AppDelegate)?.openWindow(with: detached)
            }
        }

        if let folder = tab.folder {
            menu.addItem(.separator())
            add(uiText("Copy path")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(LocationURL.abbreviated(folder), forType: .string)
            }
            if LocationURL.isLocal(folder) {
                add(tr("Show in Finder", "Finder에서 보기", "在访达中显示", "Finder で表示")) {
                    FinderBridge.open(folder)
                }
            } else if let (archive, _) = ArchiveReader.parse(folder) {
                add(tr("Show in Finder", "Finder에서 보기", "在访达中显示", "Finder で表示")) {
                    FinderBridge.reveal([archive])
                }
            }
        }

        menu.addItem(.separator())
        let closeTitle = multi ? uiText("Close {0} tabs", "\(targetIDs.count)") : uiText("Close tab")
        add(closeTitle) { [weak self] in
            if multi { self?.closeTabs(ids: targetIDs) }
            else { self?.closeTab(id: id) }
        }
        if tabs.count > targetIDs.count {
            add(uiText("Close other tabs")) { [weak self] in
                guard let self else { return }
                let toClose = self.tabs.filter { !targetIDs.contains($0.id) && !$0.isPinned }.map(\.id)
                let finalIDs = toClose.isEmpty ? self.tabs.map(\.id).filter { !targetIDs.contains($0) } : toClose
                self.closeTabs(ids: finalIDs)
            }
        }
        return menu
    }

    func tabBar(_ bar: TabBarView, validateFiles urls: [URL], onto id: UUID, operation: NSDragOperation) -> NSDragOperation {
        guard let folder = tabs.first(where: { $0.id == id })?.folder,
              !LocationURL.isVirtual(folder) else { return [] }
        if LocationURL.isSFTP(folder) {
            return urls.isEmpty ? [] : .copy
        }
        guard let mode = FileDrop.mode(for: urls, into: folder, operation: operation) else { return [] }
        return mode == .copy ? .copy : .move
    }

    func tabBar(_ bar: TabBarView, acceptFiles urls: [URL], onto id: UUID, operation: NSDragOperation) -> Bool {
        guard let folder = tabs.first(where: { $0.id == id })?.folder,
              !LocationURL.isVirtual(folder) else { return false }
        return FileDrop.perform(urls, into: folder, operation: operation)
    }

    func tabBar(_ bar: TabBarView, validateNewTabDrop urls: [URL], at index: Int, joinGroup groupID: UUID?) -> Bool {
        let supported = urls.filter { LocationURL.isSFTP($0) || $0.isFileURL || LocationURL.isVirtual($0) }
        guard !supported.isEmpty, tabs.count < Self.tabLimit else { return false }
        if let groupID, !canAddToGroup(groupID, adding: supported.count) {
            return false
        }
        return true
    }

    func tabBar(_ bar: TabBarView, acceptNewTabDrop urls: [URL], at index: Int, joinGroup groupID: UUID?) -> Bool {
        let supported = urls.filter { LocationURL.isSFTP($0) || $0.isFileURL || LocationURL.isVirtual($0) }
        guard !supported.isEmpty else { return false }
        if let groupID, !canAddToGroup(groupID, adding: supported.count) {
            showGroupFullNotice()
            return false
        }
        var insertAt = index
        var createdAny = false
        for (offset, url) in supported.enumerated() {
            let resolved = LocationResolver.resolveNow(url)
            if addTab(folder: resolved.folder, selecting: resolved.selection,
                      activate: offset == 0, at: insertAt, groupID: groupID, expandGroup: false) != nil {
                insertAt += 1
                createdAny = true
            }
        }
        return createdAny
    }

    func tabBar(_ bar: TabBarView, didTearOff id: UUID, at screenPoint: NSPoint) {
        let ids: [UUID] = (selectedTabIDs.count > 1 && selectedTabIDs.contains(id))
            ? tabs.map(\.id).filter { selectedTabIDs.contains($0) }
            : [id]
        tabBar(bar, didTearOff: ids, at: screenPoint)
    }

    func tabBar(_ bar: TabBarView, didTearOff ids: [UUID], at screenPoint: NSPoint) {
        let detached = detachTabs(ids)
        guard !detached.isEmpty else { return }
        (NSApp.delegate as? AppDelegate)?.openWindow(with: detached, at: screenPoint)
    }

    func tabBarDidRequestFocusList(_ bar: TabBarView) {
        focusList()
    }

    func tabBarDidRequestReopenClosedTab(_ bar: TabBarView) {
        windowController?.undoClosedTab(in: self)
    }

    func tabBarDidRequestUndoCloseTab(_ bar: TabBarView) {
        windowController?.undoClosedTab(in: self)
    }

    func tabBarDidRequestRedoCloseTab(_ bar: TabBarView) {
        windowController?.redoClosedTab(in: self)
    }

    func tabBarDidRequestClosePane(_ bar: TabBarView) {
        windowController?.close(self)
    }
}

// MARK: - AddressBarViewDelegate

extension PaneController: AddressBarViewDelegate {
    func addressBar(_ bar: AddressBarView, open url: URL, disposition: OpenDisposition) {
        activate()
        open(url, disposition: disposition)
    }

    func addressBarPriorityRoots(_ bar: AddressBarView) -> [String] {
        windowController?.searchPriorityRoots(from: self) ?? []
    }

    func addressBarDidEndEditing(_ bar: AddressBarView) {
        guard isActive else { return }
        focusList()
    }

    func addressBar(_ bar: AddressBarView, acceptFiles urls: [URL], into folder: URL, operation: NSDragOperation) -> Bool {
        FileDrop.perform(urls, into: folder, operation: operation)
    }

    func addressBar(_ bar: AddressBarView, didEmitStatusMessage message: String) {
        showTransientStatus(message)
    }
}

/// The address row: an opaque themed surface strip so list content never shows through.
final class PaneHeaderView: NSView {
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.surface.setFill()
        bounds.intersection(dirtyRect).fill()
    }
}

/// Root view of a pane: activates the pane on any click inside it before the click is handled.
final class PaneRootView: NSView {
    var onMouseDown: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil, let event = NSApp.currentEvent,
           [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
            onMouseDown?()
        }
        return hit
    }
}

/// Small solid color swatch dot for menus.
@MainActor
enum ThemeSwatchDot {
    static func image(color: NSColor, size: CGFloat = 10) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }
}

/// NSImage is not Sendable; icons are created off-main and handed over once.
struct SendableImage: @unchecked Sendable {
    let image: NSImage
    init(_ image: NSImage) { self.image = image }
}

/// Menu item that runs a closure (for small context menus).
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}
