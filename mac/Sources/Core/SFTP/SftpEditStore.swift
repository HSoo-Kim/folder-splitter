import Foundation
import Darwin
import CryptoKit

// Exact 1:1 port of Windows `SftpEditStore.cs`.
// Streaming binary-transparent read and SHA-256 conflict-checked atomic POSIX write-back
// for both the built-in text editor and local-app Auto Save.

struct SftpEditConflictError: Error, LocalizedError, Equatable, Sendable {
    let message: String
    init(_ message: String = "The remote file has changed.") {
        self.message = message
    }
    var errorDescription: String? { message }
}

struct SftpEditVersion: Equatable, Hashable, Sendable {
    let length: Int64
    let sha256: String

    static func of(_ data: Data) -> SftpEditVersion {
        let hex = SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
        return SftpEditVersion(length: Int64(data.count), sha256: hex)
    }
}

enum SftpEditStore {
    static let chunkSize = 65536

    static func download(
        site: SftpSite,
        path: String,
        to destinationURL: URL,
        progress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> (version: SftpEditVersion, metadata: SftpRemoteMeta) {
        var lastReported = -1
        let report: (Int64, Int64) -> Void = { done, total in
            guard let progress else { return }
            let pct = computePercent(completed: done, total: total)
            if pct != lastReported {
                lastReported = pct
                progress(pct)
            }
        }

        let fd = Darwin.open(destinationURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var closed = false
        defer {
            if !closed { Darwin.close(fd) }
        }

        let result = try await readRemote(
            site: site,
            path: path,
            maxBytes: nil,
            onChunk: { chunk in
                guard SftpAskpassWire.writeAll(fd: fd, data: chunk) else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            },
            progress: report
        )
        let synced = Darwin.fsync(fd) == 0
        let closeOK = Darwin.close(fd) == 0
        closed = true
        guard synced && closeOK else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return result
    }

    static func read(
        site: SftpSite,
        path: String,
        maxBytes: Int = SftpEditText.maxBytes
    ) async throws -> (data: Data, stamp: SftpVersionStamp) {
        var collected = Data()
        let result = try await readRemote(
            site: site,
            path: path,
            maxBytes: Int64(maxBytes),
            onChunk: { chunk in
                collected.append(chunk)
            },
            progress: nil
        )
        let stamp = SftpVersionStamp(
            size: result.version.length,
            modifiedUTC: result.metadata.modifiedUTC,
            sha256Hex: result.version.sha256
        )
        return (collected, stamp)
    }

    /// Built-in text editor write-back with full SHA-256 baseline conflict detection.
    static func save(
        site: SftpSite,
        path: String,
        original: Data,
        updated: Data
    ) async throws -> SftpVersionStamp {
        try await saveData(
            site: site,
            path: path,
            originalVersion: SftpEditVersion.of(original),
            updatedData: updated,
            progress: nil
        )
    }

    static func saveData(
        site: SftpSite,
        path: String,
        originalVersion: SftpEditVersion,
        updatedData: Data,
        progress: (@Sendable (Bool, Int) -> Void)? = nil
    ) async throws -> SftpVersionStamp {
        let updatedVersion = SftpEditVersion.of(updatedData)
        var offset = 0
        return try await saveCore(
            site: site,
            path: path,
            original: originalVersion,
            updated: updatedVersion,
            readNextChunk: {
                guard offset < updatedData.count else { return nil }
                let end = min(offset + chunkSize, updatedData.count)
                let slice = Data(updatedData[offset..<end])
                offset = end
                return slice
            },
            progress: progress
        )
    }

    /// Streaming write-back from an immutable local snapshot file (used by `SftpAutoSave`).
    static func saveSnapshot(
        site: SftpSite,
        path: String,
        original: SftpEditVersion,
        snapshotURL: URL,
        updated: SftpEditVersion,
        progress: (@Sendable (Bool, Int) -> Void)? = nil
    ) async throws -> SftpVersionStamp {
        let fd = Darwin.open(snapshotURL.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, Int64(st.st_size) == updated.length else {
            throw SftpTransferError.io("The local snapshot changed.")
        }

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        return try await saveCore(
            site: site,
            path: path,
            original: original,
            updated: updated,
            readNextChunk: {
                while true {
                    let n = Darwin.read(fd, &buffer, chunkSize)
                    if n > 0 { return Data(buffer[0..<n]) }
                    if n == 0 { return nil }
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            },
            progress: progress
        )
    }

    private static func saveCore(
        site: SftpSite,
        path: String,
        original: SftpEditVersion,
        updated: SftpEditVersion,
        readNextChunk: @escaping () throws -> Data?,
        progress: (@Sendable (Bool, Int) -> Void)?
    ) async throws -> SftpVersionStamp {
        try validatePath(path)
        try Task.checkCancellation()

        var lastVerifying = false
        var lastPercent = -1
        let report: (Bool, Int) -> Void = { verifying, rawPct in
            guard let progress else { return }
            let pct = min(max(rawPct, 0), 100)
            if verifying == lastVerifying && pct <= lastPercent { return }
            lastVerifying = verifying
            lastPercent = pct
            progress(verifying, pct)
        }

        let tempPath = try SftpPath.join(SftpPath.parent(path), SftpTransfer.makeTempName())
        var ownsTemp = false

        do {
            let totalWork = updated.length + original.length

            // Phase 1: Preflight original size, create staged temp exclusively, preserve POSIX
            // permissions, stream upload, and verify staged temp (via remote `sha256sum` if available).
            var stagedMeta: SftpRemoteMeta? = try await site.use { client in
                try ensureConnected(site: site, client: client)
                let origMeta = try await inspectRegularFile(
                    client: client,
                    siteRoot: site.root,
                    path: path,
                    conflictOnMissing: true
                )
                guard origMeta.size == original.length else {
                    throw SftpEditConflictError("The remote file has changed.")
                }

                let handle = try await client.open(tempPath, flags: [.write, .creat, .excl])
                ownsTemp = true
                do {
                    do {
                        try await SftpTransfer.matchFilePermissions(client: client, original: path, copy: tempPath)
                    } catch let err as SftpProtocolError where err.isNotFound {
                        throw SftpEditConflictError("The remote file no longer exists.")
                    }

                    report(false, 0)
                    var uploaded: Int64 = 0
                    _ = try await client.writePipelined(
                        handle: handle,
                        chunkSize: chunkSize,
                        nextChunk: {
                            try Task.checkCancellation()
                            return try readNextChunk()
                        },
                        onAcknowledged: { acked in
                            uploaded += Int64(acked)
                            if uploaded < updated.length {
                                report(false, computePercent(completed: uploaded, total: updated.length))
                            }
                        }
                    )
                    try await client.close(handle)
                } catch {
                    try? await client.close(handle)
                    throw error
                }

                try ensureConnected(site: site, client: client)
                report(false, 100)
                report(true, 0)

                let meta = try await inspectRegularFile(client: client, siteRoot: site.root, path: tempPath)
                guard meta.size == updated.length else {
                    throw SftpTransferError.io("The staged temporary file has the wrong size.")
                }

                // Prefer server-side SHA-256 verification on the unique temp file first.
                if let digest = await site.tryServerHash(path: tempPath) {
                    guard digest == updated.sha256 else {
                        throw SftpTransferError.io("The staged temporary file did not match the saved content.")
                    }
                    report(true, computePercent(completed: updated.length, total: totalWork))
                    return meta
                }
                return nil
            }

            // Phase 2 (SFTP read-back fallback when remote `sha256sum` isn't available):
            if stagedMeta == nil {
                let verified = try await readRemote(
                    site: site,
                    path: tempPath,
                    maxBytes: updated.length,
                    onChunk: { _ in },
                    progress: { done, _ in
                        report(true, computePercent(completed: done, total: totalWork))
                    }
                )
                guard verified.version == updated else {
                    throw SftpTransferError.io("The staged temporary file did not match the saved content.")
                }
                stagedMeta = verified.metadata
            }

            // Phase 3: Verify original remote file AND atomically publish via `posix-rename@openssh.com`
            // in ONE single `site.use` turn (preventing intra-process lost updates).
            let publishedMeta: SftpRemoteMeta = try await site.use { client in
                try ensureConnected(site: site, client: client)
                try await verifyOriginalRemote(
                    site: site,
                    client: client,
                    path: path,
                    expected: original,
                    onProgress: { done in
                        report(true, computePercent(completed: updated.length + done, total: totalWork))
                    }
                )
                let currentStaged = try await inspectRegularFile(client: client, siteRoot: site.root, path: tempPath)
                guard currentStaged == stagedMeta else {
                    throw SftpTransferError.io("The staged temporary file changed before publish.")
                }
                try ensureConnected(site: site, client: client)
                // NEVER fall back to delete + rename!
                try await client.rename(from: tempPath, to: path, posix: true)
                ownsTemp = false
                return try await inspectRegularFile(client: client, siteRoot: site.root, path: path)
            }

            report(true, 100)
            return SftpVersionStamp(
                size: updated.length,
                modifiedUTC: publishedMeta.modifiedUTC,
                sha256Hex: updated.sha256
            )
        } catch {
            if ownsTemp {
                await SftpTransfer.cleanupRemoteTempFile(site: site, tempPath: tempPath)
            }
            throw error
        }
    }

    private static func readRemote(
        site: SftpSite,
        path: String,
        maxBytes: Int64?,
        onChunk: (Data) throws -> Void,
        progress: ((Int64, Int64) -> Void)?
    ) async throws -> (version: SftpEditVersion, metadata: SftpRemoteMeta) {
        try validatePath(path)

        var openHandle: SftpHandle? = nil
        do {
            let (handle, before): (SftpHandle, SftpRemoteMeta) = try await site.use { client in
                try ensureConnected(site: site, client: client)
                let meta = try await inspectRegularFile(client: client, siteRoot: site.root, path: path)
                if meta.size < 0 {
                    throw SftpTransferError.io("The remote file reported an invalid size.")
                }
                if let limit = maxBytes, meta.size > limit {
                    throw SftpTransferError.nonRetryable("File exceeds the \(limit)-byte edit limit.")
                }
                let h = try await client.open(path, flags: [.read])
                return (h, meta)
            }
            openHandle = handle

            let expected = before.size
            var hasher = SHA256()
            progress?(0, expected)

            var offset: Int64 = 0
            while offset < expected {
                let windowEnd = min(expected, offset + 1024 * 1024)
                try await site.use { client in
                    while offset < windowEnd {
                        try ensureConnected(site: site, client: client)
                        let toRead = UInt32(min(Int64(min(chunkSize, client.maxReadLength)), windowEnd - offset))
                        guard let chunk = try await client.read(handle: handle, offset: UInt64(offset), length: toRead),
                              !chunk.isEmpty else {
                            throw SftpTransferError.io("The remote file changed while it was being read.")
                        }
                        try onChunk(chunk)
                        hasher.update(data: chunk)
                        offset += Int64(chunk.count)
                        if offset < expected {
                            progress?(offset, expected)
                        }
                    }
                }
            }

            try await site.use { client in
                try ensureConnected(site: site, client: client)
                let extra = try await client.read(handle: handle, offset: UInt64(offset), length: 1)
                openHandle = nil
                try? await client.close(handle)
                if let extra, !extra.isEmpty {
                    throw SftpTransferError.io("The remote file grew while it was being read.")
                }
                do {
                    let after = try await inspectRegularFile(client: client, siteRoot: site.root, path: path)
                    guard after == before else {
                        throw SftpTransferError.io("The remote file changed while it was being read.")
                    }
                } catch let err as SftpProtocolError where err.isNotFound {
                    throw SftpTransferError.io("The remote file changed while it was being read.")
                }
            }

            progress?(expected, expected)
            let hex = hasher.finalize().map { String(format: "%02X", $0) }.joined()
            return (SftpEditVersion(length: offset, sha256: hex), before)
        } catch {
            if let h = openHandle {
                await SftpTransfer.cleanupRemoteHandle(site: site, handle: h)
            }
            throw error
        }
    }

    private static func verifyOriginalRemote(
        site: SftpSite,
        client: SftpClient,
        path: String,
        expected: SftpEditVersion,
        onProgress: (Int64) -> Void
    ) async throws {
        let before = try await inspectRegularFile(
            client: client,
            siteRoot: site.root,
            path: path,
            conflictOnMissing: true
        )
        guard before.size == expected.length else {
            throw SftpEditConflictError("The remote file has changed.")
        }

        let digest: String
        if let remoteHash = await site.tryServerHash(path: path) {
            digest = remoteHash
        } else {
            digest = try await readOriginalHash(
                site: site,
                client: client,
                path: path,
                length: expected.length,
                onProgress: onProgress
            )
        }
        try ensureConnected(site: site, client: client)
        let after = try await inspectRegularFile(
            client: client,
            siteRoot: site.root,
            path: path,
            conflictOnMissing: true
        )
        guard digest == expected.sha256 && after == before else {
            throw SftpEditConflictError("The remote file has changed.")
        }
    }

    private static func readOriginalHash(
        site: SftpSite,
        client: SftpClient,
        path: String,
        length: Int64,
        onProgress: (Int64) -> Void
    ) async throws -> String {
        var hasher = SHA256()
        let handle: SftpHandle
        do {
            handle = try await client.open(path, flags: [.read])
        } catch let err as SftpProtocolError where err.isNotFound {
            throw SftpEditConflictError("The remote file no longer exists.")
        }

        do {
            var done: Int64 = 0
            while done < length {
                try ensureConnected(site: site, client: client)
                let toRead = UInt32(min(Int64(min(chunkSize, client.maxReadLength)), length - done))
                guard let chunk = try await client.read(handle: handle, offset: UInt64(done), length: toRead),
                      !chunk.isEmpty else {
                    throw SftpEditConflictError("The remote file has changed.")
                }
                hasher.update(data: chunk)
                done += Int64(chunk.count)
                onProgress(done)
            }
            if let extra = try await client.read(handle: handle, offset: UInt64(done), length: 1), !extra.isEmpty {
                throw SftpEditConflictError("The remote file has changed.")
            }
            try? await client.close(handle)
            return hasher.finalize().map { String(format: "%02X", $0) }.joined()
        } catch {
            try? await client.close(handle)
            throw error
        }
    }

    private static func inspectRegularFile(
        client: SftpClient,
        siteRoot: String,
        path: String,
        conflictOnMissing: Bool = false
    ) async throws -> SftpRemoteMeta {
        let meta: SftpRemoteMeta
        do {
            meta = try await SftpFileOps.inspectRemotePathCore(client: client, siteRoot: siteRoot, path: path)
        } catch let err as SftpProtocolError where err.isNotFound && conflictOnMissing {
            throw SftpEditConflictError("The remote file no longer exists.")
        }
        guard meta.isRegularFile else {
            throw SftpTransferError.nonRetryable("Only regular files can be edited.")
        }
        return meta
    }

    private static func validatePath(_ path: String) throws {
        guard path.count >= 2,
              path.hasPrefix("/"),
              !path.contains("\\"),
              !path.unicodeScalars.contains(where: SftpPath.isControlScalar),
              (try? SftpPath.normalize(path)) == path,
              !SftpPath.inTrash(path) else {
            throw SftpTransferError.nonRetryable("Invalid or unsupported remote file path.")
        }
    }

    private static func ensureConnected(site: SftpSite, client: SftpClient) throws {
        try Task.checkCancellation()
        if site.transportLost || !client.isConnected {
            throw SftpProtocolError.connectionLost("The SFTP connection was lost.")
        }
    }

    private static func computePercent(completed: Int64, total: Int64) -> Int {
        if total <= 0 { return 100 }
        if completed <= 0 { return 0 }
        if completed >= total { return 100 }
        return Int((Double(completed) * 100.0 / Double(total)).rounded(.towardZero))
    }
}
