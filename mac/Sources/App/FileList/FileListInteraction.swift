import AppKit
import Quartz
import UniformTypeIdentifiers

extension FileListViewController {
    private static let favoriteDragType = NSPasteboard.PasteboardType("io.github.hsoo-kim.FolderSplitter.favorite")

    @objc func doubleClick(_ sender: Any?) {
        guard outline.clickedRow >= 0 else { return }
        if let group = outline.item(atRow: outline.clickedRow) as? FileGroupNode {
            toggleGroup(group)
            return
        }
        openItems(selectedURLs, disposition: NSApp.currentEvent?.modifierFlags.contains(.command) == true ? .newTab(activate: true) : .current)
    }

    func openItems(_ urls: [URL], disposition: OpenDisposition) {
        let items = urls.compactMap { nodes[$0]?.item }
        Task { [weak self] in
            guard let self else { return }
            for item in items {
                // 1. Entry inside an archive virtual view
                if let (archive, innerPath) = ArchiveReader.parse(item.url) {
                    if item.isDirectory {
                        self.host?.open(item.url, disposition: disposition)
                        continue
                    }
                    if item.isSymbolicLink {
                        self.presentError(ArchiveReaderError.symlinkNotAllowed(innerPath).localizedDescription)
                        continue
                    }
                    let result = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                        do {
                            let cacheDir = Self.archiveTempDirectory(for: archive, innerPath: innerPath)
                            let extracted = try ArchiveReader.extractEntry(innerPath, from: archive, to: cacheDir)
                            return .success(extracted)
                        } catch {
                            return .failure(error)
                        }
                    }.value
                    switch result {
                    case .success(let extracted):
                        if !NSWorkspace.shared.open(extracted) {
                            self.presentError(tr(
                                "“\(item.name)” couldn’t be opened. Choose an application using Open With.",
                                "“\(item.name)”을(를) 열 수 없습니다. ‘다음으로 열기’에서 응용 프로그램을 선택하십시오.",
                                "无法打开“\(item.name)”。请使用“打开方式”选择应用程序。",
                                "「\(item.name)」を開けませんでした。「このアプリケーションで開く」からアプリを選択してください。"
                            ))
                        }
                    case .failure(let error):
                        self.presentError(error.localizedDescription)
                    }
                    continue
                }

                // 2. Local browsable archive file -> open inline as a virtual archive folder
                if !item.isDirectory && item.url.isFileURL && ArchiveReader.isBrowsableArchiveFile(item.url) {
                    self.host?.open(ArchiveReader.archiveURL(file: item.url, innerPath: ""), disposition: disposition)
                    continue
                }

                // 3. Normal folder / alias / symlink to folder
                if let target = await FileListReader.resolvedFolder(item) {
                    self.host?.open(target, disposition: disposition)
                } else if !NSWorkspace.shared.open(item.url) {
                    self.presentError(tr(
                        "“\(item.name)” couldn’t be opened. Choose an application using Open With.",
                        "“\(item.name)”을(를) 열 수 없습니다. ‘다음으로 열기’에서 응용 프로그램을 선택하십시오.",
                        "无法打开“\(item.name)”。请使用“打开方式”选择应用程序。",
                        "「\(item.name)」を開けませんでした。「このアプリケーションで開く」からアプリを選択してください。"
                    ))
                }
            }
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard !isTextEditing else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let control = flags.contains(.control)
        let option = flags.contains(.option)
        let shift = flags.contains(.shift)
        let characters = event.charactersIgnoringModifiers ?? ""
        if event.keyCode == 96 { refresh(nil); return true } // F5
        if event.keyCode == 120 && !command && !option && !control { // F2
            if !isArchiveView { renameSelection(nil) }
            return true
        }
        if event.keyCode == 53 { // Escape
            FileDragAccumulator.shared.clear()
            if !filterText.isEmpty { filterText = ""; return true }
            return false
        }
        // Enter / Return (36 / 76):
        // ⌘+Enter -> open in new foreground tab
        // ⌃+Enter -> open in new background tab (⌃⇧+Enter -> foreground tab)
        // Plain Enter -> open inside read-only archive view; Finder-style rename in writable views
        if event.keyCode == 36 || event.keyCode == 76 {
            if command && !control && !option {
                openItems(selectedURLs, disposition: .newTab(activate: true))
                return true
            }
            if control && !command && !option {
                openItems(selectedURLs, disposition: .newTab(activate: shift))
                return true
            }
            if !command && !control && !option {
                if isArchiveView {
                    openSelection(nil)
                } else if selectedItems.count == 1,
                          let item = selectedItems.first,
                          !item.isDirectory,
                          item.url.isFileURL,
                          ArchiveReader.isBrowsableArchiveFile(item.url) {
                    openItems([item.url], disposition: .current)
                } else {
                    renameSelection(nil)
                }
                return true
            }
        }
        // Plain Backspace inside an archive steps up to its parent folder/archive root.
        if isArchiveView, event.keyCode == 51, !command, !control, !option, !shift {
            goToEnclosingFolder(nil)
            return true
        }
        if command {
            switch characters.lowercased() {
            case "o": if control { openSelectionInNewTab(nil) } else { openSelection(nil) }; return true
            case "y": toggleQuickLook(nil); return true
            case "c": if option { copyPath(nil) } else { copy(nil) }; return true
            case "x": if !isArchiveView { cut(nil) }; return true
            case "v":
                if !isVirtualView {
                    if option { pasteAsMove(nil) } else { paste(nil) }
                }
                return true
            case "d": if !isArchiveView { duplicateSelection(nil) }; return true
            case "a": if option { deselectAll(nil) } else { selectAll(nil) }; return true
            default: break
            }
            if event.keyCode == 51 {
                if !isArchiveView {
                    if shift || option { deletePermanently(nil) }
                    else { moveToTrash(nil) }
                }
                return true
            }
            if event.keyCode == 125 { openSelection(nil); return true }
        }
        if !command, !control, characters == " " { toggleQuickLook(nil); return true }
        if !isIconView, !command, event.keyCode == 124 || event.keyCode == 123 {
            let expanding = event.keyCode == 124
            for row in outline.selectedRowIndexes {
                guard let node = outline.item(atRow: row) as? FileNode else { continue }
                if expanding, node.item.isDirectory {
                    if option { loadChildren(node, recursive: true); outline.expandItem(node, expandChildren: true) }
                    else { outline.expandItem(node) }
                } else if !expanding {
                    let wasExpanded = outline.isItemExpanded(node)
                    outline.collapseItem(node, collapseChildren: option)
                    if !wasExpanded, let parent = outline.parent(forItem: node) as? FileNode { select([parent.item.url]) }
                }
            }
            return true
        }
        if isIconView, !command, !control, characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }), !characters.isEmpty {
            if event.timestamp - typeSelectionTime > 1 { typeSelectionText = "" }
            typeSelectionTime = event.timestamp
            typeSelectionText += characters.precomposedStringWithCanonicalMapping
            let query = typeSelectionText
            let items = roots.map(\.item)
            Task { [weak self] in
                let match = await Task.detached(priority: .userInitiated) { items.first { $0.name.range(of: query, options: [.anchored, .caseInsensitive]) != nil }?.url }.value
                guard let self, self.typeSelectionText == query, let match else { return }
                self.select([match])
                self.scrollSelectionToVisible()
            }
            return true
        }
        return false
    }

    func togglePreviewPanel() {
        guard !selectedURLs.isEmpty else { return }
        if let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
            return
        }
        if isArchiveView {
            let candidates = selectedItems.filter { !$0.isDirectory && !$0.isSymbolicLink }
            guard !candidates.isEmpty else { return }
            Task { [weak self] in
                let extracted = await Task.detached(priority: .userInitiated) { () -> [URL] in
                    var out: [URL] = []
                    for item in candidates {
                        guard let (archive, innerPath) = ArchiveReader.parse(item.url) else { continue }
                        let cacheDir = Self.archiveTempDirectory(for: archive, innerPath: innerPath)
                        if let file = try? ArchiveReader.extractEntry(innerPath, from: archive, to: cacheDir) {
                            out.append(file)
                        }
                    }
                    return out
                }.value
                guard let self, !extracted.isEmpty else { return }
                self.quickLookURLs = extracted
                let panel = QLPreviewPanel.shared()
                panel?.dataSource = self
                panel?.delegate = self
                panel?.makeKeyAndOrderFront(nil)
            }
            return
        }
        quickLookURLs = selectedURLs
        let panel = QLPreviewPanel.shared()
        panel?.dataSource = self
        panel?.delegate = self
        panel?.makeKeyAndOrderFront(nil)
    }

    func iconFrameOnScreen(for url: URL) -> NSRect {
        guard let window = view.window else { return .zero }
        if isIconView, let index = roots.firstIndex(where: { $0.item.url == url }), let item = collection.item(at: IndexPath(item: index, section: 0)) as? FileIconItem {
            return window.convertToScreen(item.icon.convert(item.icon.bounds, to: nil))
        }
        guard let node = nodes[url] else { return .zero }
        let row = outline.row(forItem: node)
        if row >= 0 {
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileNameCell {
                return window.convertToScreen(cell.icon.convert(cell.icon.bounds, to: nil))
            }
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileContentCell {
                return window.convertToScreen(cell.icon.convert(cell.icon.bounds, to: nil))
            }
        }
        return .zero
    }

    static func readArchiveDragURLs(from pasteboard: NSPasteboard) -> [URL] {
        guard let data = pasteboard.data(forType: .folderSplitterArchiveItems),
              let strings = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return strings.compactMap(URL.init(string:)).filter(ArchiveReader.isArchiveLocation(_:))
    }

    func dragOperation(_ info: NSDraggingInfo, target: URL?) -> NSDragOperation {
        guard info.draggingPasteboard.availableType(from: [Self.favoriteDragType]) == nil,
              let target else { cancelSpringLoad(); return [] }
        // Archives are read-only; empty area of Recent items has no backing folder.
        guard !ArchiveReader.isArchiveLocation(target),
              !RecentItemsReader.isRecentLocation(target),
              target.isFileURL else {
            cancelSpringLoad()
            return []
        }

        let archiveURLs = Self.readArchiveDragURLs(from: info.draggingPasteboard)
        let urls = FileDrop.readURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty || !archiveURLs.isEmpty else { cancelSpringLoad(); return [] }

        let targetNorm = LocationURL.normalize(target)
        if !archiveURLs.isEmpty && urls.isEmpty {
            updateSpringLoad(targetNorm)
            return .copy
        }

        let invalid = urls.contains { url in
            let src = LocationURL.normalize(url)
            let parentSame = LocationURL.parent(of: src).map { LocationURL.sameLocation($0, targetNorm) } ?? false
            return LocationURL.sameLocation(src, targetNorm) || LocationURL.isWithin(targetNorm, src) || parentSame
        }
        guard !invalid else { cancelSpringLoad(); return [] }
        guard let mode = FileDrop.mode(for: urls, into: targetNorm, operation: info.draggingSourceOperationMask) else {
            cancelSpringLoad()
            return []
        }
        updateSpringLoad(targetNorm)
        return mode == .copy ? .copy : .move
    }

    func performDrop(_ info: NSDraggingInfo, target: URL?) -> Bool {
        guard info.draggingPasteboard.availableType(from: [Self.favoriteDragType]) == nil,
              let target else { cancelSpringLoad(); return false }
        let archiveURLs = Self.readArchiveDragURLs(from: info.draggingPasteboard)
        let urls = FileDrop.readURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty || !archiveURLs.isEmpty else { cancelSpringLoad(); return false }
        let operation = info.draggingSourceOperationMask
        let validatedOperation = dragOperation(info, target: target)
        cancelSpringLoad()
        guard !validatedOperation.isEmpty else { return false }

        let remoteURLs = urls.filter(LocationURL.isSFTP(_:))
        let localURLs = urls.filter(LocationURL.isLocal(_:))
        let targetItem = nodes[target]?.item

        Task { [weak self] in
            let destination: URL
            if let item = targetItem, item.isAlias || item.isSymbolicLink {
                guard let resolved = await FileListReader.resolvedFolder(item) else { return }
                destination = resolved
            } else { destination = target }

            if !archiveURLs.isEmpty {
                await self?.copyArchiveItems(archiveURLs, to: destination)
            }
            if !remoteURLs.isEmpty {
                self?.downloadRemoteItems(remoteURLs, to: destination)
            }
            guard !localURLs.isEmpty else { return }
            guard let mode = FileDrop.mode(for: localURLs, into: destination, operation: operation) else { return }
            let sourceFolders = Set(localURLs.map { $0.deletingLastPathComponent().standardizedFileURL })
            let result = await AppServices.shared.fileOperations.transfer(localURLs, to: destination, mode: mode)
            guard let self else { return }
            if target == self.folder { self.show(target, selecting: result.produced) }
            else if let current = self.folder {
                if let node = self.nodes[target] { self.outline.expandItem(node); self.rememberExpansion(node, expanded: true) }
                self.show(current, selecting: result.produced)
            }
            NotificationCenter.default.post(name: .fileListItemsProduced, object: self, userInfo: ["folder": destination, "items": result.produced, "sourceFolders": sourceFolders])
        }
        return true
    }

    func copyArchiveItems(_ archiveURLs: [URL], to destination: URL) async {
        let extracted = await Task.detached(priority: .userInitiated) { () -> (staging: URL, items: [URL], errors: [String]) in
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("FolderSplitter-ArchiveStage-\(UUID().uuidString)", isDirectory: true)
            var out: [URL] = []
            var errors: [String] = []
            for url in archiveURLs {
                guard let (archive, innerPath) = ArchiveReader.parse(url), !innerPath.isEmpty else { continue }
                do {
                    let extractedURL = try ArchiveReader.extractEntry(innerPath, from: archive, to: staging)
                    out.append(extractedURL)
                } catch ArchiveReaderError.notAFile {
                    do {
                        let extractedDir = try ArchiveReader.extractDirectory(innerPath, from: archive, to: staging)
                        out.append(extractedDir)
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            return (staging, out, errors)
        }.value

        defer { try? FileManager.default.removeItem(at: extracted.staging) }
        if !extracted.items.isEmpty {
            let outcome = await AppServices.shared.fileOperations.transfer(extracted.items, to: destination, mode: .copy)
            finishFileOperation(outcome, destination: destination)
        }
        if !extracted.errors.isEmpty {
            presentError(extracted.errors.joined(separator: "\n"))
        }
    }

    func updateSpringLoad(_ target: URL) {
        guard target != folder else { cancelSpringLoad(); return }
        guard springURL != target else { return }
        cancelSpringLoad()
        springURL = target
        dragTarget = target
        outline.needsDisplay = true
        collection.visibleItems().forEach { ($0 as? FileIconItem)?.updateSelection() }
        springTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.springURL == target else { return }
                if !Motion.reduceMotion, let node = self.nodes[target] {
                    let row = self.outline.row(forItem: node)
                    if row >= 0, let rowView = self.outline.rowView(atRow: row, makeIfNecessary: false) {
                        Motion.animate(response: Motion.quickResponse, { rowView.animator().alphaValue = 0.5 }, completion: { rowView.alphaValue = 1 })
                    }
                }
                self.openItems([target], disposition: .current)
                self.springTimer = nil
            }
        }
    }

    func cancelSpringLoad() {
        springTimer?.invalidate()
        springTimer = nil
        springURL = nil
        dragTarget = nil
        outline.needsDisplay = true
        collection.visibleItems().forEach { ($0 as? FileIconItem)?.updateSelection() }
    }

    nonisolated static func archiveTempDirectory(for archive: URL, innerPath: String) -> URL {
        let key = stableHash("\(archive.standardizedFileURL.path)|\(innerPath)")
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderSplitter-ArchiveCache", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }

    nonisolated private static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(hash, radix: 16)
    }
}

extension FileListViewController: @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { quickLookURLs[index] as NSURL }
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        MainActor.assumeIsolated { guard let url = item.previewItemURL else { return .zero }; return iconFrameOnScreen(for: url) }
    }
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: QLPreviewItem!, contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
        MainActor.assumeIsolated {
            guard let url = item.previewItemURL, let node = nodes[url] else { return nil }
            return FileListIconCache.shared.image(for: node.item, size: CGFloat(viewSettings.iconSize), thumbnail: isIconView) { _ in }
        }
    }
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated { handlePreviewKey(panel, event: event) }
    }
    private func handlePreviewKey(_ panel: QLPreviewPanel, event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if [123, 124, 125, 126].contains(event.keyCode) {
            let items = allDisplayedItems
            guard !items.isEmpty else { return true }
            let current = items.firstIndex(where: { $0.url == selectedURLs.first }) ?? 0
            let next = min(max(0, current + ([123, 126].contains(event.keyCode) ? -1 : 1)), items.count - 1)
            select([items[next].url])
            scrollSelectionToVisible()
            return true
        }
        if event.charactersIgnoringModifiers == " " { panel.orderOut(nil); return true }
        return handleKey(event)
    }
}

extension FileListViewController: NSFilePromiseProviderDelegate {
    private func makeArchivePromiseWriter(for item: FileItem, allDraggedItems: [FileItem], isFirst: Bool) -> NSPasteboardWriting? {
        guard !item.isSymbolicLink,
              let (archive, innerPath) = ArchiveReader.parse(item.url),
              !innerPath.isEmpty else { return nil }
        let fileType: String
        if item.isDirectory {
            fileType = UTType.folder.identifier
        } else if let typeID = item.typeIdentifier {
            fileType = typeID
        } else {
            let ext = (item.name as NSString).pathExtension
            fileType = (!ext.isEmpty ? UTType(filenameExtension: ext)?.identifier : nil) ?? UTType.data.identifier
        }
        let internalStrings: [String]? = isFirst
            ? allDraggedItems.filter { !$0.isSymbolicLink }.map(\.url.absoluteString)
            : nil
        let provider = ArchiveEntryFilePromiseProvider(
            fileType: fileType,
            delegate: self,
            allArchiveURLStrings: internalStrings
        )
        provider.userInfo = ArchivePromisePayload(archive: archive, innerPath: innerPath, name: item.name, isDirectory: item.isDirectory)
        return provider
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        guard let payload = filePromiseProvider.userInfo as? ArchivePromisePayload else { return "file" }
        return FileName.disk(payload.name)
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        archivePromiseQueue
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let payload = filePromiseProvider.userInfo as? ArchivePromisePayload else {
            completionHandler(ArchiveReaderError.entryNotFound(""))
            return
        }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderSplitter-ArchiveDrop-\(UUID().uuidString)", isDirectory: true)
        do {
            defer { try? FileManager.default.removeItem(at: staging) }
            let extracted: URL
            if payload.isDirectory {
                extracted = try ArchiveReader.extractDirectory(payload.innerPath, from: payload.archive, to: staging)
            } else {
                extracted = try ArchiveReader.extractEntry(payload.innerPath, from: payload.archive, to: staging)
            }
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
            do {
                try fm.moveItem(at: extracted, to: url)
            } catch {
                try fm.copyItem(at: extracted, to: url)
            }
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? FileNode else { return nil }
        if ArchiveReader.isArchiveLocation(node.item.url) {
            let draggedItems = selectedURLs.contains(node.item.url) ? selectedItems : [node.item]
            let isFirst = draggedItems.first?.url == node.item.url
            return makeArchivePromiseWriter(for: node.item, allDraggedItems: draggedItems, isFirst: isFirst)
        }
        return node.item.url as NSURL
    }
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) { cancelSpringLoad() }
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        FileDragAccumulator.shared.endDrag(operation: operation)
        cancelSpringLoad()
    }
    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        if item is FileGroupNode {
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return dragOperation(info, target: folder)
        }
        let node = item as? FileNode
        if let node, !node.item.isDirectory { outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex); return dragOperation(info, target: folder) }
        outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return dragOperation(info, target: node?.item.url ?? folder)
    }
    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        performDrop(info, target: (item as? FileNode)?.item.url ?? folder)
    }
    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        let item = roots[indexPath.item].item
        if ArchiveReader.isArchiveLocation(item.url) {
            let draggedItems = selectedURLs.contains(item.url) ? selectedItems : [item]
            let isFirst = draggedItems.first?.url == item.url
            return makeArchivePromiseWriter(for: item, allDraggedItems: draggedItems, isFirst: isFirst)
        }
        return item.url as NSURL
    }
    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let path = proposedDropIndexPath.pointee as IndexPath
        let target = roots.indices.contains(path.item) && roots[path.item].item.isDirectory ? roots[path.item].item.url : folder
        proposedDropOperation.pointee = target == folder ? .before : .on
        return dragOperation(draggingInfo, target: target)
    }
    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        let target = dropOperation == .on && roots.indices.contains(indexPath.item) && roots[indexPath.item].item.isDirectory ? roots[indexPath.item].item.url : folder
        return performDrop(draggingInfo, target: target)
    }
    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        FileDragAccumulator.shared.endDrag(operation: operation)
        cancelSpringLoad()
    }
}

private final class ArchivePromisePayload: NSObject, @unchecked Sendable {
    let archive: URL
    let innerPath: String
    let name: String
    let isDirectory: Bool

    init(archive: URL, innerPath: String, name: String, isDirectory: Bool) {
        self.archive = archive
        self.innerPath = innerPath
        self.name = name
        self.isDirectory = isDirectory
    }
}

private final class ArchiveEntryFilePromiseProvider: NSFilePromiseProvider {
    private let allArchiveURLStrings: [String]?

    init(fileType: String, delegate: NSFilePromiseProviderDelegate, allArchiveURLStrings: [String]?) {
        self.allArchiveURLStrings = allArchiveURLStrings
        super.init(fileType: fileType, delegate: delegate)
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        if allArchiveURLStrings != nil {
            types.append(.folderSplitterArchiveItems)
        }
        return types
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .folderSplitterArchiveItems, let allArchiveURLStrings {
            return try? JSONEncoder().encode(allArchiveURLStrings)
        }
        return super.pasteboardPropertyList(forType: type)
    }
}
