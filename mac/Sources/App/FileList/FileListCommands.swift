import AppKit

private enum FileListClipboard {
    static let cutType = NSPasteboard.PasteboardType.folderSplitterCut

    @MainActor static var urls: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    @MainActor static var remoteURLs: [URL] {
        FileDrop.readURLs(from: .general).filter(LocationURL.isSFTP(_:))
    }

    @MainActor static var hasAnyItems: Bool {
        !urls.isEmpty || !remoteURLs.isEmpty
    }
}

extension FileListViewController: FileCommands, NSMenuItemValidation, @preconcurrency NSServicesMenuRequestor {
    // A field editor owns standard editing commands; list actions must not touch its files.
    var isTextEditing: Bool { view.window?.firstResponder is NSText }

    @objc func openSelection(_ sender: Any?) { openItems(selectedURLs, disposition: .current) }
    @objc func openSelectionInNewTab(_ sender: Any?) { openItems(selectedURLs, disposition: .newTab(activate: true)) }
    @objc func openSelectionInOtherPane(_ sender: Any?) { openItems(selectedURLs, disposition: .otherPane) }
    @objc func openSelectionInNewWindow(_ sender: Any?) { openItems(selectedURLs, disposition: .newWindow) }

    @objc func addSelectionToFavorites(_ sender: Any?) {
        guard !isTextEditing, !isArchiveView else { return }
        let folders = selectedItems.filter { $0.isDirectory && LocationURL.isLocal($0.url) }
        for item in folders {
            AppServices.shared.favorites.add(item.url, at: nil)
        }
    }

    @objc func goToEnclosingFolder(_ sender: Any?) {
        if isArchiveView, let folder, let enclosing = ArchiveReader.parent(of: folder) {
            host?.open(enclosing, disposition: .current)
            return
        }
        if isRecentView { return }
        _ = parent?.tryToPerform(#selector(PaneCommands.goToEnclosingFolder(_:)), with: sender)
    }

    @objc func toggleQuickLook(_ sender: Any?) { togglePreviewPanel() }

    @objc func getInfo(_ sender: Any?) {
        if isArchiveView {
            if let archive = activeArchiveURL { UIHooks.showInfo?([archive]) }
            return
        }
        let urls = selectedURLs.isEmpty ? (isRecentView ? [] : folder.map { [$0] } ?? []) : selectedURLs
        if !urls.isEmpty { UIHooks.showInfo?(urls) }
    }

    @objc func renameSelection(_ sender: Any?) {
        guard !isTextEditing, !isArchiveView else { return }
        if selectedURLs.count > 1 { bulkRename(sender); return }
        guard selectedURLs.count == 1 else { return }
        guard sender is NSMenuItem else { beginInlineRename(); return }
        // A menu sends its action while it is still closing; editing started now would lose
        // focus to the closing menu. Start once the run loop is back in its default mode.
        let url = selectedURLs[0]
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.beginInlineRename(expectedURL: url) }
        }
    }

    @objc func bulkRename(_ sender: Any?) {
        guard !isTextEditing, !isArchiveView, !selectedURLs.isEmpty, let window = view.window else { return }
        if let hook = UIHooks.presentBulkRename {
            hook(selectedURLs, window)
        } else {
            BulkRenameSheetController.present(for: selectedURLs, in: window)
        }
    }

    @objc func duplicateSelection(_ sender: Any?) {
        guard !isArchiveView else { return }
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        performFileOperation { await AppServices.shared.fileOperations.duplicate(urls) }
    }

    @objc func makeAlias(_ sender: Any?) {
        guard !isTextEditing, !isArchiveView, !selectedURLs.isEmpty else { return }
        finishFileOperation(AppServices.shared.fileOperations.makeAlias(selectedURLs))
    }

    @objc func showOriginal(_ sender: Any?) {
        let items = selectedItems.filter { $0.isAlias || $0.isSymbolicLink }
        guard !items.isEmpty else { return }
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> ([URL], [String]) in
                var urls: [URL] = []
                var errors: [String] = []
                for item in items {
                    do {
                        let url = item.isAlias
                            ? try URL(resolvingAliasFileAt: item.url, options: [.withoutUI, .withoutMounting])
                            : item.url.resolvingSymlinksInPath()
                        urls.append(url)
                    } catch { errors.append("\(item.name): \(error.localizedDescription)") }
                }
                return (urls, errors)
            }.value
            guard let self else { return }
            for url in result.0 { self.host?.open(url, disposition: .current) }
            if !result.1.isEmpty { self.presentError(result.1.joined(separator: "\n")) }
        }
    }

    @objc func compressSelection(_ sender: Any?) {
        guard !isArchiveView else { return }
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        performFileOperation { await AppServices.shared.fileOperations.compress(urls) }
    }

    @objc func extractArchive(_ sender: Any?) {
        guard !isTextEditing, let archive = selectedArchiveURL, let window = view.window else { return }
        let onComplete: (URL, Bool) -> Void = { [weak self] destination, showFiles in
            guard let self else { return }
            if showFiles {
                self.host?.open(destination, disposition: .current)
            } else {
                self.reloadPreservingState()
            }
        }
        if let hook = UIHooks.presentExtractDialog {
            hook(archive, window, onComplete)
        } else {
            ExtractSheetController.present(archive: archive, in: window, completion: onComplete)
        }
    }

    @objc func newFolder(_ sender: Any?) {
        guard !isTextEditing, !isVirtualView, let folder else { return }
        do {
            let created = try AppServices.shared.fileOperations.newFolder(in: folder)
            renameAfterLoadURL = created
            show(folder, selecting: [created])
        } catch { presentError(error.localizedDescription) }
    }

    @objc func newFolderWithSelection(_ sender: Any?) {
        guard !isVirtualView else { return }
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        performFileOperation { await AppServices.shared.fileOperations.newFolder(containing: urls) }
    }

    @objc func moveToTrash(_ sender: Any?) {
        guard !isArchiveView else { return }
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        performFileOperation { await AppServices.shared.fileOperations.moveToTrash(urls) }
    }

    @objc func deletePermanently(_ sender: Any?) {
        guard !isArchiveView else { return }
        let urls = selectedURLs
        guard !isTextEditing, !urls.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = urls.count == 1
            ? uiText("Delete this item permanently?")
            : uiText("Delete {0} items permanently?", "\(urls.count)")
        alert.informativeText = urls.count == 1
            ? uiText("This cannot be undone. This item and all of its contents will be deleted immediately.")
            : uiText("This cannot be undone. Selected items and all of their contents will be deleted immediately.")
        let cancelButton = alert.addButton(withTitle: uiText("Cancel"))
        cancelButton.keyEquivalent = "\r"
        let deleteButton = alert.addButton(withTitle: uiText("Delete permanently"))
        deleteButton.keyEquivalent = ""
        deleteButton.hasDestructiveAction = true
        let runDelete: () -> Void = { [weak self] in
            self?.performFileOperation { await AppServices.shared.fileOperations.deletePermanently(urls) }
        }
        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertSecondButtonReturn { runDelete() }
            }
        } else if alert.runModal() == .alertSecondButtonReturn {
            runDelete()
        }
    }

    @objc func copy(_ sender: Any?) {
        if isArchiveView {
            copyArchiveSelectionToClipboard()
            return
        }
        writeClipboard(cut: false)
    }
    @objc func cut(_ sender: Any?) {
        guard !isArchiveView else { return }
        writeClipboard(cut: true)
    }

    private func writeClipboard(cut: Bool) {
        guard !isTextEditing, !selectedURLs.isEmpty else { return }
        FileDrop.writeURLs(selectedURLs, to: .general, cut: cut)
    }

    private func copyArchiveSelectionToClipboard() {
        guard !isTextEditing, !selectedItems.isEmpty else { return }
        let items = selectedItems
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> ([URL], [String]) in
                let copyDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("FolderSplitter-ArchiveCopy-\(UUID().uuidString)", isDirectory: true)
                var extracted: [URL] = []
                var errors: [String] = []
                for item in items {
                    guard let (archive, innerPath) = ArchiveReader.parse(item.url), !innerPath.isEmpty else { continue }
                    if item.isSymbolicLink {
                        errors.append(ArchiveReaderError.symlinkNotAllowed(innerPath).localizedDescription)
                        continue
                    }
                    do {
                        let url = item.isDirectory
                            ? try ArchiveReader.extractDirectory(innerPath, from: archive, to: copyDir)
                            : try ArchiveReader.extractEntry(innerPath, from: archive, to: copyDir)
                        extracted.append(url)
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
                return (extracted, errors)
            }.value
            guard let self else { return }
            if !result.0.isEmpty {
                FileDrop.writeURLs(result.0, to: .general, cut: false)
            }
            if !result.1.isEmpty {
                self.presentError(result.1.joined(separator: "\n"))
            }
        }
    }

    @objc func paste(_ sender: Any?) {
        guard !isVirtualView else { return }
        pasteFiles(moving: NSPasteboard.general.string(forType: FileListClipboard.cutType) == "1")
    }

    @objc func pasteAsMove(_ sender: Any?) {
        guard !isVirtualView else { return }
        pasteFiles(moving: true)
    }

    private func pasteFiles(moving: Bool) {
        guard !isTextEditing, !isVirtualView, let folder else { return }
        let remoteURLs = FileListClipboard.remoteURLs
        if !remoteURLs.isEmpty {
            downloadRemoteItems(remoteURLs, to: folder)
            return
        }
        let urls = FileListClipboard.urls
        guard !urls.isEmpty else { return }
        let sourceFolders = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })
        let changeCount = NSPasteboard.general.changeCount
        Task { [weak self] in
            let outcome = await AppServices.shared.fileOperations.transfer(urls, to: folder, mode: moving ? .move : .copy)
            if moving, !outcome.produced.isEmpty, NSPasteboard.general.changeCount == changeCount {
                // Retain skipped or failed cut items so a partial move can still be completed.
                let remaining = await Task.detached(priority: .utility) { urls.filter { FileManager.default.fileExists(atPath: $0.path) } }.value
                guard NSPasteboard.general.changeCount == changeCount else {
                    self?.finishFileOperation(outcome, destination: folder, sourceFolders: sourceFolders)
                    return
                }
                NSPasteboard.general.clearContents()
                if !remaining.isEmpty {
                    NSPasteboard.general.writeObjects(remaining as [NSURL])
                    NSPasteboard.general.setString("1", forType: FileListClipboard.cutType)
                }
            }
            self?.finishFileOperation(outcome, destination: folder, sourceFolders: sourceFolders)
        }
    }

    /// Downloads remote `sftp://` clipboard/dragged items into a local destination folder.
    func downloadRemoteItems(_ remoteURLs: [URL], to destination: URL) {
        var byAlias: [String: (alias: String, paths: [String])] = [:]
        var aliasOrder: [String] = []
        for url in remoteURLs {
            guard let remote = LocationURL.sftpPath(from: url) else { continue }
            let key = remote.alias.lowercased()
            if byAlias[key] == nil {
                byAlias[key] = (remote.alias, [remote.path])
                aliasOrder.append(key)
            } else {
                byAlias[key]?.paths.append(remote.path)
            }
        }
        let destPath = destination.standardizedFileURL.path
        for key in aliasOrder {
            guard let group = byAlias[key] else { continue }
            let request = SftpTransferRequest(
                sourceAlias: group.alias,
                sourcePaths: group.paths,
                destinationAlias: nil,
                destinationDirectory: destPath,
                direction: .download
            )
            if let window = view.window, let hook = UIHooks.presentSftpTransfer {
                hook(request, window) { [weak self] _ in
                    self?.reloadPreservingState()
                }
            } else if let sftp = AppServices.shared?.sftp {
                Task { [weak self] in
                    let summary = await sftp.transfer(
                        request,
                        progress: { _ in },
                        resolveConflict: { _ in SftpConflictResolution(choice: .keepBoth) }
                    )
                    guard let self else { return }
                    self.reloadPreservingState()
                    if let error = summary.errorMessage {
                        self.presentError(error)
                    }
                }
            } else {
                presentError(uiText("Connect to {0} first.", group.alias))
            }
        }
    }

    @objc override func selectAll(_ sender: Any?) {
        guard !isTextEditing else { return }
        select(allDisplayedItems.map(\.url))
    }
    @objc func deselectAll(_ sender: Any?) {
        guard !isTextEditing else { return }
        select([])
    }

    @objc func copyPath(_ sender: Any?) {
        if isArchiveView {
            let targets = selectedURLs.isEmpty ? (folder.map { [$0] } ?? []) : selectedURLs
            let strings = targets.compactMap { url -> String? in
                guard let (archive, innerPath) = ArchiveReader.parse(url) else { return url.path }
                return innerPath.isEmpty ? archive.path : "\(archive.path)/\(innerPath)"
            }
            guard !strings.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(strings.joined(separator: "\n"), forType: .string)
            return
        }
        let urls = selectedURLs.isEmpty ? (isRecentView ? [] : folder.map { [$0] } ?? []) : selectedURLs
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    @objc func copyToOtherPane(_ sender: Any?) { transferToOtherPane(mode: .copy) }
    @objc func moveToOtherPane(_ sender: Any?) {
        guard !isArchiveView else { return }
        transferToOtherPane(mode: .move)
    }

    private func transferToOtherPane(mode: TransferMode) {
        guard !isTextEditing, let destination = host?.otherPaneFolder, !selectedURLs.isEmpty else { return }
        guard !ArchiveReader.isArchiveLocation(destination), !RecentItemsReader.isRecentLocation(destination) else { return }
        if isArchiveView {
            guard mode == .copy else { return }
            let archiveURLs = selectedURLs
            if let destRemote = LocationURL.sftpPath(from: destination) {
                Task { [weak self] in
                    let extracted = await Task.detached(priority: .userInitiated) { () -> (URL, [URL], [String]) in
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
                    guard let self else { return }
                    if !extracted.1.isEmpty {
                        let request = SftpTransferRequest(
                            sourceAlias: nil,
                            sourcePaths: extracted.1.map { $0.standardizedFileURL.path },
                            destinationAlias: destRemote.alias,
                            destinationDirectory: destRemote.path,
                            direction: .upload
                        )
                        if let window = self.view.window, let hook = UIHooks.presentSftpTransfer {
                            hook(request, window) { _ in try? FileManager.default.removeItem(at: extracted.0) }
                        } else if let sftp = AppServices.shared?.sftp {
                            let summary = await sftp.transfer(request, progress: { _ in }, resolveConflict: { _ in SftpConflictResolution(choice: .keepBoth) })
                            try? FileManager.default.removeItem(at: extracted.0)
                            if let error = summary.errorMessage { self.presentError(error) }
                        } else {
                            try? FileManager.default.removeItem(at: extracted.0)
                        }
                    } else {
                        try? FileManager.default.removeItem(at: extracted.0)
                    }
                    if !extracted.2.isEmpty { self.presentError(extracted.2.joined(separator: "\n")) }
                }
                return
            }
            Task { [weak self] in
                await self?.copyArchiveItems(archiveURLs, to: destination)
            }
            return
        }
        let urls = selectedURLs
        if let destRemote = LocationURL.sftpPath(from: destination) {
            let request = SftpTransferRequest(
                sourceAlias: nil,
                sourcePaths: urls.map { $0.standardizedFileURL.path },
                destinationAlias: destRemote.alias,
                destinationDirectory: destRemote.path,
                direction: .upload
            )
            if let window = view.window, let hook = UIHooks.presentSftpTransfer {
                hook(request, window, nil)
            } else if let sftp = AppServices.shared?.sftp {
                Task { [weak self] in
                    let summary = await sftp.transfer(
                        request,
                        progress: { _ in },
                        resolveConflict: { _ in SftpConflictResolution(choice: .keepBoth) }
                    )
                    if let error = summary.errorMessage { self?.presentError(error) }
                }
            }
            return
        }
        performFileOperation(destination: destination) {
            await AppServices.shared.fileOperations.transfer(urls, to: destination, mode: mode)
        }
    }

    @objc func showInFinder(_ sender: Any?) {
        if isArchiveView {
            if let archive = activeArchiveURL { FinderBridge.reveal([archive]) }
            return
        }
        let urls = selectedURLs.isEmpty ? (isRecentView ? [] : folder.map { [$0] } ?? []) : selectedURLs
        FinderBridge.reveal(urls)
    }

    @objc func openTerminalHere(_ sender: Any?) {
        let destination: URL?
        if isArchiveView {
            destination = activeArchiveURL?.deletingLastPathComponent()
        } else if isRecentView {
            destination = selectedItems.count == 1 && selectedItems[0].isDirectory ? selectedItems[0].url : nil
        } else {
            destination = selectedItems.count == 1 && selectedItems[0].isDirectory ? selectedItems[0].url : folder
        }
        guard let destination else { return }
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            presentError(tr("Terminal could not be found.", "터미널을 찾을 수 없습니다.", "找不到终端。", "ターミナルが見つかりませんでした。")); return
        }
        openWithApplication(terminal, urls: [destination])
    }

    func openWithApplication(_ application: URL, urls: [URL]) {
        guard !urls.isEmpty else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: application, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in self?.presentError(error.localizedDescription) }
        }
    }

    @objc func setViewModeIcons(_ sender: Any?) {
        var settings = viewSettings
        settings.viewMode = .icons
        applyViewSettings(settings)
    }

    @objc func setViewModeList(_ sender: Any?) {
        var settings = viewSettings
        settings.viewMode = .list
        applyViewSettings(settings)
    }

    @objc func setViewModePreset(_ sender: Any?) {
        guard let mode = resolveViewMode(from: sender) else { return }
        var settings = viewSettings
        settings.viewMode = mode
        switch mode {
        case .extraLargeIcons: settings.iconSize = 256
        case .largeIcons: settings.iconSize = 96
        case .mediumIcons: settings.iconSize = 48
        case .smallIcons: settings.iconSize = 32
        case .tiles: settings.iconSize = 48
        case .content: settings.iconSize = 32
        case .icons: settings.iconSize = SettingsStore.shared.settings.defaultView.iconSize
        case .list, .compactList: break
        }
        applyViewSettings(settings)
    }

    @objc func setGroupBy(_ sender: Any?) {
        guard let groupBy = resolveGroupBy(from: sender) else { return }
        var settings = viewSettings
        settings.groupBy = groupBy
        applyViewSettings(settings)
    }

    private func resolveViewMode(from sender: Any?) -> ViewMode? {
        if let item = sender as? NSMenuItem {
            if let mode = item.representedObject as? ViewMode { return mode }
            if let raw = item.representedObject as? String, let mode = ViewMode(rawValue: raw) { return mode }
            if ViewMode.allCases.indices.contains(item.tag) { return ViewMode.allCases[item.tag] }
        } else if let control = sender as? NSControl {
            if ViewMode.allCases.indices.contains(control.tag) { return ViewMode.allCases[control.tag] }
        }
        return nil
    }

    private func resolveGroupBy(from sender: Any?) -> GroupBy? {
        if let item = sender as? NSMenuItem {
            if let group = item.representedObject as? GroupBy { return group }
            if let raw = item.representedObject as? String, let group = GroupBy(rawValue: raw) { return group }
            if GroupBy.allCases.indices.contains(item.tag) { return GroupBy.allCases[item.tag] }
        } else if let control = sender as? NSControl {
            if GroupBy.allCases.indices.contains(control.tag) { return GroupBy.allCases[control.tag] }
        }
        return nil
    }

    @objc func sortBy(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, SortKey.allCases.indices.contains(item.tag) else { return }
        var settings = viewSettings
        settings.sortKey = SortKey.allCases[item.tag]
        applyViewSettings(settings)
    }

    @objc func toggleSortDirection(_ sender: Any?) {
        var settings = viewSettings
        settings.ascending.toggle()
        applyViewSettings(settings)
    }

    @objc func refresh(_ sender: Any?) { reloadPreservingState() }

    func performFileOperation(destination: URL? = nil, _ operation: @escaping @MainActor () async -> FileOperationOutcome) {
        guard !isTextEditing, !selectedURLs.isEmpty else { return }
        let sourceFolders = Set(selectedURLs.map { $0.deletingLastPathComponent().standardizedFileURL })
        Task { [weak self] in
            let outcome = await operation()
            self?.finishFileOperation(outcome, destination: destination, sourceFolders: sourceFolders)
        }
    }

    func finishFileOperation(_ outcome: FileOperationOutcome, destination: URL? = nil, sourceFolders: Set<URL> = []) {
        let producedHere = outcome.produced.filter { $0.deletingLastPathComponent().standardizedFileURL == folder?.standardizedFileURL }
        if let folder, !producedHere.isEmpty { show(folder, selecting: producedHere) }
        else { reloadPreservingState() }
        if !outcome.produced.isEmpty {
            var info: [String: Any] = ["items": outcome.produced]
            if let destination { info["folder"] = destination }
            if !sourceFolders.isEmpty { info["sourceFolders"] = sourceFolders }
            NotificationCenter.default.post(name: .fileListItemsProduced, object: self, userInfo: info)
        }
    }

    func servicesRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        guard returnType == nil, !selectedURLs.isEmpty,
              sendType == .fileURL || sendType == .URL || sendType == .string else { return nil }
        return self
    }

    @objc func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard !selectedURLs.isEmpty else { return false }
        pasteboard.clearContents()
        var written = false
        if types.contains(.fileURL) || types.contains(.URL) { written = pasteboard.writeObjects(selectedURLs as [NSURL]) }
        if types.contains(.string) {
            written = pasteboard.setString(selectedURLs.map(\.path).joined(separator: "\n"), forType: .string) || written
        }
        return written
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if isTextEditing {
            switch menuItem.action {
            case #selector(moveToTrash(_:)), #selector(deletePermanently(_:)), #selector(renameSelection(_:)),
                 #selector(bulkRename(_:)), #selector(duplicateSelection(_:)), #selector(compressSelection(_:)),
                 #selector(extractArchive(_:)), #selector(makeAlias(_:)), #selector(newFolder(_:)),
                 #selector(newFolderWithSelection(_:)), #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)),
                 #selector(copy(_:)), #selector(cut(_:)), #selector(paste(_:)), #selector(pasteAsMove(_:)),
                 #selector(selectAll(_:)), #selector(deselectAll(_:)),
                 #selector(downloadCloudSelection(_:)), #selector(removeCloudDownload(_:)):
                return false
            default:
                break
            }
        }
        let hasSelection = !selectedURLs.isEmpty
        let count = selectedURLs.count
        switch menuItem.action {
        case #selector(downloadCloudSelection(_:)):
            return selectedURLs.contains { ubiquitousDownloads[$0] == false }
        case #selector(removeCloudDownload(_:)):
            return selectedURLs.contains { ubiquitousDownloads[$0] == true }
        case #selector(setViewModeIcons(_:)):
            menuItem.state = viewSettings.viewMode == .icons ? .on : .off
            return folder != nil
        case #selector(setViewModeList(_:)):
            menuItem.state = viewSettings.viewMode == .list ? .on : .off
            return folder != nil
        case #selector(setViewModePreset(_:)):
            guard let mode = resolveViewMode(from: menuItem) else { return false }
            menuItem.state = viewSettings.viewMode == mode ? .on : .off
            return folder != nil
        case #selector(setGroupBy(_:)):
            guard let group = resolveGroupBy(from: menuItem) else { return false }
            menuItem.state = viewSettings.groupBy == group ? .on : .off
            return folder != nil
        case #selector(sortBy(_:)):
            guard SortKey.allCases.indices.contains(menuItem.tag) else { return false }
            menuItem.state = viewSettings.sortKey == SortKey.allCases[menuItem.tag] ? .on : .off
            return folder != nil
        case #selector(toggleSortDirection(_:)):
            menuItem.title = viewSettings.ascending
                ? tr("Sort Descending", "내림차순 정렬", "降序排序", "降順で並べ替え")
                : tr("Sort Ascending", "오름차순 정렬", "升序排序", "昇順で並べ替え")
            return folder != nil
        case #selector(renameSelection(_:)), #selector(bulkRename(_:)):
            menuItem.title = count > 1 ? uiText("Rename {0} items", "\(count)") + "…" : uiText("Rename") + "…"
            return hasSelection && !isArchiveView
        case #selector(moveToTrash(_:)):
            menuItem.title = count > 1
                ? tr("Move \(count) Items to Trash", "항목 \(count)개를 휴지통으로 이동", "将 \(count) 个项目移到废纸篓", "\(count) 項目をゴミ箱に入れる")
                : uiText("Move to Trash")
            return hasSelection && !isArchiveView
        case #selector(deletePermanently(_:)):
            return hasSelection && !isArchiveView
        case #selector(compressSelection(_:)):
            menuItem.title = count == 1
                ? tr("Compress “\(selectedURLs[0].lastPathComponent)”", "‘\(selectedURLs[0].lastPathComponent)’ 압축", "压缩“\(selectedURLs[0].lastPathComponent)”", "「\(selectedURLs[0].lastPathComponent)」を圧縮")
                : tr("Compress \(count) Items", "항목 \(count)개 압축", "压缩 \(count) 个项目", "\(count) 項目を圧縮")
            return hasSelection && !isArchiveView
        case #selector(extractArchive(_:)):
            return selectedArchiveURL != nil
        case #selector(newFolderWithSelection(_:)):
            menuItem.title = tr(
                "New Folder with Selection (\(count) Items)",
                "선택 항목을 포함한 새로운 폴더(항목 \(count)개)",
                "用所选项目新建文件夹（\(count) 个项目）",
                "選択項目から新規フォルダー（\(count) 項目）"
            )
            return hasSelection && folder != nil && !isVirtualView
        case #selector(paste(_:)):
            if isVirtualView { return false }
            if !FileListClipboard.remoteURLs.isEmpty {
                menuItem.title = uiText("Download to local")
                return folder != nil
            }
            let urls = FileListClipboard.urls
            menuItem.title = NSPasteboard.general.string(forType: FileListClipboard.cutType) == "1"
                ? tr("Move Items Here", "항목을 여기로 이동", "将项目移到这里", "項目をここに移動")
                : tr("Paste Items", "항목 붙여넣기", "粘贴项目", "項目をペースト")
            return folder != nil && !urls.isEmpty
        case #selector(pasteAsMove(_:)):
            return !isVirtualView && folder != nil && !FileListClipboard.urls.isEmpty
        case #selector(copyToOtherPane(_:)):
            guard let other = host?.otherPaneFolder,
                  !ArchiveReader.isArchiveLocation(other),
                  !RecentItemsReader.isRecentLocation(other) else { return false }
            return hasSelection
        case #selector(moveToOtherPane(_:)):
            guard !isArchiveView,
                  let other = host?.otherPaneFolder,
                  !ArchiveReader.isArchiveLocation(other),
                  !RecentItemsReader.isRecentLocation(other) else { return false }
            return hasSelection
        case #selector(openSelectionInNewTab(_:)), #selector(openSelectionInOtherPane(_:)),
             #selector(openInNewPaneRight(_:)), #selector(openInNewPaneBelow(_:)),
             #selector(openSelectionInNewWindow(_:)):
            return hasSelection && selectedItems.allSatisfy {
                $0.isDirectory || (!$0.isDirectory && $0.url.isFileURL && ArchiveReader.isBrowsableArchiveFile($0.url))
            }
        case #selector(addSelectionToFavorites(_:)):
            return !isArchiveView && hasSelection && selectedItems.allSatisfy { $0.isDirectory && LocationURL.isLocal($0.url) }
        case #selector(goToEnclosingFolder(_:)):
            if isArchiveView { return folder.flatMap(ArchiveReader.parent(of:)) != nil }
            if isRecentView { return false }
            return (folder?.path ?? "/") != "/"
        case #selector(showOriginal(_:)):
            return !isArchiveView && selectedItems.contains { $0.isAlias || $0.isSymbolicLink }
        case #selector(newFolder(_:)):
            return folder != nil && !isVirtualView
        case #selector(refresh(_:)):
            return folder != nil
        case #selector(openTerminalHere(_:)):
            if isArchiveView { return activeArchiveURL != nil }
            if isRecentView { return selectedItems.count == 1 && selectedItems[0].isDirectory }
            return folder != nil
        case #selector(showInFinder(_:)), #selector(getInfo(_:)), #selector(copyPath(_:)):
            if isArchiveView { return activeArchiveURL != nil }
            if isRecentView { return hasSelection }
            return hasSelection || folder != nil
        case #selector(selectAll(_:)):
            return !allDisplayedItems.isEmpty
        case #selector(deselectAll(_:)):
            return hasSelection
        case #selector(toggleColumn(_:)):
            guard let identifier = menuItem.representedObject as? String,
                  let column = outline.tableColumns.first(where: { $0.identifier.rawValue == identifier }) else { return false }
            menuItem.state = column.isHidden ? .off : .on
            return column !== outline.tableColumns.first
        case #selector(applyFinderTag(_:)), #selector(openUsingApplication(_:)), #selector(chooseApplication(_:)),
             #selector(duplicateSelection(_:)), #selector(makeAlias(_:)), #selector(cut(_:)):
            return hasSelection && !isArchiveView
        case #selector(toggleQuickLook(_:)):
            if isArchiveView { return selectedItems.contains { !$0.isDirectory && !$0.isSymbolicLink } }
            return hasSelection
        case #selector(openSelection(_:)), #selector(copy(_:)):
            return hasSelection
        default:
            return true
        }
    }
}
