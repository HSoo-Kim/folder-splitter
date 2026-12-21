import Foundation

// Connected SFTP site abstraction matching Windows `SftpSite.cs`.
// Owns the SFTP client, optional secondary SSH command runner, serialized async gate,
// lifetime cancellation, and 100-entry per-folder Server Trash undo history.

/// FIFO async mutex supporting cancellation while waiting.
final class SftpAsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var locked = false
    private var waiters: [Waiter] = []

    private final class Waiter: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var resolved = false

        init(_ cont: CheckedContinuation<Void, Error>) {
            self.continuation = cont
        }

        func tryResume() -> Bool {
            lock.lock()
            guard !resolved, let cont = continuation else {
                lock.unlock()
                return false
            }
            resolved = true
            continuation = nil
            lock.unlock()
            cont.resume()
            return true
        }

        func tryCancel() {
            lock.lock()
            guard !resolved, let cont = continuation else {
                lock.unlock()
                return
            }
            resolved = true
            continuation = nil
            lock.unlock()
            cont.resume(throwing: CancellationError())
        }
    }

    func wait() async throws {
        try Task.checkCancellation()
        let acquiredImmediately = lock.withLock { () -> Bool in
            if !locked {
                locked = true
                return true
            }
            return false
        }
        if acquiredImmediately { return }

        let holder = WaiterHolder()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let waiter = Waiter(cont)
                let acquired = lock.withLock { () -> Bool in
                    if !locked {
                        locked = true
                        return true
                    }
                    holder.set(waiter)
                    waiters.append(waiter)
                    return false
                }
                if acquired {
                    _ = waiter.tryResume()
                }
            }
        } onCancel: {
            let w = lock.withLock { () -> Waiter? in
                guard let waiter = holder.get() else { return nil }
                if let idx = waiters.firstIndex(where: { $0 === waiter }) {
                    waiters.remove(at: idx)
                }
                return waiter
            }
            w?.tryCancel()
        }
    }

    private final class WaiterHolder: @unchecked Sendable {
        private var waiter: Waiter?
        func set(_ w: Waiter) { waiter = w }
        func get() -> Waiter? { waiter }
    }

    func waitUninterruptible() async {
        let acquiredImmediately = lock.withLock { () -> Bool in
            if !locked {
                locked = true
                return true
            }
            return false
        }
        if acquiredImmediately { return }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let wrapper = UninterruptibleWaiter(cont)
            let acquired = lock.withLock { () -> Bool in
                if !locked {
                    locked = true
                    return true
                }
                uninterruptibleWaiters.append(wrapper)
                return false
            }
            if acquired {
                wrapper.resume()
            }
        }
    }

    private final class UninterruptibleWaiter: @unchecked Sendable {
        private var cont: CheckedContinuation<Void, Never>?
        init(_ cont: CheckedContinuation<Void, Never>) { self.cont = cont }
        func resume() { cont?.resume(); cont = nil }
    }
    private var uninterruptibleWaiters: [UninterruptibleWaiter] = []

    func signal() {
        while true {
            lock.lock()
            if !uninterruptibleWaiters.isEmpty {
                let next = uninterruptibleWaiters.removeFirst()
                lock.unlock()
                next.resume()
                return
            }
            if waiters.isEmpty {
                locked = false
                lock.unlock()
                return
            }
            let next = waiters.removeFirst()
            lock.unlock()
            if next.tryResume() {
                return
            }
        }
    }
}

final class SftpSite: @unchecked Sendable {
    private let stateLock = NSLock()
    private let gate = SftpAsyncGate()
    private let client: SftpClient
    private let commandRunner: (any SftpCommandRunning)?
    private let onCloseCleanup: (@Sendable () -> Void)?

    private var _profile: SftpProfile
    private var _searchRoots: [String]
    private var _disposed = false
    private var _transportLost = false
    private var _hashUnavailable = false
    private var _deletions: [SftpTrashBatch] = []
    private var _pendingChangeCancel: (@Sendable () -> Void)?
    private var _hasPendingChange = false

    let root: String

    init(
        profile: SftpProfile,
        client: SftpClient,
        root: String,
        commandRunner: (any SftpCommandRunning)? = nil,
        onCloseCleanup: (@Sendable () -> Void)? = nil
    ) {
        self._profile = profile
        self.client = client
        self.root = (try? SftpPath.normalize(root)) ?? "/"
        self._searchRoots = (try? profile.resolveSearchRoots(start: self.root)) ?? [self.root]
        self.commandRunner = commandRunner
        self.onCloseCleanup = onCloseCleanup
    }

    var profile: SftpProfile {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _profile
    }

    var searchRoots: [String] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _searchRoots
    }

    var catalogCommandRunner: (any SftpCommandRunning)? {
        stateLock.lock()
        let active = !_disposed && !_transportLost
        stateLock.unlock()
        guard active, let runner = commandRunner, runner.isConnected else { return nil }
        return runner
    }

    var isConnected: Bool {
        stateLock.lock()
        let alive = !_disposed && !_transportLost
        stateLock.unlock()
        return alive && client.isConnected
    }

    var transportLost: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _transportLost
    }

    var isDisposed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _disposed
    }

    var hasPendingChange: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _hasPendingChange
    }

    func setPendingChange(cancel: (@Sendable () -> Void)?) {
        stateLock.lock()
        _pendingChangeCancel = cancel
        _hasPendingChange = cancel != nil
        stateLock.unlock()
    }

    func cancelPendingChange() {
        stateLock.lock()
        let cancel = _pendingChangeCancel
        stateLock.unlock()
        cancel?()
    }

    func setSearchScope(_ updated: SftpProfile) {
        let roots = (try? updated.resolveSearchRoots(start: root)) ?? [root]
        stateLock.lock()
        _profile = updated
        _searchRoots = roots
        stateLock.unlock()
    }

    func searches(_ path: String) -> Bool {
        stateLock.lock()
        let enabled = _profile.indexEnabled
        let roots = _searchRoots
        stateLock.unlock()
        guard enabled else { return false }
        return roots.contains { SftpPath.isSameOrDescendant($0, path) }
    }

    func lastDeletion(in directory: String) -> SftpTrashBatch? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _deletions.last { $0.directory == directory }
    }

    func rememberDeletion(directory: String, batchID: String) {
        stateLock.lock()
        if _deletions.count >= 100 { _deletions.removeFirst() }
        _deletions.append(SftpTrashBatch(directory: directory, batchID: batchID))
        stateLock.unlock()
    }

    func forgetDeletion(directory: String, batchID: String) {
        stateLock.lock()
        if let idx = _deletions.firstIndex(where: { $0.directory == directory && $0.batchID == batchID }) {
            _deletions.remove(at: idx)
        }
        stateLock.unlock()
    }

    func watchConnection(_ onDisconnect: @escaping @Sendable () -> Void) {
        client.setDisconnectHandler { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let wasDisposed = self._disposed
            if !wasDisposed { self._transportLost = true }
            self.stateLock.unlock()
            if !wasDisposed { onDisconnect() }
        }
    }

    /// Serializes operations against the site's SFTP channel.
    func use<T>(_ work: (SftpClient) async throws -> T) async throws -> T {
        guard isConnected else { throw SftpProtocolError.notConnected }
        try await gate.wait()
        defer { gate.signal() }
        try Task.checkCancellation()
        guard isConnected else { throw SftpProtocolError.notConnected }
        return try await work(client)
    }

    /// Executes bounded teardown/cleanup even when the calling Task has already been cancelled.
    func useUninterruptible(
        timeoutSeconds: TimeInterval = 5,
        _ work: @escaping @Sendable (SftpClient) async throws -> Void
    ) async {
        guard isConnected else { return }
        let task = Task.detached(priority: .utility) { [self] in
            guard self.isConnected else { return }
            await self.gate.waitUninterruptible()
            defer { self.gate.signal() }
            guard self.isConnected else { return }
            try? await work(self.client)
        }
        let deadline = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: UInt64(max(0.1, timeoutSeconds) * 1_000_000_000))
            task.cancel()
        }
        await task.value
        deadline.cancel()
    }

    /// Called inside `use`. Computes remote SHA-256 via secondary SSH exec (`sha256sum`),
    /// caching unavailability until reconnect so we gracefully fall back to SFTP hashing.
    func tryServerHash(path: String) async -> String? {
        let unavailable = stateLock.withLock { _hashUnavailable }
        guard !unavailable, let runner = catalogCommandRunner else { return nil }
        let digest = await SftpServerHash.tryCompute(runner: runner, path: path)
        if digest == nil {
            stateLock.withLock { _hashUnavailable = true }
        }
        return digest
    }

    /// Yields the SFTP gate every 256 entries while reading a directory so long background
    /// catalog scans cannot starve foreground browsing (1:1 Windows `ReadNamesAsync`).
    func readNames(path: String, visit: (String, Bool) throws -> Bool) async throws -> Bool {
        guard isConnected else { throw SftpProtocolError.notConnected }
        try await gate.wait()
        var holdingGate = true
        var handle: SftpHandle? = nil
        defer {
            if let openHandle = handle {
                Task { [client = self.client, gate = self.gate] in
                    await gate.waitUninterruptible()
                    defer { gate.signal() }
                    try? await client.close(openHandle)
                }
            }
            if holdingGate { gate.signal() }
        }

        try Task.checkCancellation()
        let dirHandle = try await client.openDir(path)
        handle = dirHandle

        var batchCount = 0
        while let items = try await client.readDir(dirHandle) {
            for item in items {
                let isDir = item.attrs.isDirectory && !item.attrs.isSymbolicLink
                let shouldContinue = try visit(item.filename, isDir)
                if !shouldContinue {
                    try? await client.close(dirHandle)
                    handle = nil
                    return false
                }
                batchCount += 1
                if batchCount >= 256 {
                    batchCount = 0
                    holdingGate = false
                    gate.signal()
                    await gate.waitUninterruptible()
                    holdingGate = true
                    try Task.checkCancellation()
                    guard isConnected else { throw SftpProtocolError.notConnected }
                }
            }
        }
        try? await client.close(dirHandle)
        handle = nil
        return true
    }

    func list(path: String) async throws -> [SftpEntry] {
        try await use { client in
            let raw = try await client.listDirectory(path)
            var entries: [SftpEntry] = []
            entries.reserveCapacity(raw.count)
            for item in raw {
                try Task.checkCancellation()
                guard SftpPath.isValidName(item.filename) else { continue }
                let isLink = item.attrs.isSymbolicLink
                let isDir = item.attrs.isDirectory
                entries.append(SftpEntry(
                    name: item.filename,
                    isDirectory: isDir,
                    size: item.attrs.signedSize,
                    modifiedUTC: item.attrs.modifiedUTC,
                    isLink: isLink,
                    permissions: item.attrs.permissionBits
                ))
            }
            return entries
        }
    }

    func statEntry(path: String) async throws -> SftpEntry? {
        try await use { client in
            do {
                let attrs = try await client.lstat(path)
                let leaf = SftpPath.leaf(path)
                return SftpEntry(
                    name: leaf.isEmpty ? "/" : leaf,
                    isDirectory: attrs.isDirectory,
                    size: attrs.signedSize,
                    modifiedUTC: attrs.modifiedUTC,
                    isLink: attrs.isSymbolicLink,
                    permissions: attrs.permissionBits
                )
            } catch let error as SftpProtocolError where error.isNotFound {
                return nil
            }
        }
    }

    func dispose() {
        stateLock.lock()
        let already = _disposed
        _disposed = true
        let cancelPending = _pendingChangeCancel
        _pendingChangeCancel = nil
        _hasPendingChange = false
        stateLock.unlock()
        guard !already else { return }

        cancelPending?()
        let c = client
        let runner = commandRunner
        let cleanup = onCloseCleanup
        DispatchQueue.global(qos: .utility).async {
            c.closeConnection()
            runner?.close()
            cleanup?()
        }
    }

    deinit {
        dispose()
    }
}
