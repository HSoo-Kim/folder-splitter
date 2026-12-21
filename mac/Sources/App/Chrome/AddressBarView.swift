import AppKit

@MainActor
protocol AddressBarViewDelegate: AnyObject {
    // Existing Wave 1 required methods (kept 100% source-compatible).
    func addressBar(_ bar: AddressBarView, open url: URL, disposition: OpenDisposition)
    func addressBarPriorityRoots(_ bar: AddressBarView) -> [String]
    func addressBarDidEndEditing(_ bar: AddressBarView)
    func addressBar(_ bar: AddressBarView, acceptFiles urls: [URL], into folder: URL, operation: NSDragOperation) -> Bool

    // Wave 2 / Wave 3 parity methods (all have sensible defaults below).
    func addressBar(_ bar: AddressBarView, didEmitStatusMessage message: String)
    func addressBar(_ bar: AddressBarView, searchRemote query: String, alias: String?, limit: Int) async -> [SftpSearchHit]
    func addressBarHasSftpProfiles(_ bar: AddressBarView) -> Bool
    func addressBar(_ bar: AddressBarView, isSftpConnected alias: String) -> Bool
}

extension AddressBarViewDelegate {
    func addressBar(_ bar: AddressBarView, didEmitStatusMessage message: String) {}
    func addressBar(_ bar: AddressBarView, searchRemote query: String, alias: String?, limit: Int) async -> [SftpSearchHit] {
        let services: AppServices? = AppServices.shared
        return await services?.sftp?.search(query, alias: alias, limit: limit) ?? []
    }
    func addressBarHasSftpProfiles(_ bar: AddressBarView) -> Bool {
        let services: AppServices? = AppServices.shared
        return !(services?.sftp?.profiles.isEmpty ?? true)
    }
    func addressBar(_ bar: AddressBarView, isSftpConnected alias: String) -> Bool {
        let services: AppServices? = AppServices.shared
        return services?.sftp?.connectionState(for: alias).isConnected ?? false
    }
}

private struct ChromeCrumb: @unchecked Sendable {
    let url: URL
    let title: String
    let icon: NSImage?
    let isRemote: Bool
}

private enum CandidateFooterKind: Equatable {
    case more
    case limit
}

/// Unified address bar, local/SFTP breadcrumb bar, source pill badge, and Windows-parity
/// `AddressCandidates` popup (scoped `Alias:query` 25ms search + 1:1 interleaved Local/SFTP search,
/// 560pt min width, up to 8 rows × 44pt, 20pt icons, bold origin tag + compacted path preserving
/// immediate parent, 50→200→500 pagination, PgUp/PgDn/↑/↓/Enter/Esc, ⌘/⌃/middle-click new tabs).
@MainActor
final class AddressBarView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let resultLimits = [50, 200, 500]
    private static let popupMinWidth: CGFloat = 560
    private static let popupRowHeight: CGFloat = 44
    private static let popupMaxVisibleRows = 8

    weak var delegate: AddressBarViewDelegate?
    var paneNumber = 1 { didSet { field.setAccessibilityIdentifier(AccessibilityID.address(paneNumber)) } }
    var url: URL? {
        didSet {
            refreshSourceBadge()
            if isEditing && url != nil {
                endEditing(refocusList: false)
            } else if !isEditing {
                loadBreadcrumbs()
            }
        }
    }
    var search: PathSearching? { didSet { if isEditing { scheduleQuery(reset: true) } } }
    /// Optional explicit SFTP workspace override; falls back to `AppServices.shared?.sftp`.
    var sftpWorkspace: (any SftpWorkspaceProviding)? {
        didSet { refreshSourceBadge() }
    }
    private(set) var isEditing = false

    private let sourceBadge = SourceBadgeView()
    private let field = NSTextField()
    private let errorLabel = NSTextField(labelWithString: "")
    private var crumbs: [ChromeCrumb] = []
    private var crumbButtons: [NSView] = []
    private var crumbsBuiltWidth: CGFloat = -1
    private var crumbGeneration = UUID()

    private var queryTask: Task<Void, Never>?
    private var queryGeneration = UUID()
    private var panel: NSPanel?
    private var panelContainer: NSView?
    private var panelGeneration = UUID()
    private var pendingSelection: Int?
    private let table = CandidateTableView()
    private let scroll = NSScrollView()

    private var hits: [SearchHit] = []
    private var messageRow: String?
    private var footerRow: (kind: CandidateFooterKind, text: String)?
    private var icons: [String: NSImage] = [:]
    private var iconRequests: Set<String> = []
    private var resultStep = 0
    private var queryText = ""

    private var outsideMonitor: Any?
    private var indexObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var sftpProfilesObserver: NSObjectProtocol?
    private var sftpStateObserver: NSObjectProtocol?
    private var sftpCatalogObserver: NSObjectProtocol?
    private var errorText: String?

    override var isFlipped: Bool { true }

    private var activeSftp: (any SftpWorkspaceProviding)? {
        if let sftpWorkspace { return sftpWorkspace }
        let services: AppServices? = AppServices.shared
        return services?.sftp
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Metrics.mediumRadius

        sourceBadge.isHidden = true
        sourceBadge.onClick = { [weak self] in self?.beginEditing() }
        addSubview(sourceBadge)

        field.font = Typography.address
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.isHidden = true
        field.setAccessibilityIdentifier(AccessibilityID.address(paneNumber))
        addSubview(field)

        errorLabel.font = Typography.status
        errorLabel.isHidden = true
        addSubview(errorLabel)

        table.headerView = nil
        table.rowHeight = Self.popupRowHeight
        table.intercellSpacing = .zero
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.onRowClick = { [weak self] row, event in
            self?.handleCandidateClick(row: row, event: event)
        }
        table.setAccessibilityIdentifier(AccessibilityID.searchResults)
        table.setAccessibilityLabel(tr("Search Results", "검색 결과", "搜索结果", "検索結果"))

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true

        let nc = NotificationCenter.default
        indexObserver = nc.addObserver(forName: .searchIndexDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isEditing else { return }
                if self.panel?.isVisible == true && !self.hits.isEmpty { return }
                self.scheduleQuery(reset: false)
            }
        }
        settingsObserver = nc.addObserver(forName: .settingsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshAppearance()
                if self.isEditing { self.scheduleQuery(reset: true) } else { self.loadBreadcrumbs() }
            }
        }
        sftpProfilesObserver = nc.addObserver(forName: .sftpProfilesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSourceBadge() }
        }
        sftpStateObserver = nc.addObserver(forName: .sftpStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshSourceBadge()
                if self.isEditing { self.scheduleQuery(reset: false) }
            }
        }
        sftpCatalogObserver = nc.addObserver(forName: .sftpCatalogDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isEditing else { return }
                if self.panel?.isVisible == true && !self.hits.isEmpty { return }
                self.scheduleQuery(reset: false)
            }
        }

        setAccessibilityRole(.group)
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        for observer in [indexObserver, settingsObserver, sftpProfilesObserver, sftpStateObserver, sftpCatalogObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        queryTask?.cancel()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Metrics.addressBarHeight) }

    // MARK: - Public Actions

    func beginEditing() {
        isEditing = true
        field.isHidden = false
        for view in crumbButtons { view.isHidden = true }
        field.stringValue = url.map(LocationURL.abbreviated(_:)) ?? ""
        clearError()
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        installOutsideMonitor()
        needsLayout = true
        needsDisplay = true
        scheduleQuery(reset: true)
    }

    /// Starts scoped SFTP search (`Alias:`) matching Windows `ExplorerPane.SearchServer`.
    func beginScopedServerSearch(alias: String) {
        isEditing = true
        field.isHidden = false
        for view in crumbButtons { view.isHidden = true }
        let prefix = "\(alias):"
        field.stringValue = prefix
        clearError()
        window?.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.string = prefix
            editor.setSelectedRange(NSRange(location: (prefix as NSString).length, length: 0))
        }
        installOutsideMonitor()
        needsLayout = true
        needsDisplay = true
        scheduleQuery(reset: true)
    }

    func refreshSourceBadge() {
        let hasProfiles = delegate?.addressBarHasSftpProfiles(self) ?? !(activeSftp?.profiles.isEmpty ?? true)
        if let url, let remote = LocationURL.sftpPath(from: url) {
            let alias = remote.alias
            let truncated = alias.count <= 10 ? alias : (String(alias.prefix(8)) + "…")
            let text = uiText("Server · {0}", truncated)
            sourceBadge.configure(text: text, isRemote: true, toolTip: remote.description)
            sourceBadge.isHidden = false
        } else if url != nil && hasProfiles {
            let text = uiText("Local")
            sourceBadge.configure(text: text, isRemote: false, toolTip: text)
            sourceBadge.isHidden = false
        } else {
            sourceBadge.isHidden = true
        }
        needsLayout = true
        crumbsBuiltWidth = -1
        needsDisplay = true
    }

    private func refreshAppearance() {
        let placeholder = tr("Type a path or search for a name", "경로 또는 검색할 이름 입력", "输入路径或搜索名称", "パスを入力するか名前で検索")
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: Typography.address, .foregroundColor: Palette.muted]
        )
        field.textColor = Palette.text
        field.setAccessibilityLabel(tr("Location and Search", "위치 및 검색", "位置与搜索", "場所と検索"))
        errorLabel.textColor = Palette.errorText
        refreshSourceBadge()
        if let panelContainer {
            panelContainer.layer?.backgroundColor = Palette.surface.cgColor
            panelContainer.layer?.borderColor = Palette.border.cgColor
        }
        table.reloadData()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    // MARK: - Drawing & Layout

    private var contentOriginX: CGFloat {
        guard !sourceBadge.isHidden else { return 0 }
        return sourceBadge.frame.maxX + 4
    }

    override func draw(_ dirtyRect: NSRect) {
        let fieldRect = NSRect(x: contentOriginX, y: 0, width: max(0, bounds.width - contentOriginX), height: bounds.height)
        ChromeStyle.drawInputField(in: fieldRect, focused: isEditing, error: errorText != nil, radius: Metrics.mediumRadius)
    }

    override func layout() {
        super.layout()
        if !sourceBadge.isHidden {
            let badgeW = min(max(44, sourceBadge.preferredWidth), bounds.width * 0.36)
            sourceBadge.frame = NSRect(x: 0, y: 2, width: badgeW, height: bounds.height - 4)
        }
        let fieldX = contentOriginX
        let fieldContainerW = max(0, bounds.width - fieldX)
        let errorWidth = errorText == nil ? 0 : min(fieldContainerW * 0.48, errorLabel.intrinsicContentSize.width + 12)
        field.frame = NSRect(x: fieldX + 8, y: (bounds.height - 20) / 2, width: max(0, fieldContainerW - 16 - errorWidth), height: 20)
        errorLabel.frame = NSRect(x: bounds.width - errorWidth, y: (bounds.height - 15) / 2, width: max(0, errorWidth - 6), height: 15)

        if abs(fieldContainerW - crumbsBuiltWidth) > 0.5 {
            crumbsBuiltWidth = fieldContainerW
            DispatchQueue.main.async { [weak self] in self?.layoutBreadcrumbs() }
        }
        if panel?.isVisible == true { positionPanel() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { beginEditing() }

    private func endEditing(refocusList: Bool) {
        queryTask?.cancel()
        dismissPanel(animated: true)
        isEditing = false
        field.isHidden = true
        clearError()
        loadBreadcrumbs()
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor); self.outsideMonitor = nil }
        if window?.firstResponder === field.currentEditor() || window?.firstResponder === field {
            window?.makeFirstResponder(nil)
        }
        needsDisplay = true
        if refocusList {
            delegate?.addressBarDidEndEditing(self)
        }
    }

    private var liveText: String { (field.currentEditor() as? NSTextView)?.string ?? field.stringValue }

    func controlTextDidChange(_ obj: Notification) {
        clearError()
        scheduleQuery(reset: true)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if isEditing { endEditing(refocusList: false) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() && (
            commandSelector == #selector(NSResponder.insertNewline(_:))
            || commandSelector == #selector(NSResponder.cancelOperation(_:))
        ) {
            return false
        }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(-1)
            return true
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)):
            movePage(1)
            return true
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)):
            movePage(-1)
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            let disposition: OpenDisposition = (flags.contains(.command) || flags.contains(.control))
                ? .newTab(activate: flags.contains(.shift))
                : .current
            activateSelection(disposition: disposition)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if panel?.isVisible == true { dismissPanel(animated: true) } else { endEditing(refocusList: true) }
            return true
        case #selector(NSResponder.insertTab(_:)):
            if PathText.looksLikePath(liveText) && !SftpPath.hasScheme(liveText) {
                completePath()
                return true
            }
            if panel?.isVisible == true { dismissPanel(animated: true) }
            return false
        default:
            return false
        }
    }

    private func installOutsideMonitor() {
        guard outsideMonitor == nil else { return }
        outsideMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.window === self.panel { return }
                if event.window === self.window, self.bounds.contains(self.convert(event.locationInWindow, from: nil)) { return }
                self.endEditing(refocusList: false)
            }
            return event
        }
    }

    // MARK: - Scoped `Alias:query` Parsing & Interleaved Local + SFTP Search

    /// Exact port of Windows `SftpWorkspace.Scoped`:
    /// `Alias:term` where `Alias` is a valid SFTP alias (>=2 chars), not `sftp://`, `file://`, or `shell:`.
    static func parseScopedServerQuery(_ input: String) -> (alias: String, term: String)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let prefix = String(trimmed[..<colon])
        guard prefix.count >= 2,
              SftpPath.isValidAlias(prefix),
              !SftpPath.hasScheme(trimmed),
              !trimmed.lowercased().hasPrefix("file://"),
              !trimmed.lowercased().hasPrefix("shell:") else { return nil }
        let rest = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (prefix, rest)
    }

    private func sftpSearchNotice(alias: String, term: String) -> String? {
        let connected = delegate?.addressBar(self, isSftpConnected: alias) ?? (activeSftp?.connectionState(for: alias).isConnected ?? false)
        if !connected { return uiText("Connect to {0} first.", alias) }
        if let profile = activeSftp?.find(alias: alias), !profile.indexEnabled {
            return uiText("Enable file search for {0} in server settings.", alias)
        }
        if term.isEmpty { return uiText("Type a file or folder name after the colon.") }
        if let status = activeSftp?.catalogStatus(for: alias), status.count == 0 {
            return StatusBarSegmentState.formatIndexNotice(catalog: status)
        }
        return nil
    }

    private func sftpIndexNotice(alias: String) -> String? {
        guard let status = activeSftp?.catalogStatus(for: alias) else { return nil }
        return StatusBarSegmentState.formatIndexNotice(catalog: status)
    }

    private func scheduleQuery(reset: Bool) {
        queryTask?.cancel()
        let generation = UUID()
        queryGeneration = generation
        let text = liveText
        queryText = text
        if reset {
            resultStep = 0
            pendingSelection = nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hits = []
            messageRow = nil
            footerRow = nil
            dismissPanel(animated: true)
            return
        }

        // 1. SFTP explicit URL (`sftp://...`) — direct path entry, no popup search.
        if SftpPath.hasScheme(trimmed) {
            dismissPanel(animated: true)
            return
        }

        // 2. Local path completion (`/`, `~`, `file://`) when not browsing remote.
        let isOnRemote = url.map(LocationURL.isSFTP(_:)) ?? false
        if PathText.looksLikePath(trimmed) && !isOnRemote {
            let hidden = SettingsStore.shared.settings.showHiddenFiles
            let base = url
            queryTask = Task { [weak self] in
                let values = await Task.detached(priority: .userInitiated) {
                    Self.pathCompletions(trimmed, base: base, hidden: hidden)
                }.value
                guard !Task.isCancelled, let self, self.queryGeneration == generation, self.isEditing else { return }
                let msg = values.isEmpty ? tr("No matching folders", "일치하는 폴더 없음", "没有匹配的文件夹", "一致するフォルダーがありません") : nil
                self.present(values, message: msg, footer: nil)
            }
            return
        }

        // 3. Scoped SFTP search (`Alias:query`) — 25ms debounce (matches Windows ExplorerPane.cs).
        if let scoped = Self.parseScopedServerQuery(trimmed) {
            if let notice = sftpSearchNotice(alias: scoped.alias, term: scoped.term) {
                present([], message: notice, footer: nil)
                return
            }
            let currentLimit = Self.resultLimits[min(resultStep, Self.resultLimits.count - 1)]
            queryTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(25))
                guard !Task.isCancelled, let self, self.queryGeneration == generation, self.isEditing else { return }
                let remoteHits: [SftpSearchHit]
                if let delegate = self.delegate {
                    remoteHits = await delegate.addressBar(self, searchRemote: scoped.term, alias: scoped.alias, limit: currentLimit + 1)
                } else if let sftp = self.activeSftp {
                    remoteHits = await sftp.search(scoped.term, alias: scoped.alias, limit: currentLimit + 1)
                } else {
                    remoteHits = []
                }
                guard !Task.isCancelled, self.queryGeneration == generation, self.isEditing else { return }
                let converted = remoteHits.map { SearchHit(path: $0.location.description, isDirectory: $0.isDirectory) }
                let hasMore = converted.count > currentLimit
                var footer = self.makeFooter(hasMore: hasMore, limit: currentLimit)
                let indexNote = self.sftpIndexNotice(alias: scoped.alias)
                if converted.isEmpty {
                    let emptyMsg = self.sftpSearchNotice(alias: scoped.alias, term: scoped.term)
                        ?? indexNote
                        ?? uiText("No matches on {0}.", scoped.alias)
                    self.present([], message: emptyMsg, footer: nil)
                } else {
                    if let indexNote {
                        if let existing = footer {
                            footer = (kind: existing.kind, text: "\(existing.text)  |  \(indexNote)")
                        } else {
                            footer = (kind: .limit, text: indexNote)
                        }
                    }
                    self.present(Array(converted.prefix(currentLimit)), message: nil, footer: footer)
                }
            }
            return
        }

        // 4. Relative path typed while on an SFTP tab (`/` prefix -> no search popup).
        if isOnRemote && trimmed.hasPrefix("/") {
            dismissPanel(animated: true)
            return
        }

        // Require at least 2 characters for name search (matching Windows `address.Text.Trim().Length < 2`).
        guard trimmed.count >= 2 else {
            dismissPanel(animated: true)
            return
        }

        // 5. Unscoped 1:1 interleaved Local + SFTP search (50ms debounce).
        let currentLimit = Self.resultLimits[min(resultStep, Self.resultLimits.count - 1)]
        let localSearch = search
        let roots = delegate?.addressBarPriorityRoots(self) ?? url.flatMap { LocationURL.isLocal($0) ? [$0.path] : nil } ?? []

        let hasIndexedSftp = activeSftp.map { sftp in
            sftp.profiles.contains { $0.indexEnabled && sftp.connectionState(for: $0.alias).isConnected }
        } ?? false

        if let localSearch, !localSearch.state.isSearchable && !hasIndexedSftp {
            present([], message: indexMessage(localSearch.state), footer: nil)
            return
        }
        if localSearch == nil && !hasIndexedSftp {
            present([], message: tr("Search is unavailable. Type a folder path.",
                                    "검색을 사용할 수 없습니다. 폴더 경로를 입력하십시오.",
                                    "搜索不可用。请输入文件夹路径。",
                                    "検索は利用できません。フォルダーパスを入力してください。"), footer: nil)
            return
        }

        queryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, let self, self.queryGeneration == generation, self.isEditing else { return }

            let capturedDelegate = self.delegate
            let capturedSftp = self.activeSftp
            async let localResult: [SearchHit] = {
                guard let localSearch, localSearch.state.isSearchable else { return [] }
                return await localSearch.search(trimmed, priorityRoots: roots, limit: currentLimit + 1)
            }()
            async let remoteResult: [SftpSearchHit] = { @MainActor in
                if let capturedDelegate {
                    return await capturedDelegate.addressBar(self, searchRemote: trimmed, alias: nil, limit: currentLimit + 1)
                }
                if let capturedSftp {
                    return await capturedSftp.search(trimmed, alias: nil, limit: currentLimit + 1)
                }
                return []
            }()

            let (localHits, remoteRaw) = await (localResult, remoteResult)
            guard !Task.isCancelled, self.queryGeneration == generation, self.isEditing else { return }

            let remoteHits = remoteRaw.map { SearchHit(path: $0.location.description, isDirectory: $0.isDirectory) }
            let combined = Self.interleave(local: localHits, remote: remoteHits, limit: currentLimit + 1)
            let hasMore = combined.count > currentLimit
            let shown = Array(combined.prefix(currentLimit))
            let footer = self.makeFooter(hasMore: hasMore, limit: currentLimit)
            let emptyMsg = shown.isEmpty ? tr("No results", "검색 결과 없음", "无结果", "結果がありません") : nil
            self.present(shown, message: emptyMsg, footer: footer)
        }
    }

    /// Exact 1:1 interleaving matching Windows `SftpWorkspace.QueryAsync`: `[L0, R0, L1, R1, ...]`.
    static func interleave(local: [SearchHit], remote: [SearchHit], limit: Int) -> [SearchHit] {
        guard !remote.isEmpty else { return Array(local.prefix(limit)) }
        guard !local.isEmpty else { return Array(remote.prefix(limit)) }
        var combined: [SearchHit] = []
        combined.reserveCapacity(min(limit, local.count + remote.count))
        var i = 0
        while combined.count < limit && (i < local.count || i < remote.count) {
            if i < local.count { combined.append(local[i]) }
            if combined.count < limit && i < remote.count { combined.append(remote[i]) }
            i += 1
        }
        return combined
    }

    private func makeFooter(hasMore: Bool, limit: Int) -> (kind: CandidateFooterKind, text: String)? {
        guard hasMore else { return nil }
        if resultStep + 1 < Self.resultLimits.count {
            return (kind: .more, text: uiText("Show more results"))
        }
        return (kind: .limit, text: uiText("Showing the first {0} matches. Type more of the name to narrow the search.", "\(limit)"))
    }

    private func indexMessage(_ state: SearchIndexState) -> String {
        switch state {
        case .building(let scanned):
            return scanned == 0 ? uiText("Building search index...") : uiText("Indexing · {0:N0} items", "\(scanned)")
        case .loading:
            return uiText("Building search index...")
        case .disabled:
            return tr("Search is disabled. Type a folder path.",
                      "검색이 꺼져 있습니다. 폴더 경로를 입력하십시오.",
                      "搜索已禁用。请输入文件夹路径。",
                      "検索は無効になっています。フォルダーパスを入力してください。")
        case .failed(let message):
            return uiText("Search failed: {0}", message)
        case .ready:
            return ""
        }
    }

    nonisolated private static func pathCompletions(_ text: String, base: URL?, hidden: Bool) -> [SearchHit] {
        guard let resolved = PathText.resolve(text, relativeTo: base), resolved.isFileURL else { return [] }
        let trailingSlash = text.hasSuffix("/") || text == "~"
        let parent = trailingSlash ? resolved : resolved.deletingLastPathComponent()
        let prefix = trailingSlash ? "" : PathText.nfc(resolved.lastPathComponent)
        return childFolders(parent, hidden: hidden).filter {
            prefix.isEmpty || PathText.nfc($0.lastPathComponent).range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }.prefix(500).map { SearchHit(path: $0.path, isDirectory: true) }
    }

    nonisolated private static func childFolders(_ url: URL, hidden: Bool) -> [URL] {
        let options: FileManager.DirectoryEnumerationOptions = hidden ? [] : [.skipsHiddenFiles]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]
        let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: options)) ?? []
        return children.filter { child in
            guard let values = try? child.resourceValues(forKeys: keys) else { return false }
            return values.isDirectory == true && values.isPackage != true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func completePath() {
        guard !hits.isEmpty else { return }
        if table.selectedRow >= 0, table.selectedRow < hits.count {
            replaceText(PathText.abbreviated(hits[table.selectedRow].url) + "/")
            return
        }
        var prefix = PathText.nfc(hits[0].path)
        for hit in hits.dropFirst() {
            let other = PathText.nfc(hit.path)
            while !prefix.isEmpty && !other.lowercased().hasPrefix(prefix.lowercased()) { prefix.removeLast() }
        }
        if !prefix.isEmpty {
            let value = PathText.abbreviated(URL(fileURLWithPath: prefix)) + (hits.count == 1 ? "/" : "")
            replaceText(value)
        }
    }

    private func replaceText(_ value: String) {
        field.stringValue = value
        if let editor = field.currentEditor() as? NSTextView {
            editor.string = value
            editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
        }
        scheduleQuery(reset: true)
    }

    // MARK: - Selection, Pagination & Navigation

    private var canShowMore: Bool { footerRow?.kind == .more }
    private var lastSelectableRow: Int {
        guard messageRow == nil else { return -1 }
        if canShowMore { return hits.count }
        return hits.count - 1
    }

    private func moveSelection(_ delta: Int) {
        if panel?.isVisible != true { scheduleQuery(reset: false) }
        guard lastSelectableRow >= 0 else { return }
        let current = table.selectedRow
        let next: Int
        if current < 0 {
            next = delta > 0 ? 0 : lastSelectableRow
        } else {
            next = min(lastSelectableRow, max(0, current + delta))
        }
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    private func movePage(_ direction: Int) {
        let visibleCount = max(1, Int(scroll.contentSize.height / Self.popupRowHeight) - 1)
        moveSelection(direction * visibleCount)
    }

    private func handleCandidateClick(row: Int, event: NSEvent) {
        guard messageRow == nil else { return }
        if row == hits.count && canShowMore {
            if event.type == .leftMouseDown { loadMoreResults() }
            return
        }
        guard hits.indices.contains(row) else { return }
        let flags = event.modifierFlags
        let disposition: OpenDisposition
        if event.buttonNumber == 2 || flags.contains(.command) || flags.contains(.control) {
            disposition = .newTab(activate: flags.contains(.shift))
        } else {
            disposition = .current
        }
        open(hits[row].url, disposition: disposition)
    }

    private func loadMoreResults() {
        guard canShowMore, resultStep + 1 < Self.resultLimits.count else { return }
        pendingSelection = hits.count
        resultStep += 1
        scheduleQuery(reset: false)
    }

    private func activateSelection(disposition: OpenDisposition) {
        let row = table.selectedRow
        if panel?.isVisible == true && messageRow == nil {
            if row == hits.count && canShowMore {
                loadMoreResults()
                return
            }
            if hits.indices.contains(row) {
                open(hits[row].url, disposition: disposition)
                return
            }
        }

        let trimmed = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Scoped `Alias:query` with Enter and no hit -> emit notice.
        if let scoped = Self.parseScopedServerQuery(trimmed) {
            let msg = sftpSearchNotice(alias: scoped.alias, term: scoped.term) ?? uiText("No matches on {0}.", scoped.alias)
            delegate?.addressBar(self, didEmitStatusMessage: msg)
            showPathError(msg)
            return
        }

        // Direct SFTP URL (`sftp://Alias/path`)
        if SftpPath.hasScheme(trimmed) {
            if let remote = SftpPath.parse(trimmed), let destination = LocationURL.sftpURL(remote) {
                open(destination, disposition: disposition)
            } else {
                let msg = uiText("No longer available: {0}", trimmed)
                delegate?.addressBar(self, didEmitStatusMessage: msg)
                showPathError(msg)
            }
            return
        }

        // Relative or POSIX path while browsing an SFTP folder
        if let base = url, let remoteBase = LocationURL.sftpPath(from: base), !trimmed.hasPrefix("file://"), !trimmed.hasPrefix("~") {
            let connected = delegate?.addressBar(self, isSftpConnected: remoteBase.alias)
                ?? (activeSftp?.connectionState(for: remoteBase.alias).isConnected ?? false)
            if !connected {
                let msg = uiText("Connect to {0} first.", remoteBase.alias)
                delegate?.addressBar(self, didEmitStatusMessage: msg)
                showPathError(msg)
                return
            }
            if let resolved = PathText.resolve(trimmed, relativeTo: base) {
                open(resolved, disposition: disposition)
                return
            }
        }

        // Local path (`/`, `~`, `file://`, or relative to local base)
        let localBase: URL? = (trimmed.hasPrefix("~") || trimmed.hasPrefix("file://")) ? nil : url
        guard let candidate = PathText.resolve(trimmed, relativeTo: localBase), candidate.isFileURL else { return }
        queryTask?.cancel()
        queryTask = Task { [weak self] in
            let exists = await Task.detached(priority: .userInitiated) {
                FileManager.default.fileExists(atPath: candidate.path)
            }.value
            guard !Task.isCancelled, let self else { return }
            if exists {
                self.open(candidate, disposition: disposition)
            } else {
                self.showPathError(tr("Location not found", "위치를 찾을 수 없음", "找不到位置", "場所が見つかりません"))
            }
        }
    }

    private func open(_ destination: URL, disposition: OpenDisposition) {
        endEditing(refocusList: false)
        delegate?.addressBar(self, open: destination, disposition: disposition)
    }

    private func showPathError(_ message: String) {
        errorText = message
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        needsLayout = true
        needsDisplay = true
        guard !Motion.reduceMotion, let layer else { return }
        let shake = CASpringAnimation(keyPath: "transform.translation.x")
        shake.fromValue = 8
        shake.toValue = 0
        shake.mass = 1
        shake.stiffness = 600
        shake.damping = 18
        shake.duration = shake.settlingDuration
        layer.add(shake, forKey: "invalidPath")
        NSAccessibility.post(element: field, notification: .valueChanged)
    }

    private func clearError() {
        errorText = nil
        errorLabel.isHidden = true
        needsLayout = true
        needsDisplay = true
    }

    // MARK: - Candidates Popup Panel (560pt min width, up to 8 rows × 44pt)

    private func present(_ values: [SearchHit], message: String?, footer: (kind: CandidateFooterKind, text: String)?) {
        hits = message == nil ? values : []
        messageRow = message
        footerRow = message == nil ? footer : nil

        let paths = Set(hits.map(\.path))
        icons = icons.filter { paths.contains($0.key) }

        table.reloadData()
        table.deselectAll(nil)

        if message == nil {
            if let row = pendingSelection, hits.indices.contains(row) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                let contextRow = max(0, row - 1)
                table.scrollRowToVisible(min(hits.count - 1, row + 5))
                table.scrollRowToVisible(contextRow)
            } else if !hits.isEmpty && !PathText.looksLikePath(queryText) {
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
        }
        pendingSelection = nil

        guard numberOfRows(in: table) > 0 else {
            dismissPanel(animated: false)
            return
        }

        ensurePanel()
        positionPanel()
        guard let panel, let window else { return }
        panel.appearance = effectiveAppearance
        let wasVisible = panel.isVisible
        panelGeneration = UUID()
        panel.alphaValue = 1
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        if !wasVisible, let layer = panel.contentView?.layer {
            layer.opacity = 0
            Motion.fade(layer, to: 1)
            if !Motion.reduceMotion {
                layer.setValue(0.98, forKeyPath: "transform.scale")
                Motion.spring(layer, keyPath: "transform.scale", to: 1, response: Motion.quickResponse)
            }
        }
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = true

        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = Metrics.mediumRadius
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.backgroundColor = Palette.surface.cgColor
        container.layer?.borderColor = Palette.border.cgColor
        container.addSubview(scroll)
        panel.contentView = container
        self.panelContainer = container
        self.panel = panel
    }

    private func positionPanel() {
        guard let panel, let window else { return }
        let anchorLocal = NSRect(x: contentOriginX, y: 0, width: max(0, bounds.width - contentOriginX), height: bounds.height)
        let anchor = window.convertToScreen(convert(anchorLocal, to: nil))
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? anchor
        let width = min(screen.width - 16, max(anchor.width, Self.popupMinWidth))
        let rowCount = min(Self.popupMaxVisibleRows, numberOfRows(in: table))
        let idealHeight = CGFloat(rowCount) * Self.popupRowHeight + 6
        let spaceBelow = anchor.minY - screen.minY - 6
        let height: CGFloat
        let y: CGFloat
        if spaceBelow >= min(idealHeight, Self.popupRowHeight * 3) {
            height = min(idealHeight, max(Self.popupRowHeight + 6, spaceBelow))
            y = anchor.minY - height - 3
        } else {
            let spaceAbove = screen.maxY - anchor.maxY - 6
            height = min(idealHeight, max(Self.popupRowHeight + 6, spaceAbove))
            y = min(screen.maxY - height - 4, anchor.maxY + 3)
        }
        let x = min(max(screen.minX + 8, anchor.minX), screen.maxX - width - 8)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        panelContainer?.layer?.backgroundColor = Palette.surface.cgColor
        panelContainer?.layer?.borderColor = Palette.border.cgColor
        scroll.frame = NSRect(x: 2, y: 2, width: width - 4, height: height - 4)
        table.tableColumns.first?.width = width - 4
    }

    private func dismissPanel(animated: Bool) {
        queryTask?.cancel()
        queryGeneration = UUID()
        guard let panel, panel.isVisible else { return }
        let generation = UUID()
        panelGeneration = generation
        if animated {
            if let layer = panel.contentView?.layer, !Motion.reduceMotion {
                Motion.spring(layer, keyPath: "transform.scale", to: 0.98, response: Motion.quickResponse)
            }
            Motion.animate(response: Motion.quickResponse, { panel.animator().alphaValue = 0 }, completion: { [weak self, weak panel] in
                guard let self, let panel, self.panelGeneration == generation else { return }
                panel.orderOut(nil)
                panel.alphaValue = 1
                panel.parent?.removeChildWindow(panel)
            })
        } else {
            panel.orderOut(nil)
            panel.parent?.removeChildWindow(panel)
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if messageRow != nil { return 1 }
        return hits.count + (footerRow == nil ? 0 : 1)
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if messageRow != nil { return false }
        if row < hits.count { return true }
        return footerRow?.kind == .more
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        CandidateRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if let msg = messageRow {
            return makeBannerCell(text: msg, color: Palette.muted)
        }
        guard hits.indices.contains(row) else {
            let color = footerRow?.kind == .more ? Palette.accent : Palette.muted
            return makeBannerCell(text: footerRow?.text ?? "", color: color)
        }
        let hit = hits[row]
        let view = ChromeSearchRow()
        let isRemote = SftpPath.hasScheme(hit.path)
        let icon: NSImage?
        if isRemote, let alias = hit.sftpAlias {
            icon = ServerIconRenderer.icon(for: alias, size: 20)
        } else {
            icon = icons[hit.path]
        }
        view.configure(hit: hit, query: queryText, icon: icon)
        if !isRemote && icons[hit.path] == nil && !iconRequests.contains(hit.path) {
            iconRequests.insert(hit.path)
            let path = hit.path
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let loaded = NSWorkspace.shared.icon(forFile: path)
                loaded.size = NSSize(width: 20, height: 20)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.iconRequests.remove(path)
                    self.icons[path] = loaded
                    if let index = self.hits.firstIndex(where: { $0.path == path }) {
                        self.table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: 0))
                    }
                }
            }
        }
        return view
    }

    private func makeBannerCell(text: String, color: NSColor) -> NSView {
        let cell = NSView()
        let label = NSTextField(labelWithString: text)
        label.font = Typography.address
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 38),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    // MARK: - Breadcrumbs (Local + Remote SFTP with Trash Batch Formatting & Leading « Overflow)

    private func loadBreadcrumbs() {
        let generation = UUID()
        crumbGeneration = generation
        guard let url else {
            crumbs = []
            layoutBreadcrumbs()
            return
        }

        // Remote SFTP breadcrumbs: `/` + POSIX segments; `.foldersplitter-trash` -> `Server trash`, batch -> `SftpPath.trashBatchLabel`.
        if let remote = LocationURL.sftpPath(from: url) {
            var list: [ChromeCrumb] = []
            if let rootURL = LocationURL.sftpURL(alias: remote.alias, posixPath: "/") {
                list.append(ChromeCrumb(url: rootURL, title: "/", icon: nil, isRemote: true))
            }
            var currentPath = "/"
            var inTrashVault = false
            for part in remote.path.split(separator: "/", omittingEmptySubsequences: true) {
                let name = String(part)
                currentPath = (try? SftpPath.join(currentPath, name)) ?? (currentPath + "/" + name)
                var title = inTrashVault ? SftpPath.trashBatchLabel(name) : name
                inTrashVault = (name == SftpPath.trashFolderName)
                if inTrashVault { title = uiText("Server trash") }
                if let segURL = LocationURL.sftpURL(alias: remote.alias, posixPath: currentPath) {
                    list.append(ChromeCrumb(url: segURL, title: title, icon: nil, isRemote: true))
                }
            }
            crumbs = list
            layoutBreadcrumbs()
            return
        }

        // Virtual Recent items breadcrumb: single non-droppable pill with clock icon.
        if LocationURL.isRecent(url) {
            crumbs = [ChromeCrumb(
                url: url,
                title: uiText("Recent items"),
                icon: NSImage(systemSymbolName: "clock", accessibilityDescription: nil),
                isRemote: false
            )]
            layoutBreadcrumbs()
            return
        }

        // Virtual archive breadcrumbs: local ancestor folders -> archive.zip -> nested inner folders.
        if let (archive, innerPath) = LocationURL.archiveComponents(from: url) {
            let parentDir = archive.deletingLastPathComponent().standardizedFileURL
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let root = (try? parentDir.resourceValues(forKeys: [.volumeURLKey]).volume) ?? URL(fileURLWithPath: "/", isDirectory: true)
                var chain: [URL] = []
                var current = parentDir
                while current.path != root.path && current.path != "/" {
                    chain.append(current)
                    current.deleteLastPathComponent()
                }
                chain.append(root)
                chain.reverse()
                var built = chain.enumerated().map { index, location -> ChromeCrumb in
                    let title = FileManager.default.displayName(atPath: location.path)
                    let icon: NSImage?
                    if index == 0 {
                        icon = NSWorkspace.shared.icon(forFile: location.path)
                    } else if location.standardizedFileURL == PathText.home.standardizedFileURL {
                        icon = NSImage(systemSymbolName: "house", accessibilityDescription: nil)
                    } else {
                        icon = nil
                    }
                    return ChromeCrumb(url: location, title: title, icon: icon, isRemote: false)
                }
                let archiveRootURL = LocationURL.archiveURL(file: archive, innerPath: "")
                built.append(ChromeCrumb(
                    url: archiveRootURL,
                    title: PathText.nfc(archive.lastPathComponent),
                    icon: NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: nil),
                    isRemote: false
                ))
                var accumulated = ""
                for part in innerPath.split(separator: "/", omittingEmptySubsequences: true) {
                    let seg = String(part)
                    accumulated = accumulated.isEmpty ? seg : "\(accumulated)/\(seg)"
                    let segURL = LocationURL.archiveURL(file: archive, innerPath: accumulated)
                    built.append(ChromeCrumb(url: segURL, title: PathText.nfc(seg), icon: nil, isRemote: false))
                }
                DispatchQueue.main.async {
                    guard let self, self.crumbGeneration == generation, !self.isEditing else { return }
                    self.crumbs = built
                    self.layoutBreadcrumbs()
                }
            }
            return
        }

        // Local breadcrumbs (resolved off main thread for volume/displayName safety).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let root = (try? url.resourceValues(forKeys: [.volumeURLKey]).volume) ?? URL(fileURLWithPath: "/", isDirectory: true)
            var chain: [URL] = []
            var current = url.standardizedFileURL
            while current.path != root.path && current.path != "/" {
                chain.append(current)
                current.deleteLastPathComponent()
            }
            chain.append(root)
            chain.reverse()
            let built = chain.enumerated().map { index, location -> ChromeCrumb in
                let title = FileManager.default.displayName(atPath: location.path)
                let icon: NSImage?
                if index == 0 {
                    icon = NSWorkspace.shared.icon(forFile: location.path)
                } else if location.standardizedFileURL == PathText.home.standardizedFileURL {
                    icon = NSImage(systemSymbolName: "house", accessibilityDescription: nil)
                } else {
                    icon = nil
                }
                return ChromeCrumb(url: location, title: title, icon: icon, isRemote: false)
            }
            DispatchQueue.main.async {
                guard let self, self.crumbGeneration == generation, !self.isEditing else { return }
                self.crumbs = built
                self.layoutBreadcrumbs()
            }
        }
    }

    /// Deepest-first right-anchored layout matching Windows `ExplorerPane.FitBreadcrumb`:
    /// ancestors that don't fit collapse into a leading `«` dropdown so the current folder stays visible.
    private func layoutBreadcrumbs() {
        guard !isEditing else { return }
        let startX = contentOriginX
        let availableWidth = max(0, bounds.width - startX)
        crumbsBuiltWidth = availableWidth
        crumbButtons.forEach { $0.removeFromSuperview() }
        crumbButtons = []
        guard !crumbs.isEmpty, availableWidth > 20 else { return }

        let isRemote = crumbs.first?.isRemote == true
        let overflowButtonW: CGFloat = 26
        let innerAvailable = availableWidth - 10

        let segmentWidths: [CGFloat] = crumbs.enumerated().map { idx, crumb in
            let textW = ceil((crumb.title as NSString).size(withAttributes: [.font: Typography.address]).width)
            if isRemote {
                let sepW: CGFloat = idx < crumbs.count - 1 ? 14 : 0
                return min(190, textW + 12) + sepW
            } else if LocationURL.isVirtual(crumb.url) {
                let iconW: CGFloat = crumb.icon == nil ? 0 : 18
                let sepW: CGFloat = idx < crumbs.count - 1 ? 14 : 0
                return min(190, textW + iconW + 14) + sepW
            } else {
                let iconW: CGFloat = crumb.icon == nil ? 0 : 18
                return min(190, textW + iconW + 14) + 17
            }
        }

        // Keep deepest segments from right to left; ancestors before `first` go into leading `«`.
        var used: CGFloat = 0
        var first = crumbs.count - 1
        for i in stride(from: crumbs.count - 1, through: 0, by: -1) {
            let w = segmentWidths[i]
            let reserveOverflow: CGFloat = i > 0 ? overflowButtonW : 0
            if i < crumbs.count - 1 && used + w > innerAvailable - reserveOverflow {
                break
            }
            used += w
            first = i
        }

        var x = startX + 5
        let maxX = bounds.width - 5

        if first > 0 {
            let hiddenIndices = Array((0..<first).reversed())
            let overflowBtn = CrumbButton()
            overflowBtn.labelText = "«"
            overflowBtn.toolTip = url.map(LocationURL.abbreviated(_:)) ?? ""
            overflowBtn.setAccessibilityLabel(tr("Hidden path folders", "숨겨진 상위 폴더", "隐藏的路径文件夹", "非表示のパスフォルダー"))
            overflowBtn.onPress = { [weak self, weak overflowBtn] _ in
                guard let self, let overflowBtn else { return }
                self.showCollapsed(hiddenIndices, sender: overflowBtn)
            }
            overflowBtn.frame = NSRect(x: x, y: 2, width: overflowButtonW, height: bounds.height - 4)
            addSubview(overflowBtn)
            crumbButtons.append(overflowBtn)
            x += overflowButtonW
        }

        for index in first..<crumbs.count {
            let crumb = crumbs[index]
            let isLast = index == crumbs.count - 1
            let remaining = max(0, maxX - x)
            let width = isLast ? min(segmentWidths[index], remaining) : min(segmentWidths[index], remaining)

            if isRemote {
                let sepW: CGFloat = isLast ? 0 : 14
                let segW = max(12, width - sepW)
                let button = CrumbButton()
                button.labelText = crumb.title
                button.toolTip = LocationURL.abbreviated(crumb.url)
                button.folder = crumb.url
                button.onPress = { [weak self] event in
                    self?.openCrumb(crumb.url, event: event)
                }
                button.onDrop = { [weak self] urls, op in
                    guard let self else { return false }
                    return self.delegate?.addressBar(self, acceptFiles: urls, into: crumb.url, operation: op) ?? false
                }
                button.frame = NSRect(x: x, y: 2, width: segW, height: bounds.height - 4)
                addSubview(button)
                crumbButtons.append(button)
                x += segW

                if !isLast && x + sepW <= maxX {
                    let sep = CrumbSeparatorView()
                    sep.frame = NSRect(x: x, y: 2, width: sepW, height: bounds.height - 4)
                    addSubview(sep)
                    crumbButtons.append(sep)
                    x += sepW
                }
            } else if LocationURL.isVirtual(crumb.url) {
                let sepW: CGFloat = isLast ? 0 : 14
                let segW = max(12, width - sepW)
                let button = CrumbButton()
                button.labelText = crumb.title
                button.crumbIcon = crumb.icon
                button.toolTip = LocationURL.abbreviated(crumb.url)
                button.folder = nil
                button.onPress = { [weak self] event in
                    self?.openCrumb(crumb.url, event: event)
                }
                button.frame = NSRect(x: x, y: 2, width: segW, height: bounds.height - 4)
                addSubview(button)
                crumbButtons.append(button)
                x += segW

                if !isLast && x + sepW <= maxX {
                    let sep = CrumbSeparatorView()
                    sep.frame = NSRect(x: x, y: 2, width: sepW, height: bounds.height - 4)
                    addSubview(sep)
                    crumbButtons.append(sep)
                    x += sepW
                }
            } else {
                let arrowW: CGFloat = min(17, width)
                let segW = max(0, width - arrowW)
                let button = CrumbButton()
                button.labelText = crumb.title
                button.crumbIcon = crumb.icon
                button.toolTip = LocationURL.abbreviated(crumb.url)
                button.folder = crumb.url
                button.onPress = { [weak self] event in
                    self?.openCrumb(crumb.url, event: event)
                }
                button.onDrop = { [weak self] urls, op in
                    guard let self else { return false }
                    return self.delegate?.addressBar(self, acceptFiles: urls, into: crumb.url, operation: op) ?? false
                }
                button.frame = NSRect(x: x, y: 2, width: segW, height: bounds.height - 4)
                addSubview(button)
                crumbButtons.append(button)

                let arrow = CrumbButton()
                arrow.symbolName = "chevron.right"
                arrow.setAccessibilityLabel(tr("Subfolders of \(crumb.title)",
                                               "\(crumb.title)의 하위 폴더",
                                               "\(crumb.title) 的子文件夹",
                                               "\(crumb.title) のサブフォルダー"))
                arrow.onPress = { [weak self, weak arrow] _ in
                    guard let self, let arrow else { return }
                    self.showChildren(crumb.url, sender: arrow)
                }
                arrow.frame = NSRect(x: x + segW, y: 2, width: arrowW, height: bounds.height - 4)
                addSubview(arrow)
                crumbButtons.append(arrow)
                x += segW + arrowW
            }
        }
    }

    private func openCrumb(_ destination: URL, event: NSEvent?) {
        let disposition: OpenDisposition
        if event?.buttonNumber == 2 {
            disposition = .newTab(activate: event?.modifierFlags.contains(.shift) == true)
        } else if event?.modifierFlags.contains(.command) == true || event?.modifierFlags.contains(.control) == true {
            disposition = .newTab(activate: event?.modifierFlags.contains(.shift) == true)
        } else {
            disposition = .current
        }
        delegate?.addressBar(self, open: destination, disposition: disposition)
    }

    private func showCollapsed(_ indices: [Int], sender: NSView) {
        let menu = NSMenu()
        for index in indices {
            menu.addItem(menuItem(title: crumbs[index].title, url: crumbs[index].url, icon: crumbs[index].icon))
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 2), in: sender)
    }

    private func showChildren(_ folder: URL, sender: NSView) {
        let hidden = SettingsStore.shared.settings.showHiddenFiles
        let menu = NSMenu()
        let loading = NSMenuItem(title: tr("Loading…", "불러오는 중…", "正在加载…", "読み込み中…"), action: nil, keyEquivalent: "")
        loading.isEnabled = false
        menu.addItem(loading)
        Task { [weak self, weak sender] in
            let entries = await Task.detached(priority: .userInitiated) {
                Self.childFolders(folder, hidden: hidden).map {
                    ChromeCrumb(url: $0, title: FileManager.default.displayName(atPath: $0.path),
                                icon: NSWorkspace.shared.icon(forFile: $0.path), isRemote: false)
                }
            }.value
            guard let self, let sender, sender.window != nil else { return }
            menu.removeAllItems()
            if entries.isEmpty {
                let empty = NSMenuItem(title: uiText("(No subfolders)"), action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
            }
            for entry in entries {
                menu.addItem(self.menuItem(title: entry.title, url: entry.url, icon: entry.icon))
            }
            menu.update()
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 2), in: sender)
    }

    private func menuItem(title: String, url: URL, icon: NSImage?) -> NSMenuItem {
        let item = ChromeMenuItem(title: title) { [weak self] in
            guard let self else { return }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            let disposition: OpenDisposition = (flags.contains(.command) || flags.contains(.control))
                ? .newTab(activate: true) : .current
            self.delegate?.addressBar(self, open: url, disposition: disposition)
        }
        if let icon {
            let copy = (icon.copy() as? NSImage) ?? icon
            copy.size = NSSize(width: 16, height: 16)
            item.image = copy
        }
        return item
    }

    /// Exact port of Windows `ExplorerPane.CompactPath`: preserves the immediate parent
    /// so duplicate filenames remain distinguishable in search results.
    static func compactPath(_ path: String, font: NSFont, availableWidth: CGFloat) -> String {
        guard availableWidth > 40 else { return path }
        func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }
        if width(path) <= availableWidth { return path }

        let slash: Character = "/"
        guard let first = path.firstIndex(of: slash),
              var tail = path.lastIndex(of: slash),
              tail > first else { return path }

        if let parent = path[..<tail].lastIndex(of: slash), parent > first {
            let parentSegmentLen = path.distance(from: parent, to: tail)
            if parentSegmentLen < 30 { tail = parent }
        }
        let suffix = "…" + String(path[tail...])
        var end = first
        while end < tail {
            let afterEnd = path.index(after: end)
            guard afterEnd < tail, let next = path[afterEnd..<tail].firstIndex(of: slash) else { break }
            let candidate = String(path[...next]) + suffix
            if width(candidate) > availableWidth { break }
            end = next
        }
        return String(path[...end]) + suffix
    }
}

// MARK: - Source Pill Badge (`Server · {alias}` or `Local`)

@MainActor
private final class SourceBadgeView: NSView {
    private var text = ""
    private var isRemote = false
    var onClick: (() -> Void)?
    override var isFlipped: Bool { true }

    var preferredWidth: CGFloat {
        let textW = ceil((text as NSString).size(withAttributes: [.font: Typography.tabTitleSelected]).width)
        return textW + 14
    }

    func configure(text: String, isRemote: Bool, toolTip: String) {
        self.text = text
        self.isRemote = isRemote
        self.toolTip = toolTip
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius)
        (isRemote ? Palette.selected : Palette.canvas).setFill()
        path.fill()
        Palette.border.setStroke()
        path.lineWidth = 0.75
        path.stroke()

        let font = Typography.tabTitleSelected
        let textH = ceil(font.ascender - font.descender + 2)
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(
            in: NSRect(x: 4, y: (bounds.height - textH) / 2, width: max(0, bounds.width - 8), height: textH),
            withAttributes: [
                .font: font,
                .foregroundColor: isRemote ? Palette.accent : Palette.muted,
                .paragraphStyle: p
            ]
        )
    }
}

// MARK: - Breadcrumb Views

@MainActor
private final class CrumbSeparatorView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let font = Typography.address
        let h = ceil(font.ascender - font.descender + 2)
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        ("›" as NSString).draw(
            in: NSRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h),
            withAttributes: [.font: font, .foregroundColor: Palette.muted, .paragraphStyle: p]
        )
    }
}

@MainActor
private final class CrumbButton: NSView {
    var labelText = "" { didSet { needsDisplay = true } }
    var symbolName: String? { didSet { needsDisplay = true } }
    var crumbIcon: NSImage? { didSet { needsDisplay = true } }
    var folder: URL?
    var onPress: ((NSEvent?) -> Void)?
    var onDrop: (([URL], NSDragOperation) -> Bool)?

    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var dropHighlighted = false { didSet { if dropHighlighted != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .folderSplitterRemoteItems])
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
                if inside { onPress?(next) }
                return
            }
        }
        pressed = false
    }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { onPress?(event) }
    }
    override func accessibilityPerformPress() -> Bool { onPress?(nil); return true }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = draggingUpdated(sender)
        dropHighlighted = !op.isEmpty
        return op
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let folder else { return [] }
        let urls = FileDrop.readURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty,
              let mode = FileDrop.mode(for: urls, into: folder, operation: sender.draggingSourceOperationMask) else {
            dropHighlighted = false
            return []
        }
        dropHighlighted = true
        return mode == .copy ? .copy : .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dropHighlighted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { dropHighlighted = false }
        let urls = FileDrop.readURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        return onDrop?(urls, sender.draggingSourceOperationMask) ?? false
    }

    override func draw(_ dirtyRect: NSRect) {
        ChromeStyle.drawButtonWash(in: bounds, hovered: hovered || dropHighlighted, pressed: pressed, selected: dropHighlighted, enabled: true, radius: Metrics.smallRadius)
        if dropHighlighted {
            ChromeStyle.drawDropOutline(in: bounds, radius: Metrics.smallRadius)
        }
        if let symbolName {
            ChromeStyle.drawSymbol(symbolName, in: bounds, pointSize: 9.5, weight: .semibold, color: hovered ? Palette.text : Palette.muted)
            return
        }
        var x: CGFloat = 5
        if let icon = crumbIcon {
            icon.draw(in: NSRect(x: x, y: (bounds.height - 15) / 2, width: 15, height: 15))
            x += 18
        }
        let font = Typography.address
        let h = ceil(font.ascender - font.descender + 2)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingMiddle
        (labelText as NSString).draw(
            in: NSRect(x: x, y: (bounds.height - h) / 2, width: max(0, bounds.width - x - 4), height: h),
            withAttributes: [.font: font, .foregroundColor: Palette.text, .paragraphStyle: p]
        )
    }
}

// MARK: - Candidates Table & Row Views

@MainActor
private final class CandidateTableView: NSTableView {
    var onRowClick: ((Int, NSEvent) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let row = self.row(at: pt)
        guard row >= 0 else { return }
        if delegate?.tableView?(self, shouldSelectRow: row) ?? true {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        onRowClick?(row, event)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { super.otherMouseDown(with: event); return }
        let pt = convert(event.locationInWindow, from: nil)
        let row = self.row(at: pt)
        guard row >= 0 else { return }
        onRowClick?(row, event)
    }
}

@MainActor
private final class CandidateRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        let rect = bounds.insetBy(dx: 3, dy: 1)
        Palette.selected.setFill()
        NSBezierPath(roundedRect: rect, xRadius: Metrics.smallRadius, yRadius: Metrics.smallRadius).fill()
    }
}

/// Exact Windows `AddressCandidates.DrawRow` parity:
/// - 20×20 icon on the left (server badge or local file/folder icon)
/// - Line 1: file/folder name with matched tokens bolded
/// - Line 2: bold origin tag (`Local` or accent `Server · Alias`) + 5pt gap + compacted path preserving immediate parent.
@MainActor
private final class ChromeSearchRow: NSTableCellView {
    private var hit: SearchHit?
    private var query = ""
    private var iconImage: NSImage?
    private var isRemote = false
    private var originTag = ""
    private var fullDisplayPath = ""

    override var isFlipped: Bool { true }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { needsDisplay = true }
    }

    func configure(hit: SearchHit, query: String, icon: NSImage?) {
        self.hit = hit
        self.query = query
        self.iconImage = icon
        if let remote = SftpPath.parse(hit.path) {
            isRemote = true
            originTag = uiText("Server · {0}", remote.alias)
            fullDisplayPath = remote.path
        } else {
            isRemote = false
            originTag = uiText("Local")
            fullDisplayPath = PathText.abbreviated(hit.url)
        }
        toolTip = hit.path
        setAccessibilityLabel("\(hit.name), \(originTag), \(fullDisplayPath)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let hit else { return }
        let isSelected = (superview as? NSTableRowView)?.isSelected == true
        let iconSize: CGFloat = 20
        let iconRect = NSRect(x: 9, y: floor((bounds.height - iconSize) / 2), width: iconSize, height: iconSize)

        if let iconImage {
            if isRemote && isSelected {
                Palette.surface.setFill()
                NSBezierPath(roundedRect: iconRect.insetBy(dx: -1.5, dy: -1.5), xRadius: 3, yRadius: 3).fill()
            }
            iconImage.draw(in: iconRect)
        } else {
            ChromeStyle.drawSymbol(hit.isDirectory ? "folder" : "doc", in: iconRect, pointSize: 15, weight: .regular, color: Palette.muted)
        }

        let titleX: CGFloat = 39
        let contentWidth = max(0, bounds.width - titleX - 10)
        guard contentWidth > 10 else { return }

        // Line 1: Name with matched query tokens bolded.
        let name = PathText.nfc(hit.name)
        let titleFont = Typography.address
        let boldTitleFont = NSFont.systemFont(ofSize: titleFont.pointSize, weight: .semibold)
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byTruncatingTail
        let attributedName = NSMutableAttributedString(string: name, attributes: [
            .font: titleFont,
            .foregroundColor: Palette.text,
            .paragraphStyle: titleParagraph
        ])

        // Strip `Alias:` prefix if scoped before highlighting matched tokens.
        let rawQuery = AddressBarView.parseScopedServerQuery(query)?.term ?? query
        let tokens = PathText.nfc(rawQuery).split(whereSeparator: { $0.isWhitespace || $0 == "/" || $0 == "\"" }).map(String.init)
        for token in tokens where !token.isEmpty {
            var range = name.startIndex..<name.endIndex
            while let match = name.range(of: token, options: [.caseInsensitive, .diacriticInsensitive], range: range) {
                attributedName.addAttribute(.font, value: boldTitleFont, range: NSRange(match, in: name))
                guard match.upperBound < name.endIndex else { break }
                range = match.upperBound..<name.endIndex
            }
        }
        let line1H = ceil(titleFont.ascender - titleFont.descender + 2)
        attributedName.draw(in: NSRect(x: titleX, y: 4, width: contentWidth, height: line1H))

        // Line 2: Bold origin tag (`Local` or accent `Server · Alias`) + 5pt gap + compacted path preserving immediate parent.
        let subFont = Typography.status
        let boldSubFont = NSFont.systemFont(ofSize: subFont.pointSize, weight: .semibold)
        let line2Y = 4 + line1H + 1
        let line2H = ceil(subFont.ascender - subFont.descender + 2)

        let measuredOrigin = ceil((originTag as NSString).size(withAttributes: [.font: boldSubFont]).width) + 2
        let tagWidth = min(contentWidth * 0.5, measuredOrigin)
        let tagParagraph = NSMutableParagraphStyle()
        tagParagraph.lineBreakMode = .byTruncatingTail
        let tagColor: NSColor = isRemote ? Palette.accent : Palette.text
        (originTag as NSString).draw(
            in: NSRect(x: titleX, y: line2Y, width: tagWidth, height: line2H),
            withAttributes: [.font: boldSubFont, .foregroundColor: tagColor, .paragraphStyle: tagParagraph]
        )

        let pathX = titleX + tagWidth + 5
        let pathWidth = max(0, titleX + contentWidth - pathX)
        if pathWidth > 12 {
            let compacted = fullDisplayPath.count > 22
                ? AddressBarView.compactPath(fullDisplayPath, font: subFont, availableWidth: pathWidth)
                : fullDisplayPath
            let pathParagraph = NSMutableParagraphStyle()
            pathParagraph.lineBreakMode = .byTruncatingMiddle
            (compacted as NSString).draw(
                in: NSRect(x: pathX, y: line2Y, width: pathWidth, height: line2H),
                withAttributes: [.font: subFont, .foregroundColor: Palette.muted, .paragraphStyle: pathParagraph]
            )
        }
    }
}
