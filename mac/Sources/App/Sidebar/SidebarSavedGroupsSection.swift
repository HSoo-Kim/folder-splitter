import AppKit

/// Section 4 of the Windows-parity Sidebar (`MainForm.SavedGroups.cs`):
/// - Visible ONLY when `AppServices.shared.savedGroups` has ≥1 saved group (0 height when empty)
/// - Collapsible `▾ Saved groups` header, max 6 visible pill rows scrolling vertically when > 6
/// - Renders colored rounded pills (`Palette.tabGroupColors`) with folder glyph, group name, and tab count
/// - Click opens/focuses saved group (`onOpenSavedGroup`); `⌘`/middle-click opens paths as tabs
/// - Right-click menu: `Open`, `Open in new window`, `Rename…`, `Delete`
@MainActor final class SidebarSavedGroupsSectionView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onOpenSavedGroup: ((SavedGroup, Bool) -> Void)?
    var onOpenGroupPathsAsTabs: (([URL], Bool) -> Void)?
    var onHeightChanged: (() -> Void)?

    private let separator = NSView()
    private let headerButton = SidebarQuietButton(title: "", color: Palette.muted, font: Typography.sectionHeader)
    private let scroll = NSScrollView()
    private let table = SavedGroupsTableView()
    private var groups: [SavedGroup] = []
    private var isExpanded = true
    private var heightConstraint: NSLayoutConstraint!
    private var scrollHeightConstraint: NSLayoutConstraint!

    private let headerHeight: CGFloat = 28
    private let rowHeight: CGFloat = 30
    private let maxVisibleRows = 6

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityIdentifier(AccessibilityID.sidebarSavedGroups)
        setAccessibilityLabel(uiText("Saved groups"))

        separator.wantsLayer = true

        headerButton.onClick = { [weak self] _ in
            guard let self else { return }
            self.isExpanded.toggle()
            self.reload()
        }

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("savedGroup"))
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.onRowClick = { [weak self] row, openAsTabs, activate in
            self?.handleRowClick(row: row, openAsTabs: openAsTabs, activate: activate)
        }
        table.onContextMenu = { [weak self] row in
            self?.makeContextMenu(for: row)
        }
        table.onHoverRowChanged = { [weak self] oldRow, newRow in
            guard let self else { return }
            if oldRow >= 0, let cell = self.table.view(atColumn: 0, row: oldRow, makeIfNecessary: false) as? SavedGroupPillCell {
                cell.setHovered(false)
            }
            if newRow >= 0, let cell = self.table.view(atColumn: 0, row: newRow, makeIfNecessary: false) as? SavedGroupPillCell {
                cell.setHovered(true)
            }
        }

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        for child in [separator, headerButton, scroll] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }

        heightConstraint = heightAnchor.constraint(equalToConstant: 0)
        scrollHeightConstraint = scroll.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            separator.heightAnchor.constraint(equalToConstant: 1),

            headerButton.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 2),
            headerButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            headerButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            headerButton.heightAnchor.constraint(equalToConstant: headerHeight),

            scroll.topAnchor.constraint(equalTo: headerButton.bottomAnchor, constant: 2),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollHeightConstraint,

            heightConstraint
        ])

        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func reload() {
        groups = AppServices.shared?.savedGroups?.groups ?? []
        layer?.backgroundColor = Palette.sidebar.cgColor
        separator.layer?.backgroundColor = Palette.border.cgColor

        let hasGroups = !groups.isEmpty
        isHidden = !hasGroups

        let chevron = isExpanded ? "▾ " : "▸ "
        headerButton.update(
            title: chevron + uiText("Saved groups"),
            color: Palette.muted,
            font: Typography.sectionHeader
        )
        headerButton.toolTip = uiText("Collapse / expand saved groups")
        headerButton.setAccessibilityLabel(uiText("Saved groups"))

        scroll.isHidden = !hasGroups || !isExpanded
        let visibleRows = (hasGroups && isExpanded) ? min(maxVisibleRows, groups.count) : 0
        let listHeight = CGFloat(visibleRows) * rowHeight
        scrollHeightConstraint.constant = listHeight
        heightConstraint.constant = hasGroups ? (1 + 2 + headerHeight + 2 + listHeight + 4) : 0

        table.reloadData()
        onHeightChanged?()
    }

    private func handleRowClick(row: Int, openAsTabs: Bool, activate: Bool) {
        guard groups.indices.contains(row) else { return }
        let group = groups[row]
        if openAsTabs {
            let urls = group.paths.compactMap { LocationURL.parse($0) }
            if !urls.isEmpty { onOpenGroupPathsAsTabs?(urls, activate) }
        } else {
            onOpenSavedGroup?(group, false)
        }
    }

    private func makeContextMenu(for row: Int) -> NSMenu? {
        guard groups.indices.contains(row) else { return nil }
        let group = groups[row]
        let menu = NSMenu()

        let openItem = NSMenuItem(title: uiText("Open"), action: #selector(menuOpen(_:)), keyEquivalent: "")
        openItem.target = self; openItem.representedObject = group; menu.addItem(openItem)

        let newWindowItem = NSMenuItem(title: uiText("Open in new window"), action: #selector(menuOpenInNewWindow(_:)), keyEquivalent: "")
        newWindowItem.target = self; newWindowItem.representedObject = group; menu.addItem(newWindowItem)

        menu.addItem(.separator())

        let renameItem = NSMenuItem(title: uiText("Rename") + "…", action: #selector(menuRename(_:)), keyEquivalent: "")
        renameItem.target = self; renameItem.representedObject = group; menu.addItem(renameItem)

        let deleteItem = NSMenuItem(title: uiText("Delete"), action: #selector(menuDelete(_:)), keyEquivalent: "")
        deleteItem.target = self; deleteItem.representedObject = group; menu.addItem(deleteItem)

        return menu
    }

    @objc private func menuOpen(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? SavedGroup else { return }
        onOpenSavedGroup?(group, false)
    }

    @objc private func menuOpenInNewWindow(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? SavedGroup else { return }
        onOpenSavedGroup?(group, true)
    }

    @objc private func menuRename(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? SavedGroup else { return }
        let alert = NSAlert()
        alert.messageText = uiText("Rename saved group")
        alert.addButton(withTitle: uiText("Save"))
        alert.addButton(withTitle: uiText("Cancel"))

        let field = NSTextField(string: group.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.placeholderString = group.color.title
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let newName = String(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SavedGroup.maxNameLength))
        do {
            try AppServices.shared?.savedGroups?.rename(id: group.id, to: newName)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func menuDelete(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? SavedGroup else { return }
        AppServices.shared?.savedGroups?.delete(id: group.id)
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { groups.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard groups.indices.contains(row) else { return nil }
        let group = groups[row]
        let cell = SavedGroupPillCell(group: group)
        cell.setHovered(table.hoveredRow == row)
        return cell
    }
}

@MainActor private final class SavedGroupPillCell: NSTableCellView {
    private let pill = NSView()
    private let folderIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let colors: TabGroupColors

    init(group: SavedGroup) {
        self.colors = Palette.tabGroupColors(group.color)
        super.init(frame: .zero)

        let displayName = group.name.isEmpty ? group.color.title : group.name
        setAccessibilityRole(.button)
        setAccessibilityLabel(uiText("{0} ({1} tabs)", displayName, "\(group.paths.count)"))
        toolTip = uiText("{0} ({1} tabs)", displayName, "\(group.paths.count)")

        pill.wantsLayer = true
        pill.layer?.cornerRadius = 6
        pill.layer?.backgroundColor = colors.pill.cgColor
        pill.layer?.borderColor = colors.border.withAlphaComponent(0.6).cgColor
        pill.layer?.borderWidth = 0.75

        folderIcon.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
        folderIcon.contentTintColor = colors.fill
        folderIcon.imageScaling = .scaleProportionallyDown

        let listFont = Typography.list(SettingsStore.shared.settings.textSize)
        titleLabel.stringValue = displayName
        titleLabel.font = listFont
        titleLabel.textColor = colors.text
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.stringValue = "\(group.paths.count)"
        countLabel.font = Typography.listSecondary(SettingsStore.shared.settings.textSize)
        countLabel.textColor = colors.text
        countLabel.alignment = .right
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        pill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        for child in [folderIcon, titleLabel, countLabel] {
            child.translatesAutoresizingMaskIntoConstraints = false
            pill.addSubview(child)
        }
        textField = titleLabel

        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            pill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            pill.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            folderIcon.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 8),
            folderIcon.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            folderIcon.widthAnchor.constraint(equalToConstant: 14),
            folderIcon.heightAnchor.constraint(equalToConstant: 14),

            titleLabel.leadingAnchor.constraint(equalTo: folderIcon.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -6),

            countLabel.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -8),
            countLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setHovered(_ hovered: Bool) {
        pill.layer?.backgroundColor = (hovered ? colors.hover : colors.pill).cgColor
    }
}

private final class SavedGroupsTableView: NSTableView {
    var onRowClick: ((Int, Bool, Bool) -> Void)?
    var onContextMenu: ((Int) -> NSMenu?)?
    var onHoverRowChanged: ((Int, Int) -> Void)?
    private(set) var hoveredRow = -1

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
        updateHover(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        updateHover(-1)
    }

    private func updateHover(_ next: Int) {
        guard next != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = next
        onHoverRowChanged?(old, next)
    }

    override func mouseUp(with event: NSEvent) {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        guard clicked >= 0 else { super.mouseUp(with: event); return }
        let cmd = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        onRowClick?(clicked, cmd, shift)
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            let clicked = row(at: convert(event.locationInWindow, from: nil))
            if clicked >= 0 { onRowClick?(clicked, true, event.modifierFlags.contains(.shift)) }
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            let row = selectedRow
            if row >= 0 { onRowClick?(row, event.modifierFlags.contains(.command), event.modifierFlags.contains(.shift)) }
            return
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        return clicked >= 0 ? onContextMenu?(clicked) : nil
    }
}
