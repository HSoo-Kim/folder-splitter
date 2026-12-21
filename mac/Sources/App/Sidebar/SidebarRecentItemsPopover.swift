import AppKit

/// Popover listing recently opened folders (`AppServices.shared.history.recentFolders`) and
/// recently modified local files (scanned asynchronously off the main thread). Clicking any item
/// opens it in the active pane (`⌘`/middle-click opens in a new tab).
@MainActor final class SidebarRecentItemsPopoverController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    struct RecentRow: Sendable {
        let url: URL
        let title: String
        let subtitle: String
        let isFolder: Bool
        let modified: Date?
    }

    var onOpen: ((URL, OpenDisposition) -> Void)?
    var onClose: (() -> Void)?

    private let headerLabel = NSTextField(labelWithString: "")
    private let clearButton = NSButton()
    private let table = RecentItemsTableView()
    private let scroll = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private var rows: [RecentRow] = []
    private var loadTask: Task<Void, Never>?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 340))
        root.wantsLayer = true
        root.layer?.backgroundColor = Palette.canvas.cgColor
        view = root

        headerLabel.stringValue = uiText("Recent items")
        headerLabel.font = Typography.sectionHeader
        headerLabel.textColor = Palette.muted

        clearButton.title = tr("Clear", "지우기", "清除", "消去")
        clearButton.bezelStyle = .inline
        clearButton.isBordered = false
        clearButton.font = NSFont.systemFont(ofSize: 11)
        clearButton.target = self
        clearButton.action = #selector(clearRecents)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("recent"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 36
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.onRowClicked = { [weak self] row, newTab in
            self?.openRow(row, newTab: newTab)
        }

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        emptyLabel.stringValue = uiText("No recent locations")
        emptyLabel.font = Typography.list(SettingsStore.shared.settings.textSize)
        emptyLabel.textColor = Palette.muted
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = Palette.border.cgColor

        for child in [headerLabel, clearButton, separator, scroll, emptyLabel] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }

        NSLayoutConstraint.activate([
            headerLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            headerLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            clearButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            clearButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),

            separator.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 8),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4),

            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
        ])

        clearButton.attributedTitle = NSAttributedString(
            string: clearButton.title,
            attributes: [.foregroundColor: Palette.accent, .font: NSFont.systemFont(ofSize: 11)]
        )
        loadRecentItems()
    }

    deinit { loadTask?.cancel() }

    private func loadRecentItems() {
        let recentFolders = AppServices.shared.history.recentFolders
        rows = recentFolders.map { url in
            RecentRow(
                url: url,
                title: LocationURL.displayName(of: url),
                subtitle: LocationURL.abbreviated(url),
                isFolder: true,
                modified: nil
            )
        }
        table.reloadData()
        emptyLabel.isHidden = !rows.isEmpty

        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let recentFiles = await Task.detached(priority: .userInitiated) { () -> [RecentRow] in
                let fm = FileManager.default
                let roots = [
                    fm.urls(for: .desktopDirectory, in: .userDomainMask).first,
                    fm.urls(for: .downloadsDirectory, in: .userDomainMask).first,
                    fm.urls(for: .documentDirectory, in: .userDomainMask).first
                ].compactMap { $0 }
                let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey, .localizedNameKey]
                var found: [(url: URL, title: String, date: Date)] = []
                for root in roots {
                    if Task.isCancelled { return [] }
                    guard let items = try? fm.contentsOfDirectory(
                        at: root,
                        includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles]
                    ) else { continue }
                    for item in items.prefix(80) {
                        guard let vals = try? item.resourceValues(forKeys: Set(keys)),
                              !(vals.isDirectory == true && vals.isPackage != true),
                              let date = vals.contentModificationDate else { continue }
                        found.append((item.standardizedFileURL, FileName.display(vals.localizedName ?? item.lastPathComponent), date))
                    }
                }
                found.sort { $0.date > $1.date }
                return found.prefix(15).map { entry in
                    RecentRow(
                        url: entry.url,
                        title: entry.title,
                        subtitle: PathText.abbreviated(entry.url.deletingLastPathComponent()),
                        isFolder: false,
                        modified: entry.date
                    )
                }
            }.value

            guard let self, !Task.isCancelled else { return }
            var combined = self.rows
            var seen = Set(combined.map { SidebarFavoritesSupport.canonicalKey(for: $0.url) })
            for file in recentFiles {
                let key = SidebarFavoritesSupport.canonicalKey(for: file.url)
                if seen.insert(key).inserted { combined.append(file) }
            }
            self.rows = combined
            self.table.reloadData()
            self.emptyLabel.isHidden = !combined.isEmpty
        }
    }

    @objc private func clearRecents() {
        AppServices.shared.history.forgetAll()
        loadRecentItems()
    }

    private func openRow(_ row: Int, newTab: Bool) {
        guard rows.indices.contains(row) else { return }
        let target = rows[row].url
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        onOpen?(target, newTab ? .newTab(activate: shift) : .current)
        onClose?()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        let cell = NSTableCellView()

        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyDown
        if LocationURL.isSFTP(item.url), let alias = LocationURL.sftpAlias(of: item.url) {
            icon.image = SidebarBadgeIcon.image(for: alias)
        } else {
            let symbol = item.isFolder ? "folder" : "doc"
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.contentTintColor = Palette.muted
        }

        let title = NSTextField(labelWithString: item.title)
        title.font = Typography.list(SettingsStore.shared.settings.textSize)
        title.textColor = Palette.text
        title.lineBreakMode = .byTruncatingTail

        let subtitle = NSTextField(labelWithString: item.subtitle)
        subtitle.font = NSFont.systemFont(ofSize: 10)
        subtitle.textColor = Palette.muted
        subtitle.lineBreakMode = .byTruncatingMiddle

        for child in [icon, title, subtitle] {
            child.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(child)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),

            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
            title.topAnchor.constraint(equalTo: cell.topAnchor, constant: 3),

            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1)
        ])
        return cell
    }
}

private final class RecentItemsTableView: NSTableView {
    var onRowClicked: ((Int, Bool) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        super.mouseDown(with: event)
        if row >= 0 {
            onRowClicked?(row, event.modifierFlags.contains(.command))
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            let row = self.row(at: convert(event.locationInWindow, from: nil))
            if row >= 0 { onRowClicked?(row, true) }
        } else {
            super.otherMouseDown(with: event)
        }
    }
}
