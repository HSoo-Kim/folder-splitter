import AppKit

// MARK: - Private Outline Node, Row, Cell & Drop Helpers

private enum SidebarNodeKind {
    case local
    case remoteFavorite
    case recentItems
    case treeFolder
}

private final class SidebarNode: NSObject {
    let kind: SidebarNodeKind
    let url: URL?
    var title: String
    var icon: NSImage?
    var symbol: String?
    var serverAlias: String?
    var children: [SidebarNode] = []
    var loaded = false
    var loadTask: Task<([SidebarEntry], String?), Never>?
    var missing = false
    var ejectable = false
    var isSymlink = false
    var error: String?

    init(
        _ title: String,
        url: URL? = nil,
        kind: SidebarNodeKind = .local
    ) {
        self.title = title
        self.url = url
        self.kind = kind
    }
}

private final class SidebarThemeRootView: NSView {
    var onAppearanceChanged: (() -> Void)?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

private final class SidebarRowView: NSTableRowView {
    var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let inset = bounds.insetBy(dx: 6, dy: 1)
        Palette.selected.setFill()
        NSBezierPath(roundedRect: inset, xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius).fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        Palette.sidebar.setFill()
        bounds.intersection(dirtyRect).fill()
        if isHovered && !isSelected {
            let inset = bounds.insetBy(dx: 6, dy: 1)
            Palette.hover.setFill()
            NSBezierPath(roundedRect: inset, xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius).fill()
        }
    }
}

private final class SidebarOutline: NSOutlineView {
    var openRow: ((Int, Bool, Bool) -> Void)?
    var contextMenu: ((Int) -> NSMenu?)?
    var dragFinished: (() -> Void)?
    var lostFocus: (() -> Void)?
    var onRefreshRequested: ((Int) -> Void)?

    /// Accent insertion gap line drawn during internal Favorites reordering.
    var insertionIndex: Int? {
        didSet { if insertionIndex != oldValue { needsDisplay = true } }
    }

    private var hoveredRow = -1

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let hitRow = row(at: pt)
        if !NSApp.isActive, hitRow >= 0, !frameOfOutlineCell(atRow: hitRow).contains(pt), let window {
            // AppKit swallows clicks on drag-enabled outlines when the app/window is inactive;
            // track mouseUp locally so background clicks on Favorites & Quick Access work cleanly.
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
                let current = convert(next.locationInWindow, from: nil)
                if next.type == .leftMouseDragged, hypot(current.x - pt.x, current.y - pt.y) >= 5 {
                    return
                }
                if next.type == .leftMouseUp {
                    if row(at: current) == hitRow {
                        openRow?(hitRow, next.modifierFlags.contains(.command), next.modifierFlags.contains(.shift))
                    }
                    return
                }
            }
            return
        }
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        setHoveredRow(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredRow(-1)
    }

    private func setHoveredRow(_ next: Int) {
        guard next != hoveredRow else { return }
        if hoveredRow >= 0, hoveredRow < numberOfRows, let prev = rowView(atRow: hoveredRow, makeIfNecessary: false) as? SidebarRowView {
            prev.isHovered = false
        }
        hoveredRow = next
        if hoveredRow >= 0, hoveredRow < numberOfRows, let curr = rowView(atRow: hoveredRow, makeIfNecessary: false) as? SidebarRowView {
            curr.isHovered = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let insertion = insertionIndex, numberOfRows > 0 else { return }
        let y: CGFloat
        if insertion <= 0 {
            y = rect(ofRow: 0).minY + 1
        } else if insertion >= numberOfRows {
            y = rect(ofRow: numberOfRows - 1).maxY - 2
        } else {
            y = rect(ofRow: insertion).minY
        }
        Palette.accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 10, y: y - 1, width: max(0, bounds.width - 20), height: 2), xRadius: 1, yRadius: 1).fill()
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { lostFocus?() }
        return result
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        insertionIndex = nil
        dragFinished?()
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        insertionIndex = nil
        dragFinished?()
        super.draggingEnded(sender)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            openRow?(selectedRow, event.modifierFlags.contains(.command), event.modifierFlags.contains(.shift))
            return
        }
        if event.keyCode == 96 { // F5
            onRefreshRequested?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            openRow?(row(at: convert(event.locationInWindow, from: nil)), true, event.modifierFlags.contains(.shift))
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

private final class SidebarCell: NSTableCellView {
    let eject = NSButton()
    var onEject: (() -> Void)?
    private var titleToEject: NSLayoutConstraint!
    private var titleToEdge: NSLayoutConstraint!

    override init(frame: NSRect) {
        super.init(frame: frame)
        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyDown
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        imageView = icon
        textField = label

        eject.image = NSImage(systemSymbolName: "eject", accessibilityDescription: tr("Eject", "추출", "推出", "取り出す"))
        eject.bezelStyle = .inline
        eject.isBordered = false
        eject.target = self
        eject.action = #selector(ejectPressed)
        eject.isHidden = true

        for child in [icon, label, eject] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }

        titleToEject = label.trailingAnchor.constraint(equalTo: eject.leadingAnchor, constant: -4)
        titleToEject.priority = NSLayoutConstraint.Priority(999)
        titleToEdge = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        titleToEdge.priority = NSLayoutConstraint.Priority(999)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),

            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleToEdge,

            eject.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            eject.centerYAnchor.constraint(equalTo: centerYAnchor),
            eject.widthAnchor.constraint(equalToConstant: 20)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setEjectable(_ ejectable: Bool) {
        eject.isHidden = !ejectable
        NSLayoutConstraint.deactivate([titleToEject, titleToEdge])
        (ejectable ? titleToEject : titleToEdge)?.isActive = true
    }

    @objc private func ejectPressed() { onEject?() }
}

/// Drop target container for Favorites header and `+ Pin folder` button so dropping folders
/// onto the header pins them (matching Windows `InitializeFavoriteDrops`).
private final class SidebarPinDropContainer: NSView {
    var onFoldersDropped: (([URL]) -> Void)?
    private var dropHighlighted = false {
        didSet {
            layer?.backgroundColor = dropHighlighted ? Palette.dropHighlight.cgColor : NSColor.clear.cgColor
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Metrics.smallRadius
        registerForDraggedTypes([.fileURL, .folderSplitterRemoteItems])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDrop.readURLs(from: sender.draggingPasteboard)
        let hasFolder = urls.contains { url in
            LocationURL.isSFTP(url) || (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }
        guard hasFolder else { return [] }
        dropHighlighted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dropHighlighted = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropHighlighted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHighlighted = false
        let urls = FileDrop.readURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        onFoldersDropped?(urls)
        return true
    }
}

// MARK: - SidebarViewController (Exact 5-Section Windows v0.10.1 Parity)

/// Exact 5-section Windows-parity Sidebar:
/// 1. Quick access (Home, Desktop, Downloads, Documents, Recent items, Computer, Trash + mounted ejectable volumes)
/// 2. Servers (header `Servers ···` + `+ Add server...`, up to 2 inline server profiles with live status & upload drop)
/// 3. Favorites (collapsible `▾ Favorites`, `+ Pin folder`, `Manage...`, drag-reorder with accent indicator, `sftp://` safe)
/// 4. Saved groups (visible only when ≥1 saved group exists; collapsible pill list up to 6 visible rows scrolling)
/// 5. Folder tree (bottom split, lazy-loaded Home + volumes, skips symlinks with muted tooltip, spring-loading drops)
@MainActor final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSplitViewDelegate {
    weak var navigator: NavigationHandling?

    var showsFolderTree = SettingsStore.shared.settings.showFolderTree {
        didSet { if showsFolderTree != oldValue, isViewLoaded { updateTreeVisibility(animated: true) } }
    }

    // Optional Wave 3 integration callbacks (all default nil with complete built-in fallbacks).
    var onOpenSavedGroup: ((SavedGroup, Bool) -> Void)?
    var onOpenRecentItems: ((OpenDisposition) -> Void)?
    var onOpenServer: ((SftpProfile, OpenDisposition) -> Void)?
    var onShowServersMenu: ((SftpProfile?, NSView) -> Void)?
    var onServerProfileMenu: ((SftpProfile) -> NSMenu?)?
    var onSearchServer: ((String) -> Void)?
    var onTransferToServer: ((SftpProfile, [URL]) -> Void)?

    // Vertical split: top = sections 1..4, bottom = section 5 (Folder tree)
    private let split = NSSplitView()
    private let upperContainer = NSView()
    private let treeContainer = NSView()

    // Section 1: Quick access
    private let quickAccessHeading = NSTextField(labelWithString: "")
    private let quickAccessOutline = SidebarOutline()
    private var quickAccessScroll: NSScrollView!
    private var quickAccessHeightConstraint: NSLayoutConstraint!
    private var quickAccessNodes: [SidebarNode] = []

    // Section 2: Servers
    private let serversSeparator = NSView()
    private let serversSection = SidebarServersSectionView()

    // Section 3: Favorites
    private let favoritesSeparator = NSView()
    private let favoritesDropHeader = SidebarPinDropContainer()
    private let favoritesHeaderButton = SidebarQuietButton(title: "", color: Palette.muted, font: Typography.sectionHeader)
    private let favoritesActionsRow = SidebarPinDropContainer()
    private let pinFolderButton = SidebarQuietButton(title: "", color: Palette.text, font: Typography.list(.medium))
    private let manageFavoritesButton = SidebarQuietButton(title: "", color: Palette.muted, font: Typography.list(.medium), alignment: .right)
    private let favoritesOutline = SidebarOutline()
    private var favoritesScroll: NSScrollView!
    private var favoriteNodes: [SidebarNode] = []

    // Section 4: Saved groups
    private let savedGroupsSection = SidebarSavedGroupsSectionView()

    // Section 5: Folder tree
    private let treeHeaderButton = SidebarQuietButton(title: "", color: Palette.muted, font: Typography.sectionHeader)
    private let tree = SidebarOutline()
    private var treeRoots: [SidebarNode] = []

    // Popover for Recent items
    private var recentPopover: NSPopover?

    // Data & background queues
    private static let volumeQueue = DispatchQueue(label: "FolderSplitter.sidebar-volumes", qos: .utility)
    private static let folderQueue = DispatchQueue(label: "FolderSplitter.sidebar-folders", qos: .userInitiated, attributes: .concurrent)
    private static let favoriteDrag = NSPasteboard.PasteboardType("io.github.hsoo-kim.FolderSplitter.favorite")

    private var activeFolder: URL?
    private var favoriteEntries: [SidebarEntry] = []
    private var externalVolumeEntries: [SidebarEntry] = []
    private var entryCache: [String: SidebarEntry] = [:]
    private var favoriteGeneration = 0
    private var volumeProbeRunning = false
    private var volumeRefreshPending = false
    private var revealGeneration = 0
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var springTask: Task<Void, Never>?
    private var springURL: URL?
    private var savedFraction: CGFloat = 0.62
    private var treeVisibilityGeneration = 0
    private var animatingTree = false
    private var needsSplitLayout = true
    private var hasAppliedSplitLayout = false
    private var applyingSplitLayout = false

    private let rowHeight: CGFloat = 27

    override func loadView() {
        let root = SidebarThemeRootView()
        root.wantsLayer = true
        root.setAccessibilityIdentifier(AccessibilityID.sidebar)
        root.onAppearanceChanged = { [weak self] in self?.applyThemeAndLanguage() }
        view = root

        split.isVertical = false
        split.dividerStyle = .thin
        split.delegate = self
        split.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(split)

        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            split.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        buildUpperSections()
        buildFolderTreeSection()

        split.addArrangedSubview(upperContainer)
        split.addArrangedSubview(treeContainer)

        let fraction = UserDefaults.standard.double(forKey: "sidebarTreeFraction")
        if fraction.isFinite, fraction > 0 { savedFraction = min(0.85, max(0.25, fraction)) }

        let watchedNotifications: [Notification.Name] = [
            .favoritesDidChange,
            .folderHistoryDidChange,
            .savedGroupsDidChange,
            .sftpProfilesDidChange,
            .sftpStateDidChange,
            .settingsDidChange
        ]
        for name in watchedNotifications {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch notification.name {
                    case .favoritesDidChange:
                        self.refreshFavorites()
                    case .folderHistoryDidChange:
                        break
                    case .savedGroupsDidChange:
                        self.savedGroupsSection.reload()
                    case .sftpProfilesDidChange, .sftpStateDidChange:
                        self.serversSection.reload()
                    case .settingsDidChange:
                        let old = notification.userInfo?["old"] as? AppSettings
                        let current = SettingsStore.shared.settings
                        self.showsFolderTree = current.showFolderTree
                        if old?.showHiddenFiles != current.showHiddenFiles {
                            for root in self.treeRoots { root.loaded = false; root.children = [] }
                            self.tree.reloadData()
                        }
                        self.applyThemeAndLanguage()
                        if old?.favoritesExpanded != current.favoritesExpanded {
                            self.updateFavoritesExpandedState()
                        }
                        if old?.language != current.language {
                            self.rebuildQuickAccessNodes()
                            self.refreshFavorites()
                            self.refreshVolumes()
                        }
                    default:
                        break
                    }
                }
            })
        }

        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVolumes() }
            })
        }

        treeRoots = [makeNode(SidebarEntry.cached(FileManager.default.homeDirectoryForCurrentUser), kind: .treeFolder)]
        rebuildQuickAccessNodes()
        refreshFavorites()
        refreshVolumes()
        serversSection.reload()
        savedGroupsSection.reload()
        applyThemeAndLanguage()
        updateFavoritesExpandedState()
        updateTreeVisibility(animated: false)
    }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        springTask?.cancel()
    }

    // MARK: - Section Construction

    private func buildUpperSections() {
        upperContainer.wantsLayer = true

        // Section 1: Quick access
        quickAccessHeading.font = Typography.sectionHeader
        quickAccessScroll = makeOutline(quickAccessOutline, identifier: AccessibilityID.sidebar, supportsReorder: false)

        // Section 2: Servers
        serversSeparator.wantsLayer = true
        serversSection.onOpenServer = { [weak self] profile, disposition in
            self?.handleOpenServer(profile, disposition: disposition)
        }
        serversSection.onShowServersMenu = { [weak self] single, anchor in
            guard let self else { return }
            if let custom = self.onShowServersMenu {
                custom(single, anchor)
                return
            }
            let profiles = AppServices.shared?.sftp?.profiles ?? []
            if profiles.isEmpty {
                self.serversSection.presentAddServer()
                return
            }
            let menu = self.serversSection.buildServersMenu(single: single)
            menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: anchor.bounds.minY), in: anchor)
        }
        serversSection.onProfileMenu = { [weak self] profile in
            self?.onServerProfileMenu?(profile)
        }
        serversSection.onSearchServer = { [weak self] alias in
            self?.onSearchServer?(alias)
        }
        serversSection.onTransferToServer = { [weak self] profile, urls in
            self?.onTransferToServer?(profile, urls)
        }

        // Section 3: Favorites
        favoritesSeparator.wantsLayer = true
        favoritesDropHeader.onFoldersDropped = { [weak self] urls in self?.pinDroppedFolders(urls, at: nil) }
        favoritesHeaderButton.onClick = { [weak self] _ in self?.toggleFavoritesExpanded() }
        favoritesHeaderButton.onContextMenu = { [weak self] in self?.makeManageFavoritesMenu() }
        favoritesHeaderButton.translatesAutoresizingMaskIntoConstraints = false
        favoritesDropHeader.addSubview(favoritesHeaderButton)
        NSLayoutConstraint.activate([
            favoritesHeaderButton.leadingAnchor.constraint(equalTo: favoritesDropHeader.leadingAnchor, constant: 6),
            favoritesHeaderButton.trailingAnchor.constraint(equalTo: favoritesDropHeader.trailingAnchor, constant: -6),
            favoritesHeaderButton.topAnchor.constraint(equalTo: favoritesDropHeader.topAnchor),
            favoritesHeaderButton.bottomAnchor.constraint(equalTo: favoritesDropHeader.bottomAnchor)
        ])

        favoritesActionsRow.onFoldersDropped = { [weak self] urls in self?.pinDroppedFolders(urls, at: nil) }
        pinFolderButton.onClick = { [weak self] _ in self?.pinActiveFolder() }
        manageFavoritesButton.onClick = { [weak self] _ in
            guard let self else { return }
            let menu = self.makeManageFavoritesMenu()
            menu.popUp(
                positioning: nil,
                at: NSPoint(x: self.manageFavoritesButton.bounds.minX, y: self.manageFavoritesButton.bounds.minY),
                in: self.manageFavoritesButton
            )
        }
        for child in [pinFolderButton, manageFavoritesButton] {
            child.translatesAutoresizingMaskIntoConstraints = false
            favoritesActionsRow.addSubview(child)
        }
        NSLayoutConstraint.activate([
            pinFolderButton.leadingAnchor.constraint(equalTo: favoritesActionsRow.leadingAnchor, constant: 6),
            pinFolderButton.topAnchor.constraint(equalTo: favoritesActionsRow.topAnchor),
            pinFolderButton.bottomAnchor.constraint(equalTo: favoritesActionsRow.bottomAnchor),

            manageFavoritesButton.trailingAnchor.constraint(equalTo: favoritesActionsRow.trailingAnchor, constant: -6),
            manageFavoritesButton.topAnchor.constraint(equalTo: favoritesActionsRow.topAnchor),
            manageFavoritesButton.bottomAnchor.constraint(equalTo: favoritesActionsRow.bottomAnchor),
            pinFolderButton.trailingAnchor.constraint(lessThanOrEqualTo: manageFavoritesButton.leadingAnchor, constant: -4)
        ])

        favoritesScroll = makeOutline(favoritesOutline, identifier: "fs.sidebar.favorites", supportsReorder: true)

        // Section 4: Saved groups
        savedGroupsSection.onOpenSavedGroup = { [weak self] group, newWindow in
            self?.handleOpenSavedGroup(group, newWindow: newWindow)
        }
        savedGroupsSection.onOpenGroupPathsAsTabs = { [weak self] urls, activate in
            self?.openGroupPathsAsTabs(urls, activateFirst: activate)
        }
        savedGroupsSection.onHeightChanged = { [weak self] in
            self?.updateQuickAccessHeight()
        }

        let subviews: [NSView] = [
            quickAccessHeading, quickAccessScroll,
            serversSeparator, serversSection,
            favoritesSeparator, favoritesDropHeader, favoritesActionsRow, favoritesScroll,
            savedGroupsSection
        ]
        for child in subviews {
            child.translatesAutoresizingMaskIntoConstraints = false
            upperContainer.addSubview(child)
        }

        quickAccessHeightConstraint = quickAccessScroll.heightAnchor.constraint(equalToConstant: rowHeight * 7)
        quickAccessHeightConstraint.priority = NSLayoutConstraint.Priority(999)

        let favoritesBottom = favoritesScroll.bottomAnchor.constraint(equalTo: savedGroupsSection.topAnchor, constant: -2)
        favoritesBottom.priority = NSLayoutConstraint.Priority(999)

        NSLayoutConstraint.activate([
            quickAccessHeading.topAnchor.constraint(equalTo: upperContainer.topAnchor, constant: 8),
            quickAccessHeading.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor, constant: 12),
            quickAccessHeading.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor, constant: -10),
            quickAccessHeading.heightAnchor.constraint(equalToConstant: 20),

            quickAccessScroll.topAnchor.constraint(equalTo: quickAccessHeading.bottomAnchor, constant: 2),
            quickAccessScroll.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor),
            quickAccessScroll.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor),
            quickAccessHeightConstraint,

            serversSeparator.topAnchor.constraint(equalTo: quickAccessScroll.bottomAnchor, constant: 4),
            serversSeparator.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor, constant: 8),
            serversSeparator.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor, constant: -8),
            serversSeparator.heightAnchor.constraint(equalToConstant: 1),

            serversSection.topAnchor.constraint(equalTo: serversSeparator.bottomAnchor, constant: 2),
            serversSection.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor),
            serversSection.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor),

            favoritesSeparator.topAnchor.constraint(equalTo: serversSection.bottomAnchor, constant: 4),
            favoritesSeparator.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor, constant: 8),
            favoritesSeparator.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor, constant: -8),
            favoritesSeparator.heightAnchor.constraint(equalToConstant: 1),

            favoritesDropHeader.topAnchor.constraint(equalTo: favoritesSeparator.bottomAnchor, constant: 2),
            favoritesDropHeader.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor),
            favoritesDropHeader.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor),
            favoritesDropHeader.heightAnchor.constraint(equalToConstant: 26),

            favoritesActionsRow.topAnchor.constraint(equalTo: favoritesDropHeader.bottomAnchor, constant: 1),
            favoritesActionsRow.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor),
            favoritesActionsRow.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor),
            favoritesActionsRow.heightAnchor.constraint(equalToConstant: 24),

            favoritesScroll.topAnchor.constraint(equalTo: favoritesActionsRow.bottomAnchor, constant: 2),
            favoritesScroll.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor),
            favoritesScroll.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor),
            favoritesBottom,

            savedGroupsSection.leadingAnchor.constraint(equalTo: upperContainer.leadingAnchor),
            savedGroupsSection.trailingAnchor.constraint(equalTo: upperContainer.trailingAnchor),
            savedGroupsSection.bottomAnchor.constraint(equalTo: upperContainer.bottomAnchor)
        ])
    }

    private func buildFolderTreeSection() {
        treeContainer.wantsLayer = true
        let treeScroll = makeOutline(tree, identifier: AccessibilityID.folderTree, supportsReorder: false)

        treeHeaderButton.onClick = { _ in
            SettingsStore.shared.update { $0.showFolderTree = false }
        }
        treeHeaderButton.translatesAutoresizingMaskIntoConstraints = false
        treeScroll.translatesAutoresizingMaskIntoConstraints = false
        treeContainer.addSubview(treeHeaderButton)
        treeContainer.addSubview(treeScroll)

        let treeBottom = treeScroll.bottomAnchor.constraint(equalTo: treeContainer.bottomAnchor)
        treeBottom.priority = NSLayoutConstraint.Priority(999)

        NSLayoutConstraint.activate([
            treeHeaderButton.topAnchor.constraint(equalTo: treeContainer.topAnchor, constant: 4),
            treeHeaderButton.leadingAnchor.constraint(equalTo: treeContainer.leadingAnchor, constant: 6),
            treeHeaderButton.trailingAnchor.constraint(equalTo: treeContainer.trailingAnchor, constant: -6),
            treeHeaderButton.heightAnchor.constraint(equalToConstant: 26),

            treeScroll.topAnchor.constraint(equalTo: treeHeaderButton.bottomAnchor, constant: 2),
            treeScroll.leadingAnchor.constraint(equalTo: treeContainer.leadingAnchor),
            treeScroll.trailingAnchor.constraint(equalTo: treeContainer.trailingAnchor),
            treeBottom
        ])
    }

    private func makeOutline(_ outline: SidebarOutline, identifier: String, supportsReorder: Bool) -> NSScrollView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.rowHeight = rowHeight
        outline.indentationPerLevel = outline === tree ? 14 : 0
        outline.floatsGroupRows = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(outlineClicked(_:))
        outline.setAccessibilityIdentifier(identifier)

        outline.openRow = { [weak self, weak outline] row, newTab, activate in
            guard let self, let outline else { return }
            self.open(row: row, in: outline, newTab: newTab, activateTab: activate)
        }
        outline.contextMenu = { [weak self, weak outline] row in
            guard let self, let outline, let node = outline.item(atRow: row) as? SidebarNode else { return nil }
            return self.makeContextMenu(for: node, in: outline)
        }
        outline.dragFinished = { [weak self] in self?.cancelSpring() }
        outline.lostFocus = { [weak self] in self?.synchronizeSelection() }
        outline.onRefreshRequested = { [weak self, weak outline] row in
            guard let self, let outline, outline === self.tree,
                  let node = outline.item(atRow: row) as? SidebarNode else { return }
            self.refreshTreeNode(node)
        }

        var types: [NSPasteboard.PasteboardType] = [.fileURL, .folderSplitterRemoteItems]
        if supportsReorder { types.append(Self.favoriteDrag) }
        outline.registerForDraggedTypes(types)
        outline.setDraggingSourceOperationMask(.move, forLocal: true)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = outline
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        return scroll
    }

    // MARK: - Layout & Split Management

    override func viewDidLayout() {
        super.viewDidLayout()
        updateQuickAccessHeight()
        guard !animatingTree, needsSplitLayout || !showsFolderTree else { return }
        applySplitLayout()
    }

    private func updateQuickAccessHeight() {
        let count = CGFloat(max(1, quickAccessNodes.count))
        let natural = count * rowHeight
        let available = upperContainer.bounds.height
        let cap: CGFloat = available > 0 ? max(rowHeight * 4, min(rowHeight * 9, floor(available * 0.44))) : rowHeight * 7
        let target = min(natural, cap)
        if abs(quickAccessHeightConstraint.constant - target) > 0.5 {
            quickAccessHeightConstraint.constant = target
        }
    }

    private func applySplitLayout() {
        guard split.bounds.height > 0, !applyingSplitLayout else { return }
        applyingSplitLayout = true
        treeContainer.isHidden = !showsFolderTree
        split.adjustSubviews()
        if showsFolderTree {
            split.setPosition(split.bounds.height * savedFraction, ofDividerAt: 0)
        } else {
            split.subviews[0].frame = split.bounds
        }
        needsSplitLayout = false
        hasAppliedSplitLayout = true
        applyingSplitLayout = false
    }

    private func updateTreeVisibility(animated: Bool) {
        treeVisibilityGeneration += 1
        let generation = treeVisibilityGeneration
        needsSplitLayout = true
        updateTreeHeaderTitle()
        guard animated, !Motion.reduceMotion, hasAppliedSplitLayout, split.bounds.height > 0 else {
            animatingTree = false
            treeContainer.isHidden = !showsFolderTree
            treeContainer.alphaValue = 1
            view.needsLayout = true
            if showsFolderTree { revealActiveFolder() }
            return
        }
        animatingTree = true
        treeContainer.isHidden = false
        let height = split.bounds.height
        let upperHeight = showsFolderTree ? height * savedFraction : height
        let divider = split.dividerThickness
        let upper = NSRect(x: 0, y: 0, width: split.bounds.width, height: upperHeight)
        let lower = NSRect(x: 0, y: upperHeight + divider, width: split.bounds.width, height: max(0, height - upperHeight - divider))
        Motion.animate {
            self.split.subviews[0].animator().frame = upper
            self.treeContainer.animator().frame = lower
            self.treeContainer.animator().alphaValue = self.showsFolderTree ? 1 : 0
        } completion: { [weak self] in
            guard let self, generation == self.treeVisibilityGeneration else { return }
            self.animatingTree = false
            self.treeContainer.alphaValue = 1
            self.applySplitLayout()
        }
        if showsFolderTree { revealActiveFolder() }
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        updateQuickAccessHeight()
        guard showsFolderTree, hasAppliedSplitLayout, !needsSplitLayout, !applyingSplitLayout, !animatingTree, split.bounds.height > 0 else { return }
        let fraction = split.subviews[0].frame.height / split.bounds.height
        if fraction >= 0.25 && fraction <= 0.85 {
            savedFraction = fraction
            UserDefaults.standard.set(Double(fraction), forKey: "sidebarTreeFraction")
        }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { 160 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { max(160, splitView.bounds.height - 110) }

    // MARK: - Section 1: Quick Access Data

    private func rebuildQuickAccessNodes() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL
        let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first?.standardizedFileURL
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first?.standardizedFileURL
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first?.standardizedFileURL
        let computer = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        let trash = home.appendingPathComponent(".Trash", isDirectory: true).standardizedFileURL

        var nodes: [SidebarNode] = []

        func appendLocal(_ url: URL?, title: String, symbol: String) {
            guard let url else { return }
            let node = SidebarNode(title, url: url, kind: .local)
            node.symbol = symbol
            node.icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            nodes.append(node)
        }

        appendLocal(home, title: uiText("Home"), symbol: "house")
        appendLocal(desktop, title: uiText("Desktop"), symbol: "menubar.dock.rectangle")
        appendLocal(downloads, title: uiText("Downloads"), symbol: "arrow.down.circle")
        appendLocal(documents, title: uiText("Documents"), symbol: "doc")

        let recentNode = SidebarNode(uiText("Recent items"), url: nil, kind: .recentItems)
        recentNode.symbol = "clock"
        recentNode.icon = NSImage(systemSymbolName: "clock", accessibilityDescription: uiText("Recent items"))
        nodes.append(recentNode)

        appendLocal(computer, title: uiText("Computer"), symbol: "desktopcomputer")
        appendLocal(trash, title: tr("Trash", "휴지통", "废纸篓", "ゴミ箱"), symbol: "trash")

        // Append mounted external/ejectable volumes (with eject button!)
        for entry in externalVolumeEntries {
            nodes.append(makeNode(entry, kind: .local))
        }

        quickAccessNodes = nodes
        quickAccessOutline.reloadData()
        updateQuickAccessHeight()
        synchronizeSelection()
    }

    // MARK: - Section 3: Favorites Data & Actions

    private func refreshFavorites() {
        favoriteGeneration += 1
        let generation = favoriteGeneration
        let favorites = AppServices.shared.favorites.favorites
        favoriteEntries = favorites.map { url in
            let key = SidebarFavoritesSupport.canonicalKey(for: url)
            return entryCache[key] ?? SidebarEntry.cached(url)
        }
        rebuildFavoriteNodes()

        Self.folderQueue.async { [weak self] in
            // SidebarEntry.read checks LocationURL.isSFTP first and NEVER touches FileManager for sftp://!
            let entries = favorites.map { SidebarEntry.read($0) }
            DispatchQueue.main.async {
                guard let self, generation == self.favoriteGeneration else { return }
                self.favoriteEntries = entries
                for entry in entries {
                    self.entryCache[SidebarFavoritesSupport.canonicalKey(for: entry.url)] = entry
                }
                self.rebuildFavoriteNodes()
            }
        }
    }

    private func rebuildFavoriteNodes() {
        favoriteNodes = favoriteEntries.map { entry in
            makeNode(entry, kind: entry.isRemote ? .remoteFavorite : .local)
        }
        favoritesOutline.reloadData()
        synchronizeSelection()
    }

    private func toggleFavoritesExpanded() {
        SettingsStore.shared.update { $0.favoritesExpanded.toggle() }
        updateFavoritesExpandedState()
    }

    private func updateFavoritesExpandedState() {
        let expanded = SettingsStore.shared.settings.favoritesExpanded
        favoritesHeaderButton.update(
            title: (expanded ? "▾ " : "▸ ") + uiText("Favorites"),
            color: Palette.muted,
            font: Typography.sectionHeader
        )
        favoritesHeaderButton.toolTip = uiText("Collapse / expand favorites")
        favoritesHeaderButton.setAccessibilityLabel(expanded ? "Collapse favorites" : "Expand favorites")
        favoritesScroll.isHidden = !expanded
    }

    private func pinActiveFolder() {
        guard let active = activeFolder else { return }
        AppServices.shared.favorites.add(active, at: nil)
        if !SettingsStore.shared.settings.favoritesExpanded {
            SettingsStore.shared.update { $0.favoritesExpanded = true }
            updateFavoritesExpandedState()
        }
    }

    private func makeManageFavoritesMenu() -> NSMenu {
        let menu = NSMenu()
        let hasFavorites = !AppServices.shared.favorites.favorites.isEmpty

        let importFinder = NSMenuItem(
            title: tr("Import from Finder", "Finder에서 가져오기", "从访达导入", "Finder からインポート"),
            action: #selector(menuImportFromFinder),
            keyEquivalent: ""
        )
        importFinder.target = self
        menu.addItem(importFinder)

        let importJSON = NSMenuItem(
            title: tr("Import…", "가져오기…", "导入…", "インポート…"),
            action: #selector(menuImportJSON),
            keyEquivalent: ""
        )
        importJSON.target = self
        menu.addItem(importJSON)

        let exportJSON = NSMenuItem(
            title: tr("Export…", "내보내기…", "导出…", "エクスポート…"),
            action: #selector(menuExportJSON),
            keyEquivalent: ""
        )
        exportJSON.target = self
        exportJSON.isEnabled = hasFavorites
        menu.addItem(exportJSON)

        menu.addItem(.separator())

        let removeAll = NSMenuItem(
            title: uiText("Remove all favorites"),
            action: #selector(menuRemoveAllFavorites),
            keyEquivalent: ""
        )
        removeAll.target = self
        removeAll.isEnabled = hasFavorites
        menu.addItem(removeAll)

        let restore = NSMenuItem(
            title: uiText("Restore favorites..."),
            action: #selector(menuRestoreFavorites),
            keyEquivalent: ""
        )
        restore.target = self
        menu.addItem(restore)

        return menu
    }

    @objc private func menuImportFromFinder() {
        Task { [weak self] in
            let paths = await SidebarFavoritesSupport.readFinderFavorites()
            let added = AppServices.shared.favorites.importPaths(paths)
            guard let self else { return }
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = tr(
                "Imported \(added) favorites from Finder.",
                "Finder에서 즐겨찾기 \(added)개를 가져왔습니다.",
                "已从访达导入 \(added) 个收藏。",
                "Finder からお気に入りを \(added) 件インポートしました。"
            )
            if let window = self.view.window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
        }
    }

    @objc private func menuImportJSON() {
        SidebarFavoritesSupport.presentImportJSON(in: view.window)
    }

    @objc private func menuExportJSON() {
        SidebarFavoritesSupport.presentExportJSON(in: view.window)
    }

    @objc private func menuRemoveAllFavorites() {
        let count = AppServices.shared.favorites.favorites.count
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = uiText("Remove all favorites")
        alert.informativeText = tr(
            "Remove all \(count) favorites from the sidebar? You can restore them later from Restore favorites.",
            "사이드바에서 즐겨찾기 \(count)개를 모두 제거할까요? 나중에 즐겨찾기 복원에서 되돌릴 수 있습니다.",
            "从侧边栏移除全部 \(count) 个收藏？您可以稍后从“恢复收藏”中还原。",
            "サイドバーから \(count) 件のお気に入りをすべて削除しますか？後から「お気に入りを復元」で戻せます。"
        )
        alert.addButton(withTitle: uiText("Remove all favorites"))
        alert.addButton(withTitle: uiText("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        AppServices.shared.favorites.removeAll()
    }

    @objc private func menuRestoreFavorites() {
        guard let window = view.window else { return }
        if let present = UIHooks.presentRestoreFavorites {
            present(window)
        } else {
            SidebarFavoritesSupport.presentFallbackRestoreFavorites(in: window)
        }
    }

    private func pinDroppedFolders(_ urls: [URL], at index: Int?) {
        Task {
            let folders = await Task.detached(priority: .userInitiated) { () -> [URL] in
                urls.filter { url in
                    if LocationURL.isSFTP(url) { return true }
                    return (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                }
            }.value
            guard !folders.isEmpty else { return }
            for (offset, folder) in folders.enumerated() {
                let targetIndex = index.map { $0 + offset }
                AppServices.shared.favorites.add(folder, at: targetIndex)
            }
            if !SettingsStore.shared.settings.favoritesExpanded {
                SettingsStore.shared.update { $0.favoritesExpanded = true }
                updateFavoritesExpandedState()
            }
        }
    }

    // MARK: - Section 2 & 4 Action Handlers

    private func handleOpenServer(_ profile: SftpProfile, disposition: OpenDisposition) {
        if let onOpenServer {
            onOpenServer(profile, disposition)
            return
        }
        let sftp = AppServices.shared?.sftp
        let path = sftp?.rootPath(for: profile.alias)
            ?? (profile.startPath.hasPrefix("/") ? profile.startPath : "/")
        if let url = LocationURL.sftpURL(alias: profile.alias, posixPath: path) {
            navigator?.open(url, disposition: disposition)
        }
    }

    private func handleOpenSavedGroup(_ group: SavedGroup, newWindow: Bool) {
        if let onOpenSavedGroup {
            onOpenSavedGroup(group, newWindow)
            return
        }
        let urls = group.paths.compactMap { LocationURL.parse($0) }
        guard let first = urls.first else { return }
        if newWindow {
            navigator?.open(first, disposition: .newWindow)
        } else {
            openGroupPathsAsTabs(urls, activateFirst: true)
        }
    }

    private func openGroupPathsAsTabs(_ urls: [URL], activateFirst: Bool) {
        for (idx, url) in urls.enumerated() {
            navigator?.open(url, disposition: .newTab(activate: activateFirst && idx == 0))
        }
    }

    // MARK: - Volumes & Folder Tree (Section 5)

    private func refreshVolumes() {
        guard !volumeProbeRunning else { volumeRefreshPending = true; return }
        volumeProbeRunning = true

        Self.volumeQueue.async { [weak self] in
            let fm = FileManager.default
            let volumes = fm.mountedVolumeURLs(
                includingResourceValuesForKeys: [.localizedNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey],
                options: .skipHiddenVolumes
            ) ?? []
            let volumeEntries = volumes.map { SidebarEntry.read($0, isLocation: true) }
            let external = volumeEntries.filter { $0.ejectable && $0.url.path != "/" }
            let homeEntry = SidebarEntry.read(fm.homeDirectoryForCurrentUser)
            let treeRootEntries = [homeEntry] + volumeEntries.filter { $0.url.standardizedFileURL != homeEntry.url.standardizedFileURL }

            DispatchQueue.main.async {
                guard let self else { return }
                self.volumeProbeRunning = false
                self.externalVolumeEntries = external
                for entry in volumeEntries + treeRootEntries {
                    self.entryCache[SidebarFavoritesSupport.canonicalKey(for: entry.url)] = entry
                }
                self.treeRoots = treeRootEntries.map { self.makeNode($0, kind: .treeFolder) }
                self.tree.reloadData()
                self.rebuildQuickAccessNodes()
                self.revealActiveFolder()
                if self.volumeRefreshPending {
                    self.volumeRefreshPending = false
                    self.refreshVolumes()
                }
            }
        }
    }

    private func makeNode(_ entry: SidebarEntry, kind: SidebarNodeKind) -> SidebarNode {
        let node = SidebarNode(entry.title, url: entry.url, kind: kind)
        node.symbol = entry.symbol
        node.serverAlias = entry.serverAlias
        if entry.isRemote, let alias = entry.serverAlias {
            node.icon = SidebarBadgeIcon.image(for: alias)
        } else if let symbol = entry.symbol {
            node.icon = NSImage(systemSymbolName: symbol, accessibilityDescription: entry.title) ?? entry.icon
        } else {
            node.icon = entry.icon
        }
        node.missing = entry.missing
        node.ejectable = entry.ejectable
        node.isSymlink = entry.isSymlink
        if entry.isSymlink {
            node.loaded = true
            node.error = uiText("Folder link (expand disabled)")
        }
        return node
    }

    func followActiveFolder(_ url: URL?) {
        activeFolder = url.map(LocationURL.normalize(_:))
        guard isViewLoaded else { return }
        synchronizeSelection()
        revealActiveFolder()
    }

    private func synchronizeSelection() {
        for outline in [quickAccessOutline, favoritesOutline, tree] {
            let matchingRow = (0..<outline.numberOfRows).first { row in
                guard let node = outline.item(atRow: row) as? SidebarNode,
                      let active = activeFolder else { return false }
                if node.kind == .recentItems {
                    return RecentItemsReader.isRecentLocation(active)
                }
                guard let url = node.url else { return false }
                return LocationURL.sameLocation(url, active)
            }
            if let matchingRow {
                outline.selectRowIndexes(IndexSet(integer: matchingRow), byExtendingSelection: false)
            } else {
                outline.deselectAll(nil)
            }
        }
    }

    private func revealActiveFolder() {
        revealGeneration += 1
        let generation = revealGeneration
        guard showsFolderTree, let target = activeFolder, LocationURL.isLocal(target) else { return }
        guard let root = treeRoots
            .filter({ $0.url.map { sidebarContains(target, in: $0) } ?? false })
            .max(by: { ($0.url?.path.count ?? 0) < ($1.url?.path.count ?? 0) }) else { return }

        Task { [weak self] in
            guard let self else { return }
            var node = root
            while let nodeURL = node.url,
                  PathText.nfc(nodeURL.standardizedFileURL.path) != PathText.nfc(target.standardizedFileURL.path) {
                guard generation == self.revealGeneration else { return }
                // Never expand through a symlink folder (prevents cycles, matches Windows FolderTree.cs).
                if node.isSymlink { break }
                await self.loadChildren(node)
                guard generation == self.revealGeneration else { return }
                self.tree.expandItem(node)
                if !node.children.contains(where: { $0.url.map { sidebarContains(target, in: $0) } ?? false }) {
                    node.loaded = false
                    await self.loadChildren(node)
                    guard generation == self.revealGeneration else { return }
                    self.tree.expandItem(node)
                }
                guard let next = node.children.first(where: { $0.url.map { sidebarContains(target, in: $0) } ?? false }) else { break }
                node = next
            }
            guard generation == self.revealGeneration else { return }
            self.synchronizeSelection()
            let row = self.tree.row(forItem: node)
            if row >= 0 { self.tree.scrollRowToVisible(row) }
        }
    }

    private func loadChildren(_ node: SidebarNode) async {
        guard !node.loaded, let url = node.url, LocationURL.isLocal(url) else { return }
        if node.isSymlink {
            node.loaded = true
            node.children = []
            node.error = uiText("Folder link (expand disabled)")
            return
        }
        let hidden = SettingsStore.shared.settings.showHiddenFiles
        let task = node.loadTask ?? Task { () -> ([SidebarEntry], String?) in
            await withCheckedContinuation { continuation in
                Self.folderQueue.async {
                    // Check if node itself became a symlink before recursing.
                    if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                        continuation.resume(returning: ([], uiText("Folder link (expand disabled)")))
                        return
                    }
                    do {
                        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .localizedNameKey]
                        let urls = try FileManager.default.contentsOfDirectory(
                            at: url,
                            includingPropertiesForKeys: keys,
                            options: hidden ? [] : [.skipsHiddenFiles]
                        )
                        var folders: [SidebarEntry] = []
                        for child in urls {
                            let vals = try? child.resourceValues(forKeys: Set(keys))
                            let isLink = vals?.isSymbolicLink == true
                            if isLink {
                                // Include folder symlinks as non-expandable items (openable, never recursed).
                                let resolved = child.resolvingSymlinksInPath()
                                let targetVals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                                if targetVals?.isDirectory == true && targetVals?.isPackage != true {
                                    folders.append(SidebarEntry.read(child))
                                }
                            } else if vals?.isDirectory == true && vals?.isPackage != true {
                                folders.append(SidebarEntry.read(child))
                            }
                        }
                        folders.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                        continuation.resume(returning: (folders, nil))
                    } catch let err as NSError {
                        let msg: String
                        if err.domain == NSCocoaErrorDomain && (err.code == NSFileReadNoPermissionError || err.code == NSFileNoSuchFileError) {
                            msg = err.code == NSFileReadNoPermissionError
                                ? uiText("Access denied")
                                : uiText("Folder no longer exists")
                        } else {
                            msg = err.localizedDescription
                        }
                        continuation.resume(returning: ([], msg))
                    }
                }
            }
        }
        node.loadTask = task
        let result = await task.value
        guard !node.loaded else { return }
        node.children = result.0.map { makeNode($0, kind: .treeFolder) }
        node.error = result.1
        node.loaded = true
        node.loadTask = nil
        tree.reloadItem(node, reloadChildren: true)
    }

    private func refreshTreeNode(_ node: SidebarNode) {
        guard !node.isSymlink else { return }
        node.loadTask?.cancel()
        node.loadTask = nil
        node.loaded = false
        node.children = []
        node.error = nil
        Task { [weak self] in
            guard let self else { return }
            await self.loadChildren(node)
            self.tree.expandItem(node)
        }
    }

    // MARK: - NSOutlineViewDataSource & Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? SidebarNode { return node.children.count }
        if outlineView === quickAccessOutline { return quickAccessNodes.count }
        if outlineView === favoritesOutline { return favoriteNodes.count }
        return treeRoots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? SidebarNode { return node.children[index] }
        if outlineView === quickAccessOutline { return quickAccessNodes[index] }
        if outlineView === favoritesOutline { return favoriteNodes[index] }
        return treeRoots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard outlineView === tree, let node = item as? SidebarNode else { return false }
        if node.isSymlink { return false }
        return !node.loaded || !node.children.isEmpty
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard notification.object as? NSOutlineView === tree,
              let node = notification.userInfo?["NSObject"] as? SidebarNode else { return }
        guard !node.isSymlink else { return }
        Task { await loadChildren(node) }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is SidebarNode
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        SidebarRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let cell = SidebarCell()
        let isSelected = outlineView.row(forItem: item) == outlineView.selectedRow && outlineView.selectedRow >= 0

        cell.textField?.stringValue = node.title
        cell.textField?.font = Typography.list(SettingsStore.shared.settings.textSize)

        if node.missing || node.isSymlink {
            cell.textField?.textColor = Palette.muted
            cell.imageView?.alphaValue = 0.55
        } else {
            cell.textField?.textColor = isSelected ? Palette.accent : Palette.text
            cell.imageView?.alphaValue = 1.0
        }

        if node.kind == .remoteFavorite, let alias = node.serverAlias {
            cell.imageView?.image = SidebarBadgeIcon.image(for: alias)
            cell.imageView?.contentTintColor = nil
        } else {
            cell.imageView?.image = node.icon
            cell.imageView?.contentTintColor = (node.symbol != nil) ? (isSelected ? Palette.accent : Palette.muted) : nil
        }

        if node.isSymlink {
            cell.toolTip = uiText("Folder link (expand disabled)")
        } else if node.missing {
            cell.toolTip = tr("This folder is no longer available.", "이 폴더를 더 이상 사용할 수 없습니다.", "此文件夹已不可用。", "このフォルダーは使用できません。")
        } else if let error = node.error {
            cell.toolTip = error
        } else if let url = node.url {
            cell.toolTip = LocationURL.abbreviated(url)
        } else {
            cell.toolTip = node.title
        }

        cell.setEjectable(node.ejectable)
        cell.eject.contentTintColor = Palette.muted
        cell.onEject = { [weak self, weak node] in
            if let url = node?.url { self?.eject(url) }
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard let outline = notification.object as? NSOutlineView else { return }
        for row in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? SidebarNode,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell else { continue }
            let selected = outline.isRowSelected(row)
            if !node.missing && !node.isSymlink {
                cell.textField?.textColor = selected ? Palette.accent : Palette.text
                if node.symbol != nil {
                    cell.imageView?.contentTintColor = selected ? Palette.accent : Palette.muted
                }
            }
        }
    }

    // MARK: - Clicks & Context Menus

    @objc private func outlineClicked(_ sender: NSOutlineView) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        open(row: sender.clickedRow, in: sender, newTab: flags.contains(.command), activateTab: flags.contains(.shift))
    }

    private func open(row: Int, in outline: NSOutlineView, newTab: Bool, activateTab: Bool) {
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode, !node.missing else { return }
        let disposition: OpenDisposition = newTab ? .newTab(activate: activateTab) : .current

        if node.kind == .recentItems {
            let recentDisposition: OpenDisposition = newTab ? .newTab(activate: activateTab) : .current
            if let onOpenRecentItems {
                onOpenRecentItems(recentDisposition)
            } else {
                navigator?.open(RecentItemsReader.locationURL, disposition: recentDisposition)
            }
            synchronizeSelection()
            return
        }

        guard let url = node.url else { return }
        navigator?.open(url, disposition: disposition)
        synchronizeSelection()
    }

    private func showRecentItemsPopover(at row: Int, in outline: NSOutlineView) {
        recentPopover?.close()
        let controller = SidebarRecentItemsPopoverController()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        controller.onOpen = { [weak self] url, disposition in
            self?.navigator?.open(url, disposition: disposition)
        }
        controller.onClose = { [weak popover] in
            popover?.close()
        }
        recentPopover = popover
        let rect = outline.rect(ofRow: row)
        popover.show(relativeTo: rect, of: outline, preferredEdge: .maxX)
    }

    private func makeContextMenu(for node: SidebarNode, in outline: NSOutlineView) -> NSMenu? {
        if node.kind == .recentItems {
            let menu = NSMenu()
            let openItem = NSMenuItem(title: uiText("Open"), action: #selector(menuOpenRecentItems), keyEquivalent: "")
            openItem.target = self
            menu.addItem(openItem)
            let newTabItem = NSMenuItem(title: uiText("Open in new tab"), action: #selector(menuOpenRecentItemsNewTab), keyEquivalent: "")
            newTabItem.target = self
            menu.addItem(newTabItem)
            let otherPaneItem = NSMenuItem(title: tr("Open in other pane", "다른 영역에서 열기", "在另一个窗格中打开", "別のペインで開く"), action: #selector(menuOpenRecentItemsOtherPane), keyEquivalent: "")
            otherPaneItem.target = self
            menu.addItem(otherPaneItem)
            let newWindowItem = NSMenuItem(title: uiText("Open in new window"), action: #selector(menuOpenRecentItemsNewWindow), keyEquivalent: "")
            newWindowItem.target = self
            menu.addItem(newWindowItem)
            menu.addItem(.separator())
            let clearItem = NSMenuItem(title: uiText("Forget frequently opened folders"), action: #selector(menuClearRecents), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
            return menu
        }

        guard let url = node.url else { return nil }
        let isRemote = LocationURL.isSFTP(url)
        let menu = NSMenu()

        func add(_ title: String, _ selector: Selector, object: Any = url, to targetMenu: NSMenu = menu) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            item.representedObject = object
            item.isEnabled = !node.missing
            targetMenu.addItem(item)
        }

        if outline === tree {
            add(uiText("Open in current pane"), #selector(openCurrent(_:)))
        }
        add(uiText("Open in new tab"), #selector(openTab(_:)))
        add(tr("Open in other pane", "다른 영역에서 열기", "在另一个窗格中打开", "別のペインで開く"), #selector(openOther(_:)))

        let splitItem = NSMenuItem(title: uiText("Open in new pane"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        add(uiText("Right"), #selector(openRight(_:)), to: submenu)
        add(uiText("Bottom"), #selector(openBelow(_:)), to: submenu)
        splitItem.submenu = submenu
        menu.addItem(splitItem)

        if !isRemote {
            menu.addItem(.separator())
            add(uiText("Show in Finder"), #selector(showFinder(_:)))
        }

        if outline === favoritesOutline || AppServices.shared.favorites.contains(url) {
            menu.addItem(.separator())
            let removeItem = NSMenuItem(title: uiText("Remove favorite"), action: #selector(removeFavorite(_:)), keyEquivalent: "")
            removeItem.target = self
            removeItem.representedObject = url
            menu.addItem(removeItem)
        }

        if outline === tree {
            menu.addItem(.separator())
            let refreshItem = NSMenuItem(title: uiText("Refresh"), action: #selector(refreshTreeMenuItem(_:)), keyEquivalent: "")
            refreshItem.target = self
            refreshItem.representedObject = node
            menu.addItem(refreshItem)
        }

        return menu
    }

    @objc private func menuOpenRecentItems() {
        openRecentItems(disposition: .current)
    }

    @objc private func menuOpenRecentItemsNewTab() {
        openRecentItems(disposition: .newTab(activate: true))
    }

    @objc private func menuOpenRecentItemsOtherPane() {
        openRecentItems(disposition: .otherPane)
    }

    @objc private func menuOpenRecentItemsNewWindow() {
        openRecentItems(disposition: .newWindow)
    }

    private func openRecentItems(disposition: OpenDisposition) {
        if let onOpenRecentItems {
            onOpenRecentItems(disposition)
        } else {
            navigator?.open(RecentItemsReader.locationURL, disposition: disposition)
        }
        synchronizeSelection()
    }

    @objc private func menuClearRecents() {
        AppServices.shared.history.forgetAll()
    }

    @objc private func openCurrent(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { navigator?.open(url, disposition: .current) }
    }

    @objc private func openTab(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { navigator?.open(url, disposition: .newTab(activate: true)) }
    }

    @objc private func openOther(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { navigator?.open(url, disposition: .otherPane) }
    }

    @objc private func openRight(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { navigator?.open(url, disposition: .newPane(.right)) }
    }

    @objc private func openBelow(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { navigator?.open(url, disposition: .newPane(.bottom)) }
    }

    @objc private func showFinder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, LocationURL.isLocal(url) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), configuration: configuration) { _, error in
            if let error { Task { @MainActor in NSAlert(error: error).runModal() } }
        }
    }

    @objc private func removeFavorite(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { AppServices.shared.favorites.remove(url) }
    }

    @objc private func refreshTreeMenuItem(_ sender: NSMenuItem) {
        if let node = sender.representedObject as? SidebarNode { refreshTreeNode(node) }
    }

    private func eject(_ url: URL) {
        Task {
            let error = await Task.detached { () -> String? in
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: url); return nil }
                catch { return error.localizedDescription }
            }.value
            if let error {
                let alert = NSAlert()
                alert.messageText = tr("The disk could not be ejected.", "디스크를 추출할 수 없습니다.", "无法推出磁盘。", "ディスクを取り出せませんでした。")
                alert.informativeText = error
                alert.runModal()
            }
        }
    }

    // MARK: - Drag & Drop (Favorites Reorder, Folder Pin, File Transfer + Spring-Loading)

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard outlineView === favoritesOutline,
              let node = item as? SidebarNode,
              let url = node.url else { return nil }
        // Favorites are app-private reorder references, never file transfer sources.
        let writer = NSPasteboardItem()
        writer.setString(LocationURL.serialize(url), forType: Self.favoriteDrag)
        return writer
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        // 1. Internal Favorite Reordering (accent insertion line)
        if info.draggingPasteboard.availableType(from: [Self.favoriteDrag]) != nil {
            cancelSpring()
            guard outlineView === favoritesOutline, item == nil else {
                favoritesOutline.insertionIndex = nil
                return []
            }
            let clamped = index >= 0 ? min(index, favoriteNodes.count) : favoriteNodes.count
            outlineView.setDropItem(nil, dropChildIndex: clamped)
            favoritesOutline.insertionIndex = clamped
            return .move
        }

        favoritesOutline.insertionIndex = nil
        let urls = FileDrop.readURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { cancelSpring(); return [] }

        // 2. Dropping between Favorites rows -> pin folders to Favorites (ignore non-folder files)
        if outlineView === favoritesOutline && item == nil {
            cancelSpring()
            let hasFolder = urls.contains { url in
                LocationURL.isSFTP(url) || (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }
            guard hasFolder else {
                favoritesOutline.insertionIndex = nil
                return []
            }
            let clamped = index >= 0 ? min(index, favoriteNodes.count) : favoriteNodes.count
            outlineView.setDropItem(nil, dropChildIndex: clamped)
            favoritesOutline.insertionIndex = clamped
            return .copy
        }

        // 3. Dropping onto a specific node (Quick access, Favorite, or Folder tree) -> transfer files into it
        guard let node = item as? SidebarNode, let destURL = node.url, !node.missing else {
            cancelSpring()
            return []
        }
        if let remoteDest = LocationURL.sftpPath(from: destURL) {
            let connected = AppServices.shared?.sftp?.connectionState(for: remoteDest.alias).isConnected == true
            guard connected else { cancelSpring(); return [] }
        }
        for url in urls {
            if let remoteSource = LocationURL.sftpPath(from: url) {
                let connected = AppServices.shared?.sftp?.connectionState(for: remoteSource.alias).isConnected == true
                guard connected else { cancelSpring(); return [] }
            }
        }
        outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)

        guard let mode = FileDrop.mode(for: urls, into: destURL, operation: info.draggingSourceOperationMask) else {
            cancelSpring()
            return []
        }

        if springURL.map({ !LocationURL.sameLocation($0, destURL) }) ?? true {
            cancelSpring()
            springURL = destURL
            springTask = Task { [weak self, weak outlineView] in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled, let self else { return }
                if outlineView === self.tree, !node.isSymlink {
                    await self.loadChildren(node)
                    self.tree.expandItem(node)
                }
                self.navigator?.open(destURL, disposition: .current)
            }
        }
        return mode == .copy ? .copy : .move
    }

    private func cancelSpring() {
        springTask?.cancel()
        springTask = nil
        springURL = nil
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        cancelSpring()
        favoritesOutline.insertionIndex = nil

        // 1. Internal Favorites reorder (case-sensitive for sftp:// POSIX paths via LocationURL.sameLocation)
        if let serialized = info.draggingPasteboard.string(forType: Self.favoriteDrag) {
            guard outlineView === favoritesOutline, item == nil,
                  let draggedURL = LocationURL.parse(serialized) else { return false }
            let favorites = AppServices.shared.favorites.favorites
            guard let source = favorites.firstIndex(where: { LocationURL.sameLocation($0, draggedURL) }) else {
                return false
            }
            let targetIndex = index >= 0 ? index : favorites.count
            let destination = source < targetIndex ? targetIndex - 1 : targetIndex
            AppServices.shared.favorites.move(from: source, to: destination)
            return true
        }

        let urls = FileDrop.readURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { return false }

        // 2. Drop folders between Favorites rows -> pin
        if outlineView === favoritesOutline && item == nil {
            let insertAt = index >= 0 ? index : favoriteNodes.count
            pinDroppedFolders(urls, at: insertAt)
            return true
        }

        // 3. Drop files onto a target row -> transfer (all SFTP directions + local FileDrop)
        guard let node = item as? SidebarNode, !node.missing, let rawDestination = node.url else { return false }
        let destination = LocationURL.normalize(rawDestination)
        let validItems = urls.filter { url in
            let source = LocationURL.normalize(url)
            let parentSame = LocationURL.parent(of: source).map { LocationURL.sameLocation($0, destination) } ?? false
            return !LocationURL.sameLocation(source, destination)
                && !LocationURL.isWithin(destination, source)
                && !parentSame
        }
        guard !validItems.isEmpty else { return false }

        let localSources = validItems.filter(LocationURL.isLocal(_:))
        let remoteSources = validItems.compactMap { url -> (url: URL, path: SftpPath)? in
            LocationURL.sftpPath(from: url).map { (url, $0) }
        }

        if let presentTransfer = UIHooks.presentSftpTransfer, let window = view.window {
            if let remoteDest = LocationURL.sftpPath(from: destination) {
                var dispatched = false
                if !localSources.isEmpty {
                    let request = SftpTransferRequest(
                        sourceAlias: nil,
                        sourcePaths: localSources.map(\.path),
                        destinationAlias: remoteDest.alias,
                        destinationDirectory: remoteDest.path,
                        direction: .upload
                    )
                    presentTransfer(request, window, nil)
                    dispatched = true
                }
                if !remoteSources.isEmpty {
                    var grouped: [String: (alias: String, items: [(url: URL, path: SftpPath)])] = [:]
                    var groupOrder: [String] = []
                    for item in remoteSources {
                        let key = item.path.alias.lowercased()
                        if grouped[key] == nil {
                            grouped[key] = (item.path.alias, [])
                            groupOrder.append(key)
                        }
                        grouped[key]?.items.append(item)
                    }
                    for key in groupOrder {
                        guard let entry = grouped[key] else { continue }
                        let groupURLs = entry.items.map(\.url)
                        let groupPaths = entry.items.map(\.path.path)
                        let sameServer = entry.alias.caseInsensitiveCompare(remoteDest.alias) == .orderedSame
                        if sameServer {
                            let mode = FileDrop.mode(for: groupURLs, into: destination, operation: info.draggingSourceOperationMask)
                            if mode == .copy {
                                let request = SftpTransferRequest(
                                    sourceAlias: entry.alias,
                                    sourcePaths: groupPaths,
                                    destinationAlias: remoteDest.alias,
                                    destinationDirectory: remoteDest.path,
                                    direction: .sameServerCopy
                                )
                                presentTransfer(request, window, nil)
                                dispatched = true
                            } else if mode == .move {
                                dispatched = FileDrop.perform(groupURLs, into: destination, operation: .move) || dispatched
                            }
                        } else {
                            let request = SftpTransferRequest(
                                sourceAlias: entry.alias,
                                sourcePaths: groupPaths,
                                destinationAlias: remoteDest.alias,
                                destinationDirectory: remoteDest.path,
                                direction: .serverToServer
                            )
                            presentTransfer(request, window, nil)
                            dispatched = true
                        }
                    }
                }
                if dispatched { return true }
            } else if !remoteSources.isEmpty {
                var grouped: [String: (alias: String, paths: [String])] = [:]
                var groupOrder: [String] = []
                for item in remoteSources {
                    let key = item.path.alias.lowercased()
                    if grouped[key] == nil {
                        grouped[key] = (item.path.alias, [])
                        groupOrder.append(key)
                    }
                    grouped[key]?.paths.append(item.path.path)
                }
                for key in groupOrder {
                    guard let entry = grouped[key] else { continue }
                    let request = SftpTransferRequest(
                        sourceAlias: entry.alias,
                        sourcePaths: entry.paths,
                        destinationAlias: nil,
                        destinationDirectory: destination.standardizedFileURL.path,
                        direction: .download
                    )
                    presentTransfer(request, window, nil)
                }
                if !localSources.isEmpty {
                    _ = FileDrop.perform(localSources, into: destination, operation: info.draggingSourceOperationMask)
                }
                return true
            }
        }

        return FileDrop.perform(validItems, into: destination, operation: info.draggingSourceOperationMask)
    }

    // MARK: - Theme & Language Refresh

    private func updateTreeHeaderTitle() {
        treeHeaderButton.update(
            title: (showsFolderTree ? "▾ " : "▸ ") + uiText("Folder tree"),
            color: Palette.muted,
            font: Typography.sectionHeader
        )
        treeHeaderButton.toolTip = uiText("Collapse / expand folder tree (Ctrl+Shift+E)")
        treeHeaderButton.setAccessibilityLabel(showsFolderTree ? "Collapse folder tree" : "Expand folder tree")
    }

    func applyThemeAndLanguage() {
        let sidebarBG = Palette.sidebar.cgColor
        let borderBG = Palette.border.cgColor
        view.layer?.backgroundColor = sidebarBG
        upperContainer.layer?.backgroundColor = sidebarBG
        treeContainer.layer?.backgroundColor = sidebarBG
        serversSeparator.layer?.backgroundColor = borderBG
        favoritesSeparator.layer?.backgroundColor = borderBG

        quickAccessHeading.stringValue = uiText("Quick access")
        quickAccessHeading.textColor = Palette.muted
        quickAccessHeading.font = Typography.sectionHeader

        let actionFont = NSFont(
            descriptor: Typography.list(SettingsStore.shared.settings.textSize).fontDescriptor,
            size: max(11, Typography.list(SettingsStore.shared.settings.textSize).pointSize - 1)
        ) ?? .systemFont(ofSize: 11)
        pinFolderButton.update(title: uiText("+  Pin folder"), color: Palette.text, font: actionFont)
        pinFolderButton.toolTip = uiText("Pin current folder to favorites (Ctrl+D)")
        manageFavoritesButton.update(title: uiText("Manage..."), color: Palette.muted, font: actionFont)
        manageFavoritesButton.toolTip = uiText("Manage favorites: import, export, remove all, restore")

        updateFavoritesExpandedState()
        updateTreeHeaderTitle()
        serversSection.reload()
        savedGroupsSection.reload()

        for outline in [quickAccessOutline, favoritesOutline, tree] {
            outline.reloadData()
        }
        synchronizeSelection()
    }
}

private func sidebarContains(_ url: URL, in folder: URL) -> Bool {
    guard LocationURL.isLocal(url) && LocationURL.isLocal(folder) else { return false }
    let path = PathText.nfc(url.standardizedFileURL.path)
    let root = PathText.nfc(folder.standardizedFileURL.path)
    return path == root || root == "/" || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
}
