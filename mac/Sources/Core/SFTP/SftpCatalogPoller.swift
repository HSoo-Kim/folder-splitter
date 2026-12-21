import Foundation

// Exact 1:1 port of Windows `SftpCatalogPoller.cs`.
// SFTP-only fallback poller when secondary SSH exec / Python is unavailable:
// probes directory mtimes in 2-second rotation, reserves a small budget for same-mtime
// repairs, responds immediately to urgent folder checks, and yields every 256 entries.

final class SftpCatalogPoller {
    static let maxStatsPerTick = 64
    static let maxListsPerTick = 16
    static let maxRepairListsPerTick = 6
    static let hugeDirThreshold = 10_000
    static let hugeDirRepairIntervalMs: Int64 = 60_000

    private final class DirState: Hashable {
        let path: String
        let depth: Int
        var blocks: [SftpCatalogDirectory]?
        var lastWriteUTC: Date?
        var retryAtMs: Int64 = 0
        var repairAtMs: Int64 = 0

        init(path: String, depth: Int) {
            self.path = path
            self.depth = depth
        }

        static func == (lhs: DirState, rhs: DirState) -> Bool { lhs === rhs }
        func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
    }

    private let site: SftpSite
    private let roots: Set<String>
    private var dirs: [String: DirState] = [:]
    private var rotation: [DirState] = []
    private var repair: [DirState] = []
    private var discovery: [DirState] = []
    private var nextRotationMs: Int64 = 0

    init(site: SftpSite, roots: [String], baseline: SftpCatalogSnapshot) {
        self.site = site
        self.roots = Set(roots.filter { !SftpPath.inTrash($0) })
        let now = Self.nowMs()
        for root in self.roots {
            _ = track(path: root, depth: 0)
        }
        for page in baseline.pages {
            for block in page {
                var depth = Int.max
                for root in self.roots where SftpPath.isSameOrDescendant(root, block.path) {
                    let suffix = root == "/" ? block.path : String(block.path.dropFirst(root.count))
                    let slashes = suffix.filter { $0 == "/" }.count
                    depth = min(depth, slashes)
                }
                if depth > SftpCatalogScan.maxDepth { continue } // synthetic parent row
                let state = track(path: block.path, depth: depth)
                if state.blocks == nil {
                    state.blocks = [block]
                } else {
                    state.blocks!.append(block)
                }
                if block.count >= Self.hugeDirThreshold {
                    state.repairAtMs = now + Self.hugeDirRepairIntervalMs
                }
            }
        }
    }

    private func track(path: String, depth: Int) -> DirState {
        if let known = dirs[path] { return known }
        let state = DirState(path: path, depth: depth)
        dirs[path] = state
        rotation.append(state)
        repair.append(state)
        return state
    }

    func poll(urgent: [String]) async throws -> [String: [SftpCatalogDirectory]?] {
        let now = Self.nowMs()
        var changes: [String: [SftpCatalogDirectory]?] = [:]
        var visited = Set<DirState>()
        var listed = 0
        var receivedBytes: Int64 = 0
        var entriesCount = 0
        var recordsCount = 0

        func removePath(_ path: String) {
            guard let state = dirs[path] else { return }
            if !roots.contains(path) { dirs.removeValue(forKey: path) }
            guard let existingBlocks = state.blocks else { return }
            for child in Self.childPaths(of: existingBlocks) where !roots.contains(child) {
                removePath(child)
            }
            state.blocks = nil
            changes[path] = .some(nil)
        }

        func visit(_ dir: DirState, force: Bool, priority: Bool) async throws {
            guard visited.insert(dir).inserted else { return }
            if !priority && dir.retryAtMs > now { return }
            let path = dir.path
            do {
                let attrs = try await site.use { client in
                    try await client.lstat(path)
                }
                if !attrs.isDirectory || attrs.isSymbolicLink {
                    removePath(path)
                    return
                }
                if !force, dir.blocks != nil, (dir.lastWriteUTC == nil || dir.lastWriteUTC == attrs.modifiedUTC) {
                    dir.lastWriteUTC = attrs.modifiedUTC
                    return
                }

                listed += 1
                var blocks: [SftpCatalogDirectory] = []
                var children = Set<String>()
                var count = 0
                var packed = ""

                func flush() throws {
                    receivedBytes += Int64(packed.utf8.count + path.utf8.count)
                    recordsCount += 1
                    if receivedBytes > SftpCatalogScan.maxBytes || recordsCount > SftpCatalogScan.maxDirectories {
                        throw SftpTransferError.io("Server directory metadata limit reached.")
                    }
                    blocks.append(SftpCatalogDirectory(path: path, packed: packed, count: count))
                    packed.removeAll(keepingCapacity: true)
                    count = 0
                }

                _ = try await site.readNames(path: path) { name, isDir in
                    guard SftpPath.isValidName(name), !(isDir && name == SftpFileOps.trashName) else {
                        return true
                    }
                    entriesCount += 1
                    if entriesCount > SftpCatalogScan.maxEntries {
                        throw SftpTransferError.io("Server entry limit reached.")
                    }
                    if isDir && dir.depth < SftpCatalogScan.maxDepth && !(path == "/" && SftpCatalogScan.isVirtualRoot(name)) {
                        if let child = try? SftpPath.join(path, name) {
                            children.insert(child)
                        }
                    }
                    SftpCatalogDirectory.append(to: &packed, name: name, isDirectory: isDir)
                    count += 1
                    if packed.utf8.count >= SftpCatalogScan.blockSize {
                        try flush()
                    }
                    return true
                }
                try flush()

                dir.lastWriteUTC = attrs.modifiedUTC
                let totalInDir = blocks.reduce(0) { $0 + $1.count }
                dir.repairAtMs = totalInDir >= Self.hugeDirThreshold ? now + Self.hugeDirRepairIntervalMs : 0

                if let oldBlocks = dir.blocks, oldBlocks.map(\.packed) == blocks.map(\.packed) {
                    return
                }
                if let oldBlocks = dir.blocks {
                    for oldChild in Self.childPaths(of: oldBlocks) where !children.contains(oldChild) && !roots.contains(oldChild) {
                        removePath(oldChild)
                    }
                }
                for child in children where dirs[child] == nil && dirs.count < SftpCatalogScan.maxDirectories {
                    discovery.append(track(path: child, depth: dir.depth + 1))
                }
                dir.blocks = blocks
                changes[path] = blocks
            } catch let proto as SftpProtocolError where proto.isNotFound && site.isConnected {
                removePath(path)
            } catch let proto as SftpProtocolError where site.isConnected && !proto.isTransportError {
                dir.retryAtMs = now + 30_000
            }
        }

        func rotate(_ queue: inout [DirState], budget: Int, force: Bool) async throws {
            var remaining = queue.count
            var left = budget
            while remaining > 0 && left > 0 && listed < Self.maxListsPerTick {
                try Task.checkCancellation()
                remaining -= 1
                let current = queue.removeFirst()
                guard dirs[current.path] === current else { continue }
                queue.append(current)
                if (force && current.repairAtMs > now) || visited.contains(current) { continue }
                try await visit(current, force: force, priority: false)
                left -= 1
            }
        }

        for path in urgent {
            var parent = path
            while parent != "/" && dirs[parent] == nil {
                parent = SftpPath.parent(parent)
            }
            if let state = dirs[parent] {
                try await visit(state, force: true, priority: true)
            }
        }

        if now >= nextRotationMs {
            nextRotationMs = now + 2000
            try await rotate(&repair, budget: min(Self.maxRepairListsPerTick, dirs.count), force: true)
            try await rotate(&rotation, budget: min(Self.maxStatsPerTick, dirs.count), force: false)
        }

        while listed < Self.maxListsPerTick && !discovery.isEmpty {
            let state = discovery.removeFirst()
            if dirs[state.path] === state {
                try await visit(state, force: true, priority: false)
            }
        }

        return changes
    }

    private static func childPaths(of blocks: [SftpCatalogDirectory]) -> [String] {
        var result: [String] = []
        for block in blocks {
            let packed = block.packed
            var pos = packed.startIndex
            while pos < packed.endIndex {
                let mark = packed[pos]
                let nameStart = packed.index(after: pos)
                guard let sep = packed[nameStart...].firstIndex(of: SftpCatalogDirectory.separator) else { break }
                if mark == SftpCatalogDirectory.folderMark {
                    let name = String(packed[nameStart..<sep])
                    if let joined = try? SftpPath.join(block.path, name) {
                        result.append(joined)
                    }
                }
                pos = packed.index(after: sep)
            }
        }
        return result
    }

    private static func nowMs() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}
