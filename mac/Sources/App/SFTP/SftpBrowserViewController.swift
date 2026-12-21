import AppKit
import UniformTypeIdentifiers

// Drop-in pane content view controller for remote `sftp://` tabs matching Windows `SftpBrowser.cs`,
// `ExplorerPane.Servers.cs`, `ExplorerPane.ServerFiles.cs`, and `MainForm.ServerFiles.cs` 1:1.

// MARK: - Host Protocol

@MainActor
protocol SftpBrowserHost: AnyObject {
    func sftpBrowserDidActivate(_ browser: SftpBrowserViewController)
    func sftpBrowserSelectionDidChange(_ browser: SftpBrowserViewController)
    func sftpBrowserContentDidChange(_ browser: SftpBrowserViewController)
    func sftpBrowser(_ browser: SftpBrowserViewController, openNewTabAt location: SftpPath, activate: Bool)
    func sftpBrowser(_ browser: SftpBrowserViewController, requestTransferToOtherPane paths: [String]) -> Bool
    func sftpBrowser(_ browser: SftpBrowserViewController, requestDownload paths: [String]) -> Bool
    func sftpBrowser(_ browser: SftpBrowserViewController, requestUpload localURLs: [URL], to directory: String) -> Bool
    func sftpBrowser(_ browser: SftpBrowserViewController, requestRemoteTransfer request: SftpTransferRequest) -> Bool
    func sftpBrowser(_ browser: SftpBrowserViewController, requestOpenFile entry: SftpEntry, asText: Bool) -> Bool
    func sftpBrowser(_ browser: SftpBrowserViewController, requestShowServersFor alias: String)
    func sftpBrowser(_ browser: SftpBrowserViewController, statusMessage message: String)
    var otherPaneFolder: URL? { get }
}

extension SftpBrowserHost {
    func sftpBrowser(_ browser: SftpBrowserViewController, openNewTabAt location: SftpPath, activate: Bool) {}
    func sftpBrowser(_ browser: SftpBrowserViewController, requestTransferToOtherPane paths: [String]) -> Bool { false }
    func sftpBrowser(_ browser: SftpBrowserViewController, requestDownload paths: [String]) -> Bool { false }
    func sftpBrowser(_ browser: SftpBrowserViewController, requestUpload localURLs: [URL], to directory: String) -> Bool { false }
    func sftpBrowser(_ browser: SftpBrowserViewController, requestRemoteTransfer request: SftpTransferRequest) -> Bool { false }
    func sftpBrowser(_ browser: SftpBrowserViewController, requestOpenFile entry: SftpEntry, asText: Bool) -> Bool { false }
    func sftpBrowser(_ browser: SftpBrowserViewController, requestShowServersFor alias: String) {}
    func sftpBrowser(_ browser: SftpBrowserViewController, statusMessage message: String) {}
    var otherPaneFolder: URL? { nil }
}

// MARK: - Main Browser Controller

@MainActor
final class SftpBrowserViewController: NSViewController,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSMenuDelegate,
    NSFilePromiseProviderDelegate,
    NSMenuItemValidation
{
    enum ViewState: Equatable {
        case disconnected
        case expired
        case busy
        case connected
        case error(String)
    }

    private enum SortColumn: String {
        case name = "name"
        case size = "size"
        case modified = "modified"
    }

    private static let maxHistory = 100
    private static let maxCachedFileTypes = 96

    // Public/internal integration surface for Wave 3 `PaneController`
    weak var host: (any SftpBrowserHost)?
    weak var workspace: (any SftpWorkspaceProviding)?
    var paneNumber: Int = 1 { didSet { updateAccessibility() } }
    var isActive: Bool = false { didSet { tableView.needsDisplay = true } }
    var showsIdentityStripWhenConnected: Bool = true { didSet { updateViewStateUI() } }

    // Optional closure callbacks for hosts that prefer closures over `SftpBrowserHost`
    var onActivated: (() -> Void)?
    var onSelectionChanged: (() -> Void)?
    var onListingChanged: (() -> Void)?
    var onOpenNewTab: ((SftpPath, Bool) -> Void)?
    var onStatusMessage: ((String) -> Void)?

    private(set) var location: SftpPath
    private(set) var viewState: ViewState = .disconnected
    private(set) var hasTrash: Bool = false

    var displayPath: String { "\(location.alias) · \(location.path)" }
    var url: URL? { LocationURL.sftpURL(location) }
    var canTransfer: Bool {
        viewState == .connected && (workspace?.connectionState(for: location.alias).isConnected ?? false)
    }
    var showFileCommands: Bool {
        switch viewState {
        case .busy, .connected: return true
        default: return false
        }
    }
    var visibleItemCount: Int { viewState == .connected ? visibleEntries.count : 0 }
    var totalItemCount: Int { viewState == .connected ? allEntries.count : 0 }
    var inTrash: Bool { SftpPath.inTrash(location.path) }
    var atTrashRoot: Bool { SftpPath.isTrashRoot(location.path) }
    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex >= 0 && historyIndex < history.count - 1 }
    var canGoUp: Bool { SftpPath.parent(location.path) != location.path }

    var backHistory: [SftpPath] {
        guard historyIndex > 0 else { return [] }
        return history[0..<historyIndex].reversed().map { SftpPath(alias: location.alias, path: $0) }
    }
    var forwardHistory: [SftpPath] {
        guard historyIndex >= 0 && historyIndex + 1 < history.count else { return [] }
        return history[(historyIndex + 1)...].map { SftpPath(alias: location.alias, path: $0) }
    }

    var filterText: String = "" {
        didSet {
            let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != normalizedFilter {
                normalizedFilter = trimmed
                if viewState == .connected {
                    rebuildVisibleEntries(selectName: nil, preserveSelection: true, resort: false)
                }
            }
        }
    }

    var hasSelection: Bool { !tableView.selectedRowIndexes.isEmpty }
    var selectionCount: Int { tableView.selectedRowIndexes.count }
    var selectedEntries: [SftpEntry] {
        tableView.selectedRowIndexes.compactMap { idx in
            (idx >= 0 && idx < visibleEntries.count) ? visibleEntries[idx] : nil
        }
    }
    var selectedEntry: SftpEntry? {
        let items = selectedEntries
        return items.count == 1 ? items[0] : nil
    }
    var hasTransferableSelection: Bool {
        let items = selectedEntries
        return !items.isEmpty && items.allSatisfy { !$0.isLink }
    }
    var selectedPaths: [String] {
        guard canTransfer, hasTransferableSelection else { return [] }
        return selectedEntries.compactMap { try? SftpPath.join(location.path, $0.name) }
    }
    var selectedURLs: [URL] {
        selectedEntries.compactMap { entry in
            guard let joined = try? SftpPath.join(location.path, entry.name) else { return nil }
            return LocationURL.sftpURL(alias: location.alias, posixPath: joined)
        }
    }
    var selectedBytes: Int64? {
        guard canTransfer, !selectedEntries.isEmpty else { return nil }
        var total: Int64 = 0
        for entry in selectedEntries {
            if entry.isLink || entry.isDirectory || entry.size < 0 { return nil }
            let (sum, overflow) = total.addingReportingOverflow(entry.size)
            if overflow { return nil }
            total = sum
        }
        return total
    }
    var trashBatch: String? {
        guard atTrashRoot, let item = selectedEntry, item.isDirectory, !item.isLink,
              SftpPath.isValidTrashBatch(item.name) else { return nil }
        return item.name
    }
    var canPurgeSelection: Bool {
        guard !selectedEntries.isEmpty else { return false }
        if !inTrash { return true }
        return atTrashRoot && selectedEntries.allSatisfy { $0.isDirectory && !$0.isLink && SftpPath.isValidTrashBatch($0.name) }
    }

    // Internal data & state
    private var allEntries: [SftpEntry] = []
    private var visibleEntries: [SftpEntry] = []
    private var hasDotfiles = false
    private var normalizedFilter = ""
    private var sortColumn: SortColumn = .name
    private var sortDescending = false
    private var history: [String] = []
    private var historyIndex = -1
    private var loadGeneration = 0
    private var loadTask: Task<Void, Never>?
    private var pendingOperationTask: Task<Void, Never>?
    private(set) var isPendingOperation = false
    private var updatingSelection = false

    // Type-ahead state
    private var typeAheadBuffer = ""
    private var typeAheadTimestamp: TimeInterval = 0

    // Async UTType icon cache (never touches disk)
    private var extensionIcons: [String: NSImage] = [:]
    private var queuedExtensions: [String] = []
    private var loadingExtensions = false
    private var folderIcon: NSImage = NSWorkspace.shared.icon(for: .folder)
    private var genericFileIcon: NSImage = NSWorkspace.shared.icon(for: .data)
    private var linkFolderIcon: NSImage = NSWorkspace.shared.icon(for: .folder)
    private var linkFileIcon: NSImage = NSWorkspace.shared.icon(for: .data)

    // File promise queue for Finder drag-out
    private nonisolated let filePromiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "FolderSplitter.SftpFilePromiseQueue"
        q.maxConcurrentOperationCount = 2
        return q
    }()

    // Subviews
    private let identityStrip = SftpIdentityStripView()
    private let contentHost = SftpThemedView()
    private let scrollView = NSScrollView()
    private let tableView = SftpRemoteTableView()
    private let stateScrollView = NSScrollView()
    private let stateContainer = SftpThemedView()
    private let stateCard = NSStackView()
    private let stateSpinner = NSProgressIndicator()
    private let stateTitleLabel = SftpSheetTheme.makeLabel("", font: Typography.title(15), wrapping: true)
    private let statePathLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.medium), wrapping: true)
    private let stateDetailLabel = SftpSheetTheme.makeLabel("", font: Typography.list(.medium), wrapping: true)
    private let stateButtonsStack = NSStackView()
    private var primaryStateButton: NSButton!
    private var secondaryStateButton: NSButton!
    private let dropOverlay = SftpDropOverlayView()
    private let contextMenu = NSMenu()
    private var identityHeightConstraint: NSLayoutConstraint?

    private var stateObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?

    // MARK: - Init & Lifecycle

    init(location: SftpPath, workspace: (any SftpWorkspaceProviding)? = nil, host: (any SftpBrowserHost)? = nil) {
        self.location = location
        self.workspace = workspace ?? AppServices.shared?.sftp
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        loadTask?.cancel()
        pendingOperationTask?.cancel()
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    override func loadView() {
        let root = SftpBrowserRootView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        root.onActivate = { [weak self] in self?.notifyActivated() }
        view = root

        // Identity strip
        identityStrip.translatesAutoresizingMaskIntoConstraints = false
        let stripHeight = identityStrip.heightAnchor.constraint(equalToConstant: 30)
        identityHeightConstraint = stripHeight

        // Content host
        contentHost.translatesAutoresizingMaskIntoConstraints = false

        // Virtualized 3-column NSTableView
        tableView.owner = self
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnSelection = false
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked(_:))
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        tableView.setDraggingSourceOperationMask([.copy], forLocal: false)
        tableView.registerForDraggedTypes([.fileURL, .folderSplitterRemoteItems, .folderSplitterArchiveItems])

        let colName = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(SortColumn.name.rawValue))
        colName.title = uiText("Name")
        colName.width = 300
        colName.minWidth = 120
        colName.resizingMask = [.autoresizingMask, .userResizingMask]
        colName.sortDescriptorPrototype = NSSortDescriptor(key: SortColumn.name.rawValue, ascending: true)

        let colSize = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(SortColumn.size.rawValue))
        colSize.title = uiText("Size")
        colSize.width = 96
        colSize.minWidth = 64
        colSize.resizingMask = [.userResizingMask]
        colSize.headerCell.alignment = .right
        colSize.sortDescriptorPrototype = NSSortDescriptor(key: SortColumn.size.rawValue, ascending: false)

        let colMod = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(SortColumn.modified.rawValue))
        colMod.title = uiText("Date modified")
        colMod.width = 160
        colMod.minWidth = 96
        colMod.resizingMask = [.userResizingMask]
        colMod.sortDescriptorPrototype = NSSortDescriptor(key: SortColumn.modified.rawValue, ascending: false)

        tableView.addTableColumn(colName)
        tableView.addTableColumn(colSize)
        tableView.addTableColumn(colMod)
        tableView.sortDescriptors = [NSSortDescriptor(key: SortColumn.name.rawValue, ascending: true)]

        contextMenu.delegate = self
        contextMenu.autoenablesItems = false
        tableView.menu = contextMenu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        // Centered state card (Disconnected / Expired / Busy / Error)
        stateSpinner.style = .spinning
        stateSpinner.controlSize = .regular
        stateSpinner.isDisplayedWhenStopped = false

        stateTitleLabel.alignment = .center
        statePathLabel.alignment = .center
        stateDetailLabel.alignment = .center

        primaryStateButton = SftpSheetTheme.makeButton(uiText("Connect"), target: self, action: #selector(primaryStateActionClicked(_:)), tone: .primary)
        secondaryStateButton = SftpSheetTheme.makeButton(uiText("Go up"), target: self, action: #selector(secondaryStateActionClicked(_:)))

        stateButtonsStack.orientation = .horizontal
        stateButtonsStack.alignment = .centerY
        stateButtonsStack.spacing = Metrics.s
        stateButtonsStack.addArrangedSubview(primaryStateButton)
        stateButtonsStack.addArrangedSubview(secondaryStateButton)

        stateCard.orientation = .vertical
        stateCard.alignment = .centerX
        stateCard.spacing = 6
        stateCard.addArrangedSubview(stateSpinner)
        stateCard.addArrangedSubview(stateTitleLabel)
        stateCard.addArrangedSubview(statePathLabel)
        stateCard.addArrangedSubview(stateDetailLabel)
        stateCard.addArrangedSubview(stateButtonsStack)
        stateCard.setCustomSpacing(12, after: stateDetailLabel)
        stateCard.translatesAutoresizingMaskIntoConstraints = false

        stateContainer.translatesAutoresizingMaskIntoConstraints = false
        stateContainer.addSubview(stateCard)

        stateScrollView.documentView = stateContainer
        stateScrollView.hasVerticalScroller = true
        stateScrollView.autohidesScrollers = true
        stateScrollView.drawsBackground = false
        stateScrollView.borderType = .noBorder
        stateScrollView.translatesAutoresizingMaskIntoConstraints = false

        // Drop overlay (hidden unless actively dragging over pane)
        dropOverlay.isHidden = true
        dropOverlay.translatesAutoresizingMaskIntoConstraints = false

        contentHost.addSubview(scrollView)
        contentHost.addSubview(stateScrollView)
        contentHost.addSubview(dropOverlay)

        root.addSubview(identityStrip)
        root.addSubview(contentHost)

        NSLayoutConstraint.activate([
            identityStrip.topAnchor.constraint(equalTo: root.topAnchor),
            identityStrip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            identityStrip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stripHeight,

            contentHost.topAnchor.constraint(equalTo: identityStrip.bottomAnchor),
            contentHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentHost.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            scrollView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),

            stateScrollView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            stateScrollView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            stateScrollView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            stateScrollView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),

            stateContainer.widthAnchor.constraint(equalTo: stateScrollView.contentView.widthAnchor),
            stateContainer.heightAnchor.constraint(greaterThanOrEqualTo: stateScrollView.contentView.heightAnchor),

            stateCard.centerXAnchor.constraint(equalTo: stateContainer.centerXAnchor),
            stateCard.centerYAnchor.constraint(equalTo: stateContainer.centerYAnchor, constant: -8),
            stateCard.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            stateCard.leadingAnchor.constraint(greaterThanOrEqualTo: stateContainer.leadingAnchor, constant: 20),
            stateCard.trailingAnchor.constraint(lessThanOrEqualTo: stateContainer.trailingAnchor, constant: -20),

            dropOverlay.topAnchor.constraint(equalTo: contentHost.topAnchor, constant: 4),
            dropOverlay.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor, constant: 4),
            dropOverlay.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor, constant: -4),
            dropOverlay.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor, constant: -4)
        ])

        rebuildBaseIcons()
        updateAccessibility()
        refreshAppearance()
        syncInitialConnectionState()

        stateObserver = NotificationCenter.default.addObserver(
            forName: .sftpStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleWorkspaceStateChanged() }
        }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleSettingsChanged() }
        }
    }

    // MARK: - Navigation & Loading

    func show(_ newLocation: SftpPath, selectName: String? = nil, remember: Bool = true) {
        loadViewIfNeeded()
        location = newLocation
        if workspace?.connectionState(for: location.alias).isConnected == true {
            load(path: location.path, selectName: selectName, remember: remember)
        } else {
            recordHistory(location.path, remember: remember)
            syncInitialConnectionState()
            notifyListingChanged()
        }
    }

    func load(path: String, selectName: String? = nil, remember: Bool = true) {
        loadViewIfNeeded()
        let normalized = (try? SftpPath.normalize(path)) ?? "/"
        let nextLocation = SftpPath(alias: location.alias, path: normalized)
        let pathChanged = nextLocation != location

        loadGeneration += 1
        let gen = loadGeneration
        loadTask?.cancel()
        loadTask = nil

        location = nextLocation
        recordHistory(normalized, remember: remember)

        if pathChanged {
            filterText = ""
            normalizedFilter = ""
        } else if let selectName, !normalizedFilter.isEmpty,
                  !Self.matchesFilter(name: selectName, query: normalizedFilter) {
            filterText = ""
            normalizedFilter = ""
        }

        allEntries.removeAll()
        visibleEntries.removeAll()
        tableView.reloadData()

        guard let workspace else {
            viewState = .disconnected
            updateViewStateUI()
            notifyListingChanged()
            return
        }

        let connState = workspace.connectionState(for: location.alias)
        guard connState.isConnected else {
            viewState = (connState == .expired) ? .expired : .disconnected
            updateViewStateUI()
            notifyListingChanged()
            return
        }

        let keepFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: tableView) == true
        viewState = .busy
        updateViewStateUI()
        notifyListingChanged()

        let alias = location.alias
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let listed = try await workspace.listDirectory(alias: alias, path: normalized)
                guard gen == self.loadGeneration, !Task.isCancelled else { return }

                self.hasTrash = false
                self.hasDotfiles = false
                var filtered: [SftpEntry] = []
                filtered.reserveCapacity(listed.count)
                for item in listed {
                    if item.isDirectory && !item.isLink && item.name == SftpPath.trashFolderName {
                        self.hasTrash = true
                    } else {
                        if item.name.hasPrefix(".") { self.hasDotfiles = true }
                        filtered.append(item)
                    }
                }
                self.allEntries = filtered
                self.viewState = .connected
                self.updateViewStateUI()
                self.rebuildVisibleEntries(selectName: selectName, preserveSelection: false, resort: true)
                workspace.checkFolder(alias: alias, path: normalized, changed: false)
                self.notifyListingChanged()
                if keepFocus { self.focusFiles() }
            } catch is CancellationError {
                guard gen == self.loadGeneration else { return }
                if workspace.connectionState(for: alias) == .expired {
                    self.viewState = .expired
                    self.updateViewStateUI()
                    self.notifyListingChanged()
                }
            } catch {
                guard gen == self.loadGeneration else { return }
                let stateNow = workspace.connectionState(for: alias)
                if stateNow == .expired || (!stateNow.isConnected && SftpUIErrorClassifier.isDisconnected(error)) {
                    self.viewState = .expired
                } else if !stateNow.isConnected {
                    self.viewState = .disconnected
                } else {
                    self.viewState = .error(SftpUIErrorClassifier.browserErrorMessage(for: error))
                }
                self.updateViewStateUI()
                self.notifyListingChanged()
            }
        }
    }

    func disconnect(expired: Bool = false) {
        loadGeneration += 1
        loadTask?.cancel()
        loadTask = nil
        allEntries.removeAll()
        visibleEntries.removeAll()
        tableView.reloadData()
        viewState = expired ? .expired : .disconnected
        updateViewStateUI()
        notifyListingChanged()
    }

    func goBack() {
        guard canGoBack, canTransfer else { return }
        historyIndex -= 1
        load(path: history[historyIndex], selectName: nil, remember: false)
    }

    func goForward() {
        guard canGoForward, canTransfer else { return }
        historyIndex += 1
        load(path: history[historyIndex], selectName: nil, remember: false)
    }

    func goUp() {
        guard canGoUp, workspace?.connectionState(for: location.alias).isConnected == true else { return }
        let parent = SftpPath.parent(location.path)
        let leaf = SftpPath.leaf(location.path)
        load(path: parent, selectName: leaf.isEmpty ? nil : leaf, remember: true)
    }

    func reload() {
        if workspace?.connectionState(for: location.alias).isConnected == true {
            let currentName = selectedEntry?.name
            load(path: location.path, selectName: currentName, remember: false)
        } else {
            requestConnect()
        }
    }

    func focusFiles() {
        guard let window = view.window else { return }
        if viewState == .connected {
            window.makeFirstResponder(tableView)
            if tableView.numberOfRows > 0 && tableView.selectedRowIndexes.isEmpty {
                tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
        } else if !primaryStateButton.isHidden && primaryStateButton.isEnabled {
            window.makeFirstResponder(primaryStateButton)
        } else {
            window.makeFirstResponder(view)
        }
    }

    func openSelection(inNewTab: Bool) {
        if inNewTab {
            for entry in selectedEntries where entry.isDirectory && !entry.isLink {
                if let joined = try? SftpPath.join(location.path, entry.name) {
                    openInNewTab(SftpPath(alias: location.alias, path: joined), activate: false)
                }
            }
            return
        }
        if let entry = selectedEntry {
            activateEntry(entry, inNewTab: false)
        } else if hasTransferableSelection && canTransfer {
            triggerTransferToOtherPaneOrDownload()
        }
    }

    func select(urls: [URL]) {
        guard viewState == .connected else { return }
        let wantedNames = Set(urls.compactMap { url -> String? in
            guard let remote = LocationURL.sftpPath(from: url),
                  remote.alias.caseInsensitiveCompare(location.alias) == .orderedSame,
                  SftpPath.parent(remote.path) == location.path else { return nil }
            return SftpPath.leaf(remote.path)
        })
        guard !wantedNames.isEmpty else { return }
        var indexes = IndexSet()
        for (idx, entry) in visibleEntries.enumerated() where wantedNames.contains(entry.name) {
            indexes.insert(idx)
        }
        guard !indexes.isEmpty else { return }
        tableView.selectRowIndexes(indexes, byExtendingSelection: false)
        if let first = indexes.first { tableView.scrollRowToVisible(first) }
        notifySelectionChanged()
    }

    // MARK: - Appearance & State Rendering

    func refreshAppearance() {
        guard isViewLoaded else { return }
        let settings = SettingsStore.shared.settings

        if let colName = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(SortColumn.name.rawValue)) {
            colName.title = uiText("Name")
        }
        if let colSize = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(SortColumn.size.rawValue)) {
            colSize.title = uiText("Size")
        }
        if let colMod = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(SortColumn.modified.rawValue)) {
            colMod.title = uiText("Date modified")
        }

        tableView.rowHeight = Metrics.rowHeight(settings.textSize, settings.rowDensity)
        tableView.backgroundColor = Palette.listBackground
        tableView.gridColor = Palette.border
        tableView.gridStyleMask = settings.showVerticalSeparators ? [.solidVerticalGridLineMask] : []
        scrollView.backgroundColor = Palette.listBackground
        contentHost.fillColor = Palette.listBackground
        stateContainer.fillColor = Palette.listBackground
        dropOverlay.applyTheme()

        rebuildBaseIcons()
        updateViewStateUI()
        tableView.reloadData()
    }

    private func syncInitialConnectionState() {
        guard let workspace else {
            viewState = .disconnected
            updateViewStateUI()
            return
        }
        switch workspace.connectionState(for: location.alias) {
        case .connected:
            load(path: location.path, selectName: nil, remember: false)
        case .expired:
            viewState = .expired
            updateViewStateUI()
        case .connecting:
            viewState = .busy
            updateViewStateUI()
        case .error(let msg):
            viewState = .error(msg)
            updateViewStateUI()
        case .disconnected:
            viewState = .disconnected
            updateViewStateUI()
        }
    }

    private func handleWorkspaceStateChanged() {
        guard let workspace else { return }
        let state = workspace.connectionState(for: location.alias)
        switch state {
        case .connected:
            if viewState != .connected && viewState != .busy {
                load(path: location.path, selectName: nil, remember: false)
            }
        case .expired:
            if viewState != .expired { disconnect(expired: true) }
        case .disconnected:
            if viewState != .disconnected { disconnect(expired: false) }
        case .connecting:
            if viewState != .busy {
                viewState = .busy
                updateViewStateUI()
            }
        case .error(let msg):
            viewState = .error(msg)
            updateViewStateUI()
        }
    }

    private func handleSettingsChanged() {
        if let workspace {
            workspace.showDotfiles = SettingsStore.shared.settings.showServerDotfiles
        }
        refreshAppearance()
        if viewState == .connected && hasDotfiles {
            rebuildVisibleEntries(selectName: nil, preserveSelection: true, resort: false)
        }
    }

    private func updateViewStateUI() {
        guard isViewLoaded else { return }
        let showStrip = showsIdentityStripWhenConnected || viewState != .connected
        identityStrip.isHidden = !showStrip
        identityHeightConstraint?.constant = showStrip ? 30 : 0
        identityStrip.configure(alias: location.alias, displayPath: displayPath, state: viewState)

        let isConnectedView = (viewState == .connected)
        scrollView.isHidden = !isConnectedView
        stateScrollView.isHidden = isConnectedView

        if isConnectedView {
            stateSpinner.stopAnimation(nil)
            updateEmptyOverlay()
        } else {
            tableView.emptyOverlayText = ""
            configureStateCard()
        }
    }

    private func updateEmptyOverlay() {
        let showDots = workspace?.showDotfiles ?? SettingsStore.shared.settings.showServerDotfiles
        if allEntries.isEmpty {
            tableView.emptyOverlayText = uiText("This folder is empty.")
        } else if visibleEntries.isEmpty && normalizedFilter.isEmpty && !showDots && !inTrash {
            tableView.emptyOverlayText = SftpUIFormat.macShortcutHint(
                uiText("Only hidden items. Press Ctrl+Shift+. to show them.")
            )
        } else if visibleEntries.isEmpty && !normalizedFilter.isEmpty {
            tableView.emptyOverlayText = uiText("No items match \"{0}\".", normalizedFilter)
        } else {
            tableView.emptyOverlayText = ""
        }
        tableView.needsDisplay = true
    }

    private func configureStateCard() {
        statePathLabel.textColor = Palette.muted
        stateDetailLabel.textColor = Palette.muted
        SftpSheetTheme.styleButton(primaryStateButton, tone: .primary)

        switch viewState {
        case .disconnected:
            stateSpinner.stopAnimation(nil)
            stateTitleLabel.textColor = Palette.text
            stateTitleLabel.stringValue = uiText("Not connected to {0}", location.alias)
            statePathLabel.stringValue = location.path
            statePathLabel.isHidden = false
            stateDetailLabel.stringValue = uiText("Connect to browse this server folder.")
            stateDetailLabel.isHidden = false
            primaryStateButton.title = uiText("Connect")
            primaryStateButton.setAccessibilityLabel(uiText("Connect"))
            primaryStateButton.isHidden = false
            primaryStateButton.isEnabled = true
            secondaryStateButton.isHidden = true
            stateButtonsStack.isHidden = false

        case .expired:
            stateSpinner.stopAnimation(nil)
            stateTitleLabel.textColor = Palette.errorText
            stateTitleLabel.stringValue = uiText("Connection to {0} expired", location.alias)
            statePathLabel.stringValue = location.path
            statePathLabel.isHidden = false
            stateDetailLabel.stringValue = uiText("Check your network and reconnect to return to this folder.")
            stateDetailLabel.isHidden = false
            primaryStateButton.title = uiText("Reconnect")
            primaryStateButton.setAccessibilityLabel(uiText("Reconnect"))
            primaryStateButton.isHidden = false
            primaryStateButton.isEnabled = true
            secondaryStateButton.isHidden = true
            stateButtonsStack.isHidden = false

        case .busy:
            stateSpinner.startAnimation(nil)
            stateTitleLabel.textColor = Palette.text
            stateTitleLabel.stringValue = uiText("Loading {0}...", location.path)
            statePathLabel.stringValue = ""
            statePathLabel.isHidden = true
            stateDetailLabel.stringValue = ""
            stateDetailLabel.isHidden = true
            primaryStateButton.isHidden = true
            secondaryStateButton.isHidden = true
            stateButtonsStack.isHidden = true

        case .error(let message):
            stateSpinner.stopAnimation(nil)
            stateTitleLabel.textColor = Palette.errorText
            stateTitleLabel.stringValue = uiText("Could not open server folder")
            statePathLabel.stringValue = displayPath
            statePathLabel.isHidden = false
            stateDetailLabel.stringValue = message
            stateDetailLabel.isHidden = false
            primaryStateButton.title = uiText("Retry")
            primaryStateButton.setAccessibilityLabel(uiText("Retry"))
            primaryStateButton.isHidden = false
            primaryStateButton.isEnabled = true
            secondaryStateButton.title = uiText("Go up")
            secondaryStateButton.setAccessibilityLabel(uiText("Go up"))
            secondaryStateButton.isHidden = !canGoUp
            secondaryStateButton.isEnabled = canGoUp
            stateButtonsStack.isHidden = false

        case .connected:
            stateSpinner.stopAnimation(nil)
        }
    }

    private func updateAccessibility() {
        guard isViewLoaded else { return }
        view.setAccessibilityIdentifier(AccessibilityID.sftpBrowser(paneNumber))
        view.setAccessibilityLabel(uiText("Remote server browser: {0}", location.alias))
        identityStrip.setAccessibilityLabel(uiText("Server status"))
        tableView.setAccessibilityLabel(uiText("Remote files"))
    }

    // MARK: - Sorting & Filtering

    private func rebuildVisibleEntries(selectName: String?, preserveSelection: Bool, resort: Bool) {
        let preservedNames: Set<String> = preserveSelection ? Set(selectedEntries.map(\.name)) : []
        if resort {
            allEntries.sort { compareEntries($0, $1) }
        }
        let showDots = workspace?.showDotfiles ?? SettingsStore.shared.settings.showServerDotfiles
        let hideDots = hasDotfiles && !showDots && !inTrash

        if !normalizedFilter.isEmpty {
            let query = normalizedFilter
            visibleEntries = allEntries.filter { entry in
                (!hideDots || !entry.name.hasPrefix(".")) && Self.matchesFilter(name: entry.name, query: query)
            }
        } else if hideDots {
            visibleEntries = allEntries.filter { !$0.name.hasPrefix(".") }
        } else {
            visibleEntries = allEntries
        }

        updatingSelection = true
        tableView.reloadData()

        var newSelection = IndexSet()
        for (idx, entry) in visibleEntries.enumerated() {
            if entry.name == selectName || preservedNames.contains(entry.name) {
                newSelection.insert(idx)
            }
        }
        if !newSelection.isEmpty {
            tableView.selectRowIndexes(newSelection, byExtendingSelection: false)
            if let first = newSelection.first {
                tableView.scrollRowToVisible(first)
            }
        } else {
            tableView.deselectAll(nil)
        }
        updatingSelection = false

        updateEmptyOverlay()
        notifySelectionChanged()
    }

    private func compareEntries(_ lhs: SftpEntry, _ rhs: SftpEntry) -> Bool {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
        let cmp: ComparisonResult
        switch sortColumn {
        case .size:
            if lhs.isDirectory && rhs.isDirectory {
                cmp = .orderedSame
            } else {
                let l = lhs.isLink ? -1 : max(0, lhs.size)
                let r = rhs.isLink ? -1 : max(0, rhs.size)
                cmp = l < r ? .orderedAscending : (l > r ? .orderedDescending : .orderedSame)
            }
        case .modified:
            cmp = lhs.modifiedUTC.compare(rhs.modifiedUTC)
        case .name:
            cmp = compareNames(lhs.name, rhs.name)
        }
        let resolved = (cmp == .orderedSame) ? compareNames(lhs.name, rhs.name) : cmp
        return sortDescending ? (resolved == .orderedDescending) : (resolved == .orderedAscending)
    }

    private func compareNames(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let natural = lhs.localizedStandardCompare(rhs)
        if natural != .orderedSame { return natural }
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    private static func matchesFilter(name: String, query: String) -> Bool {
        let tokens = query.split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return true }
        let target = PathText.nfc(name)
        return tokens.allSatisfy { token in
            target.range(of: PathText.nfc(String(token)), options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    // MARK: - Async UTType Icon Cache (Zero Disk Probes)

    private func rebuildBaseIcons() {
        let iconSize = Metrics.listIconSize(SettingsStore.shared.settings.textSize)
        folderIcon = NSWorkspace.shared.icon(for: .folder)
        folderIcon.size = NSSize(width: iconSize, height: iconSize)
        genericFileIcon = NSWorkspace.shared.icon(for: .data)
        genericFileIcon.size = NSSize(width: iconSize, height: iconSize)
        linkFolderIcon = SftpIconArt.withSymlinkBadge(base: folderIcon, size: iconSize)
        linkFileIcon = SftpIconArt.withSymlinkBadge(base: genericFileIcon, size: iconSize)
        extensionIcons.removeAll()
        queuedExtensions.removeAll()
    }

    private func icon(for entry: SftpEntry) -> NSImage {
        if entry.isLink { return entry.isDirectory ? linkFolderIcon : linkFileIcon }
        if entry.isDirectory { return folderIcon }
        guard let dot = entry.name.lastIndex(of: "."), dot > entry.name.startIndex else {
            return genericFileIcon
        }
        let ext = String(entry.name[entry.name.index(after: dot)...]).lowercased()
        guard !ext.isEmpty, ext.count <= 24,
              ext.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 == 45 || $0 == 43 }) else {
            return genericFileIcon
        }
        if let cached = extensionIcons[ext] {
            return cached
        }
        if extensionIcons.count < Self.maxCachedFileTypes {
            extensionIcons[ext] = genericFileIcon
            queuedExtensions.append(ext)
            scheduleExtensionIconBatch()
        }
        return genericFileIcon
    }

    private func scheduleExtensionIconBatch() {
        guard !loadingExtensions else { return }
        loadingExtensions = true
        let iconSize = Metrics.listIconSize(SettingsStore.shared.settings.textSize)
        Task { @MainActor [weak self] in
            while let self, !self.queuedExtensions.isEmpty {
                let batch = self.queuedExtensions
                self.queuedExtensions.removeAll()
                let resolved: [(String, UTType)] = await Task.detached(priority: .utility) {
                    batch.compactMap { ext in
                        guard let type = UTType(filenameExtension: ext) else { return nil }
                        return (ext, type)
                    }
                }.value
                for (ext, type) in resolved {
                    let img = NSWorkspace.shared.icon(for: type)
                    img.size = NSSize(width: iconSize, height: iconSize)
                    self.extensionIcons[ext] = img
                }
                if self.viewState == .connected {
                    let visibleRows = self.tableView.rows(in: self.tableView.visibleRect)
                    if visibleRows.length > 0 {
                        let rowIndexes = IndexSet(integersIn: visibleRows.location..<(visibleRows.location + visibleRows.length))
                        self.tableView.reloadData(forRowIndexes: rowIndexes, columnIndexes: IndexSet(integer: 0))
                    }
                }
            }
            self?.loadingExtensions = false
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        viewState == .connected ? visibleEntries.count : 0
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SftpTableRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < visibleEntries.count, let tableColumn else { return nil }
        let entry = visibleEntries[row]
        let settings = SettingsStore.shared.settings
        let colID = tableColumn.identifier.rawValue
        let isSortedCol = settings.highlightSortedColumn && colID == sortColumn.rawValue

        let detailTooltip: String = {
            let modified = SftpUIFormat.modified(entry.modifiedUTC)
            let kindText: String
            if entry.isLink { kindText = uiText("Remote link (not copied)") }
            else if entry.isDirectory { kindText = uiText("Folder") }
            else { kindText = uiText("{0:N0} bytes", String(max(0, entry.size))) }
            return entry.name + "\n" + kindText + (modified.isEmpty ? "" : " · " + modified)
        }()

        switch colID {
        case SortColumn.name.rawValue:
            let cellID = NSUserInterfaceItemIdentifier("SftpNameCell")
            let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView) ?? {
                let view = NSTableCellView()
                view.identifier = cellID
                let iv = NSImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                let tf = NSTextField(labelWithString: "")
                tf.lineBreakMode = .byTruncatingMiddle
                tf.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(iv)
                view.addSubview(tf)
                view.imageView = iv
                view.textField = tf
                NSLayoutConstraint.activate([
                    iv.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
                    iv.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                    iv.widthAnchor.constraint(equalToConstant: 18),
                    iv.heightAnchor.constraint(equalToConstant: 18),
                    tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
                    tf.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
                    tf.centerYAnchor.constraint(equalTo: view.centerYAnchor)
                ])
                return view
            }()
            cell.wantsLayer = true
            cell.layer?.backgroundColor = isSortedCol ? Palette.sortColumn.cgColor : NSColor.clear.cgColor
            cell.imageView?.image = icon(for: entry)
            cell.textField?.font = Typography.list(settings.textSize)
            cell.textField?.stringValue = SftpUIFormat.displayName(in: location.path, entry: entry)
            cell.textField?.textColor = entry.isLink ? Palette.muted : Palette.text
            cell.toolTip = detailTooltip
            return cell

        case SortColumn.size.rawValue:
            let cell = makeTextCell(id: "SftpSizeCell", alignment: .right)
            cell.wantsLayer = true
            cell.layer?.backgroundColor = isSortedCol ? Palette.sortColumn.cgColor : NSColor.clear.cgColor
            cell.textField?.font = Typography.listSecondary(settings.textSize)
            cell.textField?.stringValue = SftpUIFormat.listSize(entry)
            cell.textField?.textColor = entry.isLink ? Palette.muted : Palette.text
            cell.toolTip = detailTooltip
            return cell

        default:
            let cell = makeTextCell(id: "SftpModifiedCell", alignment: .left)
            cell.wantsLayer = true
            cell.layer?.backgroundColor = isSortedCol ? Palette.sortColumn.cgColor : NSColor.clear.cgColor
            cell.textField?.font = Typography.listSecondary(settings.textSize)
            cell.textField?.stringValue = SftpUIFormat.modified(entry.modifiedUTC)
            cell.textField?.textColor = entry.isLink ? Palette.muted : Palette.text
            cell.toolTip = detailTooltip
            return cell
        }
    }

    private func makeTextCell(id: String, alignment: NSTextAlignment) -> NSTableCellView {
        let cellID = NSUserInterfaceItemIdentifier(id)
        if let existing = tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView {
            return existing
        }
        let view = NSTableCellView()
        view.identifier = cellID
        let tf = NSTextField(labelWithString: "")
        tf.alignment = alignment
        tf.lineBreakMode = .byTruncatingTail
        tf.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tf)
        view.textField = tf
        NSLayoutConstraint.activate([
            tf.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            tf.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            tf.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        return view
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        notifyActivated()
        guard let descriptor = tableView.sortDescriptors.first,
              let key = descriptor.key,
              let col = SortColumn(rawValue: key) else { return }
        if col == sortColumn {
            sortDescending = !descriptor.ascending
        } else {
            sortColumn = col
            // Match Windows: Name defaults ascending; Size / Date modified default descending.
            sortDescending = (col != .name)
            tableView.sortDescriptors = [NSSortDescriptor(key: col.rawValue, ascending: !sortDescending)]
        }
        if viewState == .connected {
            rebuildVisibleEntries(selectName: nil, preserveSelection: true, resort: true)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingSelection else { return }
        notifySelectionChanged()
    }

    // MARK: - Drag Export (Internal `.folderSplitterRemoteItems` + Finder `NSFilePromiseProvider`)

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard canTransfer, row >= 0 && row < visibleEntries.count else { return nil }
        let entry = visibleEntries[row]
        guard !entry.isLink, let joined = try? SftpPath.join(location.path, entry.name) else { return nil }

        let fileType: String
        if entry.isDirectory {
            fileType = UTType.folder.identifier
        } else if let dot = entry.name.lastIndex(of: "."), dot > entry.name.startIndex {
            let ext = String(entry.name[entry.name.index(after: dot)...])
            fileType = UTType(filenameExtension: ext)?.identifier ?? UTType.data.identifier
        } else {
            fileType = UTType.data.identifier
        }

        let draggedRows = tableView.selectedRowIndexes.contains(row) ? tableView.selectedRowIndexes : IndexSet(integer: row)
        let isFirstDragged = (row == draggedRows.first)
        var allRemoteStrings: [String]? = isFirstDragged ? draggedRows.compactMap { idx -> String? in
            guard idx >= 0 && idx < visibleEntries.count else { return nil }
            let item = visibleEntries[idx]
            guard !item.isLink, let p = try? SftpPath.join(location.path, item.name) else { return nil }
            return SftpPath(alias: location.alias, path: p).description
        } : nil

        if isFirstDragged, var strings = allRemoteStrings {
            let primaryURLs = draggedRows.compactMap { idx -> URL? in
                guard idx >= 0 && idx < visibleEntries.count else { return nil }
                let item = visibleEntries[idx]
                guard !item.isLink, let p = try? SftpPath.join(location.path, item.name) else { return nil }
                return LocationURL.sftpURL(alias: location.alias, posixPath: p)
            }
            let extraRemotes = FileDragAccumulator.shared.additionalURLs(for: self, draggedURLs: primaryURLs)
                .filter(LocationURL.isSFTP(_:))
                .map(LocationURL.serialize(_:))
            strings.append(contentsOf: extraRemotes)
            allRemoteStrings = strings
        }

        let provider = SftpRemoteFilePromiseProvider(
            fileType: fileType,
            delegate: self,
            allRemotePathsForInternalDrag: allRemoteStrings
        )
        provider.userInfo = SftpRemotePromisePayload(alias: location.alias, remotePath: joined, entry: entry)
        return provider
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        notifyActivated()
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        FileDragAccumulator.shared.endDrag(operation: operation)
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        guard let payload = filePromiseProvider.userInfo as? SftpRemotePromisePayload else {
            return "file"
        }
        return SftpUILocalAppClassifier.safeLocalName(payload.entry.name)
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        filePromiseQueue
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let payload = filePromiseProvider.userInfo as? SftpRemotePromisePayload else {
            completionHandler(NSError(domain: "SftpDrag", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing remote drag item."]))
            return
        }
        let targetURL = url
        Task { @MainActor [weak self] in
            guard let self, let workspace = self.workspace else {
                completionHandler(NSError(domain: "SftpDrag", code: 2, userInfo: [NSLocalizedDescriptionKey: uiText("The server connection was closed.")]))
                return
            }
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("FolderSplitter-Drop-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            } catch {
                completionHandler(error)
                return
            }

            let request = SftpTransferRequest(
                sourceAlias: payload.alias,
                sourcePaths: [payload.remotePath],
                destinationAlias: nil,
                destinationDirectory: stagingDir.path,
                direction: .download
            )
            let summary = await workspace.transfer(
                request,
                progress: { _ in },
                resolveConflict: { _ in SftpConflictResolution(choice: .keepBoth, applyToRemaining: false) }
            )

            let moveError: Error? = await Task.detached(priority: .userInitiated) {
                defer { try? FileManager.default.removeItem(at: stagingDir) }
                guard summary.succeeded else {
                    return NSError(
                        domain: "SftpDrag",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: summary.errorMessage ?? uiText("Transfer failed")]
                    )
                }
                let fm = FileManager.default
                let stagedName = SftpPath.leaf(payload.remotePath)
                let stagedItem = stagingDir.appendingPathComponent(stagedName)
                let sourceItem: URL
                if fm.fileExists(atPath: stagedItem.path) {
                    sourceItem = stagedItem
                } else if let first = (try? fm.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: nil))?.first {
                    sourceItem = first
                } else {
                    return NSError(domain: "SftpDrag", code: 4, userInfo: [NSLocalizedDescriptionKey: uiText("Transfer failed")])
                }
                do {
                    if fm.fileExists(atPath: targetURL.path) {
                        try fm.removeItem(at: targetURL)
                    }
                    do {
                        try fm.moveItem(at: sourceItem, to: targetURL)
                    } catch {
                        try fm.copyItem(at: sourceItem, to: targetURL)
                    }
                    return nil
                } catch {
                    return error
                }
            }.value

            completionHandler(moveError)
        }
    }

    // MARK: - Drag Receive (Local Uploads & Remote Copy/Move)

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard canTransfer, !inTrash else {
            hideDropOverlay()
            return []
        }
        let pb = info.draggingPasteboard
        let archiveURLs = FileListViewController.readArchiveDragURLs(from: pb)
        let urls = FileDrop.readURLs(from: pb)
        guard !urls.isEmpty || !archiveURLs.isEmpty else {
            hideDropOverlay()
            return []
        }

        // Compute target directory (always current folder; retarget whole table cleanly)
        tableView.setDropRow(-1, dropOperation: .on)

        let remoteItems = urls.compactMap { LocationURL.sftpPath(from: $0) }
        let localItems = urls.filter { $0.isFileURL }

        if !remoteItems.isEmpty {
            let filtered = remoteItems.filter { item in
                guard item.alias.caseInsensitiveCompare(location.alias) == .orderedSame else { return true }
                return SftpPath.parent(item.path) != location.path
                    && item.path != location.path
                    && !SftpPath.isSameOrDescendant(item.path, location.path)
            }
            if !filtered.isEmpty {
                let label = uiText("Copy to {0}", location.alias) + "\n" + location.path
                showDropOverlay(text: label)
                return .copy
            }
            if localItems.isEmpty && archiveURLs.isEmpty {
                hideDropOverlay()
                return []
            }
        }

        if !localItems.isEmpty || !archiveURLs.isEmpty {
            let label = uiText("Upload to {0}", location.alias) + "\n" + location.path
            showDropOverlay(text: label)
            return .copy
        }

        hideDropOverlay()
        return []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        hideDropOverlay()
        guard canTransfer, !inTrash else { return false }
        notifyActivated()

        let archiveURLs = FileListViewController.readArchiveDragURLs(from: info.draggingPasteboard)
        let urls = FileDrop.readURLs(from: info.draggingPasteboard)
        let remoteItems = urls.compactMap { LocationURL.sftpPath(from: $0) }
        let localItems = urls.filter { $0.isFileURL }
        var handled = false

        if !remoteItems.isEmpty {
            var byAlias: [String: (alias: String, paths: [String])] = [:]
            var aliasOrder: [String] = []
            for item in remoteItems {
                let isSameServer = item.alias.caseInsensitiveCompare(location.alias) == .orderedSame
                if isSameServer {
                    guard SftpPath.parent(item.path) != location.path,
                          item.path != location.path,
                          !SftpPath.isSameOrDescendant(item.path, location.path) else { continue }
                }
                let key = item.alias.lowercased()
                if byAlias[key] == nil {
                    byAlias[key] = (item.alias, [item.path])
                    aliasOrder.append(key)
                } else {
                    byAlias[key]?.paths.append(item.path)
                }
            }
            for key in aliasOrder {
                guard let group = byAlias[key], !group.paths.isEmpty else { continue }
                let isSameServer = group.alias.caseInsensitiveCompare(location.alias) == .orderedSame
                let request = SftpTransferRequest(
                    sourceAlias: group.alias,
                    sourcePaths: group.paths,
                    destinationAlias: location.alias,
                    destinationDirectory: location.path,
                    direction: isSameServer ? .sameServerCopy : .serverToServer
                )
                triggerRemoteTransfer(request)
                handled = true
            }
        }

        if !localItems.isEmpty {
            triggerUpload(localURLs: localItems)
            handled = true
        }

        if !archiveURLs.isEmpty {
            uploadArchiveItems(archiveURLs)
            handled = true
        }

        return handled
    }

    private func uploadArchiveItems(_ archiveURLs: [URL]) {
        let destAlias = location.alias
        let destPath = location.path
        Task { [weak self] in
            let extracted = await Task.detached(priority: .userInitiated) { () -> (staging: URL, items: [URL], errors: [String]) in
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("FolderSplitter-ArchiveUpload-\(UUID().uuidString)", isDirectory: true)
                var out: [URL] = []
                var errors: [String] = []
                for url in archiveURLs {
                    guard let (archive, innerPath) = ArchiveReader.parse(url), !innerPath.isEmpty else { continue }
                    do {
                        out.append(try ArchiveReader.extractEntry(innerPath, from: archive, to: staging))
                    } catch ArchiveReaderError.notAFile {
                        do { out.append(try ArchiveReader.extractDirectory(innerPath, from: archive, to: staging)) }
                        catch { errors.append(error.localizedDescription) }
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
                return (staging, out, errors)
            }.value
            guard let self else {
                try? FileManager.default.removeItem(at: extracted.staging)
                return
            }
            if !extracted.items.isEmpty {
                let request = SftpTransferRequest(
                    sourceAlias: nil,
                    sourcePaths: extracted.items.map { $0.standardizedFileURL.path },
                    destinationAlias: destAlias,
                    destinationDirectory: destPath,
                    direction: .upload
                )
                if let window = self.view.window, let hook = UIHooks.presentSftpTransfer {
                    hook(request, window) { [weak self] _ in
                        try? FileManager.default.removeItem(at: extracted.staging)
                        self?.reload()
                    }
                } else if let workspace = self.workspace {
                    let summary = await workspace.transfer(
                        request,
                        progress: { _ in },
                        resolveConflict: { _ in SftpConflictResolution(choice: .keepBoth) }
                    )
                    try? FileManager.default.removeItem(at: extracted.staging)
                    self.reload()
                    if let error = summary.errorMessage {
                        self.postStatus(error)
                    }
                } else {
                    try? FileManager.default.removeItem(at: extracted.staging)
                }
            } else {
                try? FileManager.default.removeItem(at: extracted.staging)
            }
            if !extracted.errors.isEmpty {
                self.postStatus(extracted.errors.joined(separator: " "))
            }
        }
    }

    func handleDraggingExited() {
        hideDropOverlay()
    }

    private func showDropOverlay(text: String) {
        dropOverlay.configure(text: text)
        dropOverlay.isHidden = false
    }

    private func hideDropOverlay() {
        dropOverlay.isHidden = true
    }

    // MARK: - Mouse & Keyboard Handling

    @objc private func tableDoubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0 && row < visibleEntries.count else { return }
        notifyActivated()
        let entry = visibleEntries[row]
        let newTab = NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.control)
        activateEntry(entry, inNewTab: newTab)
    }

    fileprivate func handleMiddleClick(at pointInTable: NSPoint) {
        notifyActivated()
        let row = tableView.row(at: pointInTable)
        guard row >= 0 && row < visibleEntries.count else { return }
        let entry = visibleEntries[row]
        if entry.isDirectory && !entry.isLink,
           let joined = try? SftpPath.join(location.path, entry.name) {
            openInNewTab(SftpPath(alias: location.alias, path: joined), activate: false)
        }
    }

    fileprivate func handleSideMouseButton(_ buttonNumber: Int) {
        notifyActivated()
        if buttonNumber == 3 { goBack() }
        else if buttonNumber == 4 { goForward() }
    }

    fileprivate func handleTableKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let chars = event.charactersIgnoringModifiers ?? ""
        let lower = chars.lowercased()
        let keyCode = event.keyCode

        // ⌃⌥C -> Copy selection to other pane
        if flags == [.control, .option] && lower == "c" {
            if canTransfer && hasTransferableSelection {
                notifyActivated()
                triggerTransferToOtherPaneOrDownload()
                return true
            }
            return false
        }

        // ⇧⌘N / ⌃⇧N -> New folder
        if (flags == [.command, .shift] || flags == [.control, .shift]) && lower == "n" {
            notifyActivated()
            if canTransfer { performServerAction(.newFolder) }
            return true
        }

        // ⌃⇧. / ⇧⌘. -> Toggle hidden server items
        if (flags == [.control, .shift] || flags == [.command, .shift]) && (lower == "." || keyCode == 47) {
            notifyActivated()
            performServerAction(.toggleDotfiles)
            return true
        }

        // ⇧⌘C / ⌥⌘C -> Copy path
        if (flags == [.command, .shift] || flags == [.command, .option]) && lower == "c" {
            notifyActivated()
            copyPath(nil)
            return true
        }

        // ⌘Z / ⌘X / ⌘C / ⌘V / ⌘A / ⌘R
        if flags == .command {
            switch lower {
            case "z":
                notifyActivated()
                if canTransfer { performServerAction(.undo) }
                return true
            case "x":
                notifyActivated()
                if canTransfer { performServerAction(.cut) }
                return true
            case "c":
                notifyActivated()
                if canTransfer { performServerAction(.copy) }
                return true
            case "v":
                notifyActivated()
                if canTransfer { performServerAction(.paste) }
                return true
            case "a":
                notifyActivated()
                tableView.selectAll(nil)
                return true
            case "r":
                notifyActivated()
                reload()
                return true
            case "[":
                notifyActivated()
                goBack()
                return true
            case "]":
                notifyActivated()
                goForward()
                return true
            default:
                break
            }
        }

        // Navigation arrows with Option / Command
        if flags == .command && keyCode == 126 { // ⌘↑
            notifyActivated()
            goUp()
            return true
        }
        if flags == .command && keyCode == 125 { // ⌘↓
            notifyActivated()
            openSelection(inNewTab: false)
            return true
        }
        if flags == .option && keyCode == 123 { // ⌥←
            notifyActivated()
            goBack()
            return true
        }
        if flags == .option && keyCode == 124 { // ⌥→
            notifyActivated()
            goForward()
            return true
        }

        // Function keys: F2 (120), F4 (118), F5 (96)
        if keyCode == 120 && flags.isEmpty { // F2 Rename
            notifyActivated()
            if canTransfer { performServerAction(.rename) }
            return true
        }
        if keyCode == 118 && flags.isEmpty { // F4 Edit as text here
            if canTransfer && !inTrash, let entry = selectedEntry, !entry.isDirectory && !entry.isLink {
                notifyActivated()
                performServerAction(.editText)
                return true
            }
            return false
        }
        if keyCode == 96 && flags.isEmpty { // F5 Refresh
            notifyActivated()
            reload()
            return true
        }

        // Esc (53) -> Clear cross-pane drag accumulator and cancel pending server op
        if keyCode == 53 && flags.isEmpty {
            FileDragAccumulator.shared.clear()
            if isPendingOperation {
                notifyActivated()
                performServerAction(.cancel)
                return true
            }
            return false
        }

        // Delete / Backspace keys:
        // Forward Delete (117) or ⌘⌫ (51) -> Trash
        // ⇧Forward Delete (117) or ⇧⌘⌫ / ⌥⌘⌫ -> Delete permanently
        // Plain Backspace (51) -> Go up
        if keyCode == 117 {
            notifyActivated()
            if flags == .shift {
                if canTransfer { performServerAction(.delete) }
                return true
            }
            if flags.isEmpty {
                if canTransfer { performServerAction(.trash) }
                return true
            }
        }
        if keyCode == 51 {
            notifyActivated()
            if flags == [.command, .shift] || flags == [.command, .option] {
                if canTransfer { performServerAction(.delete) }
                return true
            }
            if flags == .command {
                if canTransfer { performServerAction(.trash) }
                return true
            }
            if flags.isEmpty {
                goUp()
                return true
            }
        }

        // Enter / Return (36 / 76)
        if keyCode == 36 || keyCode == 76 {
            notifyActivated()
            if flags == .command || flags == .control {
                openSelection(inNewTab: true)
                return true
            }
            if flags.isEmpty {
                openSelection(inNewTab: false)
                return true
            }
        }

        // Type-ahead filename prefix jump
        if flags.isEmpty || flags == .shift,
           let scalar = chars.unicodeScalars.first,
           !chars.isEmpty,
           !SftpPath.isControlScalar(scalar),
           scalar.value >= 0x20 {
            performTypeAhead(chars)
            return true
        }

        return false
    }

    private func performTypeAhead(_ input: String) {
        guard !visibleEntries.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - typeAheadTimestamp > 0.8 {
            typeAheadBuffer = input
        } else {
            typeAheadBuffer += input
        }
        typeAheadTimestamp = now

        let start = max(0, tableView.selectedRow)
        for offset in 0..<visibleEntries.count {
            let idx = (start + offset) % visibleEntries.count
            let name = SftpUIFormat.displayName(in: location.path, entry: visibleEntries[idx])
            if name.range(of: typeAheadBuffer, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil {
                tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                tableView.scrollRowToVisible(idx)
                return
            }
        }
    }

    // MARK: - Context Menu (1:1 Windows PopulateServerMenu)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard canTransfer, let workspace else { return }

        let clickedRow = tableView.clickedRow
        if clickedRow >= 0 && clickedRow < visibleEntries.count && !tableView.selectedRowIndexes.contains(clickedRow) {
            tableView.selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }

        let opIdle = !isPendingOperation
        let transferable = hasTransferableSelection
        let single = transferable && selectionCount == 1

        func addItem(_ key: String, keyEquiv: String = "", mods: NSEvent.ModifierFlags = [], enabled: Bool = true, checked: Bool = false, action: @escaping @MainActor () -> Void) {
            let target = SftpBrowserMenuAction(action)
            let item = NSMenuItem(title: uiText(key), action: #selector(SftpBrowserMenuAction.run(_:)), keyEquivalent: keyEquiv)
            item.keyEquivalentModifierMask = mods
            item.target = target
            item.representedObject = target
            item.isEnabled = enabled
            item.state = checked ? .on : .off
            menu.addItem(item)
        }

        if trashBatch != nil {
            addItem("Restore to original folder", enabled: opIdle) { [weak self] in
                self?.performServerAction(.restore)
            }
        }

        if single, let item = selectedEntry, item.isDirectory {
            addItem("Open", keyEquiv: "\r") { [weak self] in
                self?.openSelection(inNewTab: false)
            }
            addItem("Open in new tab", keyEquiv: "\r", mods: [.command]) { [weak self] in
                self?.openSelection(inNewTab: true)
            }
        } else if single, !inTrash, let file = selectedEntry {
            let kind = SftpUILocalAppClassifier.classify(file.name)
            addItem(kind == .none ? "Open" : "Open locally with Auto Save", keyEquiv: "\r") { [weak self] in
                self?.openSelection(inNewTab: false)
            }
            if kind != .document && file.size <= SftpUITextCodec.maxBytes {
                addItem("Edit as text here", keyEquiv: String(UnicodeScalar(NSF4FunctionKey)!), enabled: opIdle) { [weak self] in
                    self?.performServerAction(.editText)
                }
            }
        }

        if hasSelection {
            addItem("Download to a local folder...", enabled: transferable) { [weak self] in
                self?.triggerDownload()
            }
            menu.addItem(.separator())
        }

        if !inTrash {
            addItem("New folder", keyEquiv: "n", mods: [.command, .shift], enabled: opIdle) { [weak self] in
                self?.performServerAction(.newFolder)
            }
            addItem("Cut", keyEquiv: "x", mods: [.command], enabled: opIdle && transferable) { [weak self] in
                self?.performServerAction(.cut)
            }
        }

        addItem("Copy", keyEquiv: "c", mods: [.command], enabled: opIdle && transferable) { [weak self] in
            self?.performServerAction(.copy)
        }

        if !inTrash {
            let canPaste = SftpUIClipboard.shared.hasPasteableContent()
            addItem("Paste", keyEquiv: "v", mods: [.command], enabled: opIdle && canPaste) { [weak self] in
                self?.performServerAction(.paste)
            }
        }

        addItem("Copy path", keyEquiv: "c", mods: [.command, .shift]) { [weak self] in
            self?.copyPath(nil)
        }

        if !inTrash {
            addItem("Rename", keyEquiv: String(UnicodeScalar(NSF2FunctionKey)!), enabled: opIdle && single) { [weak self] in
                self?.performServerAction(.rename)
            }
            addItem("Move to server trash", keyEquiv: "\u{8}", mods: [.command], enabled: opIdle && transferable) { [weak self] in
                self?.performServerAction(.trash)
            }
        }

        addItem("Delete permanently...", keyEquiv: "\u{8}", mods: [.command, .shift], enabled: opIdle && transferable && canPurgeSelection) { [weak self] in
            self?.performServerAction(.delete)
        }

        menu.addItem(.separator())

        if !inTrash {
            if workspace.lastTrashBatch(alias: location.alias, in: location.path) != nil {
                addItem("Undo deletion", keyEquiv: "z", mods: [.command], enabled: opIdle) { [weak self] in
                    self?.performServerAction(.undo)
                }
            }
            addItem("Open this folder's trash", enabled: hasTrash) { [weak self] in
                guard let self, let trashPath = try? SftpPath.join(self.location.path, SftpPath.trashFolderName) else { return }
                self.load(path: trashPath, selectName: nil, remember: true)
            }
        }

        if isPendingOperation {
            addItem("Cancel", keyEquiv: "\u{1b}") { [weak self] in
                self?.performServerAction(.cancel)
            }
        }

        if !hasSelection && !inTrash && !workspace.isPathInSearchScope(alias: location.alias, path: location.path) {
            let key = location.path == "/" ? "Include entire server in search" : "Include current folder in search"
            addItem(key) { [weak self] in
                self?.includeCurrentFolderInSearch()
            }
        }

        if !inTrash {
            addItem("Show hidden server items", keyEquiv: ".", mods: [.control, .shift], checked: workspace.showDotfiles) { [weak self] in
                self?.performServerAction(.toggleDotfiles)
            }
        }

        addItem("Refresh", keyEquiv: String(UnicodeScalar(NSF5FunctionKey)!)) { [weak self] in
            self?.reload()
        }
    }

    // MARK: - Server Actions & File Operations

    func performServerAction(_ action: SftpBrowserAction) {
        guard let workspace else { return }

        if action == .toggleDotfiles {
            guard !inTrash else { return }
            let next = !workspace.showDotfiles
            workspace.showDotfiles = next
            SettingsStore.shared.update { $0.showServerDotfiles = next }
            if hasDotfiles && viewState == .connected {
                rebuildVisibleEntries(selectName: nil, preserveSelection: true, resort: false)
            }
            return
        }

        if action == .editText {
            if let entry = selectedEntry, !entry.isDirectory, !entry.isLink {
                openFile(entry, asText: true)
            }
            return
        }

        if action == .paste {
            performPaste()
            return
        }

        guard canTransfer else { return }

        if isPendingOperation {
            if action == .cancel {
                pendingOperationTask?.cancel()
                workspace.cancelPendingOperation(alias: location.alias)
            } else {
                postStatus(uiText("Server operation in progress. Press Esc to cancel."))
            }
            return
        }

        if inTrash && action != .restore && action != .copy && (action != .delete || !canPurgeSelection) {
            postStatus(uiText("Choose a deletion in the trash to restore it, or use Shift+Delete to delete permanently."))
            return
        }

        switch action {
        case .undo, .restore:
            let dir = action == .restore ? SftpPath.parent(location.path) : location.path
            let batchID = action == .restore ? trashBatch : workspace.lastTrashBatch(alias: location.alias, in: dir)?.batchID
            guard let batchID else {
                postStatus(uiText("No deletion to undo in this folder."))
                return
            }
            runServerMutation(action: action, directory: dir, entries: [], argument: batchID)

        case .newFolder:
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let name = await SftpFileDialogs.askName(
                    location: self.location,
                    original: nil,
                    isFolder: true,
                    in: self.view.window
                ) else { return }
                self.runServerMutation(action: .newFolder, directory: self.location.path, entries: [], argument: name)
            }

        case .cut, .copy:
            guard hasTransferableSelection else {
                postStatus(uiText(hasSelection ? "Select regular files or folders, not links." : "Select files or folders first."))
                return
            }
            let items = selectedEntries
            let sel = SftpUIClipboard.Selection(alias: location.alias, directory: location.path, entries: items, isCut: action == .cut)
            SftpUIClipboard.shared.store(sel)
            postStatus(uiText(
                sel.isCut ? "Cut {0} items. Paste in another folder on this server." : "Copied {0} items. Paste in Folder Splitter.",
                String(items.count)
            ))

        case .rename:
            guard hasTransferableSelection, let item = selectedEntry else {
                postStatus(uiText("Select one item to rename."))
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let newName = await SftpFileDialogs.askName(
                    location: self.location,
                    original: item.name,
                    isFolder: item.isDirectory,
                    in: self.view.window
                ) else { return }
                self.runServerMutation(action: .rename, directory: self.location.path, entries: [item], argument: newName)
            }

        case .trash:
            guard hasTransferableSelection else {
                postStatus(uiText(hasSelection ? "Select regular files or folders, not links." : "Select files or folders first."))
                return
            }
            let items = selectedEntries
            Task { @MainActor [weak self] in
                guard let self else { return }
                let confirmed = await SftpFileDialogs.confirmTrash(location: self.location, items: items, in: self.view.window)
                guard confirmed else { return }
                self.runServerMutation(action: .trash, directory: self.location.path, entries: items, argument: "")
            }

        case .delete:
            guard hasTransferableSelection && canPurgeSelection else {
                postStatus(uiText(hasSelection ? "Select regular files or folders, not links." : "Select files or folders first."))
                return
            }
            let items = selectedEntries
            Task { @MainActor [weak self] in
                guard let self else { return }
                let confirmed = await SftpFileDialogs.confirmPermanentDelete(location: self.location, items: items, in: self.view.window)
                guard confirmed else { return }
                self.runServerMutation(action: .delete, directory: self.location.path, entries: items, argument: "")
            }

        case .cancel, .toggleDotfiles, .editText, .paste:
            break
        }
    }

    private func performPaste() {
        guard canTransfer else { return }
        guard !inTrash else {
            postStatus(uiText("Cannot copy into the server trash."))
            return
        }

        if let selection = SftpUIClipboard.shared.currentSelection {
            if selection.isCut {
                guard selection.alias.caseInsensitiveCompare(location.alias) == .orderedSame else {
                    postStatus(uiText("Cut and paste only within one server. Use Copy for other destinations."))
                    return
                }
                guard selection.directory != location.path else {
                    postStatus(uiText("Choose another folder on this server."))
                    return
                }
                runServerMutation(action: .cut, directory: selection.directory, entries: selection.entries, argument: location.path)
            } else {
                let paths = selection.entries.compactMap { try? SftpPath.join(selection.directory, $0.name) }
                guard !paths.isEmpty else { return }
                let sameServer = selection.alias.caseInsensitiveCompare(location.alias) == .orderedSame
                let req = SftpTransferRequest(
                    sourceAlias: selection.alias,
                    sourcePaths: paths,
                    destinationAlias: location.alias,
                    destinationDirectory: location.path,
                    direction: sameServer ? .sameServerCopy : .serverToServer
                )
                triggerRemoteTransfer(req)
            }
            return
        }

        let localPaths = SftpUIClipboard.shared.readLocalPasteboardPaths()
        if !localPaths.isEmpty {
            let urls = localPaths.map { URL(fileURLWithPath: $0) }
            triggerUpload(localURLs: urls)
            return
        }

        postStatus(uiText("Select files or folders first."))
    }

    private func runServerMutation(action: SftpBrowserAction, directory: String, entries: [SftpEntry], argument: String) {
        guard let workspace else { return }
        let alias = location.alias
        let origLocation = location
        isPendingOperation = true
        postStatus(uiText("Server operation in progress. Press Esc to cancel."))

        pendingOperationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var failureMessage: String?
            do {
                switch action {
                case .newFolder:
                    try await workspace.createDirectory(alias: alias, in: directory, name: argument)
                case .rename:
                    if let first = entries.first {
                        try await workspace.rename(alias: alias, in: directory, entry: first, to: argument)
                    }
                case .cut:
                    try await workspace.move(alias: alias, from: directory, entries: entries, to: argument)
                    SftpUIClipboard.shared.clear(ifAlias: alias)
                case .trash:
                    _ = try await workspace.moveToTrash(alias: alias, in: directory, entries: entries)
                case .delete:
                    try await workspace.deletePermanently(alias: alias, in: directory, entries: entries)
                case .restore, .undo:
                    try await workspace.restoreTrashBatch(alias: alias, in: directory, batchID: argument)
                default:
                    break
                }
            } catch {
                failureMessage = SftpUIErrorClassifier.fileOpErrorMessage(
                    for: error,
                    isConnected: workspace.connectionState(for: alias).isConnected
                )
            }

            self.isPendingOperation = false
            self.pendingOperationTask = nil

            if workspace.connectionState(for: alias).isConnected {
                workspace.checkFolder(alias: alias, path: directory, changed: true)
                if action == .cut {
                    workspace.checkFolder(alias: alias, path: argument, changed: true)
                }
                let revealName: String? = failureMessage == nil ? {
                    switch action {
                    case .newFolder, .rename: return argument
                    case .cut: return entries.first?.name
                    default: return nil
                    }
                }() : nil
                let targetDir = (action == .restore && failureMessage == nil) ? directory : self.location.path
                self.load(path: targetDir, selectName: revealName, remember: false)
            }

            if let failureMessage {
                var full = "\(origLocation.alias) · \(directory)\n\n\(failureMessage)"
                if entries.count > 1 || action == .restore || action == .undo || action == .delete {
                    full += "\n\n" + uiText("Some changes may be complete. Check the folder and its trash before retrying.")
                }
                SftpSheetTheme.showAlert(title: uiText("Server file actions"), message: full, style: .warning, in: self.view.window)
            } else {
                let hiddenItem = !workspace.showDotfiles
                    && (((action == .newFolder || action == .rename) && argument.hasPrefix("."))
                        || (action == .cut && (entries.first?.name.hasPrefix(".") ?? false)))
                if hiddenItem {
                    self.postStatus(SftpUIFormat.macShortcutHint(uiText("The item is hidden. Press Ctrl+Shift+. to show it.")))
                } else {
                    switch action {
                    case .trash:
                        self.postStatus(SftpUIFormat.macShortcutHint(uiText("Moved to server trash. Ctrl+Z to restore.")))
                    case .delete:
                        self.postStatus(uiText("Permanently deleted on the server."))
                    case .rename:
                        self.postStatus(uiText("Renamed on the server."))
                    case .newFolder:
                        self.postStatus(uiText("Folder created on the server."))
                    case .cut:
                        self.postStatus(uiText("Moved on the server."))
                    case .restore, .undo:
                        self.postStatus(uiText("Restored to the original folder."))
                    default:
                        break
                    }
                }
            }
        }
    }

    private func includeCurrentFolderInSearch() {
        guard let workspace else { return }
        do {
            try workspace.includeFolderInSearch(alias: location.alias, path: location.path)
        } catch {
            SftpSheetTheme.showAlert(
                title: uiText("SFTP servers"),
                message: SftpUIFormat.macShortcutHint(uiText("Check search folders in server settings (Ctrl+K).")),
                style: .warning,
                in: view.window
            )
        }
    }

    // MARK: - Activation, Editing & Transfers

    private func activateEntry(_ entry: SftpEntry, inNewTab: Bool) {
        guard !entry.isLink, canTransfer else { return }
        if entry.isDirectory {
            guard let full = try? SftpPath.join(location.path, entry.name) else { return }
            if inNewTab {
                openInNewTab(SftpPath(alias: location.alias, path: full), activate: false)
            } else {
                load(path: full, selectName: nil, remember: true)
            }
        } else if inTrash {
            triggerTransferToOtherPaneOrDownload()
        } else {
            openFile(entry, asText: false)
        }
    }

    private func openFile(_ entry: SftpEntry, asText: Bool) {
        guard !entry.isDirectory, !entry.isLink, canTransfer, !inTrash else { return }
        if isPendingOperation {
            postStatus(uiText("Server operation in progress. Press Esc to cancel."))
            return
        }
        if host?.sftpBrowser(self, requestOpenFile: entry, asText: asText) == true {
            return
        }
        guard let joined = try? SftpPath.join(location.path, entry.name) else { return }
        let kind = SftpUILocalAppClassifier.classify(entry.name)
        if !asText && kind != .none {
            if let hook = UIHooks.openSftpLocalAutoSave {
                hook(location.alias, joined)
            } else {
                SftpSyncCoordinator.shared.open(
                    alias: location.alias,
                    posixPath: joined,
                    workspace: workspace,
                    parentWindow: view.window
                )
            }
            return
        }
        if entry.size > SftpUITextCodec.maxBytes {
            SftpSheetTheme.showAlert(
                title: uiText("Server file"),
                message: uiText(kind == .none
                    ? "Download this file to open it locally. This format cannot be opened automatically."
                    : "The built-in editor supports text up to 4 MB. Double-click to open this file in a local app."),
                style: .informational,
                in: view.window
            )
            return
        }
        if let hook = UIHooks.openSftpTextEditor {
            hook(location.alias, joined)
        } else {
            SftpTextEditorWindowController.open(
                alias: location.alias,
                posixPath: joined,
                workspace: workspace,
                parentWindow: view.window,
                onPublished: { [weak self] _, _ in self?.reload() }
            )
        }
    }

    private func triggerDownload() {
        let paths = selectedPaths
        guard !paths.isEmpty else {
            postStatus(uiText("Select files or folders first."))
            return
        }
        if host?.sftpBrowser(self, requestDownload: paths) == true {
            return
        }
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.title = uiText("Download to a local folder...")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let other = host?.otherPaneFolder, other.isFileURL {
            panel.directoryURL = other
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let destURL = panel.url else { return }
            let req = SftpTransferRequest(
                sourceAlias: self.location.alias,
                sourcePaths: paths,
                destinationAlias: nil,
                destinationDirectory: destURL.path,
                direction: .download
            )
            self.presentTransfer(req, sizeEstimate: self.selectedBytes)
        }
    }

    private func triggerUpload(localURLs: [URL]) {
        guard canTransfer, !inTrash, !localURLs.isEmpty else { return }
        if host?.sftpBrowser(self, requestUpload: localURLs, to: location.path) == true { return }
        let req = SftpTransferRequest(
            sourceAlias: nil,
            sourcePaths: localURLs.map(\.standardizedFileURL.path),
            destinationAlias: location.alias,
            destinationDirectory: location.path,
            direction: .upload
        )
        presentTransfer(req, sizeEstimate: nil)
    }

    private func triggerRemoteTransfer(_ request: SftpTransferRequest) {
        if host?.sftpBrowser(self, requestRemoteTransfer: request) == true { return }
        presentTransfer(request, sizeEstimate: nil)
    }

    private func triggerTransferToOtherPaneOrDownload() {
        let paths = selectedPaths
        guard !paths.isEmpty else {
            postStatus(uiText("Select files or folders first."))
            return
        }
        if host?.sftpBrowser(self, requestTransferToOtherPane: paths) == true {
            return
        }
        if let other = host?.otherPaneFolder {
            if let remoteOther = LocationURL.sftpPath(from: other) {
                guard !SftpPath.inTrash(remoteOther.path) else {
                    postStatus(uiText("Cannot copy into the server trash."))
                    return
                }
                let sameServer = remoteOther.alias.caseInsensitiveCompare(location.alias) == .orderedSame
                let req = SftpTransferRequest(
                    sourceAlias: location.alias,
                    sourcePaths: paths,
                    destinationAlias: remoteOther.alias,
                    destinationDirectory: remoteOther.path,
                    direction: sameServer ? .sameServerCopy : .serverToServer
                )
                presentTransfer(req, sizeEstimate: selectedBytes)
                return
            } else if other.isFileURL {
                let req = SftpTransferRequest(
                    sourceAlias: location.alias,
                    sourcePaths: paths,
                    destinationAlias: nil,
                    destinationDirectory: other.path,
                    direction: .download
                )
                presentTransfer(req, sizeEstimate: selectedBytes)
                return
            }
        }
        triggerDownload()
    }

    private func presentTransfer(_ request: SftpTransferRequest, sizeEstimate: Int64?) {
        guard let window = view.window else { return }
        if let hook = UIHooks.presentSftpTransfer {
            hook(request, window) { [weak self] summary in
                self?.afterTransfer(request: request, summary: summary)
            }
            return
        }
        SftpTransferSheetController.present(
            request: request,
            sizeEstimate: sizeEstimate,
            workspace: workspace,
            in: window
        ) { [weak self] summary in
            self?.afterTransfer(request: request, summary: summary)
        }
    }

    private func afterTransfer(request: SftpTransferRequest, summary: SftpTransferSummary) {
        if let destAlias = request.destinationAlias,
           destAlias.caseInsensitiveCompare(location.alias) == .orderedSame,
           request.destinationDirectory == location.path {
            reload()
        }
        if summary.succeeded {
            if request.destinationAlias == nil, let src = request.sourceAlias {
                postStatus(uiText("Downloaded from {0}", src))
            } else if request.sourceAlias == nil, let dst = request.destinationAlias {
                postStatus(uiText("Uploaded to {0}", dst))
            } else if let dst = request.destinationAlias {
                postStatus(uiText("Copied to {0}", dst))
            }
        }
    }

    // MARK: - State Card Buttons & Connect Flow

    @objc private func primaryStateActionClicked(_ sender: Any?) {
        notifyActivated()
        switch viewState {
        case .disconnected, .expired:
            requestConnect()
        case .error:
            reload()
        default:
            break
        }
    }

    @objc private func secondaryStateActionClicked(_ sender: Any?) {
        notifyActivated()
        goUp()
    }

    private func requestConnect() {
        guard let workspace else { return }
        guard workspace.find(alias: location.alias) != nil else {
            host?.sftpBrowser(self, requestShowServersFor: location.alias)
            return
        }
        viewState = .busy
        updateViewStateUI()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let connected = await SftpUIConnectionFlow.connect(
                alias: self.location.alias,
                workspace: workspace,
                in: self.view.window
            )
            if connected {
                self.load(path: self.location.path, selectName: nil, remember: false)
            } else {
                let stateNow = workspace.connectionState(for: self.location.alias)
                self.viewState = (stateNow == .expired) ? .expired : .disconnected
                self.updateViewStateUI()
                self.notifyListingChanged()
            }
        }
    }

    // MARK: - Responder Chain Commands (Menu Bar Integration)

    @objc func copy(_ sender: Any?) { performServerAction(.copy) }
    @objc func cut(_ sender: Any?) { performServerAction(.cut) }
    @objc func paste(_ sender: Any?) { performServerAction(.paste) }
    @objc override func selectAll(_ sender: Any?) { tableView.selectAll(nil) }
    @objc func refresh(_ sender: Any?) { reload() }
    @objc func newFolder(_ sender: Any?) { performServerAction(.newFolder) }
    @objc func renameSelection(_ sender: Any?) { performServerAction(.rename) }
    @objc func moveToTrash(_ sender: Any?) { performServerAction(.trash) }
    @objc func deletePermanently(_ sender: Any?) { performServerAction(.delete) }
    @objc func editServerTextFile(_ sender: Any?) { performServerAction(.editText) }
    @objc func restoreTrashBatch(_ sender: Any?) { performServerAction(.restore) }
    @objc func copyToOtherPane(_ sender: Any?) { triggerTransferToOtherPaneOrDownload() }
    @objc func openSelection(_ sender: Any?) { openSelection(inNewTab: false) }
    @objc func openSelectionInNewTab(_ sender: Any?) { openSelection(inNewTab: true) }

    @objc func copyPath(_ sender: Any?) {
        let strings: [String]
        if selectedEntries.isEmpty {
            strings = [location.description]
        } else {
            strings = selectedEntries.compactMap { entry in
                guard let joined = try? SftpPath.join(location.path, entry.name) else { return nil }
                return SftpPath(alias: location.alias, path: joined).description
            }
        }
        guard !strings.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(strings.joined(separator: "\n"), forType: .string)
        if strings.count == 1 {
            postStatus(uiText("Path copied: {0}", strings[0]))
        } else {
            postStatus(uiText("Folder path copied."))
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): return canTransfer && hasTransferableSelection
        case #selector(cut(_:)): return canTransfer && !inTrash && hasTransferableSelection
        case #selector(paste(_:)): return canTransfer && !inTrash && SftpUIClipboard.shared.hasPasteableContent()
        case #selector(selectAll(_:)): return viewState == .connected && !visibleEntries.isEmpty
        case #selector(refresh(_:)): return true
        case #selector(newFolder(_:)): return canTransfer && !inTrash && !isPendingOperation
        case #selector(renameSelection(_:)): return canTransfer && !inTrash && selectionCount == 1 && hasTransferableSelection
        case #selector(moveToTrash(_:)): return canTransfer && !inTrash && hasTransferableSelection
        case #selector(deletePermanently(_:)): return canTransfer && hasTransferableSelection && canPurgeSelection
        case #selector(editServerTextFile(_:)):
            guard canTransfer, !inTrash, let item = selectedEntry else { return false }
            return !item.isDirectory && !item.isLink && item.size <= SftpUITextCodec.maxBytes
        case #selector(restoreTrashBatch(_:)): return canTransfer && trashBatch != nil
        case #selector(copyToOtherPane(_:)): return canTransfer && hasTransferableSelection
        case #selector(copyPath(_:)): return true
        case #selector(openSelection(_:)), #selector(openSelectionInNewTab(_:)): return canTransfer && hasSelection
        default: return true
        }
    }

    // MARK: - Helpers

    private func recordHistory(_ normalizedPath: String, remember: Bool) {
        if remember {
            if historyIndex < 0 {
                history.append(normalizedPath)
                historyIndex = 0
            } else if history[historyIndex] != normalizedPath {
                if historyIndex + 1 < history.count {
                    history.removeSubrange((historyIndex + 1)..<history.count)
                }
                history.append(normalizedPath)
                if history.count > Self.maxHistory {
                    history.removeFirst()
                }
                historyIndex = history.count - 1
            }
        } else if historyIndex < 0 {
            history.append(normalizedPath)
            historyIndex = 0
        }
    }

    private func openInNewTab(_ target: SftpPath, activate: Bool) {
        host?.sftpBrowser(self, openNewTabAt: target, activate: activate)
        onOpenNewTab?(target, activate)
    }

    private func notifyActivated() {
        host?.sftpBrowserDidActivate(self)
        onActivated?()
    }

    private func notifySelectionChanged() {
        host?.sftpBrowserSelectionDidChange(self)
        onSelectionChanged?()
    }

    private func notifyListingChanged() {
        host?.sftpBrowserContentDidChange(self)
        onListingChanged?()
    }

    private func postStatus(_ message: String) {
        host?.sftpBrowser(self, statusMessage: message)
        onStatusMessage?(message)
    }
}

// MARK: - Supporting Subviews

@MainActor
private final class SftpBrowserRootView: NSView {
    var onActivate: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        FileDragAccumulator.shared.clear()
        onActivate?()
        super.mouseDown(with: event)
    }
}

/// Tinted top strip painting the 3px left accent bar, dual-rack server glyph using
/// `Palette.serverBadgeColor(for:)`, `Server · Alias`, rounded `StatePill`, and 1px bottom divider.
@MainActor
private final class SftpIdentityStripView: NSView {
    private var alias: String = ""
    private var displayPath: String = ""
    private var viewState: SftpBrowserViewController.ViewState = .disconnected

    private var stripBackground = RGBColor.white
    private var accentStripeColor: NSColor = .controlAccentColor
    private var glyphColor: NSColor = .controlAccentColor
    private var dividerColor: NSColor = .separatorColor

    private let serverLabel = NSTextField(labelWithString: "")
    private let statePill = SftpStatePillView()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        serverLabel.lineBreakMode = .byTruncatingTail
        serverLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        addSubview(serverLabel)
        addSubview(statePill)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func configure(alias: String, displayPath: String, state: SftpBrowserViewController.ViewState) {
        self.alias = alias
        self.displayPath = displayPath
        self.viewState = state

        let palette = Palette.current
        stripBackground = SftpUIColor.readableTint(
            surface: palette.surface,
            accent: palette.accent,
            text: palette.text,
            amount: palette.isDark ? 0.16 : 0.08
        )

        let isProblem: Bool
        switch state {
        case .error, .expired: isProblem = true
        default: isProblem = false
        }

        switch state {
        case .connected, .busy:
            accentStripeColor = NSColor(rgb: palette.accent)
        case .error, .expired:
            accentStripeColor = NSColor(rgb: palette.errorText)
        case .disconnected:
            accentStripeColor = NSColor(rgb: palette.border)
        }

        let badgeRGB = ServerBadgePalette.color(for: alias)
        let preferredGlyph = isProblem ? palette.errorText : badgeRGB
        glyphColor = NSColor(rgb: SftpUIColor.ensureContrast(preferredGlyph, against: stripBackground, minimum: 3.0, fallback: palette.text))
        dividerColor = NSColor(rgb: palette.border.mixed(with: palette.accent, amount: palette.isDark ? 0.35 : 0.22))

        serverLabel.textColor = NSColor(rgb: palette.text)
        serverLabel.toolTip = displayPath

        let stateText: String
        switch state {
        case .connected: stateText = uiText("Connected")
        case .busy: stateText = uiText("Loading...")
        case .expired: stateText = uiText("Connection expired")
        case .error: stateText = uiText("Error")
        case .disconnected: stateText = uiText("Disconnected")
        }

        let pillBackRGB: RGBColor
        let pillBorderRGB: RGBColor
        let pillTextRGB: RGBColor
        switch state {
        case .error, .expired:
            pillBackRGB = stripBackground.mixed(with: palette.errorText, amount: palette.isDark ? 0.24 : 0.12)
            pillBorderRGB = stripBackground.mixed(with: palette.errorText, amount: 0.55)
            pillTextRGB = SftpUIColor.ensureContrast(palette.errorText, against: pillBackRGB, minimum: 4.5, fallback: palette.text)
        case .connected, .busy:
            pillBackRGB = stripBackground.mixed(with: palette.accent, amount: palette.isDark ? 0.24 : 0.12)
            pillBorderRGB = stripBackground.mixed(with: palette.accent, amount: 0.45)
            pillTextRGB = SftpUIColor.ensureContrast(palette.text, against: pillBackRGB, minimum: 4.5, fallback: palette.text)
        case .disconnected:
            pillBackRGB = stripBackground.mixed(with: palette.border, amount: palette.isDark ? 0.35 : 0.30)
            pillBorderRGB = palette.border
            pillTextRGB = SftpUIColor.ensureContrast(palette.muted, against: pillBackRGB, minimum: 4.5, fallback: palette.text)
        }

        statePill.configure(
            text: stateText,
            fill: NSColor(rgb: pillBackRGB),
            border: NSColor(rgb: pillBorderRGB),
            textColor: NSColor(rgb: pillTextRGB)
        )
        statePill.setAccessibilityLabel(uiText("Connection state: {0}", stateText))

        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let narrow = bounds.width < 360
        let accentW: CGFloat = 3
        let padX: CGFloat = narrow ? 5 : 8
        let gap: CGFloat = narrow ? 4 : 6
        let glyphSize: CGFloat = 16
        let dividerH: CGFloat = 1
        let contentH = max(0, bounds.height - dividerH)

        let title = narrow ? alias : uiText("Server · {0}", alias)
        serverLabel.stringValue = title
        serverLabel.setAccessibilityLabel(uiText("Server · {0}", alias))

        let pillSize = statePill.intrinsicContentSize
        let fixedLeft = accentW + padX + glyphSize + gap
        let rightLimit = bounds.width - padX
        let maxPillW = max(48, rightLimit - fixedLeft - gap * 2 - 44)
        let pillW = min(pillSize.width, maxPillW)

        let measuredTitleW = ceil(serverLabel.intrinsicContentSize.width) + 4
        let maxTitleW = max(36, rightLimit - fixedLeft - gap - pillW)
        let titleW = min(measuredTitleW, maxTitleW)
        let titleH = ceil(serverLabel.intrinsicContentSize.height)

        serverLabel.frame = NSRect(x: fixedLeft, y: floor((contentH - titleH) / 2), width: titleW, height: titleH)
        let pillX = serverLabel.frame.maxX + gap
        let actualPillW = max(0, min(pillW, rightLimit - pillX))
        statePill.frame = NSRect(x: pillX, y: floor((contentH - pillSize.height) / 2), width: actualPillW, height: pillSize.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dividerH: CGFloat = 1
        NSColor(rgb: stripBackground).setFill()
        bounds.fill()

        accentStripeColor.setFill()
        NSRect(x: 0, y: 0, width: 3, height: max(0, bounds.height - dividerH)).fill()

        dividerColor.setFill()
        NSRect(x: 0, y: bounds.height - dividerH, width: bounds.width, height: dividerH).fill()

        let narrow = bounds.width < 360
        let padX: CGFloat = narrow ? 5 : 8
        let glyphSize: CGFloat = 16
        let glyphRect = NSRect(x: 3 + padX, y: floor((bounds.height - dividerH - glyphSize) / 2), width: glyphSize, height: glyphSize)
        SftpIconArt.drawServerGlyph(in: glyphRect, color: glyphColor)
    }
}

@MainActor
private final class SftpStatePillView: NSView {
    private var text: String = ""
    private var fillColor: NSColor = .clear
    private var borderColor: NSColor = .clear
    private var textColor: NSColor = .labelColor
    private let font = NSFont.systemFont(ofSize: 11, weight: .medium)

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let size = (text as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(size.width) + 14, height: ceil(size.height) + 4)
    }

    func configure(text: String, fill: NSColor, border: NSColor, textColor: NSColor) {
        self.text = text
        self.fillColor = fill
        self.borderColor = border
        self.textColor = textColor
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width >= 4 && bounds.height >= 4 else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = min(rect.height / 2, 6)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fillColor.setFill()
        path.fill()
        borderColor.setStroke()
        path.lineWidth = 1
        path.stroke()

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: para
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let textRect = NSRect(x: 5, y: floor((bounds.height - textSize.height) / 2), width: max(0, bounds.width - 10), height: ceil(textSize.height))
        (text as NSString).draw(in: textRect, withAttributes: attrs)
    }
}

@MainActor
private final class SftpTableRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        Palette.selected.setFill()
        bounds.fill()
    }
}

@MainActor
private final class SftpRemoteTableView: NSTableView {
    weak var owner: SftpBrowserViewController?
    var emptyOverlayText: String = ""
    private var didStartDragInMouseDown = false

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let commandHeld = event.modifierFlags.contains(.command)
        let hitRow = clickedRow >= 0 && clickedRow < numberOfRows
        let hitSelected = hitRow && selectedRowIndexes.contains(clickedRow)

        if let owner {
            if event.clickCount >= 2 || !owner.canTransfer {
                FileDragAccumulator.shared.clear()
            } else {
                FileDragAccumulator.shared.mouseDown(in: owner, commandHeld: commandHeld, hitSelectedItem: hitSelected)
            }
        }

        didStartDragInMouseDown = false
        super.mouseDown(with: event)

        if let owner, owner.canTransfer, event.clickCount < 2, !didStartDragInMouseDown {
            FileDragAccumulator.shared.mouseUp(in: owner, commandClickOnItem: commandHeld && hitRow)
        }
        didStartDragInMouseDown = false
    }

    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource) -> NSDraggingSession {
        didStartDragInMouseDown = true
        var allItems = items
        if let owner, owner.canTransfer {
            let extras = FileDragAccumulator.shared.additionalURLs(for: owner, draggedURLs: owner.dragParticipantURLs)
            let extraLocal = extras.filter(LocationURL.isLocal(_:))
            if !extraLocal.isEmpty {
                let anchorFrame = items.first?.draggingFrame ?? NSRect(x: 0, y: 0, width: 120, height: 22)
                for (offset, url) in extraLocal.enumerated() {
                    let dragItem = NSDraggingItem(pasteboardWriter: url as NSURL)
                    let icon = NSWorkspace.shared.icon(forFile: url.path)
                    icon.size = NSSize(width: 20, height: 20)
                    let shifted = anchorFrame.offsetBy(dx: CGFloat(offset + 1) * 4, dy: CGFloat(offset + 1) * 4)
                    dragItem.setDraggingFrame(shifted, contents: icon)
                    allItems.append(dragItem)
                }
            }
            FileDragAccumulator.shared.beginDrag()
        }
        return super.beginDraggingSession(with: allItems, event: event, source: source)
    }

    override func keyDown(with event: NSEvent) {
        if owner?.handleTableKeyDown(event) == true { return }
        super.keyDown(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 {
            let point = convert(event.locationInWindow, from: nil)
            owner?.handleMiddleClick(at: point)
            return
        }
        if event.buttonNumber == 3 || event.buttonNumber == 4 {
            owner?.handleSideMouseButton(event.buttonNumber)
            return
        }
        super.otherMouseUp(with: event)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        owner?.handleDraggingExited()
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        owner?.handleDraggingExited()
        super.draggingEnded(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard numberOfRows == 0, !emptyOverlayText.isEmpty else { return }
        let pad: CGFloat = 20
        let viewport = visibleRect.isEmpty ? bounds : visibleRect
        let area = NSRect(x: viewport.minX + pad, y: viewport.minY + pad, width: max(0, viewport.width - pad * 2), height: max(0, viewport.height - pad * 2))
        guard area.width > 0 && area.height > 0 else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Typography.list(.medium),
            .foregroundColor: Palette.muted,
            .paragraphStyle: para
        ]
        let measured = (emptyOverlayText as NSString).boundingRect(
            with: NSSize(width: area.width, height: area.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let drawRect = NSRect(
            x: area.minX,
            y: area.minY + max(0, (area.height - measured.height) / 2),
            width: area.width,
            height: ceil(measured.height) + 4
        )
        (emptyOverlayText as NSString).draw(in: drawRect, withAttributes: attrs)
    }
}

private final class SftpRemotePromisePayload: NSObject, @unchecked Sendable {
    let alias: String
    let remotePath: String
    let entry: SftpEntry

    init(alias: String, remotePath: String, entry: SftpEntry) {
        self.alias = alias
        self.remotePath = remotePath
        self.entry = entry
    }
}

private final class SftpRemoteFilePromiseProvider: NSFilePromiseProvider {
    private let allRemotePaths: [String]?

    init(fileType: String, delegate: NSFilePromiseProviderDelegate, allRemotePathsForInternalDrag: [String]?) {
        self.allRemotePaths = allRemotePathsForInternalDrag
        super.init(fileType: fileType, delegate: delegate)
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        if allRemotePaths != nil {
            types.append(.folderSplitterRemoteItems)
        }
        return types
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .folderSplitterRemoteItems, let allRemotePaths {
            return try? JSONEncoder().encode(allRemotePaths)
        }
        return super.pasteboardPropertyList(forType: type)
    }
}

@MainActor
private final class SftpBrowserMenuAction: NSObject {
    private let handler: @MainActor () -> Void
    init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
    @objc func run(_ sender: Any?) { handler() }
}

extension SftpBrowserViewController: CrossPaneDragParticipant {
    var dragParticipantView: NSView? { isViewLoaded ? view : nil }
    var dragParticipantURLs: [URL] {
        guard canTransfer, hasTransferableSelection else { return [] }
        return selectedURLs
    }
}
