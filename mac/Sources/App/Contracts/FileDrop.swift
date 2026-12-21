import AppKit

/// Finder's drop rules for files dropped on a tab, a breadcrumb or anything else that stands
/// for a folder: same volume moves, another volume copies, ⌥ forces copy, ⌘ forces move.
/// Supports both local `file://` URLs and remote `sftp://` locations.
@MainActor
enum FileDrop {
    /// Reads both in-app remote `sftp://` items (`.folderSplitterRemoteItems`) and local `.fileURL` items.
    static func readURLs(from pasteboard: NSPasteboard) -> [URL] {
        var result: [URL] = []
        if let data = pasteboard.data(forType: .folderSplitterRemoteItems),
           let paths = try? JSONDecoder().decode([String].self, from: data) {
            result.append(contentsOf: paths.compactMap { LocationURL.parse($0, isDirectory: false) })
        }
        if let local = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            result.append(contentsOf: local)
        }
        return result
    }

    /// Writes local or remote URLs to a pasteboard safely (remote items stay app-private).
    static func writeURLs(_ urls: [URL], to pasteboard: NSPasteboard, cut: Bool = false) {
        pasteboard.clearContents()
        let local = urls.filter(LocationURL.isLocal(_:))
        let remote = urls.filter(LocationURL.isSFTP(_:))
        if !local.isEmpty {
            pasteboard.writeObjects(local as [NSURL])
        }
        if !remote.isEmpty,
           let data = try? JSONEncoder().encode(remote.map(LocationURL.serialize(_:))) {
            pasteboard.setData(data, forType: .folderSplitterRemoteItems)
        }
        if cut {
            pasteboard.setString("1", forType: .folderSplitterCut)
        }
    }

    /// Pass AppKit's original draggingSourceOperationMask, never a destination's chosen
    /// cursor operation: narrowing it to .move would bypass the cross-volume copy rule.
    static func mode(for urls: [URL], into folder: URL, operation: NSDragOperation) -> TransferMode? {
        guard !urls.isEmpty else { return nil }
        let destRemote = LocationURL.sftpPath(from: folder)
        let anyRemoteSource = urls.contains(where: LocationURL.isSFTP(_:))

        // Cross-boundary (Local <-> SFTP) or cross-server (SFTP A <-> SFTP B): always copy by default
        // (matching Windows SFTP policy: originals are kept across servers / local boundaries).
        if destRemote != nil || anyRemoteSource {
            if let destAlias = destRemote?.alias,
               urls.allSatisfy({ LocationURL.sftpAlias(of: $0)?.caseInsensitiveCompare(destAlias) == .orderedSame }) {
                if operation == .copy { return .copy }
                if operation == .move || operation == .generic { return .move }
                return operation.contains(.move) || operation.contains(.generic) ? .move : (operation.contains(.copy) ? .copy : nil)
            }
            return operation.contains(.copy) || operation.contains(.generic) || operation.contains(.move) ? .copy : nil
        }

        // Local -> Local: Finder rules.
        if operation == .copy { return .copy }
        if operation == .move || operation == .generic { return .move }
        guard operation.contains(.move) || operation.contains(.generic) else {
            return operation.contains(.copy) ? .copy : nil
        }
        let target = volumeID(of: folder)
        let sameVolume = target != nil && urls.allSatisfy { volumeID(of: $0) == target }
        if sameVolume { return .move }
        return operation.contains(.copy) ? .copy : .move
    }

    /// Starts the transfer. Returns false when nothing would happen (dropping onto itself or
    /// into the folder it already lives in).
    @discardableResult
    static func perform(_ urls: [URL], into folder: URL, operation: NSDragOperation) -> Bool {
        let destination = LocationURL.normalize(folder)
        let items = urls.filter { url in
            let source = LocationURL.normalize(url)
            let parentSame = LocationURL.parent(of: source).map { LocationURL.sameLocation($0, destination) } ?? false
            return !LocationURL.sameLocation(source, destination)
                && !LocationURL.isWithin(destination, source)
                && !parentSame
        }
        guard !items.isEmpty, let mode = mode(for: items, into: destination, operation: operation) else { return false }
        let operations = AppServices.shared.fileOperations
        let sourceFolders = Set(items.compactMap { LocationURL.parent(of: $0) })
        Task {
            let outcome = await operations.transfer(items, to: destination, mode: mode)
            if !outcome.produced.isEmpty {
                NotificationCenter.default.post(
                    name: .fileListItemsProduced,
                    object: nil,
                    userInfo: ["folder": destination, "items": outcome.produced, "sourceFolders": sourceFolders]
                )
            }
        }
        return true
    }

    private static func volumeID(of url: URL) -> String? {
        guard url.isFileURL,
              let id = try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier else { return nil }
        return String(describing: id)
    }
}
