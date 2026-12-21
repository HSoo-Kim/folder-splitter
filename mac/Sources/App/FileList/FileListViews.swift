import AppKit

@MainActor
final class FileListStateStackView: NSStackView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit is NSButton { return hit }
        return nil
    }
}

@MainActor
final class FileListBackgroundView: NSView {
    weak var owner: FileListViewController?
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // NSView doesn't clip to bounds since the macOS 14 SDK; filling dirtyRect would paint
    // over neighbouring views (the pane's tab bar and address row).
    override func draw(_ dirtyRect: NSRect) {
        Palette.listBackground.setFill()
        bounds.intersection(dirtyRect).fill()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        owner?.handleEffectiveAppearanceChange()
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
        FileDragAccumulator.shared.clear()
        owner?.focus()
    }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 3 {
            owner?.activate()
            NSApp.sendAction(#selector(PaneCommands.goBack(_:)), to: nil, from: self)
            return
        }
        if event.buttonNumber == 4 {
            owner?.activate()
            NSApp.sendAction(#selector(PaneCommands.goForward(_:)), to: nil, from: self)
            return
        }
        super.otherMouseDown(with: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.focus()
        return owner?.contextMenu(for: nil)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        owner?.dragOperation(sender, target: owner?.folder) ?? []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        owner?.dragOperation(sender, target: owner?.folder) ?? []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        owner?.cancelSpringLoad()
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        owner?.performDrop(sender, target: owner?.folder) ?? false
    }
}

@MainActor
final class FileListHeaderView: NSTableHeaderView {
    weak var owner: FileListViewController?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipsToBounds = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.listBackground.setFill()
        bounds.intersection(dirtyRect).fill()
        super.draw(dirtyRect)
        // Bottom hairline separating header from rows
        Palette.border.setFill()
        NSRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }
}

@MainActor
final class FileListCornerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipsToBounds = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.listBackground.setFill()
        bounds.intersection(dirtyRect).fill()
        Palette.border.setFill()
        NSRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }
}

@MainActor
final class FileListHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let highlighted = self.isHighlighted
        (highlighted ? Palette.hover : Palette.listBackground).setFill()
        cellFrame.fill()

        // Column right border hairline
        Palette.border.setFill()
        NSRect(x: cellFrame.maxX - 1, y: cellFrame.minY + 3, width: 1, height: max(0, cellFrame.height - 6)).fill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()

        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let textRect = cellFrame.insetBy(dx: 8, dy: 2)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        let baseFont = FileListTypography.list(.small)
        let font = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: Palette.text,
            .paragraphStyle: paragraph
        ]
        let size = (stringValue as NSString).size(withAttributes: attrs)
        let y = textRect.minY + max(0, (textRect.height - size.height) / 2)
        let drawRect = NSRect(x: textRect.minX, y: y, width: max(0, textRect.width - 14), height: size.height)
        (stringValue as NSString).draw(in: drawRect, withAttributes: attrs)
    }

    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {
        guard priority == 0 else { return }
        let arrowRect = sortIndicatorRect(forBounds: cellFrame)
        let midX = arrowRect.midX
        let midY = arrowRect.midY
        let path = NSBezierPath()
        if ascending {
            path.move(to: NSPoint(x: midX - 3.5, y: midY + 1.5))
            path.line(to: NSPoint(x: midX, y: midY - 2.0))
            path.line(to: NSPoint(x: midX + 3.5, y: midY + 1.5))
        } else {
            path.move(to: NSPoint(x: midX - 3.5, y: midY - 1.5))
            path.line(to: NSPoint(x: midX, y: midY + 2.0))
            path.line(to: NSPoint(x: midX + 3.5, y: midY - 1.5))
        }
        path.lineWidth = 1.4
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        Palette.muted.setStroke()
        path.stroke()
    }
}

@MainActor
final class FileOutlineView: NSOutlineView {
    weak var owner: FileListViewController?
    private(set) var hoveredRow: Int = -1
    private var hoverTrackingArea: NSTrackingArea?
    private var didStartDragInMouseDown = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateHoveredRow(row(at: point))
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        updateHoveredRow(-1)
        super.mouseExited(with: event)
    }

    private func updateHoveredRow(_ next: Int) {
        guard next != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = next
        if old >= 0 && old < numberOfRows {
            rowView(atRow: old, makeIfNecessary: false)?.needsDisplay = true
        }
        if next >= 0 && next < numberOfRows {
            rowView(atRow: next, makeIfNecessary: false)?.needsDisplay = true
        }
    }

    override func drawBackground(inClipRect clipRect: NSRect) {
        Palette.listBackground.setFill()
        clipRect.fill()

        guard SettingsStore.shared.settings.highlightSortedColumn,
              owner?.viewSettings.viewMode == .list,
              let sortKey = owner?.viewSettings.sortKey else { return }
        let colIndex = column(withIdentifier: NSUserInterfaceItemIdentifier(sortKey.rawValue))
        guard colIndex >= 0 else { return }
        var colRect = rect(ofColumn: colIndex)
        if numberOfRows > 0 {
            let lastRowMaxY = rect(ofRow: numberOfRows - 1).maxY
            colRect.origin.y = max(colRect.origin.y, lastRowMaxY)
            colRect.size.height = max(0, clipRect.maxY - colRect.origin.y)
        }
        let tintRect = colRect.intersection(clipRect)
        if !tintRect.isEmpty {
            Palette.sortColumn.setFill()
            tintRect.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if owner?.renameURL == nil, window?.firstResponder !== self { window?.makeFirstResponder(self) }
        owner?.activate()

        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        let commandHeld = event.modifierFlags.contains(.command)
        let hitFileNode = clickedRow >= 0 && (item(atRow: clickedRow) is FileNode)
        let hitSelected = hitFileNode && selectedRowIndexes.contains(clickedRow)

        if let owner {
            if event.clickCount >= 2 || owner.isArchiveView {
                FileDragAccumulator.shared.clear()
            } else {
                FileDragAccumulator.shared.mouseDown(in: owner, commandHeld: commandHeld, hitSelectedItem: hitSelected)
            }
        }

        didStartDragInMouseDown = false
        super.mouseDown(with: event)

        if let owner, !owner.isArchiveView, event.clickCount < 2, !didStartDragInMouseDown {
            FileDragAccumulator.shared.mouseUp(in: owner, commandClickOnItem: commandHeld && hitFileNode)
        }
        didStartDragInMouseDown = false
    }

    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource) -> NSDraggingSession {
        didStartDragInMouseDown = true
        var allItems = items
        if let owner, !owner.isArchiveView {
            let extracted: [URL] = items.compactMap { ($0.item as? URL) ?? (($0.item as? NSURL) as URL?) }
            let initialURLs = extracted.isEmpty ? owner.selectedURLs : extracted
            let extras = FileDragAccumulator.shared.additionalURLs(for: owner, draggedURLs: initialURLs)
            if !extras.isEmpty {
                let anchorFrame = items.first?.draggingFrame ?? NSRect(x: 0, y: 0, width: 120, height: 22)
                var offset = 0
                for url in extras where LocationURL.isLocal(url) {
                    offset += 1
                    let dragItem = NSDraggingItem(pasteboardWriter: url as NSURL)
                    let icon = NSWorkspace.shared.icon(forFile: url.path)
                    icon.size = NSSize(width: 20, height: 20)
                    let shifted = anchorFrame.offsetBy(dx: CGFloat(offset) * 4, dy: CGFloat(offset) * 4)
                    dragItem.setDraggingFrame(shifted, contents: icon)
                    allItems.append(dragItem)
                }
                let extraRemote = extras.filter(LocationURL.isSFTP(_:))
                if !extraRemote.isEmpty,
                   let data = try? JSONEncoder().encode(extraRemote.map(LocationURL.serialize(_:))) {
                    offset += 1
                    let pbItem = NSPasteboardItem()
                    pbItem.setData(data, forType: .folderSplitterRemoteItems)
                    let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
                    let icon = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil) ?? NSImage()
                    icon.size = NSSize(width: 20, height: 20)
                    let shifted = anchorFrame.offsetBy(dx: CGFloat(offset) * 4, dy: CGFloat(offset) * 4)
                    dragItem.setDraggingFrame(shifted, contents: icon)
                    allItems.append(dragItem)
                }
            }
            FileDragAccumulator.shared.beginDrag()
        }
        return super.beginDraggingSession(with: allItems, event: event, source: source)
    }

    /// Like Finder, a click into a background window selects (or starts dragging) right away.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draggingExited(_ sender: NSDraggingInfo?) { owner?.cancelSpringLoad(); super.draggingExited(sender) }
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        owner?.activate()
        return result
    }
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        Task { @MainActor [weak self] in self?.owner?.refreshSelectionAppearance() }
        return result
    }
    override func keyDown(with event: NSEvent) { owner?.activate(); if owner?.handleKey(event) != true { super.keyDown(with: event) } }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 3 {
            owner?.activate()
            NSApp.sendAction(#selector(PaneCommands.goBack(_:)), to: nil, from: self)
            return
        }
        if event.buttonNumber == 4 {
            owner?.activate()
            NSApp.sendAction(#selector(PaneCommands.goForward(_:)), to: nil, from: self)
            return
        }
        guard event.buttonNumber == 2 else { super.otherMouseDown(with: event); return }
        let row = row(at: convert(event.locationInWindow, from: nil))
        if let node = item(atRow: row) as? FileNode { owner?.openItems([node.item.url], disposition: .newTab(activate: false)) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        if owner?.renameURL == nil, window?.firstResponder !== self { window?.makeFirstResponder(self) }
        owner?.activate()
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, item(atRow: row) is FileNode {
            if !selectedRowIndexes.contains(row) { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            return owner?.contextMenu(for: (item(atRow: row) as? FileNode)?.item)
        }
        deselectAll(nil)
        return owner?.contextMenu(for: nil)
    }
}

@MainActor
final class FileCollectionView: NSCollectionView {
    override func draggingExited(_ sender: NSDraggingInfo?) { owner?.cancelSpringLoad(); super.draggingExited(sender) }
    weak var owner: FileListViewController?
    private var didStartDragInMouseDown = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if owner?.renameURL == nil, window?.firstResponder !== self { window?.makeFirstResponder(self) }
        owner?.activate()

        let point = convert(event.locationInWindow, from: nil)
        let hitPath = indexPathForItem(at: point)
        let commandHeld = event.modifierFlags.contains(.command)
        let hitSelected = hitPath.map { selectionIndexPaths.contains($0) } ?? false

        if let owner {
            if event.clickCount >= 2 || owner.isArchiveView {
                FileDragAccumulator.shared.clear()
            } else {
                FileDragAccumulator.shared.mouseDown(in: owner, commandHeld: commandHeld, hitSelectedItem: hitSelected)
            }
        }

        didStartDragInMouseDown = false
        super.mouseDown(with: event)

        if let owner, !owner.isArchiveView, event.clickCount < 2, !didStartDragInMouseDown {
            FileDragAccumulator.shared.mouseUp(in: owner, commandClickOnItem: commandHeld && hitPath != nil)
        }
        didStartDragInMouseDown = false
        if event.clickCount == 2 {
            owner?.openItems(owner?.selectedURLs ?? [], disposition: event.modifierFlags.contains(.command) ? .newTab(activate: true) : .current)
        }
    }

    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource) -> NSDraggingSession {
        didStartDragInMouseDown = true
        var allItems = items
        if let owner, !owner.isArchiveView {
            let extracted: [URL] = items.compactMap { ($0.item as? URL) ?? (($0.item as? NSURL) as URL?) }
            let initialURLs = extracted.isEmpty ? owner.selectedURLs : extracted
            let extras = FileDragAccumulator.shared.additionalURLs(for: owner, draggedURLs: initialURLs)
            if !extras.isEmpty {
                let anchorFrame = items.first?.draggingFrame ?? NSRect(x: 0, y: 0, width: 64, height: 64)
                var offset = 0
                for url in extras where LocationURL.isLocal(url) {
                    offset += 1
                    let dragItem = NSDraggingItem(pasteboardWriter: url as NSURL)
                    let icon = NSWorkspace.shared.icon(forFile: url.path)
                    icon.size = NSSize(width: 32, height: 32)
                    let shifted = anchorFrame.offsetBy(dx: CGFloat(offset) * 6, dy: CGFloat(offset) * 6)
                    dragItem.setDraggingFrame(shifted, contents: icon)
                    allItems.append(dragItem)
                }
                let extraRemote = extras.filter(LocationURL.isSFTP(_:))
                if !extraRemote.isEmpty,
                   let data = try? JSONEncoder().encode(extraRemote.map(LocationURL.serialize(_:))) {
                    offset += 1
                    let pbItem = NSPasteboardItem()
                    pbItem.setData(data, forType: .folderSplitterRemoteItems)
                    let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
                    let icon = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil) ?? NSImage()
                    icon.size = NSSize(width: 32, height: 32)
                    let shifted = anchorFrame.offsetBy(dx: CGFloat(offset) * 6, dy: CGFloat(offset) * 6)
                    dragItem.setDraggingFrame(shifted, contents: icon)
                    allItems.append(dragItem)
                }
            }
            FileDragAccumulator.shared.beginDrag()
        }
        return super.beginDraggingSession(with: allItems, event: event, source: source)
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        owner?.activate()
        visibleItems().forEach { ($0 as? FileIconItem)?.updateSelection() }
        return result
    }
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        Task { @MainActor [weak self] in self?.visibleItems().forEach { ($0 as? FileIconItem)?.updateSelection() } }
        return result
    }
    override func keyDown(with event: NSEvent) { owner?.activate(); if owner?.handleKey(event) != true { super.keyDown(with: event) } }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 3 {
            owner?.activate()
            NSApp.sendAction(#selector(PaneCommands.goBack(_:)), to: nil, from: self)
            return
        }
        if event.buttonNumber == 4 {
            owner?.activate()
            NSApp.sendAction(#selector(PaneCommands.goForward(_:)), to: nil, from: self)
            return
        }
        guard event.buttonNumber == 2 else { super.otherMouseDown(with: event); return }
        if let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let owner, owner.roots.indices.contains(path.item) {
            owner.openItems([owner.roots[path.item].item.url], disposition: .newTab(activate: false))
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        if owner?.renameURL == nil, window?.firstResponder !== self { window?.makeFirstResponder(self) }
        owner?.activate()
        let path = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if let path, !selectionIndexPaths.contains(path) { selectionIndexPaths = [path]; owner?.selectionDidChange() }
        if path == nil { selectionIndexPaths = []; owner?.selectionDidChange() }
        return owner?.contextMenu(for: path.flatMap { owner?.roots[$0.item].item })
    }
}

@MainActor
final class FileCloudBadgeView: NSImageView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageScaling = .scaleProportionallyUpOrDown
        imageAlignment = .alignCenter
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 14),
            heightAnchor.constraint(equalToConstant: 14)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityIdentifier("fs.cloudBadge")
        setAccessibilityRole(.image)
        configure(.none)
    }
    required init?(coder: NSCoder) { fatalError("init(frame:) required") }

    func configure(_ status: CloudStatus) {
        let symbol: String
        let label: String
        let tint: NSColor
        switch status {
        case .none:
            isHidden = true
            image = nil
            contentTintColor = nil
            toolTip = nil
            setAccessibilityLabel(nil)
            setAccessibilityElement(false)
            return
        case .dropboxSynced:
            symbol = "checkmark.circle.fill"
            label = tr("Up to date", "최신 상태", "已是最新", "最新")
            tint = .systemGreen
        case .dropboxOnlineOnly:
            symbol = "icloud"
            label = tr("Online-only", "온라인 전용", "仅限联机", "オンラインのみ")
            tint = Palette.muted
        case .dropboxIgnored:
            symbol = "minus.circle.fill"
            label = tr("Ignored by Dropbox", "Dropbox에서 무시됨", "已由 Dropbox 忽略", "Dropbox により無視")
            tint = Palette.muted
        case .cloudNotDownloaded:
            symbol = "icloud.and.arrow.down"
            label = tr("Not downloaded", "다운로드되지 않음", "尚未下载", "未ダウンロード")
            tint = Palette.muted
        case .cloudDownloading:
            symbol = "arrow.down.circle"
            label = tr("Downloading", "다운로드 중", "正在下载", "ダウンロード中")
            tint = Palette.accent
        case .cloudUploading:
            symbol = "arrow.up.circle"
            label = tr("Uploading", "업로드 중", "正在上传", "アップロード中")
            tint = Palette.accent
        case .cloudConflict:
            symbol = "exclamationmark.triangle.fill"
            label = tr("Conflict", "충돌", "冲突", "競合")
            tint = Palette.errorText
        }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        contentTintColor = tint
        toolTip = label
        setAccessibilityLabel(label)
        setAccessibilityElement(true)
        isHidden = false
    }
}

@MainActor
protocol FileRenameCapableCell: NSTableCellView {
    var name: NSTextField { get }
    var representedURL: URL? { get }
}

@MainActor
final class FileNameCell: NSTableCellView, FileRenameCapableCell {
    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    let tags = NSStackView()
    let cloudBadge = FileCloudBadgeView()
    var representedURL: URL?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.lineBreakMode = .byTruncatingTail
        name.isSelectable = false
        tags.orientation = .horizontal
        tags.spacing = 3
        let stack = NSStackView(views: [icon, name, tags, cloudBadge])
        stack.detachesHiddenViews = true
        stack.spacing = Metrics.s
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.s),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20)
        ])
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView = icon
        textField = name
    }
    required init?(coder: NSCoder) { fatalError("init(frame:) required") }
    func configure(_ item: FileItem, owner: FileListViewController) {
        representedURL = item.url
        name.stringValue = item.displayName(showExtension: SettingsStore.shared.settings.showAllExtensions)
        name.font = FileListTypography.list(SettingsStore.shared.settings.textSize)
        name.textColor = Palette.text
        name.isEditable = false
        name.isSelectable = false
        name.delegate = owner
        setAccessibilityLabel(name.stringValue)
        cloudBadge.configure(item.cloud)
        tags.arrangedSubviews.forEach { tags.removeArrangedSubview($0); $0.removeFromSuperview() }
        for tag in item.tags.prefix(7) {
            let dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: tag.components(separatedBy: "\n").first)!)
            dot.contentTintColor = FileTagColors.color(for: tag)
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7)])
            tags.addArrangedSubview(dot)
        }
        icon.image = NSImage(systemSymbolName: item.isDirectory ? "folder" : "doc", accessibilityDescription: nil)
        let image = FileListIconCache.shared.image(for: item, size: 20, thumbnail: false) { [weak self] image in
            guard self?.representedURL == item.url else { return }
            self?.icon.image = image
        }
        if let image { icon.image = image }
    }
}

/// Windows "Content" view row cell: 32px icon + two-line primary/detail layout.
@MainActor
final class FileContentCell: NSTableCellView, FileRenameCapableCell {
    static let identifier = NSUserInterfaceItemIdentifier("FileContentCell")

    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    let kindLabel = NSTextField(labelWithString: "")
    let modifiedLabel = NSTextField(labelWithString: "")
    let sizeLabel = NSTextField(labelWithString: "")
    let tags = NSStackView()
    let cloudBadge = FileCloudBadgeView()
    var representedURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32)
        ])

        name.lineBreakMode = .byTruncatingTail
        name.isSelectable = false
        kindLabel.lineBreakMode = .byTruncatingTail
        modifiedLabel.lineBreakMode = .byTruncatingTail
        modifiedLabel.alignment = .right
        sizeLabel.lineBreakMode = .byTruncatingTail
        sizeLabel.alignment = .right

        tags.orientation = .horizontal
        tags.spacing = 3

        let topLeft = NSStackView(views: [name, tags, cloudBadge])
        topLeft.detachesHiddenViews = true
        topLeft.orientation = .horizontal
        topLeft.alignment = .centerY
        topLeft.spacing = Metrics.xs
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let leftColumn = NSStackView(views: [topLeft, kindLabel])
        leftColumn.orientation = .vertical
        leftColumn.alignment = .leading
        leftColumn.spacing = 2

        let rightColumn = NSStackView(views: [modifiedLabel, sizeLabel])
        rightColumn.orientation = .vertical
        rightColumn.alignment = .trailing
        rightColumn.spacing = 2
        rightColumn.setContentHuggingPriority(.required, for: .horizontal)
        rightColumn.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [icon, leftColumn, rightColumn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Metrics.m
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.s),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.m),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])

        imageView = icon
        textField = name
    }

    required init?(coder: NSCoder) { fatalError("init(frame:) required") }

    func configure(_ item: FileItem, owner: FileListViewController) {
        representedURL = item.url
        let settings = SettingsStore.shared.settings
        name.stringValue = item.displayName(showExtension: settings.showAllExtensions)
        name.font = FileListTypography.list(settings.textSize)
        name.isEditable = false
        name.isSelectable = false
        name.delegate = owner

        kindLabel.stringValue = item.kind
        kindLabel.font = FileListTypography.list(.small)
        modifiedLabel.stringValue = item.modified.map { "\(uiText("Date modified")): \(Format.date($0))" } ?? ""
        modifiedLabel.font = FileListTypography.listSecondary(.small)
        if item.isDirectory {
            sizeLabel.stringValue = ""
        } else {
            let formatted = item.cloud == .dropboxOnlineOnly ? "—" : (item.size.map(Format.bytes) ?? "")
            sizeLabel.stringValue = formatted.isEmpty ? "" : "\(uiText("Size")): \(formatted)"
        }
        sizeLabel.font = FileListTypography.listSecondary(.small)

        cloudBadge.configure(item.cloud)
        tags.arrangedSubviews.forEach { tags.removeArrangedSubview($0); $0.removeFromSuperview() }
        for tag in item.tags.prefix(5) {
            let dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: tag.components(separatedBy: "\n").first)!)
            dot.contentTintColor = FileTagColors.color(for: tag)
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 7), dot.heightAnchor.constraint(equalToConstant: 7)])
            tags.addArrangedSubview(dot)
        }

        icon.image = NSImage(systemSymbolName: item.isDirectory ? "folder" : "doc", accessibilityDescription: nil)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let image = FileListIconCache.shared.image(for: item, size: 32, thumbnail: true, scale: scale) { [weak self] image in
            guard self?.representedURL == item.url else { return }
            self?.icon.image = image
        }
        if let image { icon.image = image }
        setAccessibilityLabel(name.stringValue)
        applyTheme()
    }

    func applyTheme() {
        name.textColor = Palette.text
        kindLabel.textColor = Palette.muted
        modifiedLabel.textColor = Palette.muted
        sizeLabel.textColor = Palette.muted
    }
}

@MainActor
private final class FileIconHoverView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        super.mouseExited(with: event)
    }
}

@MainActor
final class FileIconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileIconItem")
    let icon = NSImageView()
    let name = NSTextField(wrappingLabelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let cloudBadge = FileCloudBadgeView()
    weak var owner: FileListViewController?
    var representedURL: URL?

    private var isHovered = false
    private var activeLayoutMode: ViewMode?
    private var dynamicConstraints: [NSLayoutConstraint] = []
    private var iconWidth: NSLayoutConstraint?
    private var iconHeight: NSLayoutConstraint?

    override var isSelected: Bool { didSet { updateSelection() } }

    override func loadView() {
        let hoverView = FileIconHoverView()
        hoverView.onHoverChanged = { [weak self] hovered in
            self?.isHovered = hovered
            self?.updateSelection()
        }
        view = hoverView
        view.wantsLayer = true
        view.layer?.cornerRadius = Metrics.smallRadius

        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.imageAlignment = .alignCenter
        icon.imageFrameStyle = .none
        icon.translatesAutoresizingMaskIntoConstraints = false

        name.translatesAutoresizingMaskIntoConstraints = false
        detail.translatesAutoresizingMaskIntoConstraints = false
        detail.lineBreakMode = .byTruncatingTail

        view.addSubview(icon)
        view.addSubview(name)
        view.addSubview(detail)
        view.addSubview(cloudBadge)

        let width = icon.widthAnchor.constraint(equalToConstant: 72)
        let height = icon.heightAnchor.constraint(equalToConstant: 72)
        iconWidth = width
        iconHeight = height
        NSLayoutConstraint.activate([
            width,
            height,
            cloudBadge.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
            cloudBadge.bottomAnchor.constraint(equalTo: icon.bottomAnchor)
        ])

        applyLayout(for: .icons)
        imageView = icon
        textField = name
    }

    private func applyLayout(for mode: ViewMode) {
        let bucket: ViewMode = (mode == .tiles || mode == .smallIcons) ? mode : .icons
        guard activeLayoutMode != bucket else { return }
        activeLayoutMode = bucket
        NSLayoutConstraint.deactivate(dynamicConstraints)

        switch bucket {
        case .tiles:
            name.alignment = .left
            name.maximumNumberOfLines = 1
            name.lineBreakMode = .byTruncatingTail
            detail.isHidden = false
            dynamicConstraints = [
                icon.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.s),
                icon.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Metrics.s),
                name.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.s),
                name.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
                detail.leadingAnchor.constraint(equalTo: name.leadingAnchor),
                detail.trailingAnchor.constraint(equalTo: name.trailingAnchor),
                detail.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2)
            ]
        case .smallIcons:
            name.alignment = .left
            name.maximumNumberOfLines = 1
            name.lineBreakMode = .byTruncatingTail
            detail.isHidden = true
            dynamicConstraints = [
                icon.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.xs),
                icon.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Metrics.s),
                name.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.xs),
                name.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ]
        default:
            name.alignment = .center
            name.maximumNumberOfLines = 2
            name.lineBreakMode = .byWordWrapping
            detail.isHidden = true
            dynamicConstraints = [
                icon.topAnchor.constraint(equalTo: view.topAnchor, constant: Metrics.xs),
                icon.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                name.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: Metrics.xs),
                name.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.xs),
                name.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.xs),
                name.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -Metrics.xs),
                name.heightAnchor.constraint(equalToConstant: 36)
            ]
        }
        NSLayoutConstraint.activate(dynamicConstraints)
    }

    func configure(_ item: FileItem, owner: FileListViewController) {
        self.owner = owner
        representedURL = item.url
        let mode = owner.viewSettings.viewMode
        applyLayout(for: mode)

        let (edge, _) = owner.collectionItemSize(availableWidth: max(1, owner.iconScroll.contentSize.width))
        iconWidth?.constant = edge
        iconHeight?.constant = edge

        let settings = SettingsStore.shared.settings
        name.stringValue = item.displayName(showExtension: settings.showAllExtensions)
        name.font = FileListTypography.list(settings.textSize)
        name.isEditable = false
        name.isSelectable = false
        name.delegate = owner

        if mode == .tiles {
            let sizeText = item.isDirectory ? "" : (item.size.map(Format.bytes) ?? "")
            detail.stringValue = sizeText.isEmpty ? item.kind : "\(item.kind) · \(sizeText)"
            detail.font = FileListTypography.list(.small)
        } else {
            detail.stringValue = ""
        }

        cloudBadge.configure(item.cloud)
        icon.image = NSImage(systemSymbolName: item.isDirectory ? "folder" : "doc", accessibilityDescription: nil)
        let scale = view.window?.backingScaleFactor ?? owner.view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let cached = FileListIconCache.shared.image(for: item, size: edge, thumbnail: true, scale: scale) { [weak self] image in
            guard self?.representedURL == item.url else { return }
            self?.icon.image = image
        }
        if let cached { icon.image = cached }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(name.stringValue)
        updateSelection()
    }

    func updateSelection() {
        guard isViewLoaded else { return }
        let emphasized = owner?.isActive == true && view.window?.firstResponder === owner?.collection
        let isTarget = owner?.dragTarget == representedURL && representedURL != nil
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if isTarget {
                view.layer?.backgroundColor = Palette.dropHighlight.cgColor
                view.layer?.borderWidth = 1.5
                view.layer?.borderColor = Palette.dropOutline.cgColor
            } else if isSelected {
                view.layer?.backgroundColor = (emphasized ? Palette.selected : Palette.hover).cgColor
                view.layer?.borderWidth = 0
                view.layer?.borderColor = nil
            } else if isHovered {
                view.layer?.backgroundColor = Palette.hover.cgColor
                view.layer?.borderWidth = 0
                view.layer?.borderColor = nil
            } else {
                view.layer?.backgroundColor = NSColor.clear.cgColor
                view.layer?.borderWidth = 0
                view.layer?.borderColor = nil
            }
        }
        name.textColor = Palette.text
        detail.textColor = Palette.muted
        view.setAccessibilitySelected(isSelected)
    }
}

@MainActor
enum FileTagColors {
    static func color(for tag: String) -> NSColor {
        switch Int(tag.components(separatedBy: "\n").last ?? "") ?? 0 {
        case 1: return .systemGray
        case 2: return .systemGreen
        case 3: return .systemPurple
        case 4: return .systemBlue
        case 5: return .systemYellow
        case 6: return .systemRed
        case 7: return .systemOrange
        default: return .secondaryLabelColor
        }
    }
}

extension FileListViewController: NSOutlineViewDataSource, NSOutlineViewDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSTextFieldDelegate {
    @MainActor
    final class FileSelectionRow: NSTableRowView {
        weak var owner: FileListViewController?
        var targetURL: URL?
        var isGroupRow = false

        override func drawBackground(in dirtyRect: NSRect) {
            let paintRect = bounds.intersection(dirtyRect)
            guard !paintRect.isEmpty else { return }

            if isGroupRow {
                Palette.listBackground.setFill()
                paintRect.fill()
                return
            }

            if isSelected {
                drawThemedSelection(in: paintRect)
                return
            }

            let rowIndex = owner?.outline.row(for: self) ?? -1
            let isHovered = rowIndex >= 0 && owner?.outline.hoveredRow == rowIndex

            if isHovered {
                Palette.hover.setFill()
            } else if rowIndex >= 0 && rowIndex % 2 == 1 {
                let alt = Palette.current.listBackground.mixed(with: Palette.current.canvas, amount: 0.25)
                NSColor(rgb: alt).setFill()
            } else {
                Palette.listBackground.setFill()
            }
            paintRect.fill()

            // Highlight sorted column when enabled in Details view
            if SettingsStore.shared.settings.highlightSortedColumn,
               let owner, owner.viewSettings.viewMode == .list {
                let colIndex = owner.outline.column(withIdentifier: NSUserInterfaceItemIdentifier(owner.viewSettings.sortKey.rawValue))
                if colIndex >= 0 {
                    let colRectInOutline = owner.outline.rect(ofColumn: colIndex)
                    let colRect = convert(colRectInOutline, from: owner.outline)
                    let cellRect = NSRect(x: colRect.minX, y: bounds.minY, width: colRect.width, height: bounds.height).intersection(paintRect)
                    if !cellRect.isEmpty {
                        let fill = isHovered
                            ? NSColor(rgb: Palette.current.sortColumn.mixed(with: Palette.current.hover, amount: 0.5))
                            : Palette.sortColumn
                        fill.setFill()
                        cellRect.fill()
                    }
                }
            }

            if let targetURL, owner?.dragTarget == targetURL {
                Palette.dropHighlight.setFill()
                paintRect.fill()
                Palette.dropOutline.setStroke()
                NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
        }

        override func drawSelection(in dirtyRect: NSRect) {
            let paintRect = bounds.intersection(dirtyRect)
            guard !paintRect.isEmpty else { return }
            drawThemedSelection(in: paintRect)
        }

        private func drawThemedSelection(in paintRect: NSRect) {
            (isEmphasized ? Palette.selected : Palette.hover).setFill()
            paintRect.fill()
            if owner?.comparisonColumnsEnabled == true {
                let stripe = NSRect(x: bounds.minX, y: bounds.minY, width: 2, height: bounds.height).intersection(paintRect)
                if !stripe.isEmpty {
                    Palette.accent.setFill()
                    stripe.fill()
                }
            }
        }

        override var isEmphasized: Bool {
            get { owner?.isActive == true && window?.firstResponder === owner?.outline }
            set { }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = FileSelectionRow()
        row.owner = self
        row.targetURL = (item as? FileNode)?.item.url
        row.isGroupRow = item is FileGroupNode
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        item is FileGroupNode
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !(item is FileGroupNode)
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        rowHeight(for: item)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let group = item as? FileGroupNode { return group.children.count }
        if let node = item as? FileNode { return node.children?.count ?? 0 }
        return isGrouped ? groupNodes.count : roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let group = item as? FileGroupNode { return group.children[index] }
        if let node = item as? FileNode { return node.children![index] }
        return isGrouped ? groupNodes[index] : roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if item is FileGroupNode { return true }
        guard let node = item as? FileNode else { return false }
        return node.item.isDirectory && !node.isExpansionBlocked
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        if item is FileGroupNode { return true }
        guard let node = item as? FileNode, !node.isExpansionBlocked else { return false }
        loadChildren(node)
        return true
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if let group = notification.userInfo?["NSObject"] as? FileGroupNode {
            collapsedGroupIDs.remove(group.id)
            let row = outline.row(forItem: group)
            if row >= 0 { outline.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0)) }
            return
        }
        if let node = notification.userInfo?["NSObject"] as? FileNode { rememberExpansion(node, expanded: true) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let group = notification.userInfo?["NSObject"] as? FileGroupNode {
            collapsedGroupIDs.insert(group.id)
            let row = outline.row(forItem: group)
            if row >= 0 { outline.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0)) }
            return
        }
        if let node = notification.userInfo?["NSObject"] as? FileNode { rememberExpansion(node, expanded: false) }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) { selectionDidChange() }
    func outlineViewColumnDidResize(_ notification: Notification) { handleColumnDidResize() }
    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        (item as? FileNode)?.item.name
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let group = item as? FileGroupNode {
            let view = (outlineView.makeView(withIdentifier: FileGroupHeaderView.identifier, owner: self) as? FileGroupHeaderView)
                ?? FileGroupHeaderView()
            view.identifier = FileGroupHeaderView.identifier
            view.configure(
                title: group.title,
                count: group.children.count,
                collapsed: collapsedGroupIDs.contains(group.id) || !outlineView.isItemExpanded(group)
            ) { [weak self] in
                self?.toggleGroup(group)
            }
            return view
        }

        guard let node = item as? FileNode, let column = tableColumn, let key = SortKey(rawValue: column.identifier.rawValue) else { return nil }

        if viewSettings.viewMode == .content && key == .name {
            let cell = (outlineView.makeView(withIdentifier: FileContentCell.identifier, owner: self) as? FileContentCell)
                ?? FileContentCell()
            cell.identifier = FileContentCell.identifier
            cell.configure(node.item, owner: self)
            styleCell(cell, for: node)
            return cell
        }

        if key == .name {
            let id = NSUserInterfaceItemIdentifier("FileName")
            let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? FileNameCell) ?? FileNameCell()
            cell.identifier = id
            cell.configure(node.item, owner: self)
            styleCell(cell, for: node)
            return cell
        }

        let id = NSUserInterfaceItemIdentifier("FileSecondary")
        let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? NSTableCellView()
        cell.identifier = id
        let label: NSTextField
        if let existing = cell.textField { label = existing }
        else {
            label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        label.font = FileListTypography.listSecondary(SettingsStore.shared.settings.textSize)
        label.textColor = Palette.muted
        label.lineBreakMode = .byTruncatingTail
        label.alignment = key == .size ? .right : .left
        switch key {
        case .modified: label.stringValue = node.item.modified.map(Format.date) ?? "—"
        case .created: label.stringValue = node.item.created.map(Format.date) ?? "—"
        case .added: label.stringValue = node.item.added.map(Format.date) ?? "—"
        case .size: label.stringValue = node.item.cloud == .dropboxOnlineOnly ? "—" : (node.item.size.map(Format.bytes) ?? "—")
        case .kind: label.stringValue = node.item.kind
        case .name: break
        }
        styleCell(cell, for: node)
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = outlineView.sortDescriptors.first, let raw = descriptor.key, let key = SortKey(rawValue: raw) else { return }
        guard viewSettings.sortKey != key || viewSettings.ascending != descriptor.ascending else { return }
        var settings = viewSettings
        settings.sortKey = key
        settings.ascending = descriptor.ascending
        applyViewSettings(settings)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { roots.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FileIconItem.identifier, for: indexPath) as! FileIconItem
        item.configure(roots[indexPath.item].item, owner: self)
        return item
    }
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionDidChange() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionDidChange() }

    func beginInlineRename(expectedURL: URL? = nil) {
        guard renameURL == nil, !isArchiveView else { return }
        if loadState == .loading {
            renameAfterLoadURL = expectedURL ?? (selectedURLs.count == 1 ? selectedURLs.first : nil)
            return
        }
        guard let url = selectedURLs.first, selectedURLs.count == 1,
              expectedURL == nil || expectedURL?.standardizedFileURL == url.standardizedFileURL else { return }
        let field: NSTextField?
        if isIconView, let index = roots.firstIndex(where: { $0.item.url == url }) {
            field = (collection.item(at: IndexPath(item: index, section: 0)) as? FileIconItem)?.name
        } else {
            let column = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(SortKey.name.rawValue))
            guard column >= 0 else { return }
            field = (outline.view(atColumn: column, row: outline.selectedRow, makeIfNecessary: true) as? FileRenameCapableCell)?.name
        }
        guard let field, inlineRenameField(field, represents: url) else { return }
        renameURL = url
        renameField = field
        field.stringValue = FileName.display(PathText.nfc(url.lastPathComponent))
        field.isEditable = true
        field.isSelectable = true
        // One way in: making the field first responder starts editing. Calling selectText first
        // would start a session that this call then ends (and ending disables the field).
        view.window?.makeFirstResponder(field)
        guard let editor = field.currentEditor() else {
            completeInlineRename(endingField: field, commit: false)
            return
        }
        let name = FileName.display(PathText.nfc(url.lastPathComponent)) as NSString
        let stem = (nodes[url]?.item.isDirectory == true ? name as String : name.deletingPathExtension) as NSString
        editor.selectedRange = NSRange(location: 0, length: stem.length)
    }

    /// Check both the editor identity and its live item binding, never just the selected row.
    private func inlineRenameField(_ field: NSTextField, represents url: URL) -> Bool {
        let row = outline.row(for: field)
        let column = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(SortKey.name.rawValue))
        if row >= 0, column >= 0,
           let cell = outline.view(atColumn: column, row: row, makeIfNecessary: false) as? FileRenameCapableCell {
            return cell.name === field && cell.representedURL == url
                && (outline.item(atRow: row) as? FileNode)?.item.url == url
        }
        for case let item as FileIconItem in collection.visibleItems() where item.name === field {
            guard item.representedURL == url, let path = collection.indexPath(for: item),
                  roots.indices.contains(path.item) else { return false }
            return roots[path.item].item.url == url
        }
        return false
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === renameField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            completeInlineRename(endingField: renameField, commit: false)
            focus()
            return true
        }
        // AppKit ends editing for Return, Tab and focus changes, then sends the end notification.
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        completeInlineRename(endingField: obj.object as? NSTextField, commit: true)
    }

    private func completeInlineRename(endingField: NSTextField?, commit: Bool) {
        guard let url = renameURL else { return }
        let editorField = renameField
        let validBinding = editorField != nil && endingField === editorField
            && editorField.map { inlineRenameField($0, represents: url) } == true
        let currentName = FileName.display(PathText.nfc(nodes[url]?.item.name ?? url.lastPathComponent))
        let newName = validBinding ? editorField.map { PathText.nfc($0.stringValue) } : nil
        // Clear the session before aborting/disabling the field; AppKit may notify reentrantly.
        renameURL = nil
        renameField = nil
        if !commit || !validBinding { _ = editorField?.abortEditing() }
        if let editorField {
            editorField.isEditable = false
            editorField.isSelectable = false
            if inlineRenameField(editorField, represents: url) {
                editorField.stringValue = nodes[url]?.item.displayName(showExtension: SettingsStore.shared.settings.showAllExtensions) ?? currentName
            }
        }
        var renamed: URL?
        if commit, validBinding, let newName, newName != currentName {
            do { renamed = try AppServices.shared.fileOperations.rename(url, to: FileName.disk(newName)) }
            catch { presentError(error.localizedDescription) }
        }
        finishDeferredInlineRenameRefresh(selecting: renamed)
    }
}
