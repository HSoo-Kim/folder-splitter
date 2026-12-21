import AppKit
import UniformTypeIdentifiers

// MARK: - Colored Server Badge Icon (matching Windows Theme.ServerIcons)

@MainActor enum SidebarBadgeIcon {
    /// Crisp 16×16 colored rounded-square server rack badge matching Windows `Theme.ServerIcons`.
    static func image(for alias: String, size: CGFloat = 16) -> NSImage {
        let color = Palette.serverBadgeColor(for: alias)
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: inset, xRadius: 3.5, yRadius: 3.5)
            color.setFill()
            path.fill()

            NSColor.white.withAlphaComponent(0.95).setFill()
            // Two crisp server rack blades + indicator dots
            let bladeW = rect.width - 5.5
            let bladeH: CGFloat = 2.4
            let x = (rect.width - bladeW) / 2
            NSBezierPath(roundedRect: NSRect(x: x, y: rect.height * 0.58, width: bladeW, height: bladeH), xRadius: 0.8, yRadius: 0.8).fill()
            NSBezierPath(roundedRect: NSRect(x: x, y: rect.height * 0.28, width: bladeW, height: bladeH), xRadius: 0.8, yRadius: 0.8).fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}

// MARK: - Sidebar Entry Model (Local + Remote SFTP Safe)

struct SidebarEntry: @unchecked Sendable {
    let url: URL
    var title: String
    let icon: NSImage
    var symbol: String?
    let missing: Bool
    let ejectable: Bool
    let isSymlink: Bool
    let isRemote: Bool
    let serverAlias: String?

    init(
        url: URL,
        title: String,
        icon: NSImage,
        symbol: String? = nil,
        missing: Bool = false,
        ejectable: Bool = false,
        isSymlink: Bool = false,
        isRemote: Bool = false,
        serverAlias: String? = nil
    ) {
        self.url = url
        self.title = title
        self.icon = icon
        self.symbol = symbol
        self.missing = missing
        self.ejectable = ejectable
        self.isSymlink = isSymlink
        self.isRemote = isRemote
        self.serverAlias = serverAlias
    }

    static func cached(_ url: URL) -> SidebarEntry {
        if let remote = LocationURL.sftpPath(from: url) {
            return SidebarEntry(
                url: url,
                title: LocationURL.displayName(of: url),
                icon: NSImage(),
                symbol: nil,
                missing: false,
                ejectable: false,
                isSymlink: false,
                isRemote: true,
                serverAlias: remote.alias
            )
        }
        let fallbackIcon = NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage()
        return SidebarEntry(
            url: url,
            title: FileName.display(PathText.nfc(url.lastPathComponent)),
            icon: fallbackIcon,
            symbol: "folder",
            missing: false,
            ejectable: false,
            isSymlink: false,
            isRemote: false,
            serverAlias: nil
        )
    }

    /// Reads filesystem metadata for local URLs ONLY; `sftp://` URLs never touch `FileManager`
    /// or `NSWorkspace.icon(forFile:)`.
    static func read(_ url: URL, isLocation: Bool = false) -> SidebarEntry {
        if let remote = LocationURL.sftpPath(from: url) {
            return SidebarEntry(
                url: url,
                title: LocationURL.displayName(of: url),
                icon: NSImage(),
                symbol: nil,
                missing: false,
                ejectable: false,
                isSymlink: false,
                isRemote: true,
                serverAlias: remote.alias
            )
        }

        let fm = FileManager.default
        let values = try? url.resourceValues(forKeys: [
            .localizedNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
            .volumeIsLocalKey, .isSymbolicLinkKey
        ])
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL
        let std = url.standardizedFileURL
        let trash = home.appendingPathComponent(".Trash", isDirectory: true).standardizedFileURL
        let symbols = [
            "Desktop": "menubar.dock.rectangle",
            "Documents": "doc",
            "Downloads": "arrow.down.circle",
            "Pictures": "photo",
            "Music": "music.note",
            "Movies": "film"
        ]
        let symbol: String?
        if std == home { symbol = "house" }
        else if std == trash { symbol = "trash" }
        else if std.path == "/Volumes" { symbol = "desktopcomputer" }
        else if std.deletingLastPathComponent() == home { symbol = symbols[std.lastPathComponent] }
        else if isLocation { symbol = "externaldrive" }
        else { symbol = nil }

        let title: String
        if std == home { title = uiText("Home") }
        else if std == trash { title = tr("Trash", "휴지통", "废纸篓", "ゴミ箱") }
        else if std.path == "/Volumes" { title = uiText("Computer") }
        else { title = FileName.display(values?.localizedName ?? std.lastPathComponent) }

        let isSymlink = values?.isSymbolicLink == true
        let ejectable = isLocation && (
            values?.volumeIsEjectable == true
            || values?.volumeIsRemovable == true
            || values?.volumeIsLocal == false
        )
        let missing = !fm.fileExists(atPath: std.path)
        let icon = NSWorkspace.shared.icon(forFile: std.path)

        return SidebarEntry(
            url: std,
            title: title,
            icon: icon,
            symbol: symbol,
            missing: missing,
            ejectable: ejectable,
            isSymlink: isSymlink,
            isRemote: false,
            serverAlias: nil
        )
    }
}

// MARK: - Finder Favorites Importer & JSON Import/Export

enum SidebarFavoritesSupport {
    /// Canonical deduplication key: preserves case-sensitive POSIX paths for `sftp://` URLs
    /// (case-insensitive server alias only) while folding local paths on macOS case-insensitively.
    static func canonicalKey(for url: URL) -> String {
        if let remote = LocationURL.sftpPath(from: url) {
            return remote.canonicalKey
        }
        return PathText.nfc(url.standardizedFileURL.path).lowercased()
    }

    private static let sharedFileListNames = [
        "com.apple.LSSharedFileList.FavoriteItems.sfl3",
        "com.apple.LSSharedFileList.FavoriteItems.sfl2"
    ]

    /// Reads Finder sidebar favorite folders off the main thread without mounting offline volumes.
    /// Falls back gracefully to standard Finder sidebar folders when macOS privacy blocks `.sfl` access.
    static func readFinderFavorites() async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let supportDir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/com.apple.sharedfilelist", isDirectory: true)
            var found: [String] = []
            var seen = Set<String>()

            func appendIfValid(_ url: URL) {
                let std = url.standardizedFileURL
                guard std.isFileURL, std.path.hasPrefix("/") else { return }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: std.path, isDirectory: &isDir), isDir.boolValue else { return }
                let key = PathText.nfc(std.path).lowercased()
                if seen.insert(key).inserted {
                    found.append(PathText.nfc(std.path))
                }
            }

            for filename in sharedFileListNames {
                let fileURL = supportDir.appendingPathComponent(filename)
                guard let data = try? Data(contentsOf: fileURL),
                      let root = try? NSKeyedUnarchiver.unarchivedObject(
                          ofClasses: [NSDictionary.self, NSArray.self, NSData.self, NSString.self, NSURL.self, NSNumber.self],
                          from: data
                      ) as? NSDictionary,
                      let items = root["items"] as? [Any] else { continue }

                for item in items {
                    guard let dict = item as? NSDictionary,
                          let bookmark = dict["Bookmark"] as? Data else { continue }
                    var stale = false
                    if let resolved = try? URL(
                        resolvingBookmarkData: bookmark,
                        options: [.withoutUI, .withoutMounting],
                        relativeTo: nil,
                        bookmarkDataIsStale: &stale
                    ) {
                        appendIfValid(resolved)
                    }
                }
                if !found.isEmpty { break }
            }

            if found.isEmpty {
                let home = fm.homeDirectoryForCurrentUser
                let standardCandidates: [URL?] = [
                    fm.urls(for: .desktopDirectory, in: .userDomainMask).first,
                    fm.urls(for: .documentDirectory, in: .userDomainMask).first,
                    fm.urls(for: .downloadsDirectory, in: .userDomainMask).first,
                    home.appendingPathComponent("Pictures", isDirectory: true),
                    home.appendingPathComponent("Music", isDirectory: true),
                    home.appendingPathComponent("Movies", isDirectory: true),
                    URL(fileURLWithPath: "/Applications", isDirectory: true)
                ]
                for candidate in standardCandidates.compactMap({ $0 }) {
                    appendIfValid(candidate)
                }
            }
            return found
        }.value
    }

    /// Parses favorites from a JSON file (supports `["/path", ...]` or `{ "favorites": [...] }`).
    static func parseFavoritesJSON(data: Data) throws -> [String] {
        if let direct = try? JSONDecoder().decode([String].self, from: data) {
            return direct
        }
        struct Wrapper: Decodable {
            let favorites: [String]?
            let Favorites: [String]?
        }
        let wrapped = try JSONDecoder().decode(Wrapper.self, from: data)
        if let list = wrapped.favorites ?? wrapped.Favorites {
            return list
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    static func encodeFavoritesJSON(paths: [String]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(paths)
    }

    @MainActor
    static func presentImportJSON(in window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.title = tr("Import favorites", "즐겨찾기 가져오기", "导入收藏夹", "お気に入りをインポート")

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let fileURL = panel.url else { return }
            Task {
                do {
                    let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: fileURL) }.value
                    let paths = try parseFavoritesJSON(data: data)
                    let added = AppServices.shared.favorites.importPaths(paths)
                    let alert = NSAlert()
                    alert.alertStyle = .informational
                    alert.messageText = tr(
                        "Imported \(added) favorites.",
                        "즐겨찾기 \(added)개를 가져왔습니다.",
                        "已导入 \(added) 个收藏。",
                        "お気に入りを \(added) 件インポートしました。"
                    )
                    if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
                } catch {
                    let alert = NSAlert(error: error)
                    if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
                }
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handleResponse) }
        else { handleResponse(panel.runModal()) }
    }

    @MainActor
    static func presentExportJSON(in window: NSWindow?) {
        let paths = AppServices.shared.favorites.exportPaths()
        guard !paths.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "FolderSplitter-Favorites.json"
        panel.title = tr("Export favorites", "즐겨찾기 내보내기", "导出收藏夹", "お気に入りをエクスポート")

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let targetURL = panel.url else { return }
            Task {
                do {
                    let data = try encodeFavoritesJSON(paths: paths)
                    try await Task.detached(priority: .userInitiated) {
                        try data.write(to: targetURL, options: .atomic)
                    }.value
                } catch {
                    let alert = NSAlert(error: error)
                    if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
                }
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handleResponse) }
        else { handleResponse(panel.runModal()) }
    }

    /// Fallback Restore Favorites sheet matching Windows `ShowRestoreFavorites()` when
    /// `UIHooks.presentRestoreFavorites` has not been installed by another slice.
    @MainActor
    static func presentFallbackRestoreFavorites(in hostWindow: NSWindow) {
        let controller = SidebarRestoreFavoritesSheetController()
        let sheetWindow = NSWindow(contentViewController: controller)
        sheetWindow.title = uiText("Restore favorites")
        sheetWindow.styleMask = [.titled, .closable, .resizable]
        sheetWindow.setContentSize(NSSize(width: 520, height: 360))
        sheetWindow.minSize = NSSize(width: 400, height: 260)
        sheetWindow.backgroundColor = Palette.canvas
        controller.onDismiss = { [weak hostWindow, weak sheetWindow] in
            if let sheetWindow { hostWindow?.endSheet(sheetWindow) }
        }
        hostWindow.beginSheet(sheetWindow)
    }
}

// MARK: - Fallback Restore Favorites Sheet

@MainActor private final class SidebarRestoreFavoritesSheetController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onDismiss: (() -> Void)?
    private var candidates: [(label: String, url: URL)] = []
    private let table = NSTableView()
    private let restoreButton = NSButton()
    private let cancelButton = NSButton()

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 360))
        root.wantsLayer = true
        root.layer?.backgroundColor = Palette.canvas.cgColor
        view = root

        let favs = AppServices.shared.favorites
        var seen = Set<String>()
        for url in favs.deletedFavorites {
            let key = SidebarFavoritesSupport.canonicalKey(for: url)
            if seen.insert(key).inserted {
                let title = LocationURL.displayName(of: url)
                candidates.append(("\(title) — \(LocationURL.abbreviated(url))", url))
            }
        }
        let fm = FileManager.default
        let standards: [URL?] = [
            fm.homeDirectoryForCurrentUser,
            fm.urls(for: .desktopDirectory, in: .userDomainMask).first,
            fm.urls(for: .downloadsDirectory, in: .userDomainMask).first,
            fm.urls(for: .documentDirectory, in: .userDomainMask).first,
            URL(fileURLWithPath: "/Volumes", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        ]
        for url in standards.compactMap({ $0 }) where !favs.contains(url) {
            let key = SidebarFavoritesSupport.canonicalKey(for: url)
            if seen.insert(key).inserted {
                candidates.append(("\(LocationURL.displayName(of: url)) — \(LocationURL.abbreviated(url))", url))
            }
        }

        let heading = NSTextField(wrappingLabelWithString: uiText("Removed favorites and standard locations (including Recycle Bin). Select items to restore."))
        heading.font = Typography.list(SettingsStore.shared.settings.textSize)
        heading.textColor = Palette.muted

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        table.addTableColumn(col)
        table.headerView = nil
        table.allowsMultipleSelection = true
        table.rowHeight = 24
        table.backgroundColor = Palette.listBackground
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Palette.listBackground
        scroll.borderType = .bezelBorder

        restoreButton.title = uiText("Restore selected")
        restoreButton.bezelStyle = .rounded
        restoreButton.keyEquivalent = "\r"
        restoreButton.target = self
        restoreButton.action = #selector(restoreSelected)
        restoreButton.isEnabled = false

        cancelButton.title = uiText("Cancel")
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)

        let buttons = NSStackView(views: [cancelButton, restoreButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        for child in [heading, scroll, buttons] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            heading.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),

            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { candidates.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: candidates[row].label)
        label.font = Typography.list(SettingsStore.shared.settings.textSize)
        label.textColor = Palette.text
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        restoreButton.isEnabled = !table.selectedRowIndexes.isEmpty
    }

    @objc private func restoreSelected() {
        let selected = table.selectedRowIndexes.map { candidates[$0].url }
        if !selected.isEmpty {
            AppServices.shared.favorites.restore(selected)
        }
        onDismiss?()
    }

    @objc private func cancelClicked() {
        onDismiss?()
    }
}
