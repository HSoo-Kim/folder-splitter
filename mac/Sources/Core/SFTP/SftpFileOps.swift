import Foundation

// Exact 1:1 port of Windows `SftpFileOps.cs` plus listing sorting/filtering from `SftpBrowser.cs`.
// Covers: listing (dirs first, natural sort, dotfiles toggle, symlink detection), new folder,
// non-overwriting rename, same-server move, Server Trash (`0700` `.foldersplitter-trash/<batch>`),
// restore with conflict refusal + empty batch cleanup, and preflight-checked permanent delete.

struct SftpFileError: Error, LocalizedError, Equatable, Sendable {
    let issue: SftpFileIssue
    let path: String

    var errorDescription: String? {
        switch issue {
        case .invalidName:
            return uiText("Names cannot be '.' or '..', or contain '/' or control characters.")
        case .conflict:
            return uiText("An item with that name already exists.")
        case .changed:
            return uiText("The file changed. Check both files again.")
        case .unsafe:
            return uiText("Remote links are not copied. Select regular files or folders.")
        case .recursive:
            return "Cannot move a folder into itself."
        case .tooLarge:
            return "Selection exceeds the server operation safety limit."
        case .unsupported:
            return uiText("The server does not support replacement. The target was not changed.")
        }
    }
}

struct SftpRemoteMeta: Equatable, Sendable {
    let canonicalPath: String
    let isDirectory: Bool
    let isRegularFile: Bool
    let size: Int64
    let modifiedUTC: Date
    let permissions: UInt32?
}

enum SftpFileOps {
    static let trashName = SftpPath.trashFolderName
    static let maxDeleteDepth = 64
    static let maxDeleteEntries = 50_000

    private struct DeleteNode {
        let path: String
        let entry: SftpEntry
    }

    // MARK: - Listing Sort, Filter & Display Helpers

    /// Separates `.foldersplitter-trash` regular dir into `hasTrash`, applies dotfiles filter,
    /// and sorts directories first with natural filename ordering.
    static func filterAndSort(
        _ entries: [SftpEntry],
        showDotfiles: Bool
    ) -> (visible: [SftpEntry], hasTrash: Bool, hasDotfiles: Bool) {
        var hasTrash = false
        var hasDotfiles = false
        var visible: [SftpEntry] = []
        visible.reserveCapacity(entries.count)

        for entry in entries {
            if entry.isDirectory && !entry.isLink && entry.name == trashName {
                hasTrash = true
                continue
            }
            let isDotfile = entry.name.hasPrefix(".")
            if isDotfile { hasDotfiles = true }
            if !showDotfiles && isDotfile { continue }
            visible.append(entry)
        }

        visible.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            let cmp = a.name.localizedStandardCompare(b.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return a.name < b.name
        }
        return (visible, hasTrash, hasDotfiles)
    }

    static func displayName(in directory: String, entry: SftpEntry) -> String {
        if entry.isDirectory && SftpPath.isTrashRoot(directory) {
            return SftpPath.trashBatchLabel(entry.name)
        }
        return entry.name
    }

    // MARK: - Directory & Entry Inspection (Shared with Transfers & Editing)

    static func inspectRemotePathCore(
        client: SftpClient,
        siteRoot: String,
        path: String
    ) async throws -> SftpRemoteMeta {
        let attrs = try await client.lstat(path)
        if attrs.isSymbolicLink {
            throw SftpFileError(issue: .unsafe, path: path)
        }
        if !attrs.isDirectory && !attrs.isRegularFile {
            throw SftpFileError(issue: .unsafe, path: path)
        }

        let canonical = try await client.realpath(path)
        if path != "/" {
            // Comparing canonical paths catches symlinks on BOTH the leaf entry and any
            // ancestor component below `siteRoot`.
            let parentPath = SftpPath.parent(path)
            let parentCanonical = try await client.realpath(parentPath)
            let expectedFromParent = try SftpPath.join(parentCanonical, SftpPath.leaf(path))
            guard canonical == expectedFromParent else {
                throw SftpFileError(issue: .unsafe, path: path)
            }

            let expectedFull = try await expectedCanonicalPath(client: client, siteRoot: siteRoot, path: path)
            guard canonical == expectedFull else {
                throw SftpFileError(issue: .unsafe, path: path)
            }
        }

        return SftpRemoteMeta(
            canonicalPath: canonical,
            isDirectory: attrs.isDirectory,
            isRegularFile: attrs.isRegularFile,
            size: attrs.signedSize,
            modifiedUTC: attrs.modifiedUTC,
            permissions: attrs.permissions
        )
    }

    static func expectedCanonicalPath(client: SftpClient, siteRoot: String, path: String) async throws -> String {
        if !siteRoot.isEmpty && siteRoot.hasPrefix("/") && siteRoot != "/" {
            let rootPrefix = siteRoot.hasSuffix("/") ? String(siteRoot.dropLast()) : siteRoot
            if path == rootPrefix || path.hasPrefix(rootPrefix + "/") {
                let rawCanonicalRoot = try await client.realpath(rootPrefix)
                let canonicalRoot = rawCanonicalRoot.hasSuffix("/") && rawCanonicalRoot != "/"
                    ? String(rawCanonicalRoot.dropLast())
                    : rawCanonicalRoot
                let suffix = String(path.dropFirst(rootPrefix.count))
                if canonicalRoot == "/" || canonicalRoot.isEmpty {
                    return suffix.isEmpty ? "/" : suffix
                }
                return canonicalRoot + suffix
            }
        }
        return path
    }

    // MARK: - Create Directory

    static func createDirectory(site: SftpSite, directory: String, name: String) async throws {
        try await site.use { client in
            try validateDirectory(directory)
            try validateName(name)
            _ = try await inspectDirectory(client: client, siteRoot: site.root, path: directory)
            let target = try SftpPath.join(directory, name)
            try await ensureAbsent(client: client, parent: directory, name: name)
            try Task.checkCancellation()
            try await client.mkdir(target)
        }
    }

    // MARK: - Rename, Move, Server Trash & Restore

    static func rename(site: SftpSite, directory: String, entry: SftpEntry, to newName: String) async throws {
        try await relocate(
            site: site,
            directory: directory,
            selection: [entry],
            destination: directory,
            rename: newName,
            batch: nil
        )
    }

    static func move(site: SftpSite, directory: String, entries: [SftpEntry], to destination: String) async throws {
        try await relocate(
            site: site,
            directory: directory,
            selection: entries,
            destination: destination,
            rename: nil,
            batch: nil
        )
    }

    static func trash(site: SftpSite, directory: String, entries: [SftpEntry], batchID: String) async throws {
        try await relocate(
            site: site,
            directory: directory,
            selection: entries,
            destination: directory,
            rename: nil,
            batch: batchID
        )
    }

    static func restore(site: SftpSite, directory: String, batchID: String) async throws {
        try await relocate(
            site: site,
            directory: directory,
            selection: nil,
            destination: directory,
            rename: nil,
            batch: batchID
        )
    }

    /// Unified non-overwriting relocation engine matching Windows `SftpFileOps.RelocateAsync`.
    /// Restore reads exact names from the server rather than a client-side log.
    /// All four operations use standard SFTP v3 no-replace `SSH_FXP_RENAME` — never copy+delete.
    private static func relocate(
        site: SftpSite,
        directory: String,
        selection: [SftpEntry]?,
        destination initialDestination: String,
        rename: String?,
        batch: String?
    ) async throws {
        try validateDirectory(directory)
        try validateDirectory(initialDestination)
        if let rename { try validateName(rename) }

        let isRestore = selection == nil
        let isTrash = batch != nil && !isRestore
        let vault = try SftpPath.join(directory, trashName)
        var source = directory
        var destination = initialDestination

        if let batch {
            guard SftpPath.isValidTrashBatch(batch) else {
                throw SftpFileError(issue: .invalidName, path: batch)
            }
            if isRestore {
                source = try SftpPath.join(vault, batch)
            } else {
                destination = try SftpPath.join(vault, batch)
            }
        }

        let (items, canonicalRoot, canonicalTarget, createVault): ([SftpEntry], String, String, Bool) = try await site.use { client in
            let parentMeta = try await inspectDirectory(client: client, siteRoot: site.root, path: directory)
            let cRoot = try await canonicalSiteRoot(client: client, site: site)
            var fromMap = try await listingMap(client: client, directory: directory)
            let vaultExisting = fromMap[trashName]
            let vaultExists = vaultExisting != nil

            if let batch, vaultExists {
                if vaultExisting!.isLink || !vaultExisting!.isDirectory {
                    throw SftpFileError(issue: .unsafe, path: vault)
                }
                _ = try await inspectDirectory(client: client, siteRoot: site.root, path: vault)
                if isTrash {
                    try await ensureAbsent(client: client, parent: vault, name: batch)
                }
            }

            var toMap = fromMap
            var targetCanonical = parentMeta.canonicalPath
            if isRestore {
                guard vaultExists else { throw SftpFileError(issue: .changed, path: vault) }
                _ = try await inspectDirectory(client: client, siteRoot: site.root, path: source)
                fromMap = try await listingMap(client: client, directory: source, strict: true)
            } else if !isTrash && destination != directory {
                targetCanonical = try await inspectDirectory(client: client, siteRoot: site.root, path: destination).canonicalPath
                toMap = try await listingMap(client: client, directory: destination)
            }

            let entries = selection ?? Array(fromMap.values)
            try validateSelection(directory: source, entries: entries, live: fromMap, siteRoot: site.root)

            for entry in entries {
                let targetName = rename ?? entry.name
                if !isTrash && toMap[targetName] != nil {
                    throw SftpFileError(issue: .conflict, path: try SftpPath.join(destination, targetName))
                }
            }
            return (entries, cRoot, targetCanonical, !vaultExists)
        }

        // Preflight every entry before mutating anything; yields between entries.
        for item in items {
            let path = try SftpPath.join(source, item.name)
            let meta = try await site.use { client in
                try await inspectEntry(
                    client: client,
                    siteRoot: site.root,
                    path: path,
                    expected: item,
                    canonicalRoot: canonicalRoot
                )
            }
            if !isTrash && item.isDirectory && SftpPath.isSameOrDescendant(meta.canonicalPath, canonicalTarget) {
                throw SftpFileError(issue: .recursive, path: path)
            }
        }

        if isTrash {
            try await site.use { client in
                _ = try await inspectDirectory(client: client, siteRoot: site.root, path: directory)
                if createVault {
                    try await createPrivateDirectory(client: client, siteRoot: site.root, path: vault)
                } else {
                    _ = try await inspectDirectory(client: client, siteRoot: site.root, path: vault)
                }
                try Task.checkCancellation()
                try await createPrivateDirectory(client: client, siteRoot: site.root, path: destination)
            }
        }

        var moved = 0
        do {
            for item in items {
                let oldPath = try SftpPath.join(source, item.name)
                let newPath = try SftpPath.join(destination, rename ?? item.name)
                try await site.use { client in
                    _ = try await inspectDirectory(client: client, siteRoot: site.root, path: destination)
                    _ = try await inspectEntry(
                        client: client,
                        siteRoot: site.root,
                        path: oldPath,
                        expected: item,
                        canonicalRoot: canonicalRoot
                    )
                    if try await client.exists(newPath) {
                        throw SftpFileError(issue: .conflict, path: newPath)
                    }
                    try Task.checkCancellation()
                    try await client.rename(from: oldPath, to: newPath, posix: false)
                }
                moved += 1
            }
        } catch {
            if isTrash && moved == 0 && site.isConnected {
                await removeEmptyBatch(site: site, path: destination)
            }
            throw error
        }

        if isRestore {
            await removeEmptyBatch(site: site, path: source)
        }
    }

    // MARK: - Permanent Delete (Preflight Walk + Bottom-Up Delete)

    static func deletePermanently(site: SftpSite, directory: String, entries: [SftpEntry]) async throws {
        try Task.checkCancellation()
        let inVault = SftpPath.leaf(directory) == trashName
        try validateDirectory(inVault ? SftpPath.parent(directory) : directory)

        let canonicalRoot: String = try await site.use { client in
            _ = try await inspectDirectory(client: client, siteRoot: site.root, path: directory)
            let live = try await listingMap(client: client, directory: directory)
            try validateSelection(directory: directory, entries: entries, live: live, siteRoot: site.root)
            if inVault && entries.contains(where: { !$0.isDirectory || !SftpPath.isValidTrashBatch($0.name) }) {
                throw SftpFileError(issue: .unsafe, path: directory)
            }
            return try await canonicalSiteRoot(client: client, site: site)
        }

        // Preflight entire tree before unlinking anything.
        var plan: [DeleteNode] = []
        var visited = Set<String>()

        func planWalk(parent: String, item: SftpEntry, depth: Int) async throws {
            try Task.checkCancellation()
            let path = try SftpPath.join(parent, item.name)
            if depth >= maxDeleteDepth || plan.count >= maxDeleteEntries {
                throw SftpFileError(issue: .tooLarge, path: path)
            }
            plan.append(DeleteNode(path: path, entry: item))
            guard item.isDirectory else { return }

            let remainingBudget = maxDeleteEntries - plan.count
            let children: [String: SftpEntry] = try await site.use { client in
                let meta = try await inspectEntry(
                    client: client,
                    siteRoot: site.root,
                    path: path,
                    expected: item,
                    canonicalRoot: canonicalRoot
                )
                guard visited.insert(meta.canonicalPath).inserted else {
                    throw SftpFileError(issue: .unsafe, path: path)
                }
                return try await listingMap(client: client, directory: path, strict: true, limit: remainingBudget)
            }
            for child in children.values {
                try await planWalk(parent: path, item: child, depth: depth + 1)
            }
        }

        for item in entries {
            try await planWalk(parent: directory, item: item, depth: 0)
        }

        // Bottom-up deletion, re-inspecting each node right before unlink.
        for node in plan.reversed() {
            try await site.use { client in
                _ = try await inspectEntry(
                    client: client,
                    siteRoot: site.root,
                    path: node.path,
                    expected: node.entry,
                    canonicalRoot: canonicalRoot
                )
                try Task.checkCancellation()
                if node.entry.isDirectory {
                    try await client.rmdir(node.path)
                } else {
                    try await client.remove(node.path)
                }
            }
        }
    }

    // MARK: - Internal Validation & Helpers

    private static func validateDirectory(_ path: String) throws {
        guard path.hasPrefix("/"),
              !path.contains("\\"),
              !path.unicodeScalars.contains(where: SftpPath.isControlScalar),
              (try? SftpPath.normalize(path)) == path,
              !SftpPath.inTrash(path) else {
            throw SftpFileError(issue: .unsafe, path: path)
        }
    }

    private static func validateName(_ name: String) throws {
        guard SftpPath.isValidName(name), !name.contains("\\"), name != trashName else {
            throw SftpFileError(issue: .invalidName, path: name)
        }
    }

    private static func validateSelection(
        directory: String,
        entries: [SftpEntry],
        live: [String: SftpEntry],
        siteRoot: String
    ) throws {
        guard !entries.isEmpty else {
            throw SftpFileError(issue: .changed, path: directory)
        }
        var seen = Set<String>()
        for entry in entries {
            try validateName(entry.name)
            let path = try SftpPath.join(directory, entry.name)
            if entry.isLink || !seen.insert(entry.name).inserted || SftpPath.isSameOrDescendant(path, siteRoot) {
                throw SftpFileError(issue: .unsafe, path: path)
            }
            guard let current = live[entry.name],
                  current.isDirectory == entry.isDirectory,
                  sameSecond(current.modifiedUTC, entry.modifiedUTC),
                  (entry.isDirectory || current.size == entry.size) else {
                throw SftpFileError(issue: .changed, path: path)
            }
            if current.isLink {
                throw SftpFileError(issue: .unsafe, path: path)
            }
        }
    }

    private static func listingMap(
        client: SftpClient,
        directory: String,
        strict: Bool = false,
        limit: Int = Int.max
    ) async throws -> [String: SftpEntry] {
        let raw = try await client.listDirectory(directory)
        var items: [String: SftpEntry] = [:]
        items.reserveCapacity(raw.count)
        for child in raw {
            try Task.checkCancellation()
            if child.filename == "." || child.filename == ".." { continue }
            if items.count >= limit {
                throw SftpFileError(issue: .tooLarge, path: directory)
            }
            let isUnsafe = child.attrs.isSymbolicLink || (!child.attrs.isDirectory && !child.attrs.isRegularFile)
            if strict && (isUnsafe || !SftpPath.isValidName(child.filename) || child.filename.contains("\\")) {
                throw SftpFileError(issue: .unsafe, path: directory)
            }
            guard items[child.filename] == nil else {
                throw SftpFileError(issue: .unsafe, path: directory)
            }
            items[child.filename] = SftpEntry(
                name: child.filename,
                isDirectory: child.attrs.isDirectory,
                size: child.attrs.signedSize,
                modifiedUTC: child.attrs.modifiedUTC,
                isLink: isUnsafe,
                permissions: child.attrs.permissionBits
            )
        }
        return items
    }

    private static func ensureAbsent(client: SftpClient, parent: String, name: String) async throws {
        let raw = try await client.listDirectory(parent)
        for child in raw {
            try Task.checkCancellation()
            if child.filename == name {
                throw SftpFileError(issue: .conflict, path: try SftpPath.join(parent, name))
            }
        }
    }

    private static func canonicalSiteRoot(client: SftpClient, site: SftpSite) async throws -> String {
        if site.root == "/" { return "/" }
        return try await client.realpath(site.root)
    }

    private static func inspectPath(client: SftpClient, siteRoot: String, path: String) async throws -> SftpRemoteMeta {
        do {
            return try await inspectRemotePathCore(client: client, siteRoot: siteRoot, path: path)
        } catch let error as SftpProtocolError where error.isNotFound {
            throw SftpFileError(issue: .changed, path: path)
        }
    }

    private static func inspectDirectory(client: SftpClient, siteRoot: String, path: String) async throws -> SftpRemoteMeta {
        let meta = try await inspectPath(client: client, siteRoot: siteRoot, path: path)
        guard meta.isDirectory else {
            throw SftpFileError(issue: .changed, path: path)
        }
        return meta
    }

    private static func inspectEntry(
        client: SftpClient,
        siteRoot: String,
        path: String,
        expected: SftpEntry,
        canonicalRoot: String
    ) async throws -> SftpRemoteMeta {
        let meta = try await inspectPath(client: client, siteRoot: siteRoot, path: path)
        if SftpPath.isSameOrDescendant(meta.canonicalPath, canonicalRoot) {
            throw SftpFileError(issue: .unsafe, path: path)
        }
        guard meta.isDirectory == expected.isDirectory else {
            throw SftpFileError(issue: .changed, path: path)
        }
        if !expected.isDirectory && (meta.size != expected.size || !sameSecond(meta.modifiedUTC, expected.modifiedUTC)) {
            throw SftpFileError(issue: .changed, path: path)
        }
        return meta
    }

    private static func createPrivateDirectory(client: SftpClient, siteRoot: String, path: String) async throws {
        try await client.mkdir(path)
        _ = try await inspectDirectory(client: client, siteRoot: siteRoot, path: path)
        // Request owner-only 0700 access before moving any file into this directory.
        try await client.setstat(path, attrs: SftpAttributes(permissions: 0o700))
    }

    private static func removeEmptyBatch(site: SftpSite, path: String) async {
        let root = site.root
        await site.useUninterruptible(timeoutSeconds: 5) { client in
            _ = try await inspectDirectory(client: client, siteRoot: root, path: path)
            try await client.rmdir(path)
        }
    }

    private static func sameSecond(_ a: Date, _ b: Date) -> Bool {
        Int64(a.timeIntervalSince1970.rounded(.towardZero)) == Int64(b.timeIntervalSince1970.rounded(.towardZero))
    }
}
