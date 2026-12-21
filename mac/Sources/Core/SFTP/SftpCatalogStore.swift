import Foundation
import Darwin
import CryptoKit

// Exact 1:1 port of Windows `SftpCatalogIndex.cs` + `SftpCatalogChanges.cs` + `SftpCatalogStore`.
// Packed directory index, incremental copy-on-write page updates, POSIX name/path search with
// ranking, and SHA-256-verified binary disk cache (`.sftp-catalog/<aliasKey>-<endpointKey>.v2.catalog`).

struct SftpCatalogGaps: Equatable, Hashable, Sendable {
    let skipped: Int
    let limited: Bool

    static func create(skipped: Int, limited: Bool) -> SftpCatalogGaps? {
        (skipped == 0 && !limited) ? nil : SftpCatalogGaps(skipped: skipped, limited: limited)
    }
}

struct SftpCatalogDirectory: Equatable, Sendable {
    static let folderMark: Character = "d"
    static let fileMark: Character = "f"
    static let separator: Character = "\0"
    static let folderByte: UInt8 = 100 // 'd'
    static let fileByte: UInt8 = 102   // 'f'

    let path: String
    /// Packed entries: `('d' | 'f') + name + '\0'`, repeated `count` times.
    let packed: String
    let count: Int

    init(path: String, packed: String, count: Int) {
        self.path = path
        self.packed = packed
        self.count = count
    }

    init(path: String, entries: [(name: String, isDirectory: Bool)]) {
        var str = ""
        str.reserveCapacity(entries.count * 20)
        for entry in entries {
            Self.append(to: &str, name: entry.name, isDirectory: entry.isDirectory)
        }
        self.path = path
        self.packed = str
        self.count = entries.count
    }

    static func append(to buffer: inout String, name: String, isDirectory: Bool) {
        buffer.append(isDirectory ? folderMark : fileMark)
        buffer.append(name)
        buffer.append(separator)
    }

    var byteSize: Int {
        path.utf8.count + packed.utf8.count
    }
}

struct SftpCatalogIdentity: Equatable, Hashable, Sendable {
    let sessionKey: String
    let alias: String
    let host: String
    let port: Int
    let user: String
    let fingerprint: String
    let scope: String
    let aliasKey: String
    let cacheURL: URL

    static func sidecarDirectory(for sessionURL: URL) -> URL {
        let full = sessionURL.standardizedFileURL
        let dir = full.deletingLastPathComponent()
        var stem = full.deletingPathExtension().lastPathComponent
        if stem.isEmpty { stem = "session" }
        return dir.appendingPathComponent(stem + ".sftp-catalog", isDirectory: true)
    }

    static func computeAliasKey(_ alias: String) -> String {
        let data = Data(("alias\0" + alias.uppercased()).utf8)
        let hex = SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
        return String(hex.prefix(16))
    }

    static func create(sessionURL: URL, site: SftpSite) -> SftpCatalogIdentity {
        let sessionKey = sessionURL.standardizedFileURL.path.uppercased()
        let profile = site.profile
        let alias = profile.alias
        let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let port = profile.port
        let user = profile.user
        let fingerprint = profile.fingerprint
        let scope = site.searchRoots.joined(separator: "\n")
        let aliasKey = computeAliasKey(alias)

        var hashInput = Data()
        func writeField(_ text: String) {
            let utf8 = Data(text.utf8)
            var len = UInt32(utf8.count).littleEndian
            withUnsafeBytes(of: &len) { hashInput.append(contentsOf: $0) }
            hashInput.append(utf8)
        }
        writeField(sessionKey)
        writeField(alias)
        writeField(host)
        var pLE = Int32(port).littleEndian
        withUnsafeBytes(of: &pLE) { hashInput.append(contentsOf: $0) }
        writeField(user)
        writeField(fingerprint)
        writeField(scope)

        let endpointHex = SHA256.hash(data: hashInput).map { String(format: "%02X", $0) }.joined()
        let endpointKey = String(endpointHex.prefix(32))
        let cacheURL = sidecarDirectory(for: sessionURL)
            .appendingPathComponent("\(aliasKey)-\(endpointKey).v2.catalog", isDirectory: false)

        return SftpCatalogIdentity(
            sessionKey: sessionKey,
            alias: alias,
            host: host,
            port: port,
            user: user,
            fingerprint: fingerprint,
            scope: scope,
            aliasKey: aliasKey,
            cacheURL: cacheURL
        )
    }

    var fields: [String] {
        [sessionKey, alias, host, String(port), user, fingerprint, scope]
    }
}

// MARK: - POSIX Query & Top Matches Ranking

struct SftpPosixPathTerm: Equatable, Sendable {
    let term: String
    let parentPart: String
    let leafPart: String
}

struct SftpPosixQuery: Sendable {
    let nameTerms: [String]
    let pathTerms: [SftpPosixPathTerm]
    let requiredNameSubstring: String?

    var isEmpty: Bool { nameTerms.isEmpty && pathTerms.isEmpty }

    static func parse(_ input: String) -> SftpPosixQuery {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SftpPosixQuery(nameTerms: [], pathTerms: [], requiredNameSubstring: nil)
        }

        var nameList: [String] = []
        var pathList: [SftpPosixPathTerm] = []
        var token = ""
        var quoted = false

        func flushToken() {
            guard !token.isEmpty else { return }
            let t = token
            token = ""
            if t.contains("/") {
                if let split = t.lastIndex(of: "/") {
                    let parentPart = String(t[..<split])
                    let leafPart = String(t[t.index(after: split)...])
                    pathList.append(SftpPosixPathTerm(term: t, parentPart: parentPart, leafPart: leafPart))
                }
            } else {
                nameList.append(t)
            }
        }

        for ch in trimmed {
            if ch == "\"" {
                quoted.toggle()
                continue
            }
            if ch.isWhitespace && !quoted {
                flushToken()
                continue
            }
            if ch != "/" || !token.hasSuffix("/") {
                token.append(ch)
            }
        }
        flushToken()

        let required: String?
        if let longest = nameList.max(by: { $0.count < $1.count }) {
            required = longest
        } else if pathList.count == 1 && !pathList[0].leafPart.isEmpty {
            required = pathList[0].leafPart
        } else {
            required = nil
        }
        return SftpPosixQuery(nameTerms: nameList, pathTerms: pathList, requiredNameSubstring: required)
    }

    func matchesAllNameTerms(_ name: Substring) -> Bool {
        for term in nameTerms {
            if name.range(of: term, options: [.caseInsensitive]) == nil {
                return false
            }
        }
        return true
    }

    func computeNameTier(_ name: Substring) -> Int {
        if nameTerms.count == 1 && name.compare(nameTerms[0], options: .caseInsensitive) == .orderedSame {
            return 0
        }
        if !nameTerms.isEmpty && startsWithCaseInsensitive(name, prefix: nameTerms[0]) {
            return 1
        }
        for i in 1..<nameTerms.count {
            if startsWithCaseInsensitive(name, prefix: nameTerms[i]) {
                return 2
            }
        }
        return 3
    }
}

private func startsWithCaseInsensitive(_ haystack: Substring, prefix: String) -> Bool {
    guard let range = haystack.range(of: prefix, options: [.caseInsensitive, .anchored]) else { return false }
    return range.lowerBound == haystack.startIndex
}

private func endsWithCaseInsensitive(_ haystack: String, suffix: String) -> Bool {
    guard !suffix.isEmpty else { return true }
    guard let range = haystack.range(of: suffix, options: [.caseInsensitive, .backwards, .anchored]) else { return false }
    return range.upperBound == haystack.endIndex
}

final class SftpTopMatches {
    struct RankedHit: Sendable {
        let hit: SftpSearchHit
        let fullDisplayPath: String
        let ancestorPenalty: Int
        let nameTier: Int
        let nameLength: Int

        /// True if `self` ranks strictly better than `other`.
        func precedes(_ other: RankedHit) -> Bool {
            if ancestorPenalty != other.ancestorPenalty { return ancestorPenalty < other.ancestorPenalty }
            if nameTier != other.nameTier { return nameTier < other.nameTier }
            if hit.isDirectory != other.hit.isDirectory { return hit.isDirectory }
            if nameLength != other.nameLength { return nameLength < other.nameLength }
            let ci = fullDisplayPath.compare(other.fullDisplayPath, options: .caseInsensitive)
            if ci != .orderedSame { return ci == .orderedAscending }
            return fullDisplayPath < other.fullDisplayPath
        }
    }

    let limit: Int
    private var heap: [RankedHit] = [] // max-heap where index 0 is the WORST kept hit

    init(limit: Int) {
        self.limit = max(0, limit)
        heap.reserveCapacity(min(self.limit, 512))
    }

    func consider(
        alias: String,
        dirTrim: String,
        name: Substring,
        isDirectory: Bool,
        ancestorPenalty: Int,
        nameTier: Int
    ) {
        guard limit > 0 else { return }
        let nameLen = name.count
        if heap.count == limit {
            let worst = heap[0]
            if ancestorPenalty > worst.ancestorPenalty { return }
            if ancestorPenalty == worst.ancestorPenalty {
                if nameTier > worst.nameTier { return }
                if nameTier == worst.nameTier {
                    if !isDirectory && worst.hit.isDirectory { return }
                    if isDirectory == worst.hit.isDirectory && nameLen > worst.nameLength { return }
                }
            }
        }

        let absolutePath = dirTrim + "/" + name
        let display = "sftp://\(alias)\(absolutePath)"
        let ranked = RankedHit(
            hit: SftpSearchHit(alias: alias, path: absolutePath, isDirectory: isDirectory),
            fullDisplayPath: display,
            ancestorPenalty: ancestorPenalty,
            nameTier: nameTier,
            nameLength: nameLen
        )
        insert(ranked)
    }

    private func insert(_ ranked: RankedHit) {
        guard limit > 0 else { return }
        if heap.count < limit {
            heap.append(ranked)
            siftUp(heap.count - 1)
        } else if ranked.precedes(heap[0]) {
            heap[0] = ranked
            siftDown(0)
        }
    }

    func merge(_ other: SftpTopMatches) {
        for item in other.heap {
            insert(item)
        }
    }

    func results() -> [SftpSearchHit] {
        heap.sorted { $0.precedes($1) }.map(\.hit)
    }

    private func siftUp(_ startIndex: Int) {
        var child = startIndex
        while child > 0 {
            let parent = (child - 1) / 2
            // Parent should be WORSE than child (i.e. child precedes parent -> parent stays on top).
            if heap[parent].precedes(heap[child]) {
                heap.swapAt(parent, child)
                child = parent
            } else {
                break
            }
        }
    }

    private func siftDown(_ startIndex: Int) {
        var parent = startIndex
        while true {
            let left = parent * 2 + 1
            guard left < heap.count else { break }
            let right = left + 1
            var worstChild = left
            if right < heap.count && heap[left].precedes(heap[right]) {
                worstChild = right
            }
            if heap[parent].precedes(heap[worstChild]) {
                heap.swapAt(parent, worstChild)
                parent = worstChild
            } else {
                break
            }
        }
    }
}

// MARK: - Immutable Paged Snapshot & Incremental Changes

final class SftpCatalogSnapshot: Sendable {
    static let empty = SftpCatalogSnapshot(directories: [], count: 0, gaps: nil, builtUTC: .distantPast)

    let pages: [[SftpCatalogDirectory]]
    let directoryCount: Int
    let count: Int
    let metadataBytes: Int64
    let gaps: SftpCatalogGaps?
    let builtUTC: Date

    var allDirectories: [SftpCatalogDirectory] {
        if pages.count == 1 { return pages[0] }
        return pages.flatMap { $0 }
    }

    init(directories: [SftpCatalogDirectory], count: Int, gaps: SftpCatalogGaps?, builtUTC: Date) {
        self.pages = [directories]
        self.directoryCount = directories.count
        self.count = count
        self.metadataBytes = directories.reduce(Int64(0)) { $0 + Int64($1.byteSize) }
        self.gaps = gaps
        self.builtUTC = builtUTC
    }

    private init(pages: [[SftpCatalogDirectory]], directoryCount: Int, count: Int, metadataBytes: Int64, gaps: SftpCatalogGaps?) {
        self.pages = pages
        self.directoryCount = directoryCount
        self.count = count
        self.metadataBytes = metadataBytes
        self.gaps = gaps
        self.builtUTC = Date()
    }

    func hasSameContents(as other: SftpCatalogSnapshot) -> Bool {
        guard count == other.count, gaps == other.gaps,
              directoryCount == other.directoryCount,
              pages.count == 1, other.pages.count == 1 else {
            return false
        }
        return pages[0] == other.pages[0]
    }

    /// Partitions directories into power-of-2 buckets so incremental updates copy only touched buckets.
    func forChanges(locations: inout [String: Int]) throws -> SftpCatalogSnapshot {
        var size = 16
        while size < 8192 && size * 128 < directoryCount { size *= 2 }
        var groups: [[SftpCatalogDirectory]] = Array(repeating: [], count: size)
        var bytes: Int64 = 0
        var index = 0
        for page in pages {
            for dir in page {
                try Task.checkCancellation()
                let bucket: Int
                if let existing = locations[dir.path] {
                    bucket = existing
                } else {
                    let computed = directoryCount > 0 ? Int((Int64(index) * Int64(size)) / Int64(directoryCount)) : 0
                    bucket = min(max(computed, 0), size - 1)
                    locations[dir.path] = bucket
                }
                index += 1
                groups[bucket].append(dir)
                bytes += Int64(dir.byteSize)
            }
        }
        return SftpCatalogSnapshot(
            pages: groups,
            directoryCount: directoryCount,
            count: count,
            metadataBytes: bytes,
            gaps: gaps
        )
    }

    /// Applies directory additions, replacements, and removals (nil) incrementally.
    func apply(
        locations: inout [String: Int],
        changes inputChanges: [String: [SftpCatalogDirectory]?],
        roots: [String],
        gaps newGaps: SftpCatalogGaps?
    ) throws -> SftpCatalogSnapshot {
        if inputChanges.isEmpty {
            if gaps == newGaps { return self }
            return SftpCatalogSnapshot(
                pages: pages,
                directoryCount: directoryCount,
                count: count,
                metadataBytes: metadataBytes,
                gaps: newGaps
            )
        }

        var changes = inputChanges

        func blocks(for path: String) -> [SftpCatalogDirectory] {
            guard let pageIdx = locations[path], pageIdx < pages.count else { return [] }
            return pages[pageIdx].filter { $0.path == path }
        }

        // Propagate removals down directory edges present in the old snapshot.
        var removedQueue: [String] = changes.compactMap { $0.value == nil ? $0.key : nil }
        var head = 0
        let rootSet = Set(roots)
        while head < removedQueue.count {
            try Task.checkCancellation()
            let parent = removedQueue[head]
            head += 1
            for block in blocks(for: parent) {
                let packed = block.packed
                var pos = packed.startIndex
                while pos < packed.endIndex {
                    let mark = packed[pos]
                    let nameStart = packed.index(after: pos)
                    guard let sep = packed[nameStart...].firstIndex(of: SftpCatalogDirectory.separator) else { break }
                    if mark == SftpCatalogDirectory.folderMark {
                        let name = packed[nameStart..<sep]
                        let child = (parent == "/" ? "" : parent) + "/" + name
                        if !rootSet.contains(child) {
                            if case .some(nil) = changes[child] {
                                // already removed
                            } else {
                                changes[child] = .some(nil)
                                removedQueue.append(child)
                            }
                        }
                    }
                    pos = packed.index(after: sep)
                }
            }
        }

        // Rebuild synthetic parent rows for top-level non-`/` search roots when touched.
        let topRoots = roots.filter { root in
            root != "/" && !roots.contains { other in other != root && SftpPath.isSameOrDescendant(other, root) }
        }
        let groupedByParent = Dictionary(grouping: topRoots) { SftpPath.parent($0) }
        for (parentDir, childRoots) in groupedByParent {
            guard childRoots.contains(where: { changes.keys.contains($0) }) else { continue }
            let alive = childRoots.filter { root in
                if let entry = changes[root] {
                    return entry != nil
                }
                return !blocks(for: root).isEmpty
            }
            changes[parentDir] = alive.map { root in
                SftpCatalogDirectory(path: parentDir, entries: [(SftpPath.leaf(root), true)])
            }
        }

        var nextPages = pages
        var records = directoryCount
        var items = count
        var bytes = metadataBytes
        let mask = max(1, pages.count) - 1

        func pageIndex(for path: String) -> Int {
            if let existing = locations[path] { return existing }
            var hash: UInt64 = 14695981039346656037
            for b in path.utf8 {
                hash ^= UInt64(b)
                hash = hash &* 1099511628211
            }
            return Int(hash & UInt64(mask))
        }

        let byPage = Dictionary(grouping: changes.keys) { pageIndex(for: $0) }
        for (pageIdx, pathsInPage) in byPage {
            try Task.checkCancellation()
            let touchedSet = Set(pathsInPage)
            var updated: [SftpCatalogDirectory] = []
            updated.reserveCapacity(pages[pageIdx].count)
            for dir in pages[pageIdx] {
                if touchedSet.contains(dir.path) {
                    records -= 1
                    items -= dir.count
                    bytes -= Int64(dir.byteSize)
                } else {
                    updated.append(dir)
                }
            }
            for path in pathsInPage {
                guard let replacement = changes[path], let newBlocks = replacement, !newBlocks.isEmpty else {
                    locations.removeValue(forKey: path)
                    continue
                }
                locations[path] = pageIdx
                for dir in newBlocks {
                    updated.append(dir)
                    records += 1
                    items += dir.count
                    bytes += Int64(dir.byteSize)
                }
            }
            nextPages[pageIdx] = updated
        }

        if items > SftpCatalogScan.maxEntries || records > SftpCatalogScan.maxDirectories || bytes > SftpCatalogScan.maxBytes {
            throw SftpTransferError.io("Server search index capacity reached.")
        }
        return SftpCatalogSnapshot(
            pages: nextPages,
            directoryCount: records,
            count: items,
            metadataBytes: bytes,
            gaps: newGaps
        )
    }

    // MARK: - Search

    func searchInto(
        alias: String,
        query: SftpPosixQuery,
        top: SftpTopMatches,
        showDotfiles: Bool
    ) {
        guard count > 0, directoryCount > 0, !query.isEmpty else { return }
        let units = pages.count == 1 ? directoryCount : pages.count
        let workers = min(4, ProcessInfo.processInfo.activeProcessorCount)
        if count < 250_000 || units < workers || workers <= 1 {
            searchRange(alias: alias, query: query, top: top, showDotfiles: showDotfiles, start: 0, end: units)
            return
        }

        let lock = NSLock()
        var partitions: [SftpTopMatches] = []
        DispatchQueue.concurrentPerform(iterations: workers) { i in
            let local = SftpTopMatches(limit: top.limit)
            self.searchRange(
                alias: alias,
                query: query,
                top: local,
                showDotfiles: showDotfiles,
                start: i * units / workers,
                end: (i + 1) * units / workers
            )
            lock.withLock { partitions.append(local) }
        }
        for part in partitions {
            top.merge(part)
        }
    }

    private func searchRange(
        alias: String,
        query: SftpPosixQuery,
        top: SftpTopMatches,
        showDotfiles: Bool,
        start: Int,
        end: Int
    ) {
        let required = query.requiredNameSubstring
        let uncasedRequired = required.map { $0.unicodeScalars.allSatisfy(Self.isUncasedScalar) } ?? false
        let requiredOptions: String.CompareOptions = uncasedRequired ? [] : [.caseInsensitive]

        let pathTermCount = query.pathTerms.count
        var pathFlags = [UInt8](repeating: 0, count: pathTermCount)
        let flagInDir: UInt8 = 1
        let flagInDirExact: UInt8 = 2
        let flagCanStraddle: UInt8 = 4
        let flagStraddleExact: UInt8 = 8

        let flat = pages.count == 1
        let pageStart = flat ? 0 : start
        let pageEnd = flat ? 1 : end

        for pIdx in pageStart..<pageEnd {
            let slice: ArraySlice<SftpCatalogDirectory> = flat ? pages[0][start..<end] : pages[pIdx][...]
            for directory in slice {
                if Task.isCancelled { return }
                if directory.count == 0 { continue }
                if !showDotfiles && directory.path.contains("/.") { continue }
                if let required, directory.packed.range(of: required, options: requiredOptions) == nil { continue }

                let dirTrim = directory.path == "/" ? "" : directory.path

                if pathTermCount > 0 {
                    var directoryPossible = true
                    var anyCanStraddle = false
                    for p in 0..<pathTermCount {
                        let pt = query.pathTerms[p]
                        var flags: UInt8 = 0
                        if pt.term == "/" {
                            if !query.nameTerms.isEmpty { flags |= flagInDir | flagInDirExact }
                            if dirTrim.isEmpty { flags |= flagCanStraddle | flagStraddleExact }
                        } else {
                            if let exact = containsPathTerm(dirTrim: dirTrim, term: pt.term) {
                                flags |= flagInDir
                                if exact { flags |= flagInDirExact }
                            }
                            if endsWithCaseInsensitive(dirTrim, suffix: pt.parentPart) {
                                flags |= flagCanStraddle
                                let prefixLen = dirTrim.count - pt.parentPart.count
                                if pt.term.hasPrefix("/") || prefixLen == 0 {
                                    flags |= flagStraddleExact
                                } else {
                                    let idx = dirTrim.index(dirTrim.startIndex, offsetBy: prefixLen - 1)
                                    if dirTrim[idx] == "/" { flags |= flagStraddleExact }
                                }
                            }
                        }
                        if (flags & (flagInDir | flagCanStraddle)) == 0 {
                            directoryPossible = false
                            break
                        }
                        if (flags & flagCanStraddle) != 0 { anyCanStraddle = true }
                        pathFlags[p] = flags
                    }
                    if !directoryPossible || (query.nameTerms.isEmpty && !anyCanStraddle) { continue }
                }

                let packed = directory.packed
                var pos = packed.startIndex
                var checked = 0
                while pos < packed.endIndex {
                    if (checked & 255) == 0 && Task.isCancelled { return }
                    checked += 1
                    let isDir = packed[pos] == SftpCatalogDirectory.folderMark
                    let nameStart = packed.index(after: pos)
                    guard let sep = packed[nameStart...].firstIndex(of: SftpCatalogDirectory.separator) else { break }
                    let name = packed[nameStart..<sep]
                    pos = packed.index(after: sep)

                    if (!showDotfiles && name.hasPrefix(".")) || !query.matchesAllNameTerms(name) {
                        continue
                    }

                    var ancestorPenalty = 0
                    var anchoredLeafTier = 2
                    if pathTermCount > 0 {
                        var matchedAll = true
                        var anyAnchored = false
                        for p in 0..<pathTermCount {
                            let pt = query.pathTerms[p]
                            let flags = pathFlags[p]
                            let inDir = (flags & flagInDir) != 0
                            let straddles = (flags & flagCanStraddle) != 0
                                && (pt.leafPart.isEmpty || startsWithCaseInsensitive(name, prefix: pt.leafPart))
                            if !inDir && !straddles {
                                matchedAll = false
                                break
                            }
                            if straddles {
                                anyAnchored = true
                                if !pt.leafPart.isEmpty {
                                    let tier = name.count == pt.leafPart.count ? 0 : 1
                                    if tier < anchoredLeafTier { anchoredLeafTier = tier }
                                }
                            }
                            let exact = (flags & flagInDirExact) != 0
                                || (straddles && (flags & flagStraddleExact) != 0)
                            if !exact { ancestorPenalty += 1 }
                        }
                        if !matchedAll || (query.nameTerms.isEmpty && !anyAnchored) { continue }
                    }

                    let nameTier = !query.nameTerms.isEmpty
                        ? query.computeNameTier(name)
                        : anchoredLeafTier
                    top.consider(
                        alias: alias,
                        dirTrim: dirTrim,
                        name: name,
                        isDirectory: isDir,
                        ancestorPenalty: ancestorPenalty,
                        nameTier: nameTier
                    )
                }
            }
        }
    }

    private func containsPathTerm(dirTrim: String, term: String) -> Bool? {
        guard let first = dirTrim.range(of: term, options: .caseInsensitive) else { return nil }
        if term.hasPrefix("/") { return true }
        var searchStart = first.lowerBound
        while true {
            if searchStart == dirTrim.startIndex || dirTrim[dirTrim.index(before: searchStart)] == "/" {
                return true
            }
            let nextStart = dirTrim.index(after: searchStart)
            if nextStart >= dirTrim.endIndex { return false }
            guard let nextRange = dirTrim.range(of: term, options: .caseInsensitive, range: nextStart..<dirTrim.endIndex) else {
                return false
            }
            searchStart = nextRange.lowerBound
        }
    }

    private static func isUncasedScalar(_ s: UnicodeScalar) -> Bool {
        let v = s.value
        return (v >= 0x30 && v <= 0x39)
            || (v >= 0xAC00 && v <= 0xD7A3)
            || (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3040 && v <= 0x30FF)
    }
}

// MARK: - SHA-256 Verified Binary Disk Cache (`FQCS` v2)

enum SftpCatalogStore {
    static let magic: Int32 = 0x53435146 // "FQCS"
    static let version: Int32 = 2
    static let digestLength = 32
    static let maxFileBytes: Int64 = Int64(SftpCatalogScan.maxBytes) + 16 * Int64(SftpCatalogScan.maxDirectories) + 1024 * 1024

    static func load(
        identity: SftpCatalogIdentity,
        maxDirectories: Int = SftpCatalogScan.maxDirectories,
        maxEntries: Int = SftpCatalogScan.maxEntries
    ) -> SftpCatalogSnapshot? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: identity.cacheURL.path),
              let attrs = try? fm.attributesOfItem(atPath: identity.cacheURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              fileSize >= Int64(20 + digestLength),
              fileSize <= maxFileBytes,
              let data = try? Data(contentsOf: identity.cacheURL, options: .mappedIfSafe),
              data.count >= 20 + digestLength else {
            return nil
        }

        let payloadLength = data.count - digestLength
        let payload = data[0..<payloadLength]
        let expectedDigest = Data(data[payloadLength..<data.count])
        let actualDigest = Data(SHA256.hash(data: payload))
        guard SftpSocketDirectory.fixedTimeEquals(actualDigest, expectedDigest) else {
            return nil
        }

        var reader = BinaryReader(payload)
        guard let fileMagic = reader.readInt32(), fileMagic == magic,
              let fileVersion = reader.readInt32(), fileVersion == version,
              let builtUnixMicros = reader.readInt64() else {
            return nil
        }
        let builtUTC = Date(timeIntervalSince1970: TimeInterval(builtUnixMicros) / 1_000_000.0)

        let expectedFields = identity.fields
        guard let fieldCount = reader.readInt32(), Int(fieldCount) == expectedFields.count else {
            return nil
        }
        for expected in expectedFields {
            guard let actual = reader.readLengthPrefixedUTF8(), actual == expected else { return nil }
        }

        guard let skipped = reader.readInt32(), skipped >= 0,
              let limitedByte = reader.readByte() else {
            return nil
        }
        let gaps = SftpCatalogGaps.create(skipped: Int(skipped), limited: limitedByte != 0)

        guard let dirCount = reader.readInt32(),
              dirCount >= 0,
              Int(dirCount) <= maxDirectories + 1 else {
            return nil
        }

        var directories: [SftpCatalogDirectory] = []
        directories.reserveCapacity(min(Int(dirCount), 4096))
        var totalEntries = 0
        for _ in 0..<Int(dirCount) {
            if Task.isCancelled { return nil }
            guard let dirPath = reader.readLengthPrefixedUTF8(),
                  dirPath.hasPrefix("/"),
                  !(dirPath.count > 1 && dirPath.hasSuffix("/")),
                  !dirPath.unicodeScalars.contains(where: SftpPath.isControlScalar),
                  let entryCount = reader.readInt32(),
                  entryCount >= 0,
                  Int(entryCount) <= maxEntries - totalEntries,
                  let packed = reader.readLengthPrefixedUTF8(),
                  isValidPacked(packed, expectedCount: Int(entryCount)) else {
                return nil
            }
            totalEntries += Int(entryCount)
            directories.append(SftpCatalogDirectory(path: dirPath, packed: packed, count: Int(entryCount)))
        }

        guard reader.atEnd else { return nil }
        return SftpCatalogSnapshot(directories: directories, count: totalEntries, gaps: gaps, builtUTC: builtUTC)
    }

    @discardableResult
    static func save(
        identity: SftpCatalogIdentity,
        snapshot: SftpCatalogSnapshot,
        storeLock: NSLock,
        canCommit: () -> Bool
    ) -> Bool {
        let dirURL = identity.cacheURL.deletingLastPathComponent()
        let tmpName = "\(identity.cacheURL.lastPathComponent).\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).tmp"
        let tmpURL = dirURL.appendingPathComponent(tmpName)

        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            var writer = BinaryWriter()
            writer.writeInt32(magic)
            writer.writeInt32(version)
            writer.writeInt64(Int64((snapshot.builtUTC.timeIntervalSince1970 * 1_000_000.0).rounded()))
            let fields = identity.fields
            writer.writeInt32(Int32(fields.count))
            for field in fields { writer.writeLengthPrefixedUTF8(field) }
            writer.writeInt32(Int32(snapshot.gaps?.skipped ?? 0))
            writer.writeByte((snapshot.gaps?.limited ?? false) ? 1 : 0)
            writer.writeInt32(Int32(snapshot.directoryCount))
            for page in snapshot.pages {
                for dir in page {
                    if Task.isCancelled { return false }
                    writer.writeLengthPrefixedUTF8(dir.path)
                    writer.writeInt32(Int32(dir.count))
                    writer.writeLengthPrefixedUTF8(dir.packed)
                }
            }

            let digest = Data(SHA256.hash(data: writer.data))
            writer.data.append(digest)

            let fd = Darwin.open(tmpURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            guard fd >= 0 else { return false }
            var cleanupTmp = true
            defer {
                if cleanupTmp { _ = Darwin.unlink(tmpURL.path) }
            }
            let wrote = SftpAskpassWire.writeAll(fd: fd, data: writer.data)
            let synced = wrote && (Darwin.fsync(fd) == 0)
            let closed = Darwin.close(fd) == 0
            guard wrote && synced && closed else { return false }

            if Task.isCancelled { return false }
            return storeLock.withLock {
                guard canCommit() else { return false }
                guard Darwin.rename(tmpURL.path, identity.cacheURL.path) == 0 else { return false }
                cleanupTmp = false
                deleteOtherAliasCachesLocked(directory: dirURL, aliasKey: identity.aliasKey, keepURL: identity.cacheURL)
                return true
            }
        } catch {
            _ = Darwin.unlink(tmpURL.path)
            return false
        }
    }

    static func deleteForAlias(
        sessionURL: URL,
        alias: String,
        storeLock: NSLock,
        canDelete: () -> Bool
    ) {
        let dirURL = SftpCatalogIdentity.sidecarDirectory(for: sessionURL)
        let aliasKey = SftpCatalogIdentity.computeAliasKey(alias)
        storeLock.withLock {
            guard canDelete(), FileManager.default.fileExists(atPath: dirURL.path) else { return }
            deleteOtherAliasCachesLocked(directory: dirURL, aliasKey: aliasKey, keepURL: nil)
        }
    }

    private static func deleteOtherAliasCachesLocked(directory: URL, aliasKey: String, keepURL: URL?) {
        let prefix = aliasKey + "-"
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items {
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix),
                  name.lowercased().hasSuffix(".v1.catalog") || name.lowercased().hasSuffix(".v2.catalog") else {
                continue
            }
            if let keepURL, url.standardizedFileURL.path.caseInsensitiveCompare(keepURL.standardizedFileURL.path) == .orderedSame {
                continue
            }
            _ = Darwin.unlink(url.path)
        }
    }

    static func isValidPacked(_ packed: String, expectedCount: Int) -> Bool {
        var count = 0
        var pos = packed.startIndex
        while pos < packed.endIndex {
            let mark = packed[pos]
            guard mark == SftpCatalogDirectory.folderMark || mark == SftpCatalogDirectory.fileMark else {
                return false
            }
            let nameStart = packed.index(after: pos)
            guard let sep = packed[nameStart...].firstIndex(of: SftpCatalogDirectory.separator) else {
                return false
            }
            let name = packed[nameStart..<sep]
            guard !name.isEmpty, name != ".", name != ".." else { return false }
            if mark == SftpCatalogDirectory.folderMark && name == SftpFileOps.trashName { return false }
            for scalar in name.unicodeScalars {
                if scalar == "/" || SftpPath.isControlScalar(scalar) { return false }
            }
            pos = packed.index(after: sep)
            count += 1
        }
        return count == expectedCount
    }

    private struct BinaryWriter {
        var data = Data()

        mutating func writeByte(_ b: UInt8) { data.append(b) }

        mutating func writeInt32(_ v: Int32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        mutating func writeInt64(_ v: Int64) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        mutating func writeLengthPrefixedUTF8(_ s: String) {
            let utf8 = Data(s.utf8)
            // 7-bit LEB128 matching .NET BinaryWriter.Write(string)
            var value = UInt32(utf8.count)
            while value >= 0x80 {
                data.append(UInt8((value & 0x7F) | 0x80))
                value >>= 7
            }
            data.append(UInt8(value))
            data.append(utf8)
        }
    }

    private struct BinaryReader {
        private let data: Data
        private var offset: Int

        init(_ slice: Data.SubSequence) {
            self.data = Data(slice)
            self.offset = 0
        }

        var atEnd: Bool { offset == data.count }

        mutating func readByte() -> UInt8? {
            guard offset < data.count else { return nil }
            let b = data[offset]
            offset += 1
            return b
        }

        mutating func readInt32() -> Int32? {
            guard offset + 4 <= data.count else { return nil }
            let v = UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
            offset += 4
            return Int32(bitPattern: v)
        }

        mutating func readInt64() -> Int64? {
            guard let lo = readInt32(), let hi = readInt32() else { return nil }
            let combined = UInt64(UInt32(bitPattern: lo)) | (UInt64(UInt32(bitPattern: hi)) << 32)
            return Int64(bitPattern: combined)
        }

        mutating func readLengthPrefixedUTF8() -> String? {
            var length: UInt32 = 0
            var shift: UInt32 = 0
            while true {
                guard let byte = readByte() else { return nil }
                if shift == 28 && (byte & 0xF0) != 0 { return nil }
                length |= UInt32(byte & 0x7F) << shift
                if (byte & 0x80) == 0 { break }
                shift += 7
                if shift >= 35 { return nil }
            }
            let len = Int(length)
            guard len >= 0, offset + len <= data.count else { return nil }
            let slice = data[offset..<(offset + len)]
            offset += len
            return String(data: slice, encoding: .utf8)
        }
    }
}
