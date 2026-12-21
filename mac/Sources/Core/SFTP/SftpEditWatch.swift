import Foundation
import Darwin
import CoreServices

// Exact 1:1 port of Windows `SftpEditWatch.cs` using macOS FSEvents + 450ms debounce + 3s poll.
// Watches the working file's parent directory (never holding the file handle open) so it
// cleanly survives atomic editor saves (write-temp + rename over target).

final class SftpEditWatch: @unchecked Sendable {
    static let defaultDebounceMs: Int = 450
    static let defaultFallbackPollMs: Int = 3000

    private struct FileMetadata: Equatable {
        let exists: Bool
        let size: Int64
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
        let inode: UInt64
    }

    private let filePath: String
    private let fileName: String
    private let debounceNs: UInt64
    private let fallbackPollNs: UInt64
    private let queue = DispatchQueue(label: "FolderSplitter.SftpEditWatch", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let lock = NSLock()
    private let onChange: @MainActor () -> Void

    private var stream: FSEventStreamRef?
    private var timer: DispatchSourceTimer?
    private var lastSnapshot: FileMetadata
    private var _revision: Int64 = 0
    private var notifiedRevision: Int64 = 0
    private var dueNs: UInt64 = 0
    private var disposed = false
    private var postPending = false

    init(
        fileURL: URL,
        debounceMs: Int = defaultDebounceMs,
        fallbackPollMs: Int = defaultFallbackPollMs,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.filePath = fileURL.path
        self.fileName = fileURL.lastPathComponent
        self.debounceNs = UInt64(max(10, debounceMs)) * 1_000_000
        self.fallbackPollNs = UInt64(max(50, fallbackPollMs)) * 1_000_000
        self.onChange = onChange
        self.lastSnapshot = Self.readMetadata(path: fileURL.path) ?? FileMetadata(
            exists: false, size: 0, mtimeSec: 0, mtimeNsec: 0, ctimeSec: 0, ctimeNsec: 0, inode: 0
        )
        self.queue.setSpecific(key: queueKey, value: 1)

        let timerSource = DispatchSource.makeTimerSource(queue: queue)
        timerSource.setEventHandler { [weak self] in
            self?.tick()
        }
        timerSource.schedule(deadline: .now() + .nanoseconds(Int(self.fallbackPollNs)))
        self.timer = timerSource
        timerSource.resume()

        startFSEvents(directoryPath: fileURL.deletingLastPathComponent().path)
    }

    var revision: Int64 {
        lock.withLock { _revision }
    }

    private func startFSEvents(directoryPath: String) {
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagNoDefer
        )
        guard let fsStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, numEvents, eventPaths, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<SftpEditWatch>.fromOpaque(info).takeUnretainedValue()
                let paths = unsafeBitCast(eventPaths, to: NSArray.self)
                for i in 0..<numEvents {
                    guard let path = paths[i] as? String else { continue }
                    if (path as NSString).lastPathComponent == watcher.fileName {
                        watcher.handleFSEvent()
                        return
                    }
                }
            },
            &ctx,
            [directoryPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            flags
        ) else {
            return
        }
        FSEventStreamSetDispatchQueue(fsStream, queue)
        if FSEventStreamStart(fsStream) {
            lock.withLock { self.stream = fsStream }
        } else {
            FSEventStreamInvalidate(fsStream)
            FSEventStreamRelease(fsStream)
        }
    }

    private func handleFSEvent() {
        // Ignore stale pre-init FSEvents (e.g. from the download write/xattr that occurred
        // milliseconds before the watcher started) when file metadata is completely unchanged.
        let current = Self.readMetadata(path: filePath)
        let isStaleNoOp = lock.withLock { () -> Bool in
            guard !disposed else { return true }
            if let current, _revision == 0 && current == lastSnapshot {
                return true
            }
            return false
        }
        if !isStaleNoOp {
            signalChange()
        }
    }

    func signalChange() {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            guard !disposed else { return }
            _revision += 1
            dueNs = now + debounceNs
            timer?.schedule(deadline: .now() + .nanoseconds(Int(debounceNs)))
        }
    }

    private func tick() {
        let before = revision
        let current = Self.readMetadata(path: filePath)
        let now = DispatchTime.now().uptimeNanoseconds

        let shouldDeliver = lock.withLock { () -> Bool in
            guard !disposed, _revision == before else { return false }
            if dueNs > now {
                let remaining = dueNs - now
                timer?.schedule(deadline: .now() + .nanoseconds(Int(remaining)))
                return false
            }
            timer?.schedule(deadline: .now() + .nanoseconds(Int(fallbackPollNs)))
            if notifiedRevision == before {
                guard let current, current != lastSnapshot else { return false }
                _revision += 1
            }
            if let current { lastSnapshot = current }
            notifiedRevision = _revision
            if postPending { return false }
            postPending = true
            return true
        }

        if shouldDeliver {
            Task { @MainActor [weak self] in
                self?.deliverNotification()
            }
        }
    }

    @MainActor
    private func deliverNotification() {
        let active = lock.withLock { () -> Bool in
            postPending = false
            return !disposed
        }
        if active {
            onChange()
        }
    }

    func stop() {
        let (fsStream, timerRef) = lock.withLock { () -> (FSEventStreamRef?, DispatchSourceTimer?) in
            guard !disposed else { return (nil, nil) }
            disposed = true
            let s = stream
            stream = nil
            let t = timer
            timer = nil
            return (s, t)
        }
        timerRef?.cancel()
        if let fsStream {
            let disposeStream = {
                FSEventStreamStop(fsStream)
                FSEventStreamInvalidate(fsStream)
                FSEventStreamRelease(fsStream)
            }
            if DispatchQueue.getSpecific(key: queueKey) != nil {
                disposeStream()
            } else {
                queue.sync(execute: disposeStream)
            }
        }
    }

    deinit {
        stop()
    }

    private static func readMetadata(path: String) -> FileMetadata? {
        var st = stat()
        if Darwin.lstat(path, &st) != 0 {
            if errno == ENOENT {
                return FileMetadata(exists: false, size: 0, mtimeSec: 0, mtimeNsec: 0, ctimeSec: 0, ctimeNsec: 0, inode: 0)
            }
            return nil
        }
        return FileMetadata(
            exists: true,
            size: Int64(st.st_size),
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            ctimeSec: st.st_ctimespec.tv_sec,
            ctimeNsec: st.st_ctimespec.tv_nsec,
            inode: st.st_ino
        )
    }
}
