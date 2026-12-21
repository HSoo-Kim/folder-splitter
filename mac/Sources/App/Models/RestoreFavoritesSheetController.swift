import AppKit

/// Exact port of Windows `MainForm.ShowRestoreFavorites`: lists previously removed favorites
/// and missing standard folders (Home, Desktop, Downloads, Documents) with checkboxes to restore.
@MainActor
final class RestoreFavoritesSheetController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private struct Candidate {
        let url: URL
        let title: String
        let detail: String
        let isStandard: Bool
    }

    private var candidates: [Candidate] = []
    private var checkedRows = Set<Int>()
    private var tableView: NSTableView!
    private var restoreButton: NSButton!
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")

    static func present(in window: NSWindow) {
        let controller = RestoreFavoritesSheetController()
        guard let sheet = controller.window else { return }
        window.beginSheet(sheet) { [controller] _ in
            _ = controller
        }
    }

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = uiText("Restore favorites")
        window.minSize = NSSize(width: 460, height: 300)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        loadCandidates()
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func loadCandidates() {
        let favorites = AppServices.shared?.favorites
        let activeKeys = Set((favorites?.favorites ?? []).map(Self.locationKey(_:)))
        var seen = activeKeys
        var items: [Candidate] = []

        for url in favorites?.deletedFavorites ?? [] {
            let key = Self.locationKey(url)
            guard seen.insert(key).inserted else { continue }
            items.append(Candidate(
                url: url,
                title: LocationURL.displayName(of: url),
                detail: LocationURL.abbreviated(url),
                isStandard: false
            ))
        }

        let standardFolders: [StandardFolder] = [.home, .desktop, .downloads, .documents]
        let fm = FileManager.default
        for standard in standardFolders {
            guard let url = standard.url?.standardizedFileURL,
                  fm.fileExists(atPath: url.path) else { continue }
            let key = Self.locationKey(url)
            guard seen.insert(key).inserted else { continue }
            items.append(Candidate(
                url: url,
                title: standard.title,
                detail: LocationURL.abbreviated(url),
                isStandard: true
            ))
        }

        candidates = items
    }

    private static func locationKey(_ url: URL) -> String {
        if let remote = LocationURL.sftpPath(from: url) {
            return remote.canonicalKey
        }
        return PathText.nfc(url.standardizedFileURL.path).lowercased()
    }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = Palette.canvas.cgColor

        let heading = NSTextField(labelWithString: uiText("Restore favorites"))
        heading.font = Typography.title()
        heading.textColor = Palette.text

        let subtitle = NSTextField(wrappingLabelWithString: tr(
            "Removed favorites and standard locations. Select items to restore.",
            "제거한 즐겨찾기 및 기본 위치입니다. 복원할 항목을 선택하세요.",
            "已移除的收藏和标准位置。请选择要恢复的项目。",
            "削除したお気に入りと標準の場所です。復元する項目を選択してください。"
        ))
        subtitle.font = Typography.list(.small)
        subtitle.textColor = Palette.muted

        let table = NSTableView()
        table.rowHeight = 32
        table.headerView = nil
        table.backgroundColor = Palette.listBackground
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(uiText("Restore favorites"))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("favorite"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        tableView = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = Palette.listBackground

        emptyLabel.stringValue = tr(
            "There are no removed favorites or missing standard locations to restore.",
            "복원할 즐겨찾기나 누락된 기본 위치가 없습니다.",
            "没有可恢复的已移除收藏或缺失的标准位置。",
            "復元できる削除済みのお気に入りや不足している標準の場所はありません。"
        )
        emptyLabel.font = Typography.list(.medium)
        emptyLabel.textColor = Palette.muted
        emptyLabel.alignment = .center
        emptyLabel.isHidden = !candidates.isEmpty

        let cancelButton = NSButton(title: uiText("Cancel"), target: self, action: #selector(cancel(_:)))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.font = Typography.list(.medium)

        restoreButton = NSButton(title: uiText("Restore selected"), target: self, action: #selector(restoreSelected(_:)))
        restoreButton.bezelStyle = .rounded
        restoreButton.keyEquivalent = "\r"
        restoreButton.font = Typography.list(.medium)
        restoreButton.isEnabled = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spacer, cancelButton, restoreButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = Metrics.s

        let content = NSStackView(views: [heading, subtitle, scroll, footer])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Metrics.m
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.xl),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.xl),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.xl),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.l),
            subtitle.widthAnchor.constraint(equalTo: content.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            footer.widthAnchor.constraint(equalTo: content.widthAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -32)
        ])
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        candidates.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard candidates.indices.contains(row) else { return nil }
        let candidate = candidates[row]

        let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRow(_:)))
        checkbox.tag = row
        checkbox.state = checkedRows.contains(row) ? .on : .off
        checkbox.setAccessibilityLabel(candidate.title)
        checkbox.setContentHuggingPriority(.required, for: .horizontal)

        let iconView = NSImageView()
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18)
        ])
        if let remote = LocationURL.sftpPath(from: candidate.url) {
            iconView.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
            iconView.contentTintColor = Palette.serverBadgeColor(for: remote.alias)
        } else {
            iconView.image = NSWorkspace.shared.icon(forFile: candidate.url.path)
        }

        let titleLabel = NSTextField(labelWithString: candidate.title)
        titleLabel.font = Typography.list(.medium)
        titleLabel.textColor = Palette.text
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        let pathLabel = NSTextField(labelWithString: candidate.detail)
        pathLabel.font = Typography.list(.small)
        pathLabel.textColor = Palette.muted
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [checkbox, iconView, titleLabel, pathLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Metrics.s
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Metrics.s, bottom: 0, right: Metrics.s)
        stack.toolTip = candidate.detail
        return stack
    }

    @objc private func toggleRow(_ sender: NSButton) {
        let row = sender.tag
        guard candidates.indices.contains(row) else { return }
        if sender.state == .on {
            checkedRows.insert(row)
        } else {
            checkedRows.remove(row)
        }
        restoreButton.isEnabled = !checkedRows.isEmpty
    }

    @objc private func restoreSelected(_ sender: Any?) {
        let urls = checkedRows.sorted().compactMap { candidates.indices.contains($0) ? candidates[$0].url : nil }
        if !urls.isEmpty {
            AppServices.shared?.favorites.restore(urls)
        }
        closeSheet(response: .OK)
    }

    @objc private func cancel(_ sender: Any?) {
        closeSheet(response: .cancel)
    }

    private func closeSheet(response: NSApplication.ModalResponse) {
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window, returnCode: response)
        } else {
            window.orderOut(nil)
        }
    }
}
