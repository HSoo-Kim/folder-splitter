import Foundation

/// AppKit-free reader for the browsable `Recent items` virtual view (`fs-recent://items`).
/// Combines recently visited local folders with recently modified files from Desktop,
/// Downloads, Documents, and recently visited folders into real local `FileItem` entries.
enum RecentItemsReader {
    static let scheme = "fs-recent"
    static let locationURL = URL(string: "fs-recent://items")!

    static func isRecentLocation(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme
    }

    private static let itemKeys: Set<URLResourceKey> = [
        .nameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey,
        .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey,
        .localizedTypeDescriptionKey, .typeIdentifierKey, .tagNamesKey
    ]

    private static let excludedScanRoots: Set<String> = ["/", "/Volumes", "/System", "/Applications", "/Library"]

    /// Collects real existing files and folders, deduplicated by standardized path and sorted
    /// newest-modified first.
    static func read(
        recentFolders: [URL],
        showHidden: Bool,
        limit: Int = 150,
        standardRoots: [URL]? = nil
    ) -> [FileItem] {
        guard limit > 0 else { return [] }
        let fm = FileManager.default
        let roots = standardRoots ?? defaultStandardRoots()
        let localRecentFolders = recentFolders
            .filter(LocationURL.isLocal(_:))
            .map(\.standardizedFileURL)

        var seenPaths = Set<String>()
        var collected: [FileItem] = []
        collected.reserveCapacity(min(limit * 2, 300))

        func appendIfValid(_ url: URL) {
            let std = url.standardizedFileURL
            let key = PathText.nfc(std.path)
            guard !seenPaths.contains(key) else { return }
            guard let item = makeItem(at: std, showHidden: showHidden) else { return }
            seenPaths.insert(key)
            collected.append(item)
        }

        // 1. Include recently visited local folders themselves if they still exist.
        for folder in localRecentFolders {
            if Task.isCancelled { return [] }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { continue }
            appendIfValid(folder)
        }

        // 2. Scan recently modified top-level items across standard user folders + recent folders.
        var scanDirs: [URL] = []
        var seenScanDirs = Set<String>()
        for candidate in roots + Array(localRecentFolders.prefix(12)) {
            let std = candidate.standardizedFileURL
            let key = PathText.nfc(std.path)
            guard !excludedScanRoots.contains(key), seenScanDirs.insert(key).inserted else { continue }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: std.path, isDirectory: &isDir), isDir.boolValue {
                scanDirs.append(std)
            }
        }

        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let keysArray = Array(itemKeys)
        let perFolderCap = 200

        for dir in scanDirs {
            if Task.isCancelled { return [] }
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: keysArray,
                options: options
            ) else { continue }

            // When a folder is very large, take up to `perFolderCap` most recently modified entries.
            let candidates: [URL]
            if children.count > perFolderCap {
                candidates = children
                    .compactMap { url -> (URL, Date)? in
                        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                        return (url, date ?? .distantPast)
                    }
                    .sorted { $0.1 > $1.1 }
                    .prefix(perFolderCap)
                    .map(\.0)
            } else {
                candidates = children
            }

            for child in candidates {
                if Task.isCancelled { return [] }
                appendIfValid(child)
            }
        }

        collected.sort { lhs, rhs in
            let lDate = lhs.modified ?? lhs.created ?? .distantPast
            let rDate = rhs.modified ?? rhs.created ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            let cmp = lhs.name.localizedStandardCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.url.path < rhs.url.path
        }

        if collected.count > limit {
            return Array(collected.prefix(limit))
        }
        return collected
    }

    private static func defaultStandardRoots() -> [URL] {
        let fm = FileManager.default
        return [
            fm.urls(for: .desktopDirectory, in: .userDomainMask).first,
            fm.urls(for: .downloadsDirectory, in: .userDomainMask).first,
            fm.urls(for: .documentDirectory, in: .userDomainMask).first
        ].compactMap { $0 }
    }

    private static func makeItem(at url: URL, showHidden: Bool) -> FileItem? {
        guard let values = try? url.resourceValues(forKeys: itemKeys) else { return nil }
        let name = FileName.display(PathText.nfc(values.name ?? url.lastPathComponent))
        let hidden = values.isHidden == true || name.hasPrefix(".")
        if !showHidden && hidden { return nil }
        let isPackage = values.isPackage == true
        let isDirectory = values.isDirectory == true && !isPackage
        let size: Int64? = isDirectory ? nil : values.fileSize.map(Int64.init)
        let tags = (values.tagNames ?? []).map { PathText.nfc($0) }
        let kind = PathText.nfc(values.localizedTypeDescription
            ?? (isDirectory ? tr("Folder", "폴더", "文件夹", "フォルダー") : tr("File", "파일", "文件", "ファイル")))
        return FileItem(
            url: url,
            name: name,
            isDirectory: isDirectory,
            isPackage: isPackage,
            isHidden: hidden,
            isSymbolicLink: values.isSymbolicLink == true,
            isAlias: values.isAliasFile == true,
            size: size,
            modified: values.contentModificationDate,
            created: values.creationDate,
            added: values.addedToDirectoryDate,
            kind: kind,
            typeIdentifier: values.typeIdentifier,
            tags: tags,
            cloud: .none
        )
    }
}
