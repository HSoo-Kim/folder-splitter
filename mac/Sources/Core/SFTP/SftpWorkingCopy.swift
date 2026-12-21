import Foundation
import Darwin
import CryptoKit

// Exact 1:1 port of Windows `SftpWorkingCopy.cs`.
// Manages the local working copy for remote editing with a 260ms settle snapshot
// that survives atomic editor saves (rename over target) without holding open handles.

enum SftpWorkingCopyError: Error, Equatable {
    case transientChange
    case locked
    case symlinkRejected
}

final class SftpWorkingCopy: Sendable {
    static let blockSize = 65536
    static let maxBufferSize = 256 * 1024
    static let settleIntervalNanoseconds: UInt64 = 260_000_000 // 260 ms

    let fileURL: URL
    let folderURL: URL
    let initial: SftpEditVersion
    let initialMetadata: SftpRemoteMeta?

    init(fileURL: URL, initial: SftpEditVersion, initialMetadata: SftpRemoteMeta? = nil) {
        self.fileURL = fileURL
        self.folderURL = fileURL.deletingLastPathComponent()
        self.initial = initial
        self.initialMetadata = initialMetadata
    }

    static var defaultRootDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Folder Splitter/ServerEdits", isDirectory: true)
    }

    static func localName(for name: String) -> String {
        SftpEditApp.isSafeEditableFileName(name) ? name : "document.txt"
    }

    static func download(
        site: SftpSite,
        remotePath: String,
        baseDirectory: URL? = nil,
        progress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> SftpWorkingCopy {
        let name = SftpPath.leaf(remotePath)
        guard SftpEditApp.classify(name) != .none else {
            throw SftpTransferError.nonRetryable("This file format cannot be opened automatically.")
        }
        let root = baseDirectory ?? defaultRootDirectory
        let folder = root.appendingPathComponent(
            UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = Darwin.chmod(folder.path, 0o700)

        let fileURL = folder.appendingPathComponent(name, isDirectory: false)
        do {
            let (version, meta) = try await SftpEditStore.download(
                site: site,
                path: remotePath,
                to: fileURL,
                progress: progress
            )
            // Mark downloaded file with macOS quarantine metadata (analogous to Windows Zone.Identifier).
            let stamp = String(format: "%08x", UInt32(Date().timeIntervalSince1970))
            let quarantine = "0081;\(stamp);Folder Splitter;"
            _ = quarantine.withCString { ptr in
                setxattr(fileURL.path, "com.apple.quarantine", ptr, strlen(ptr), 0, 0)
            }
            return SftpWorkingCopy(fileURL: fileURL, initial: version, initialMetadata: meta)
        } catch {
            _ = try? FileManager.default.removeItem(at: fileURL)
            _ = try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func version(exclusive: Bool = false) async throws -> SftpEditVersion {
        try await Task.detached(priority: .utility) { [self] in
            try self.measureCurrentVersion(exclusive: exclusive)
        }.value
    }

    /// Captures a private immutable snapshot, waits out the 260ms settle interval, and
    /// re-opens by path to verify byte-for-byte stability across atomic editor renames.
    /// Caller owns and MUST unlink the returned `snapshotURL` when finished.
    func prepare(baseline: SftpEditVersion) async throws -> (version: SftpEditVersion, snapshotURL: URL?) {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let snapshotURL = folderURL.appendingPathComponent(
            ".fs-snap-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        )

        var snapshotCreated = false
        do {
            let capturedVersion: SftpEditVersion = try await Task.detached(priority: .utility) { [self] in
                try self.captureSnapshot(to: snapshotURL)
            }.value
            snapshotCreated = true

            if capturedVersion == baseline {
                _ = Darwin.unlink(snapshotURL.path)
                return (baseline, nil)
            }

            let elapsed = DispatchTime.now().uptimeNanoseconds - startNs
            if elapsed < Self.settleIntervalNanoseconds {
                try await Task.sleep(nanoseconds: Self.settleIntervalNanoseconds - elapsed)
            }
            try Task.checkCancellation()

            try await Task.detached(priority: .utility) { [self] in
                try self.verifyUnchanged(against: snapshotURL, expectedLength: capturedVersion.length)
            }.value
            try Task.checkCancellation()

            return (capturedVersion, snapshotURL)
        } catch {
            if snapshotCreated {
                _ = Darwin.unlink(snapshotURL.path)
            }
            throw error
        }
    }

    @discardableResult
    func remove() -> Bool {
        var dirStat = stat()
        guard Darwin.lstat(folderURL.path, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            return false
        }
        _ = Darwin.unlink(fileURL.path)
        // Remove directory only if empty (rmdir fails cleanly if non-empty).
        _ = Darwin.rmdir(folderURL.path)
        return !FileManager.default.fileExists(atPath: fileURL.path)
    }

    // MARK: - Low-Level Safe POSIX I/O

    private func openReadFD(exclusive: Bool) throws -> Int32 {
        var dirStat = stat()
        guard Darwin.lstat(folderURL.path, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw SftpWorkingCopyError.symlinkRejected
        }
        let openFlags = exclusive
            ? (O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK)
            : (O_RDONLY | O_NOFOLLOW)
        let fd = Darwin.open(fileURL.path, openFlags)
        guard fd >= 0 else {
            let err = errno
            if err == ENOENT { throw SftpWorkingCopyError.transientChange }
            if err == ELOOP { throw SftpWorkingCopyError.symlinkRejected }
            if exclusive && (err == EWOULDBLOCK || err == EAGAIN) {
                throw SftpWorkingCopyError.locked
            }
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
        return fd
    }

    private func measureCurrentVersion(exclusive: Bool) throws -> SftpEditVersion {
        let fd = try openReadFD(exclusive: exclusive)
        defer { Darwin.close(fd) }
        return try hashAndOptionallyCopy(inFD: fd, outFD: -1)
    }

    private func captureSnapshot(to snapshotURL: URL) throws -> SftpEditVersion {
        let inFD = try openReadFD(exclusive: false)
        defer { Darwin.close(inFD) }

        let outFD = Darwin.open(snapshotURL.path, O_CREAT | O_EXCL | O_RDWR, 0o600)
        guard outFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var ok = false
        defer {
            Darwin.close(outFD)
            if !ok { _ = Darwin.unlink(snapshotURL.path) }
        }
        let version = try hashAndOptionallyCopy(inFD: inFD, outFD: outFD)
        ok = true
        return version
    }

    private func hashAndOptionallyCopy(inFD: Int32, outFD: Int32) throws -> SftpEditVersion {
        var st = stat()
        guard Darwin.fstat(inFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw SftpWorkingCopyError.transientChange
        }
        let expectedLength = Int64(st.st_size)
        var hasher = SHA256()
        let bufSize = max(1, Int(min(Int64(Self.maxBufferSize), max(1, expectedLength))))
        var buffer = [UInt8](repeating: 0, count: bufSize)

        var remaining = expectedLength
        while remaining > 0 {
            try Task.checkCancellation()
            let want = Int(min(Int64(bufSize), remaining))
            let n = Darwin.read(inFD, &buffer, want)
            if n > 0 {
                let slice = Data(buffer[0..<n])
                hasher.update(data: slice)
                if outFD >= 0 {
                    guard SftpAskpassWire.writeAll(fd: outFD, data: slice) else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
                remaining -= Int64(n)
            } else if n == 0 {
                throw SftpWorkingCopyError.transientChange
            } else if errno == EINTR {
                continue
            } else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        var stAfter = stat()
        guard Darwin.fstat(inFD, &stAfter) == 0, Int64(stAfter.st_size) == expectedLength else {
            throw SftpWorkingCopyError.transientChange
        }

        let hex = hasher.finalize().map { String(format: "%02X", $0) }.joined()
        return SftpEditVersion(length: expectedLength, sha256: hex)
    }

    private func verifyUnchanged(against snapshotURL: URL, expectedLength: Int64) throws {
        let liveFD = try openReadFD(exclusive: false)
        defer { Darwin.close(liveFD) }

        let snapFD = Darwin.open(snapshotURL.path, O_RDONLY | O_NOFOLLOW)
        guard snapFD >= 0 else {
            throw SftpWorkingCopyError.transientChange
        }
        defer { Darwin.close(snapFD) }

        var liveSt = stat()
        var snapSt = stat()
        guard Darwin.fstat(liveFD, &liveSt) == 0,
              Darwin.fstat(snapFD, &snapSt) == 0,
              Int64(liveSt.st_size) == expectedLength,
              Int64(snapSt.st_size) == expectedLength else {
            throw SftpWorkingCopyError.transientChange
        }

        let chunkLen = max(1, Int(min(Int64(Self.maxBufferSize), max(1, expectedLength))))
        var liveBuf = [UInt8](repeating: 0, count: chunkLen)
        var snapBuf = [UInt8](repeating: 0, count: chunkLen)

        var remaining = expectedLength
        while remaining > 0 {
            try Task.checkCancellation()
            let want = Int(min(Int64(chunkLen), remaining))
            guard readFull(fd: liveFD, into: &liveBuf, count: want),
                  readFull(fd: snapFD, into: &snapBuf, count: want) else {
                throw SftpWorkingCopyError.transientChange
            }
            if memcmp(liveBuf, snapBuf, want) != 0 {
                throw SftpWorkingCopyError.transientChange
            }
            remaining -= Int64(want)
        }

        var liveAfter = stat()
        guard Darwin.fstat(liveFD, &liveAfter) == 0, Int64(liveAfter.st_size) == expectedLength else {
            throw SftpWorkingCopyError.transientChange
        }
    }

    private func readFull(fd: Int32, into buf: inout [UInt8], count: Int) -> Bool {
        var offset = 0
        return buf.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            while offset < count {
                let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if n > 0 { offset += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
    }
}
