import Foundation

// Exact 1:1 port of Windows `SftpCatalogScan.cs` + `SftpCatalog.cs` + embedded `catalog.py`.
// Streams live Linux `inotify` + 60s rolling stat deltas via `FSC3` binary framing over the
// secondary SSH exec channel, falling back seamlessly to `SftpCatalogPoller` over SFTP.

final class SftpCatalogScan: @unchecked Sendable {
    static let maxEntries = 25_000_000
    static let maxDirectories = 2_000_000
    static let maxBytes: Int64 = 1024 * 1024 * 1024
    static let blockSize = 1024 * 1024
    static let maxDepth = 128
    static let virtualRoots = ["proc", "sys", "dev", "run"]

    static func isVirtualRoot(_ name: String) -> Bool {
        virtualRoots.contains(name)
    }

    /// Exact embedded `src/FolderSplitter/Remote/catalog.py` script.
    static let pythonScript: String = #"""
"""Folder Splitter metadata stream. Runs under python3 -ISB on the pinned SSH channel."""
import collections
import ctypes
import json
import os
import re
import stat
import struct
import sys
import time

os.nice(10)
out = sys.stdout.buffer
out.write(b"FSC3")
out.flush()
source = sys.stdin.buffer
folders, virtual, trash, depth_limit, dir_limit, entry_limit, byte_limit, block = json.loads(source.readline())
roots = set(folders)
invalid = re.compile(r"[\x00-\x1f\x7f-\x9f\ud800-\udfff]").search
header = struct.Struct("<iii").pack
notification = struct.Struct("iIII")

# Keep most of the user's kernel budget available to editors and other sessions.
fd = -1
try:
    libc = ctypes.CDLL(None)
    with open("/proc/sys/fs/inotify/max_user_watches", "rb") as limits:
        capacity = min(8192, int(limits.read()) // 8)
    if capacity:
        fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
except (OSError, ValueError, AttributeError):
    pass
watched = {}
by_path = {}
recent = collections.OrderedDict()
# CREATE, DELETE, MOVED_FROM/TO, DELETE_SELF, MOVE_SELF, ATTRIB, ONLYDIR, DONT_FOLLOW
mask = 0x00000fc4 | 0x03000000


def unwatch(path):
    wd = by_path.pop(path, None)
    if wd is not None:
        watched.pop(wd, None)
        libc.inotify_rm_watch(fd, wd)
    recent.pop(path, None)


def watch(path, priority):
    if fd < 0 or path in by_path:
        if path in recent:
            recent.move_to_end(path)
        return
    if not priority and len(watched) >= capacity * 3 // 4:
        return
    if len(watched) >= capacity and recent:
        unwatch(next(iter(recent)))
    if len(watched) >= capacity:
        return
    wd = libc.inotify_add_watch(fd, os.fsencode(path), mask)
    if wd >= 0 and wd not in watched:
        watched[wd] = path
        by_path[path] = wd
        if priority and path not in roots:
            recent[path] = None


# A failed directory stays in the rotation so restored permissions and re-created
# roots are discovered. Keep directory metadata only, never every file name.
stamps = collections.OrderedDict()
children = {}
pending = collections.deque()
enqueued = set()
unreadable = set()
limited = 0
bad_names = {}
repair = 0


def queue(path):
    if path not in enqueued:
        enqueued.add(path)
        pending.append(path)


def forget(path):
    for child in children.pop(path, ()):
        forget(child)
    unwatch(path)
    stamps.pop(path, None)
    bad_names.pop(path, None)
    unreadable.discard(path)


def stamp(path):
    try:
        info = os.stat(path, follow_symlinks=False)
        if stat.S_ISDIR(info.st_mode):
            return (info.st_ctime_ns, info.st_mtime_ns, info.st_ino)
    except OSError:
        pass
    return None


def events():
    global repair
    if fd < 0:
        return
    # Bound each drain even under continuous writes. The listing, not the event
    # name, is authoritative for atomic saves and both sides of a rename.
    for _ in range(16):
        try:
            data = os.read(fd, 65536)
        except BlockingIOError:
            return
        pos = 0
        while pos < len(data):
            wd, flags, cookie, length = notification.unpack_from(data, pos)
            pos += notification.size + length
            if flags & 0x4000:  # IN_Q_OVERFLOW
                repair = len(stamps)
            path = watched.get(wd)
            if path is not None:
                if flags & 0x8000:  # IN_IGNORED
                    watched.pop(wd, None)
                    by_path.pop(path, None)
                    recent.pop(path, None)
                queue(path)
                if flags & 0x40000000 and flags & 0x180:  # Replacement at an existing path
                    name = os.fsdecode(data[pos - length:pos].rstrip(b"\0"))
                    child = os.path.join(path, name)
                    if child in stamps:
                        queue(child)


def send(folder, data, count):
    global byte_limit, dir_limit, entry_limit, limited
    byte_limit -= len(folder) + len(data)
    dir_limit -= 1
    entry_limit -= count
    if min(byte_limit, dir_limit, entry_limit) < 0:
        limited = 1
        pending.clear()
        enqueued.clear()
        return False
    out.write(header(len(folder), len(data), count))
    out.write(folder)
    out.write(data)
    return True


def remove(path):
    raw = path.encode()
    out.write(header(len(raw), -1, 0))
    out.write(raw)


def scan(path, initial):
    global limited
    folder = path.encode()
    data = bytearray()
    count = 0
    found = []
    before = stamp(path)
    stamps[path] = before
    bad_names.pop(path, None)
    try:
        if before is None:
            raise NotADirectoryError()
        watch(path, path in roots or not initial)
        with os.scandir(path) as listing:
            for item in listing:
                name = item.name
                if invalid(name):
                    bad_names[path] = bad_names.get(path, 0) + 1
                    continue
                directory = item.is_dir(follow_symlinks=False)
                if directory:
                    if name == trash:
                        continue
                    if item.path not in roots and not (path == "/" and name in virtual):
                        if item.path not in stamps and (len(stamps) + len(pending) + len(found) >= max_paths or
                                                       item.path.count("/") > depth_limit + root_depth):
                            limited = 1
                        else:
                            found.append(item.path)
                data.append(100 if directory else 102)
                data.extend(name.encode())
                data.append(0)
                count += 1
                if len(data) >= block:
                    if not send(folder, data, count):
                        return
                    data.clear()
                    count = 0
        if not send(folder, data, count):
            return
        unreadable.discard(path)
    except OSError:
        unreadable.add(path)
        unwatch(path)
        if not initial:
            remove(path)
        found.clear()
    old = children.pop(path, ())
    if old:
        for child in set(old).difference(found):
            forget(child)
            remove(child)
    if found:
        children[path] = set(found) if len(found) > 16 else found
        for child in found:
            if child not in stamps:
                queue(child)


def finish():
    out.write(header(0, len(unreadable) + sum(bad_names.values()), limited))
    out.write(header(len(watched), len(stamps), repair + len(pending)))
    out.flush()


max_paths = dir_limit
budgets = (dir_limit, entry_limit, byte_limit)
root_depth = max(path.count("/") for path in roots)
for folder in folders:
    queue(folder)
while pending:
    current = pending.popleft()
    enqueued.discard(current)
    scan(current, True)
finish()

# Requests are also leases: EOF on disconnect ends the process and releases all
# watches. No daemon, package installation or server-side cache is necessary.
last_check = time.monotonic()
for request in source:
    dir_limit, entry_limit, byte_limit = budgets
    events()
    for path in json.loads(request):
        while path not in stamps and path != "/":
            path = os.path.dirname(path)
        if path in stamps:
            watch(path, True)
            queue(path)
    now = time.monotonic()
    # Spread one metadata pass over a minute; never relist unchanged directories.
    batch = min(len(stamps), 32000, max(128, int(len(stamps) * (now - last_check) / 60)))
    last_check = now
    if repair:
        batch = min(len(stamps), 32000)
        repair = max(0, repair - batch)
    for _ in range(batch):
        path = next(iter(stamps))
        stamps.move_to_end(path)
        if stamp(path) != stamps[path]:
            queue(path)
    for _ in range(4096):
        if not pending:
            break
        current = pending.popleft()
        enqueued.discard(current)
        if current in roots or current in stamps or current in children.get(os.path.dirname(current), ()):
            scan(current, False)
    finish()
"""#

    static func buildCommand(pythonExecutable: String = "/usr/bin/python3") -> String {
        let escaped = pythonScript
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "'", with: "'\\''")
        return "\(pythonExecutable) -ISB -c '\(escaped)'"
    }

    private let roots: [String]
    private let progressCallback: ([SftpCatalogDirectory], Int) -> Void
    private let pythonExecutable: String

    private var directories: [SftpCatalogDirectory] = []
    private var channel: (any SftpExecChannel)?
    private var total = 0
    private var skipped = 0
    private var bytes: Int64 = 0
    private var limited = false
    private var nextUpdateMs: Int64

    private(set) var watches: Int = 0
    private(set) var tracked: Int = 0
    private(set) var repairing: Int = 0

    var isStreaming: Bool { channel != nil }
    var gaps: SftpCatalogGaps? { SftpCatalogGaps.create(skipped: skipped, limited: limited) }

    init(
        roots: [String],
        pythonExecutable: String = "/usr/bin/python3",
        progress: @escaping ([SftpCatalogDirectory], Int) -> Void
    ) {
        self.roots = roots
        self.pythonExecutable = pythonExecutable
        self.progressCallback = progress
        self.nextUpdateMs = Self.nowMs() + 500
    }

    func run(site: SftpSite, allowExec: Bool) async throws -> SftpCatalogSnapshot {
        let hasTrashRoot = roots.contains(where: SftpPath.inTrash)
        var streamed = false
        if allowExec && !hasTrashRoot, let runner = site.catalogCommandRunner {
            streamed = try await tryStream(runner: runner)
        }
        if !streamed {
            try Task.checkCancellation()
            try await walkSftp(site: site)
        }

        // Add synthetic parent entries so top-level search root folder names themselves are searchable.
        let existingPaths = Set(directories.map(\.path))
        for root in roots {
            if root == "/" { continue }
            if roots.contains(where: { $0 != root && SftpPath.isSameOrDescendant($0, root) }) { continue }
            guard existingPaths.contains(root) else { continue }
            let parentPath = SftpPath.parent(root)
            var packed = ""
            SftpCatalogDirectory.append(to: &packed, name: SftpPath.leaf(root), isDirectory: true)
            _ = add(path: parentPath, packed: packed, count: 1)
        }

        let snapshot = SftpCatalogSnapshot(
            directories: directories,
            count: total,
            gaps: gaps,
            builtUTC: Date()
        )
        directories.removeAll()
        return snapshot
    }

    func poll(urgent: [String]) async throws -> [String: [SftpCatalogDirectory]?] {
        guard let activeChannel = channel else { return [:] }
        return try await Task.detached(priority: .utility) { [self] in
            try self.writeJSONLine(urgent, to: activeChannel)
            var changes: [String: [SftpCatalogDirectory]?] = [:]
            try self.readFrames(from: activeChannel, changes: &changes)
            return changes
        }.value
    }

    func close() {
        let ch = channel
        channel = nil
        ch?.closeStdin()
        ch?.terminate()
    }

    deinit {
        close()
    }

    // MARK: - Embedded `catalog.py` Streaming (`FSC3`)

    private func tryStream(runner: any SftpCommandRunning) async throws -> Bool {
        try await Task.detached(priority: .utility) { [self] in
            let command = Self.buildCommand(pythonExecutable: self.pythonExecutable)
            guard let ch = try? runner.openExec(command: command) else {
                return false
            }

            let startupTimer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            startupTimer.schedule(deadline: .now() + .seconds(5))
            startupTimer.setEventHandler { ch.terminate() }
            startupTimer.resume()

            do {
                guard let magic = try ch.readStdoutExact(4),
                      magic == Data("FSC3".utf8) else {
                    startupTimer.cancel()
                    ch.terminate()
                    return false
                }
                startupTimer.cancel()

                let config: [Any] = [
                    self.roots,
                    Self.virtualRoots,
                    SftpFileOps.trashName,
                    Self.maxDepth,
                    Self.maxDirectories,
                    Self.maxEntries,
                    Self.maxBytes,
                    Self.blockSize
                ]
                try self.writeJSONLine(config, to: ch)
                self.channel = ch
                var ignored: [String: [SftpCatalogDirectory]?]? = nil
                try self.readFramesInitial(from: ch, changes: &ignored)
                return true
            } catch {
                startupTimer.cancel()
                self.close()
                if Task.isCancelled { throw CancellationError() }
                return false
            }
        }.value
    }

    private func writeJSONLine(_ object: Any, to ch: any SftpExecChannel) throws {
        var json = try JSONSerialization.data(withJSONObject: object, options: [])
        json.append(0x0A)
        try ch.writeStdin(json)
    }

    private func readFramesInitial(
        from ch: any SftpExecChannel,
        changes: inout [String: [SftpCatalogDirectory]?]?
    ) throws {
        var dummy: [String: [SftpCatalogDirectory]?] = [:]
        try readFramesCore(from: ch, isInitial: true, changes: &dummy)
    }

    private func readFrames(
        from ch: any SftpExecChannel,
        changes: inout [String: [SftpCatalogDirectory]?]
    ) throws {
        try readFramesCore(from: ch, isInitial: false, changes: &changes)
    }

    private func readFramesCore(
        from ch: any SftpExecChannel,
        isInitial: Bool,
        changes: inout [String: [SftpCatalogDirectory]?]
    ) throws {
        var records = 0
        var items = 0
        var received: Int64 = 0

        while true {
            try Task.checkCancellation()
            guard let hdr = try ch.readStdoutExact(12) else {
                throw SftpProtocolError.connectionLost("Catalog stream closed unexpectedly.")
            }
            let pathLen = Int(readInt32LE(hdr, offset: 0))
            let dataLen = Int(readInt32LE(hdr, offset: 4))
            let count = Int(readInt32LE(hdr, offset: 8))

            if pathLen == 0 && dataLen >= 0 && (count == 0 || count == 1) {
                guard let tail = try ch.readStdoutExact(12) else {
                    throw SftpProtocolError.connectionLost("Catalog stream truncated trailer.")
                }
                skipped = dataLen
                limited = (count != 0)
                watches = Int(readInt32LE(tail, offset: 0))
                tracked = Int(readInt32LE(tail, offset: 4))
                repairing = Int(readInt32LE(tail, offset: 8))
                return
            }

            guard pathLen >= 1, pathLen <= 16384,
                  dataLen >= -1, dataLen <= Self.blockSize + 16384,
                  count >= 0, (dataLen == -1 ? count == 0 : count <= dataLen / 3) else {
                throw SftpProtocolError.protocolViolation("Invalid server directory record header.")
            }
            records += 1
            received += Int64(pathLen + max(0, dataLen))
            items += count
            if records > Self.maxDirectories || received > Self.maxBytes || items > Self.maxEntries {
                throw SftpProtocolError.protocolViolation("Server directory record exceeded capacity limits.")
            }

            guard let pathBytes = try ch.readStdoutExact(pathLen),
                  let path = String(data: pathBytes, encoding: .utf8),
                  validScopedPath(path) else {
                throw SftpProtocolError.protocolViolation("Server returned a directory outside the search scope.")
            }

            if dataLen == -1 {
                if isInitial {
                    throw SftpProtocolError.protocolViolation("Unexpected removal during initial scan.")
                }
                changes[path] = .some(nil)
                continue
            }

            let packedBytes = dataLen == 0 ? Data() : (try ch.readStdoutExact(dataLen) ?? Data())
            guard packedBytes.count == dataLen,
                  let packed = String(data: packedBytes, encoding: .utf8),
                  SftpCatalogStore.isValidPacked(packed, expectedCount: count) else {
                throw SftpProtocolError.protocolViolation("Invalid server file name in catalog stream.")
            }

            if isInitial {
                _ = add(path: path, packed: packed, count: count)
            } else {
                let block = SftpCatalogDirectory(path: path, packed: packed, count: count)
                if let existing = changes[path], var arr = existing {
                    arr.append(block)
                    changes[path] = arr
                } else {
                    changes[path] = [block]
                }
            }
        }
    }

    private func validScopedPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !SftpPath.inTrash(path) else { return false }
        if path != "/" {
            for seg in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
                if seg.isEmpty || seg == "." || seg == ".." { return false }
                if seg.unicodeScalars.contains(where: SftpPath.isControlScalar) { return false }
            }
        }
        return roots.contains { root in
            root == "/" || path == root || path.hasPrefix(root + "/")
        }
    }

    // MARK: - SFTP-Only Fallback Walk

    private func walkSftp(site: SftpSite) async throws {
        var queue: [(path: String, depth: Int)] = roots.map { ($0, 0) }
        var head = 0
        let rootSet = Set(roots)
        var packed = ""

        while head < queue.count {
            try Task.checkCancellation()
            let current = queue[head]
            head += 1

            let path = current.path
            let depth = current.depth
            var count = 0
            packed.removeAll(keepingCapacity: true)

            if SftpPath.inTrash(path) {
                skipped += 1
                continue
            }

            do {
                let complete = try await site.readNames(path: path) { name, isDir in
                    if name == "." || name == ".." { return true }
                    guard SftpPath.isValidName(name) else {
                        skipped += 1
                        return true
                    }
                    if isDir {
                        if name == SftpFileOps.trashName { return true }
                        if let child = try? SftpPath.join(path, name),
                           !rootSet.contains(child),
                           !(path == "/" && Self.isVirtualRoot(name)) {
                            let pendingCount = queue.count - head
                            if depth >= Self.maxDepth || pendingCount >= Self.maxDirectories - directories.count {
                                limited = true
                            } else {
                                queue.append((child, depth + 1))
                            }
                        }
                    }
                    SftpCatalogDirectory.append(to: &packed, name: name, isDirectory: isDir)
                    count += 1
                    if packed.utf8.count < Self.blockSize { return true }
                    if !add(path: path, packed: packed, count: count) { return false }
                    packed.removeAll(keepingCapacity: true)
                    count = 0
                    return true
                }
                if !complete || !add(path: path, packed: packed, count: count) {
                    break
                }
            } catch let proto as SftpProtocolError where site.isConnected && !proto.isTransportError {
                skipped += 1
            }
        }
    }

    private func add(path: String, packed: String, count: Int) -> Bool {
        bytes += Int64(path.utf8.count + packed.utf8.count)
        if directories.count >= Self.maxDirectories || count > Self.maxEntries - total || bytes > Self.maxBytes {
            limited = true
            return false
        }
        directories.append(SftpCatalogDirectory(path: path, packed: packed, count: count))
        total += count
        let now = Self.nowMs()
        if now >= nextUpdateMs {
            progressCallback(directories, total)
            nextUpdateMs = now + 1000
        }
        return true
    }

    private func readInt32LE(_ data: Data, offset: Int) -> Int32 {
        let base = data.startIndex + offset
        let raw = UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
        return Int32(bitPattern: raw)
    }

    private static func nowMs() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}

// MARK: - Multi-Server SftpCatalog Manager

final class SftpCatalog: @unchecked Sendable {
    private let sessionURL: URL
    private let gate = NSLock()
    private let storeLock = NSLock()
    private var entries: [String: CatalogEntry] = [:] // lowercased alias -> entry
    private var generations: [String: Int64] = [:]
    private var nextGeneration: Int64 = 0
    private var disposed = false

    /// Configurable Python executable path (defaults to `/usr/bin/python3`; overridable in tests).
    var pythonExecutable: String = "/usr/bin/python3"
    var onChanged: (@Sendable (String) -> Void)?

    private final class CatalogEntry: @unchecked Sendable {
        let alias: String
        let key: String
        let generation: Int64
        let site: SftpSite
        let identity: SftpCatalogIdentity
        var task: Task<Void, Never>?
        var snapshot: SftpCatalogSnapshot = .empty
        var urgent: Set<String> = []
        var lastFolder: String? = nil
        var watches: Int = 0
        var tracked: Int = 0
        var scanned: Int = 0
        var failure: String? = nil
        var isBuilding: Bool = true
        var pendingChange: Bool = false
        var stopped: Bool = false
        var wakeContinuations: [CheckedContinuation<Void, Never>] = []

        init(alias: String, generation: Int64, site: SftpSite, identity: SftpCatalogIdentity) {
            self.alias = alias
            self.key = alias.lowercased()
            self.generation = generation
            self.site = site
            self.identity = identity
        }
    }

    init(sessionURL: URL) {
        self.sessionURL = sessionURL.standardizedFileURL
    }

    func start(site: SftpSite) {
        let alias = site.profile.alias
        guard !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if !site.profile.indexEnabled {
            stop(alias: alias, forget: false)
            return
        }

        let identity = SftpCatalogIdentity.create(sessionURL: sessionURL, site: site)
        let key = alias.lowercased()
        let (entry, previousTask, generation): (CatalogEntry?, Task<Void, Never>?, Int64) = gate.withLock {
            guard !disposed else { return (nil, nil, 0) }
            var oldTask: Task<Void, Never>? = nil
            var preservedSnapshot: SftpCatalogSnapshot? = nil
            if let existing = entries[key] {
                existing.stopped = true
                oldTask = existing.task
                wakeLocked(existing)
                if existing.identity == identity && existing.site === site {
                    preservedSnapshot = existing.snapshot
                }
            }
            nextGeneration += 1
            let gen = nextGeneration
            generations[key] = gen
            let newEntry = CatalogEntry(alias: alias, generation: gen, site: site, identity: identity)
            if let preservedSnapshot { newEntry.snapshot = preservedSnapshot }
            entries[key] = newEntry
            return (newEntry, oldTask, gen)
        }

        previousTask?.cancel()
        guard let entry else { return }
        notifyChanged(alias: alias, generation: generation)

        entry.task = Task.detached(priority: .utility) { [weak self] in
            await self?.runEntry(entry)
        }
    }

    func refresh(site: SftpSite) {
        start(site: site)
    }

    func checkFolder(site: SftpSite, path: String, changed: Bool = false) {
        guard site.searches(path), !SftpPath.inTrash(path) else { return }
        let key = site.profile.alias.lowercased()
        gate.withLock {
            guard !disposed, let entry = entries[key], !entry.stopped, entry.site === site else { return }
            if !changed && entry.lastFolder == path { return }
            entry.lastFolder = path
            entry.urgent.insert(path)
            if changed { entry.pendingChange = true }
            wakeLocked(entry)
        }
    }

    func stop(alias: String, forget: Bool = false) {
        guard !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let key = alias.lowercased()
        let (previousTask, notifyAlias, stopGeneration): (Task<Void, Never>?, String?, Int64) = gate.withLock {
            guard !disposed else { return (nil, nil, 0) }
            nextGeneration += 1
            let gen = nextGeneration
            generations[key] = gen
            if let existing = entries.removeValue(forKey: key) {
                existing.stopped = true
                existing.isBuilding = false
                wakeLocked(existing)
                return (existing.task, existing.alias, gen)
            }
            return (nil, nil, gen)
        }

        previousTask?.cancel()

        if forget {
            SftpCatalogStore.deleteForAlias(
                sessionURL: sessionURL,
                alias: alias,
                storeLock: storeLock,
                canDelete: { [self] in self.isCurrentGeneration(key: key, generation: stopGeneration) }
            )
        }

        if let notifyAlias {
            notifyChanged(alias: notifyAlias, generation: stopGeneration)
        }
    }

    func status(for alias: String) -> SftpCatalogStatus {
        guard !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return SftpCatalogStatus() }
        let key = alias.lowercased()
        return gate.withLock {
            guard !disposed, let entry = entries[key] else { return SftpCatalogStatus() }
            return SftpCatalogStatus(
                isBuilding: entry.isBuilding || entry.pendingChange,
                scanned: entry.scanned,
                count: entry.snapshot.count,
                unreadableCount: entry.snapshot.gaps?.skipped ?? 0,
                limitReached: entry.snapshot.gaps?.limited ?? false,
                failure: entry.failure,
                watches: entry.watches,
                tracked: entry.tracked
            )
        }
    }

    func query(_ input: String, alias: String?, limit: Int, showDotfiles: Bool) -> [SftpSearchHit] {
        guard limit > 0, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let parsed = SftpPosixQuery.parse(input)
        guard !parsed.isEmpty else { return [] }

        let targets: [(alias: String, snapshot: SftpCatalogSnapshot)] = gate.withLock {
            guard !disposed, !entries.isEmpty else { return [] }
            if let alias {
                guard let single = entries[alias.lowercased()],
                      single.snapshot.count > 0,
                      single.site.isConnected else { return [] }
                return [(single.alias, single.snapshot)]
            }
            return entries.values.compactMap { entry in
                guard entry.snapshot.count > 0, entry.site.isConnected else { return nil }
                return (entry.alias, entry.snapshot)
            }
        }
        guard !targets.isEmpty else { return [] }

        let top = SftpTopMatches(limit: limit)
        for target in targets {
            if Task.isCancelled { return [] }
            target.snapshot.searchInto(
                alias: target.alias,
                query: parsed,
                top: top,
                showDotfiles: showDotfiles
            )
        }
        return top.results()
    }

    func dispose() {
        let tasksToCancel: [Task<Void, Never>] = gate.withLock {
            guard !disposed else { return [] }
            disposed = true
            var list: [Task<Void, Never>] = []
            for entry in entries.values {
                entry.stopped = true
                entry.isBuilding = false
                wakeLocked(entry)
                if let t = entry.task { list.append(t) }
            }
            entries.removeAll()
            generations.removeAll()
            return list
        }
        for t in tasksToCancel { t.cancel() }
    }

    deinit {
        dispose()
    }

    // MARK: - Background Scan & Live Watch Loop

    private func runEntry(_ entry: CatalogEntry) async {
        let roots = entry.identity.scope.split(separator: "\n").map(String.init)
        defer {
            gate.withLock {
                entry.stopped = true
                entry.isBuilding = false
                entry.pendingChange = false
                wakeLocked(entry)
            }
        }

        // Load cached `.v2.catalog` immediately for instant search while live scan reconciles.
        let needsCacheLoad = gate.withLock { entry.snapshot.count == 0 }
        if needsCacheLoad, let cached = SftpCatalogStore.load(identity: entry.identity) {
            publish(entry: entry, snapshot: cached, building: true, scan: nil)
        }

        var failures = 0
        while entry.site.isConnected && !Task.isCancelled && isEntryActive(entry) {
            let cold = gate.withLock { entry.snapshot.count == 0 }
            let scan = SftpCatalogScan(roots: roots, pythonExecutable: pythonExecutable) { [weak self] dirs, count in
                guard let self else { return }
                let shouldNotify = self.gate.withLock { () -> Bool in
                    guard self.isEntryActiveLocked(entry) else { return false }
                    entry.scanned = count
                    if cold {
                        entry.snapshot = SftpCatalogSnapshot(directories: dirs, count: count, gaps: nil, builtUTC: Date())
                    }
                    return true
                }
                if shouldNotify {
                    self.notifyChanged(alias: entry.alias, generation: entry.generation)
                }
            }
            defer { scan.close() }

            do {
                let original = try await scan.run(site: entry.site, allowExec: failures < 2)
                try Task.checkCancellation()

                let currentSnap = gate.withLock { entry.snapshot }
                let shouldSave = cold
                    || !original.hasSameContents(as: currentSnap)
                    || !FileManager.default.fileExists(atPath: entry.identity.cacheURL.path)

                var locations: [String: Int] = [:]
                locations.reserveCapacity(original.directoryCount)
                let paged = try original.forChanges(locations: &locations)
                publish(entry: entry, snapshot: paged, building: false, scan: scan)
                if shouldSave {
                    persist(entry: entry, snapshot: original)
                }

                try await watchLoop(entry: entry, roots: roots, scan: scan, locations: &locations)
                return
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled || !entry.site.isConnected || !isEntryActive(entry) { return }
                failures += 1
                let shouldNotify = gate.withLock { () -> Bool in
                    guard isEntryActiveLocked(entry) else { return false }
                    entry.failure = error.localizedDescription
                    entry.pendingChange = false
                    entry.isBuilding = false
                    return true
                }
                if shouldNotify {
                    notifyChanged(alias: entry.alias, generation: entry.generation)
                }
                let backoffSec: UInt64 = failures == 1 ? 3 : 30
                try? await Task.sleep(nanoseconds: backoffSec * 1_000_000_000)
                if Task.isCancelled || !entry.site.isConnected { return }
                gate.withLock {
                    guard isEntryActiveLocked(entry) else { return }
                    entry.isBuilding = true
                    entry.scanned = 0
                }
            }
        }
    }

    private func watchLoop(
        entry: CatalogEntry,
        roots: [String],
        scan: SftpCatalogScan,
        locations: inout [String: Int]
    ) async throws {
        let initialSnapshot = gate.withLock { entry.snapshot }
        let poller = scan.isStreaming ? nil : SftpCatalogPoller(site: entry.site, roots: roots, baseline: initialSnapshot)
        var checkpointMs = Self.nowMs()
        var dirty = false

        while entry.site.isConnected && !Task.isCancelled && isEntryActive(entry) {
            let intervalMs: UInt64 = scan.isStreaming ? (scan.repairing > 0 ? 100 : 600) : 2000
            await waitForWakeOrTimeout(entry: entry, timeoutMs: intervalMs)
            try Task.checkCancellation()

            let (active, urgent): (Bool, [String]) = gate.withLock {
                guard isEntryActiveLocked(entry) else { return (false, []) }
                let list = Array(entry.urgent)
                entry.urgent.removeAll()
                return (true, list)
            }
            guard active else { return }

            let changes: [String: [SftpCatalogDirectory]?]
            if let poller {
                changes = try await poller.poll(urgent: urgent)
            } else {
                changes = try await scan.poll(urgent: urgent)
            }
            try Task.checkCancellation()

            let previous = gate.withLock { entry.snapshot }
            let next = try previous.apply(locations: &locations, changes: changes, roots: roots, gaps: scan.gaps)
            if next !== previous {
                publish(entry: entry, snapshot: next, building: false, scan: scan)
                dirty = true
            }
            gate.withLock {
                guard isEntryActiveLocked(entry) else { return }
                if entry.urgent.isEmpty { entry.pendingChange = false }
            }

            // 5-minute dirty checkpointing to `.v2.catalog` matching Windows (300_000 ms).
            let now = Self.nowMs()
            if dirty && now - checkpointMs >= 300_000 {
                persist(entry: entry, snapshot: next)
                dirty = false
                checkpointMs = now
            }
        }
    }

    private func waitForWakeOrTimeout(entry: CatalogEntry, timeoutMs: UInt64) async {
        let alreadyHasUrgent = gate.withLock { !entry.urgent.isEmpty || entry.stopped }
        if alreadyHasUrgent { return }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutMs * 1_000_000)
            }
            group.addTask { [self] in
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    let shouldResumeImmediately = self.gate.withLock { () -> Bool in
                        if !entry.urgent.isEmpty || entry.stopped || self.disposed {
                            return true
                        }
                        entry.wakeContinuations.append(cont)
                        return false
                    }
                    if shouldResumeImmediately { cont.resume() }
                }
            }
            _ = await group.next()
            group.cancelAll()
            self.gate.withLock { self.wakeLocked(entry) }
        }
    }

    private func wakeLocked(_ entry: CatalogEntry) {
        let waiters = entry.wakeContinuations
        entry.wakeContinuations.removeAll()
        for cont in waiters { cont.resume() }
    }

    private func publish(entry: CatalogEntry, snapshot: SftpCatalogSnapshot, building: Bool, scan: SftpCatalogScan?) {
        let ok = gate.withLock { () -> Bool in
            guard isEntryActiveLocked(entry) else { return false }
            entry.snapshot = snapshot
            entry.failure = nil
            entry.isBuilding = building
            entry.watches = scan?.watches ?? 0
            entry.tracked = scan?.tracked ?? 0
            if !building { entry.scanned = snapshot.count }
            return true
        }
        if ok {
            notifyChanged(alias: entry.alias, generation: entry.generation)
        }
    }

    private func persist(entry: CatalogEntry, snapshot: SftpCatalogSnapshot) {
        _ = SftpCatalogStore.save(
            identity: entry.identity,
            snapshot: snapshot,
            storeLock: storeLock,
            canCommit: { [self] in self.isEntryActive(entry) && !Task.isCancelled }
        )
    }

    private func isEntryActive(_ entry: CatalogEntry) -> Bool {
        gate.withLock { isEntryActiveLocked(entry) }
    }

    private func isEntryActiveLocked(_ entry: CatalogEntry) -> Bool {
        !disposed && !entry.stopped && entries[entry.key] === entry
    }

    private func isCurrentGeneration(key: String, generation: Int64) -> Bool {
        gate.withLock { !disposed && generations[key] == generation }
    }

    private func notifyChanged(alias: String, generation: Int64) {
        let handler: (@Sendable (String) -> Void)? = gate.withLock {
            guard !disposed, generations[alias.lowercased()] == generation else { return nil }
            return onChanged
        }
        handler?(alias)
    }

    private static func nowMs() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}
