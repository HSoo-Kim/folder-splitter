import Foundation
import Darwin

// Pure Foundation binary SFTP v3 (draft-ietf-secsh-filexfer-02) packet codec and pipelined
// async client. Runs over any `SftpByteTransport` (production `/usr/bin/ssh -T -e none -s --`
// or direct `/usr/libexec/sftp-server` pipes in integration tests).

// MARK: - Protocol Constants & Types

enum SftpPacketType: UInt8, Sendable {
    case initialize = 1       // SSH_FXP_INIT
    case version = 2          // SSH_FXP_VERSION
    case open = 3             // SSH_FXP_OPEN
    case close = 4            // SSH_FXP_CLOSE
    case read = 5             // SSH_FXP_READ
    case write = 6            // SSH_FXP_WRITE
    case lstat = 7            // SSH_FXP_LSTAT
    case fstat = 8            // SSH_FXP_FSTAT
    case setstat = 9          // SSH_FXP_SETSTAT
    case fsetstat = 10        // SSH_FXP_FSETSTAT
    case opendir = 11         // SSH_FXP_OPENDIR
    case readdir = 12         // SSH_FXP_READDIR
    case remove = 13          // SSH_FXP_REMOVE
    case mkdir = 14           // SSH_FXP_MKDIR
    case rmdir = 15           // SSH_FXP_RMDIR
    case realpath = 16        // SSH_FXP_REALPATH
    case stat = 17            // SSH_FXP_STAT
    case rename = 18          // SSH_FXP_RENAME
    case readlink = 19        // SSH_FXP_READLINK
    case symlink = 20         // SSH_FXP_SYMLINK
    case status = 101         // SSH_FXP_STATUS
    case handle = 102         // SSH_FXP_HANDLE
    case data = 103           // SSH_FXP_DATA
    case name = 104           // SSH_FXP_NAME
    case attrs = 105          // SSH_FXP_ATTRS
    case extended = 200       // SSH_FXP_EXTENDED
    case extendedReply = 201  // SSH_FXP_EXTENDED_REPLY
}

enum SftpStatusCode: UInt32, Sendable, Equatable {
    case ok = 0
    case eof = 1
    case noSuchFile = 2
    case permissionDenied = 3
    case failure = 4
    case badMessage = 5
    case noConnection = 6
    case connectionLost = 7
    case opUnsupported = 8
    case unknown = 0xFFFF_FFFF

    init(rawCode: UInt32) {
        self = SftpStatusCode(rawValue: rawCode) ?? .unknown
    }
}

struct SftpOpenFlags: OptionSet, Sendable {
    let rawValue: UInt32
    static let read   = SftpOpenFlags(rawValue: 0x0000_0001)
    static let write  = SftpOpenFlags(rawValue: 0x0000_0002)
    static let append = SftpOpenFlags(rawValue: 0x0000_0004)
    static let creat  = SftpOpenFlags(rawValue: 0x0000_0008)
    static let trunc  = SftpOpenFlags(rawValue: 0x0000_0010)
    static let excl   = SftpOpenFlags(rawValue: 0x0000_0020)
}

struct SftpAttrFlags: OptionSet, Sendable {
    let rawValue: UInt32
    static let size        = SftpAttrFlags(rawValue: 0x0000_0001)
    static let uidgid      = SftpAttrFlags(rawValue: 0x0000_0002)
    static let permissions = SftpAttrFlags(rawValue: 0x0000_0004)
    static let acmodtime   = SftpAttrFlags(rawValue: 0x0000_0008)
    static let extended    = SftpAttrFlags(rawValue: 0x8000_0000)
}

struct SftpAttributes: Equatable, Hashable, Sendable {
    var size: UInt64?
    var uid: UInt32?
    var gid: UInt32?
    var permissions: UInt32?
    var atime: UInt32?
    var mtime: UInt32?

    init(
        size: UInt64? = nil,
        uid: UInt32? = nil,
        gid: UInt32? = nil,
        permissions: UInt32? = nil,
        atime: UInt32? = nil,
        mtime: UInt32? = nil
    ) {
        self.size = size
        self.uid = uid
        self.gid = gid
        self.permissions = permissions
        self.atime = atime
        self.mtime = mtime
    }

    var fileType: UInt32 { (permissions ?? 0) & 0o170000 }
    var isRegularFile: Bool { fileType == 0o100000 }
    var isDirectory: Bool { fileType == 0o040000 }
    var isSymbolicLink: Bool { fileType == 0o120000 }
    var isSpecialFile: Bool { !isRegularFile && !isDirectory && !isSymbolicLink }
    var permissionBits: UInt32? { permissions.map { $0 & 0o7777 } }
    var signedSize: Int64 { Int64(bitPattern: size ?? 0) }
    var modifiedUTC: Date { Date(timeIntervalSince1970: TimeInterval(mtime ?? 0)) }
}

struct SftpNameEntry: Equatable, Hashable, Sendable {
    let filename: String
    let longname: String
    let attrs: SftpAttributes
}

struct SftpStatVFS: Equatable, Sendable {
    let blockSize: UInt64
    let fragmentSize: UInt64
    let blocks: UInt64
    let blocksFree: UInt64
    let blocksAvailable: UInt64
    let files: UInt64
    let filesFree: UInt64
    let filesAvailable: UInt64
    let filesystemID: UInt64
    let flags: UInt64
    let maxNameLength: UInt64
}

struct SftpServerLimits: Equatable, Sendable {
    let maxPacketLength: UInt64
    let maxReadLength: UInt64
    let maxWriteLength: UInt64
    let maxOpenHandles: UInt64
}

struct SftpHandle: Hashable, Sendable {
    let raw: Data
}

enum SftpProtocolError: Error, LocalizedError, Equatable {
    case notConnected
    case connectionLost(String)
    case protocolViolation(String)
    case unexpectedPacket(UInt8)
    case status(SftpStatusCode, String)
    case timedOut

    var isNotFound: Bool {
        if case .status(.noSuchFile, _) = self { return true }
        return false
    }

    var isPermissionDenied: Bool {
        if case .status(.permissionDenied, _) = self { return true }
        return false
    }

    var isOpUnsupported: Bool {
        if case .status(.opUnsupported, _) = self { return true }
        return false
    }

    var isTransportError: Bool {
        switch self {
        case .notConnected, .connectionLost, .timedOut: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return uiText("The server connection was closed.")
        case .connectionLost(let detail):
            return detail.isEmpty ? uiText("The server connection was closed.") : detail
        case .protocolViolation(let msg):
            return "SFTP protocol error: \(msg)"
        case .unexpectedPacket(let type):
            return "Unexpected SFTP packet type: \(type)"
        case .status(let code, let message):
            switch code {
            case .noSuchFile:
                return message.isEmpty ? uiText("This server folder does not exist.") : message
            case .permissionDenied:
                return message.isEmpty ? uiText("Access denied on the server.") : message
            case .opUnsupported:
                return message.isEmpty ? uiText("The server does not support replacement. The target was not changed.") : message
            default:
                return message.isEmpty ? "SFTP error (\(code.rawValue))" : message
            }
        case .timedOut:
            return uiText("The server did not respond in time.")
        }
    }
}

// MARK: - Binary Packet Writer & Reader

struct SftpPacketWriter {
    private(set) var buffer = Data()

    init(capacity: Int = 128) {
        buffer.reserveCapacity(capacity)
    }

    mutating func writeUInt8(_ value: UInt8) {
        buffer.append(value)
    }

    mutating func writeUInt32(_ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { buffer.append(contentsOf: $0) }
    }

    mutating func writeUInt64(_ value: UInt64) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { buffer.append(contentsOf: $0) }
    }

    mutating func writeBytes(_ data: Data) {
        writeUInt32(UInt32(data.count))
        buffer.append(data)
    }

    mutating func writeString(_ string: String) {
        writeBytes(Data(string.utf8))
    }

    mutating func writeAttributes(_ attrs: SftpAttributes) {
        var flags: UInt32 = 0
        if attrs.size != nil { flags |= SftpAttrFlags.size.rawValue }
        if attrs.uid != nil && attrs.gid != nil { flags |= SftpAttrFlags.uidgid.rawValue }
        if attrs.permissions != nil { flags |= SftpAttrFlags.permissions.rawValue }
        if attrs.atime != nil && attrs.mtime != nil { flags |= SftpAttrFlags.acmodtime.rawValue }
        writeUInt32(flags)
        if let size = attrs.size { writeUInt64(size) }
        if let uid = attrs.uid, let gid = attrs.gid {
            writeUInt32(uid)
            writeUInt32(gid)
        }
        if let perms = attrs.permissions { writeUInt32(perms) }
        if let atime = attrs.atime, let mtime = attrs.mtime {
            writeUInt32(atime)
            writeUInt32(mtime)
        }
    }

    func framedPacket() -> Data {
        var frame = Data(capacity: 4 + buffer.count)
        var lengthBE = UInt32(buffer.count).bigEndian
        withUnsafeBytes(of: &lengthBE) { frame.append(contentsOf: $0) }
        frame.append(buffer)
        return frame
    }
}

struct SftpPacketReader {
    private let data: Data
    private(set) var offset: Int = 0

    init(_ data: Data) {
        self.data = data
    }

    var remaining: Int { data.count - offset }

    mutating func readUInt8() throws -> UInt8 {
        guard remaining >= 1 else { throw SftpProtocolError.protocolViolation("Truncated uint8") }
        let value = data[data.startIndex + offset]
        offset += 1
        return value
    }

    mutating func readUInt32() throws -> UInt32 {
        guard remaining >= 4 else { throw SftpProtocolError.protocolViolation("Truncated uint32") }
        let base = data.startIndex + offset
        let value = (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
        offset += 4
        return value
    }

    mutating func readUInt64() throws -> UInt64 {
        let hi = UInt64(try readUInt32())
        let lo = UInt64(try readUInt32())
        return (hi << 32) | lo
    }

    mutating func readBytes() throws -> Data {
        let length = Int(try readUInt32())
        guard length >= 0, remaining >= length else {
            throw SftpProtocolError.protocolViolation("Truncated byte string (\(length) bytes)")
        }
        let start = data.startIndex + offset
        let slice = Data(data[start..<(start + length)])
        offset += length
        return slice
    }

    mutating func readString() throws -> String {
        let bytes = try readBytes()
        return String(decoding: bytes, as: UTF8.self)
    }

    mutating func readAttributes() throws -> SftpAttributes {
        let flags = try readUInt32()
        var attrs = SftpAttributes()
        if (flags & SftpAttrFlags.size.rawValue) != 0 {
            attrs.size = try readUInt64()
        }
        if (flags & SftpAttrFlags.uidgid.rawValue) != 0 {
            attrs.uid = try readUInt32()
            attrs.gid = try readUInt32()
        }
        if (flags & SftpAttrFlags.permissions.rawValue) != 0 {
            attrs.permissions = try readUInt32()
        }
        if (flags & SftpAttrFlags.acmodtime.rawValue) != 0 {
            attrs.atime = try readUInt32()
            attrs.mtime = try readUInt32()
        }
        if (flags & SftpAttrFlags.extended.rawValue) != 0 {
            let extCount = try readUInt32()
            guard extCount <= 256 else {
                throw SftpProtocolError.protocolViolation("Too many extended attributes")
            }
            for _ in 0..<extCount {
                _ = try readBytes()
                _ = try readBytes()
            }
        }
        return attrs
    }

    mutating func readRemainingData() -> Data {
        let start = data.startIndex + offset
        let slice = Data(data[start..<data.endIndex])
        offset = data.count
        return slice
    }
}

// MARK: - Injectable Byte Transport

protocol SftpByteTransport: AnyObject, Sendable {
    var isOpen: Bool { get }
    /// Blocks until `count` bytes are read or EOF/error occurs. Returns nil on clean EOF.
    func readExact(_ count: Int) throws -> Data?
    /// Writes all bytes atomically (caller holds write lock).
    func writeAll(_ data: Data) throws
    /// Optional diagnostic stderr text captured from the underlying subprocess.
    func stderrSummary() -> String
    func close()
}

/// Process-backed byte transport for `/usr/bin/ssh -T -e none -s -- ... sftp` and
/// `/usr/libexec/sftp-server` (in integration tests).
final class SftpProcessTransport: SftpByteTransport, @unchecked Sendable {
    private let process: Process
    private let readFD: Int32
    private let writeFD: Int32
    private let stderrPipe: Pipe?
    private let stateLock = NSLock()
    private var closed = false
    private var stderrBuffer = Data()
    private let maxStderrBytes = 8192

    init(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        captureStderr: Bool = true
    ) throws {
        var inPipe: [Int32] = [-1, -1]
        var outPipe: [Int32] = [-1, -1]
        guard Darwin.pipe(&inPipe) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard Darwin.pipe(&outPipe) == 0 else {
            Darwin.close(inPipe[0]); Darwin.close(inPipe[1])
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        // Prevent SIGPIPE on closed child stdin.
        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(inPipe[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(outPipe[0], F_SETFD, FD_CLOEXEC)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let environment { proc.environment = environment }
        if let currentDirectoryURL { proc.currentDirectoryURL = currentDirectoryURL }

        let childStdin = FileHandle(fileDescriptor: inPipe[0], closeOnDealloc: true)
        let childStdout = FileHandle(fileDescriptor: outPipe[1], closeOnDealloc: true)
        proc.standardInput = childStdin
        proc.standardOutput = childStdout

        let errPipe: Pipe?
        if captureStderr {
            let p = Pipe()
            proc.standardError = p
            errPipe = p
        } else {
            proc.standardError = FileHandle.nullDevice
            errPipe = nil
        }

        self.process = proc
        self.writeFD = inPipe[1]
        self.readFD = outPipe[0]
        self.stderrPipe = errPipe

        if let errPipe {
            errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                self?.appendStderr(chunk)
            }
        }

        do {
            try proc.run()
        } catch {
            errPipe?.fileHandleForReading.readabilityHandler = nil
            Darwin.close(inPipe[1])
            Darwin.close(outPipe[0])
            throw error
        }

        // Parent closes child-side endpoints immediately so EOF is observed on exit.
        try? childStdin.close()
        try? childStdout.close()
    }

    /// Convenience factory for real local `/usr/libexec/sftp-server` integration tests.
    static func localSftpServer(workingDirectory: URL? = nil, extraArguments: [String] = []) throws -> SftpProcessTransport {
        try SftpProcessTransport(
            executablePath: "/usr/libexec/sftp-server",
            arguments: extraArguments,
            currentDirectoryURL: workingDirectory,
            captureStderr: true
        )
    }

    var isOpen: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !closed
    }

    private func appendStderr(_ chunk: Data) {
        stateLock.lock()
        stderrBuffer.append(chunk)
        if stderrBuffer.count > maxStderrBytes {
            stderrBuffer.removeFirst(stderrBuffer.count - maxStderrBytes)
        }
        stateLock.unlock()
    }

    func stderrSummary() -> String {
        stateLock.lock()
        let copy = stderrBuffer
        stateLock.unlock()
        return String(decoding: copy, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func readExact(_ count: Int) throws -> Data? {
        if count == 0 { return Data() }
        var data = Data(count: count)
        var offset = 0
        var errorCode: Int32 = 0
        let reachedEOF = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            while offset < count {
                let n = Darwin.read(readFD, base.advanced(by: offset), count - offset)
                if n > 0 {
                    offset += n
                } else if n == 0 {
                    return true
                } else if errno == EINTR {
                    continue
                } else {
                    errorCode = errno
                    return true
                }
            }
            return false
        }
        if errorCode != 0 {
            throw SftpProtocolError.connectionLost(String(cString: strerror(errorCode)))
        }
        if reachedEOF {
            if offset == 0 { return nil }
            throw SftpProtocolError.connectionLost(stderrSummary())
        }
        return data
    }

    func writeAll(_ data: Data) throws {
        if data.isEmpty { return }
        var errorCode: Int32 = 0
        let ok = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < data.count {
                let n = Darwin.write(writeFD, base.advanced(by: offset), data.count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    errorCode = errno
                    return false
                }
            }
            return true
        }
        if !ok {
            let detail = stderrSummary()
            let fallback = errorCode != 0 ? String(cString: strerror(errorCode)) : ""
            throw SftpProtocolError.connectionLost(detail.isEmpty ? fallback : detail)
        }
    }

    func close() {
        stateLock.lock()
        let alreadyClosed = closed
        closed = true
        stateLock.unlock()
        guard !alreadyClosed else { return }

        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        Darwin.close(writeFD)
        Darwin.close(readFD)
        if process.isRunning {
            process.terminate()
        }
        // Reap asynchronously so callers never block waiting for slow remote ssh teardown.
        DispatchQueue.global(qos: .utility).async { [proc = self.process] in
            proc.waitUntilExit()
        }
    }

    deinit {
        close()
    }
}

// MARK: - Pipelined Async SFTP v3 Client

struct SftpRawPacket: Sendable {
    let type: UInt8
    let payload: Data
}

final class SftpClient: @unchecked Sendable {
    static let maxIncomingPacketBytes: Int = 16 * 1024 * 1024
    static let defaultChunkSize: Int = 65536
    static let defaultPipelineDepth: Int = 8

    private let transport: any SftpByteTransport
    private let stateLock = NSLock()
    private let writeLock = NSLock()
    private var nextRequestID: UInt32 = 1
    private var pending: [UInt32: PendingSlot] = [:]
    private var initSlot: PendingSlot?
    private var connected = false
    private var closed = false
    private var disconnectHandler: (@Sendable () -> Void)?
    private var readerThread: Thread?

    private(set) var protocolVersion: UInt32 = 3
    private(set) var extensions: [String: String] = [:]
    private(set) var maxReadLength: Int = defaultChunkSize
    private(set) var maxWriteLength: Int = defaultChunkSize

    /// Optional override for testing servers that lack `posix-rename@openssh.com`.
    var simulateUnsupportedPosixRename: Bool = false

    private final class PendingSlot: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<SftpRawPacket, Error>?
        private var resolved = false

        init(_ continuation: CheckedContinuation<SftpRawPacket, Error>) {
            self.continuation = continuation
        }

        func resume(returning packet: SftpRawPacket) {
            lock.lock()
            guard !resolved, let cont = continuation else {
                lock.unlock()
                return
            }
            resolved = true
            continuation = nil
            lock.unlock()
            cont.resume(returning: packet)
        }

        func resume(throwing error: Error) {
            lock.lock()
            guard !resolved, let cont = continuation else {
                lock.unlock()
                return
            }
            resolved = true
            continuation = nil
            lock.unlock()
            cont.resume(throwing: error)
        }
    }

    init(transport: any SftpByteTransport) {
        self.transport = transport
    }

    var isConnected: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return connected && !closed && transport.isOpen
    }

    var supportsPosixRename: Bool {
        !simulateUnsupportedPosixRename && extensions["posix-rename@openssh.com"] != nil
    }

    var supportsStatVFS: Bool {
        extensions["statvfs@openssh.com"] != nil
    }

    var supportsCopyData: Bool {
        extensions["copy-data"] != nil
    }

    var supportsLimits: Bool {
        extensions["limits@openssh.com"] != nil
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable () -> Void) {
        stateLock.lock()
        disconnectHandler = handler
        let alreadyLost = closed
        stateLock.unlock()
        if alreadyLost { handler() }
    }

    /// Performs the SFTP v3 `SSH_FXP_INIT` / `SSH_FXP_VERSION` handshake and queries `limits@openssh.com` if advertised.
    func initialize(timeoutSeconds: TimeInterval = 30) async throws {
        startReader()

        var writer = SftpPacketWriter(capacity: 9)
        writer.writeUInt8(SftpPacketType.initialize.rawValue)
        writer.writeUInt32(3)
        let initFrame = writer.framedPacket()

        let packet: SftpRawPacket = try await withTimeout(seconds: timeoutSeconds) { [self] in
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    let slot = PendingSlot(cont)
                    let isClosed = self.stateLock.withLock { () -> Bool in
                        if self.closed { return true }
                        self.initSlot = slot
                        return false
                    }
                    if isClosed {
                        slot.resume(throwing: SftpProtocolError.notConnected)
                        return
                    }

                    do {
                        try self.sendFrame(initFrame)
                    } catch {
                        self.stateLock.withLock {
                            if self.initSlot === slot { self.initSlot = nil }
                        }
                        slot.resume(throwing: error)
                    }
                }
            } onCancel: {
                let slot = self.stateLock.withLock { () -> PendingSlot? in
                    let s = self.initSlot
                    self.initSlot = nil
                    return s
                }
                slot?.resume(throwing: CancellationError())
            }
        }

        guard packet.type == SftpPacketType.version.rawValue else {
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
        var reader = SftpPacketReader(packet.payload)
        let version = try reader.readUInt32()
        var exts: [String: String] = [:]
        while reader.remaining > 0 {
            let name = try reader.readString()
            let value = try reader.readString()
            exts[name] = value
        }

        stateLock.withLock {
            self.protocolVersion = version
            self.extensions = exts
            self.connected = true
        }

        // Best-effort OpenSSH limits query to tune chunk size safely.
        if supportsLimits, let serverLimits = try? await limits() {
            let readCap = serverLimits.maxReadLength > 0
                ? Int(min(serverLimits.maxReadLength, UInt64(262_144)))
                : Self.defaultChunkSize
            let writeCap = serverLimits.maxWriteLength > 0
                ? Int(min(serverLimits.maxWriteLength, UInt64(262_144)))
                : Self.defaultChunkSize
            stateLock.withLock {
                self.maxReadLength = max(16384, min(readCap, Self.defaultChunkSize))
                self.maxWriteLength = max(16384, min(writeCap, Self.defaultChunkSize))
            }
        }
    }

    private func startReader() {
        stateLock.lock()
        guard readerThread == nil else {
            stateLock.unlock()
            return
        }
        let thread = Thread { [weak self] in
            self?.readLoop()
        }
        thread.name = "SftpClientReader"
        readerThread = thread
        stateLock.unlock()
        thread.start()
    }

    private func readLoop() {
        var disconnectError: Error = SftpProtocolError.connectionLost("")
        do {
            while true {
                guard let header = try transport.readExact(4) else {
                    let detail = transport.stderrSummary()
                    disconnectError = SftpProtocolError.connectionLost(detail)
                    break
                }
                let length = Int(
                    (UInt32(header[0]) << 24)
                    | (UInt32(header[1]) << 16)
                    | (UInt32(header[2]) << 8)
                    | UInt32(header[3])
                )
                guard length >= 1, length <= Self.maxIncomingPacketBytes else {
                    disconnectError = SftpProtocolError.protocolViolation("Invalid packet length \(length)")
                    break
                }
                guard let body = try transport.readExact(length) else {
                    let detail = transport.stderrSummary()
                    disconnectError = SftpProtocolError.connectionLost(detail)
                    break
                }
                let type = body[body.startIndex]
                let payload = Data(body[(body.startIndex + 1)...])
                dispatchPacket(SftpRawPacket(type: type, payload: payload))
            }
        } catch {
            disconnectError = error
        }

        failAllPending(with: disconnectError)
    }

    private func dispatchPacket(_ packet: SftpRawPacket) {
        if packet.type == SftpPacketType.version.rawValue {
            stateLock.lock()
            let slot = initSlot
            initSlot = nil
            stateLock.unlock()
            slot?.resume(returning: packet)
            return
        }

        guard packet.payload.count >= 4 else { return }
        let base = packet.payload.startIndex
        let requestID = (UInt32(packet.payload[base]) << 24)
            | (UInt32(packet.payload[base + 1]) << 16)
            | (UInt32(packet.payload[base + 2]) << 8)
            | UInt32(packet.payload[base + 3])

        stateLock.lock()
        let slot = pending.removeValue(forKey: requestID)
        stateLock.unlock()

        let rest = Data(packet.payload[(base + 4)...])
        slot?.resume(returning: SftpRawPacket(type: packet.type, payload: rest))
    }

    private func failAllPending(with error: Error) {
        stateLock.lock()
        let wasConnected = connected
        connected = false
        closed = true
        let initPending = initSlot
        initSlot = nil
        let slots = Array(pending.values)
        pending.removeAll()
        let handler = disconnectHandler
        stateLock.unlock()

        initPending?.resume(throwing: error)
        for slot in slots {
            slot.resume(throwing: error)
        }
        if wasConnected {
            handler?()
        }
    }

    private func sendFrame(_ frame: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try transport.writeAll(frame)
    }

    private func allocateRequestID() -> UInt32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        let id = nextRequestID
        nextRequestID = nextRequestID &+ 1
        if nextRequestID == 0 { nextRequestID = 1 }
        return id
    }

    private func sendRequest(
        type: SftpPacketType,
        buildPayload: (inout SftpPacketWriter) -> Void
    ) async throws -> SftpRawPacket {
        try Task.checkCancellation()
        let requestID = allocateRequestID()
        var writer = SftpPacketWriter(capacity: 128)
        writer.writeUInt8(type.rawValue)
        writer.writeUInt32(requestID)
        buildPayload(&writer)
        let frame = writer.framedPacket()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let slot = PendingSlot(cont)
                let isReady = stateLock.withLock { () -> Bool in
                    guard connected && !closed else { return false }
                    pending[requestID] = slot
                    return true
                }
                guard isReady else {
                    slot.resume(throwing: SftpProtocolError.notConnected)
                    return
                }

                do {
                    try sendFrame(frame)
                } catch {
                    stateLock.withLock { _ = pending.removeValue(forKey: requestID) }
                    slot.resume(throwing: error)
                }
            }
        } onCancel: {
            let slot = stateLock.withLock { pending.removeValue(forKey: requestID) }
            slot?.resume(throwing: CancellationError())
        }
    }

    private func decodeStatus(_ payload: Data) throws -> (code: SftpStatusCode, message: String) {
        var reader = SftpPacketReader(payload)
        let rawCode = try reader.readUInt32()
        let message = reader.remaining >= 4 ? (try? reader.readString()) ?? "" : ""
        return (SftpStatusCode(rawCode: rawCode), message)
    }

    private func expectOK(_ packet: SftpRawPacket) throws {
        guard packet.type == SftpPacketType.status.rawValue else {
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
        let (code, message) = try decodeStatus(packet.payload)
        guard code == .ok else {
            throw SftpProtocolError.status(code, message)
        }
    }

    private func decodeNames(_ payload: Data) throws -> [SftpNameEntry] {
        var reader = SftpPacketReader(payload)
        let count = Int(try reader.readUInt32())
        guard count >= 0, count <= 1_000_000 else {
            throw SftpProtocolError.protocolViolation("Invalid NAME count \(count)")
        }
        var results: [SftpNameEntry] = []
        results.reserveCapacity(min(count, 4096))
        for _ in 0..<count {
            let filename = try reader.readString()
            let longname = try reader.readString()
            let attrs = try reader.readAttributes()
            results.append(SftpNameEntry(filename: filename, longname: longname, attrs: attrs))
        }
        return results
    }

    // MARK: - Standard SFTP v3 Operations

    func realpath(_ path: String) async throws -> String {
        let packet = try await sendRequest(type: .realpath) { $0.writeString(path) }
        switch packet.type {
        case SftpPacketType.name.rawValue:
            let names = try decodeNames(packet.payload)
            guard let first = names.first else {
                throw SftpProtocolError.protocolViolation("Empty REALPATH reply")
            }
            return first.filename
        case SftpPacketType.status.rawValue:
            let (code, msg) = try decodeStatus(packet.payload)
            throw SftpProtocolError.status(code, msg)
        default:
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
    }

    func stat(_ path: String) async throws -> SftpAttributes {
        let packet = try await sendRequest(type: .stat) { $0.writeString(path) }
        return try parseAttrsOrStatus(packet)
    }

    func lstat(_ path: String) async throws -> SftpAttributes {
        let packet = try await sendRequest(type: .lstat) { $0.writeString(path) }
        return try parseAttrsOrStatus(packet)
    }

    func fstat(_ handle: SftpHandle) async throws -> SftpAttributes {
        let packet = try await sendRequest(type: .fstat) { $0.writeBytes(handle.raw) }
        return try parseAttrsOrStatus(packet)
    }

    func setstat(_ path: String, attrs: SftpAttributes) async throws {
        let packet = try await sendRequest(type: .setstat) {
            $0.writeString(path)
            $0.writeAttributes(attrs)
        }
        try expectOK(packet)
    }

    func fsetstat(_ handle: SftpHandle, attrs: SftpAttributes) async throws {
        let packet = try await sendRequest(type: .fsetstat) {
            $0.writeBytes(handle.raw)
            $0.writeAttributes(attrs)
        }
        try expectOK(packet)
    }

    func readlink(_ path: String) async throws -> String {
        let packet = try await sendRequest(type: .readlink) { $0.writeString(path) }
        switch packet.type {
        case SftpPacketType.name.rawValue:
            let names = try decodeNames(packet.payload)
            guard let first = names.first else {
                throw SftpProtocolError.protocolViolation("Empty READLINK reply")
            }
            return first.filename
        case SftpPacketType.status.rawValue:
            let (code, msg) = try decodeStatus(packet.payload)
            throw SftpProtocolError.status(code, msg)
        default:
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
    }

    func openDir(_ path: String) async throws -> SftpHandle {
        let packet = try await sendRequest(type: .opendir) { $0.writeString(path) }
        return try parseHandleOrStatus(packet)
    }

    /// Returns `nil` on `SSH_FX_EOF`.
    func readDir(_ handle: SftpHandle) async throws -> [SftpNameEntry]? {
        let packet = try await sendRequest(type: .readdir) { $0.writeBytes(handle.raw) }
        switch packet.type {
        case SftpPacketType.name.rawValue:
            return try decodeNames(packet.payload)
        case SftpPacketType.status.rawValue:
            let (code, msg) = try decodeStatus(packet.payload)
            if code == .eof { return nil }
            throw SftpProtocolError.status(code, msg)
        default:
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
    }

    func open(_ path: String, flags: SftpOpenFlags, attrs: SftpAttributes = SftpAttributes()) async throws -> SftpHandle {
        let packet = try await sendRequest(type: .open) {
            $0.writeString(path)
            $0.writeUInt32(flags.rawValue)
            $0.writeAttributes(attrs)
        }
        return try parseHandleOrStatus(packet)
    }

    func close(_ handle: SftpHandle) async throws {
        let packet = try await sendRequest(type: .close) { $0.writeBytes(handle.raw) }
        try expectOK(packet)
    }

    /// Returns `nil` on `SSH_FX_EOF`.
    func read(handle: SftpHandle, offset: UInt64, length: UInt32) async throws -> Data? {
        let packet = try await sendRequest(type: .read) {
            $0.writeBytes(handle.raw)
            $0.writeUInt64(offset)
            $0.writeUInt32(length)
        }
        switch packet.type {
        case SftpPacketType.data.rawValue:
            var reader = SftpPacketReader(packet.payload)
            return try reader.readBytes()
        case SftpPacketType.status.rawValue:
            let (code, msg) = try decodeStatus(packet.payload)
            if code == .eof { return nil }
            throw SftpProtocolError.status(code, msg)
        default:
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
    }

    func write(handle: SftpHandle, offset: UInt64, data: Data) async throws {
        let packet = try await sendRequest(type: .write) {
            $0.writeBytes(handle.raw)
            $0.writeUInt64(offset)
            $0.writeBytes(data)
        }
        try expectOK(packet)
    }

    func mkdir(_ path: String, attrs: SftpAttributes = SftpAttributes()) async throws {
        let packet = try await sendRequest(type: .mkdir) {
            $0.writeString(path)
            $0.writeAttributes(attrs)
        }
        try expectOK(packet)
    }

    func rmdir(_ path: String) async throws {
        let packet = try await sendRequest(type: .rmdir) { $0.writeString(path) }
        try expectOK(packet)
    }

    func remove(_ path: String) async throws {
        let packet = try await sendRequest(type: .remove) { $0.writeString(path) }
        try expectOK(packet)
    }

    /// When `posix == true`, uses `posix-rename@openssh.com` strictly and NEVER falls back to delete+rename.
    /// When `posix == false`, uses standard SFTP v3 `SSH_FXP_RENAME` (no-replace).
    func rename(from oldPath: String, to newPath: String, posix: Bool) async throws {
        if posix {
            guard supportsPosixRename else {
                throw SftpProtocolError.status(.opUnsupported, "Server does not advertise posix-rename@openssh.com")
            }
            let packet = try await sendRequest(type: .extended) {
                $0.writeString("posix-rename@openssh.com")
                $0.writeString(oldPath)
                $0.writeString(newPath)
            }
            try expectOK(packet)
        } else {
            let packet = try await sendRequest(type: .rename) {
                $0.writeString(oldPath)
                $0.writeString(newPath)
            }
            try expectOK(packet)
        }
    }

    // MARK: - OpenSSH Extensions

    func statvfs(_ path: String) async throws -> SftpStatVFS {
        guard supportsStatVFS else {
            throw SftpProtocolError.status(.opUnsupported, "Server does not advertise statvfs@openssh.com")
        }
        let packet = try await sendRequest(type: .extended) {
            $0.writeString("statvfs@openssh.com")
            $0.writeString(path)
        }
        switch packet.type {
        case SftpPacketType.extendedReply.rawValue:
            var r = SftpPacketReader(packet.payload)
            return SftpStatVFS(
                blockSize: try r.readUInt64(),
                fragmentSize: try r.readUInt64(),
                blocks: try r.readUInt64(),
                blocksFree: try r.readUInt64(),
                blocksAvailable: try r.readUInt64(),
                files: try r.readUInt64(),
                filesFree: try r.readUInt64(),
                filesAvailable: try r.readUInt64(),
                filesystemID: try r.readUInt64(),
                flags: try r.readUInt64(),
                maxNameLength: try r.readUInt64()
            )
        case SftpPacketType.status.rawValue:
            let (code, msg) = try decodeStatus(packet.payload)
            throw SftpProtocolError.status(code, msg)
        default:
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
    }

    func copyData(
        from readHandle: SftpHandle,
        readOffset: UInt64,
        length: UInt64,
        to writeHandle: SftpHandle,
        writeOffset: UInt64
    ) async throws {
        guard supportsCopyData else {
            throw SftpProtocolError.status(.opUnsupported, "Server does not advertise copy-data")
        }
        let packet = try await sendRequest(type: .extended) {
            $0.writeString("copy-data")
            $0.writeBytes(readHandle.raw)
            $0.writeUInt64(readOffset)
            $0.writeUInt64(length)
            $0.writeBytes(writeHandle.raw)
            $0.writeUInt64(writeOffset)
        }
        try expectOK(packet)
    }

    func limits() async throws -> SftpServerLimits {
        guard supportsLimits else {
            throw SftpProtocolError.status(.opUnsupported, "Server does not advertise limits@openssh.com")
        }
        let packet = try await sendRequest(type: .extended) {
            $0.writeString("limits@openssh.com")
        }
        switch packet.type {
        case SftpPacketType.extendedReply.rawValue:
            var r = SftpPacketReader(packet.payload)
            return SftpServerLimits(
                maxPacketLength: try r.readUInt64(),
                maxReadLength: try r.readUInt64(),
                maxWriteLength: try r.readUInt64(),
                maxOpenHandles: try r.readUInt64()
            )
        case SftpPacketType.status.rawValue:
            let (code, msg) = try decodeStatus(packet.payload)
            throw SftpProtocolError.status(code, msg)
        default:
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
    }

    // MARK: - Convenience & Pipelined Helpers

    func exists(_ path: String) async throws -> Bool {
        do {
            _ = try await lstat(path)
            return true
        } catch let error as SftpProtocolError where error.isNotFound {
            return false
        }
    }

    func listDirectory(_ path: String) async throws -> [SftpNameEntry] {
        let handle = try await openDir(path)
        var entries: [SftpNameEntry] = []
        do {
            while let batch = try await readDir(handle) {
                try Task.checkCancellation()
                entries.append(contentsOf: batch)
            }
            try? await close(handle)
            return entries
        } catch {
            try? await close(handle)
            throw error
        }
    }

    /// Pipelined multi-in-flight `SSH_FXP_READ` streaming chunks in strict offset order.
    /// Correctly handles SFTP v3 short reads and honours Task cancellation.
    func readPipelined(
        handle: SftpHandle,
        totalLength: UInt64,
        chunkSize: Int? = nil,
        pipelineDepth: Int = defaultPipelineDepth,
        onChunk: (Data) async throws -> Void
    ) async throws -> UInt64 {
        let effectiveChunk = UInt64(max(4096, min(chunkSize ?? maxReadLength, maxReadLength)))
        let maxInFlight = max(1, pipelineDepth)

        var nextRequestOffset: UInt64 = 0
        var deliveredOffset: UInt64 = 0
        var eofSeen = false
        var tasks: [(offset: UInt64, expected: UInt32, task: Task<Data?, Error>)] = []
        tasks.reserveCapacity(maxInFlight)

        func enqueueMore() {
            while !eofSeen && tasks.count < maxInFlight && nextRequestOffset < totalLength {
                let offset = nextRequestOffset
                let remaining = totalLength - offset
                let len = UInt32(min(effectiveChunk, remaining))
                nextRequestOffset += UInt64(len)
                let task = Task<Data?, Error> { [self] in
                    try await self.read(handle: handle, offset: offset, length: len)
                }
                tasks.append((offset, len, task))
            }
        }

        defer {
            for entry in tasks { entry.task.cancel() }
        }

        enqueueMore()
        while !tasks.isEmpty {
            try Task.checkCancellation()
            let head = tasks.removeFirst()
            let data = try await head.task.value
            guard let data, !data.isEmpty else {
                eofSeen = true
                for entry in tasks { entry.task.cancel() }
                tasks.removeAll()
                break
            }

            try await onChunk(data)
            deliveredOffset += UInt64(data.count)

            // Handle valid SFTP v3 short read by synchronously filling the tail of this slice
            // before delivering later pipelined chunks so chunks stay strictly ordered.
            if data.count < Int(head.expected) {
                var subOffset = head.offset + UInt64(data.count)
                let sliceEnd = head.offset + UInt64(head.expected)
                while subOffset < sliceEnd {
                    try Task.checkCancellation()
                    let need = UInt32(sliceEnd - subOffset)
                    guard let tail = try await read(handle: handle, offset: subOffset, length: need), !tail.isEmpty else {
                        eofSeen = true
                        for entry in tasks { entry.task.cancel() }
                        tasks.removeAll()
                        return deliveredOffset
                    }
                    try await onChunk(tail)
                    subOffset += UInt64(tail.count)
                    deliveredOffset += UInt64(tail.count)
                }
            }
            enqueueMore()
        }
        return deliveredOffset
    }

    /// Pipelined multi-in-flight `SSH_FXP_WRITE` keeping up to `pipelineDepth` writes on the wire.
    func writePipelined(
        handle: SftpHandle,
        chunkSize: Int? = nil,
        pipelineDepth: Int = defaultPipelineDepth,
        nextChunk: () async throws -> Data?,
        onAcknowledged: (Int) async throws -> Void
    ) async throws -> UInt64 {
        let maxInFlight = max(1, pipelineDepth)
        var writeOffset: UInt64 = 0
        var inFlight: [(length: Int, task: Task<Void, Error>)] = []
        inFlight.reserveCapacity(maxInFlight)

        defer {
            for entry in inFlight { entry.task.cancel() }
        }

        while true {
            try Task.checkCancellation()
            guard let chunk = try await nextChunk(), !chunk.isEmpty else { break }

            // Split oversized chunk to respect server maxWriteLength.
            let step = max(4096, min(chunkSize ?? maxWriteLength, maxWriteLength))
            var cursor = 0
            while cursor < chunk.count {
                try Task.checkCancellation()
                let end = min(cursor + step, chunk.count)
                let slice = cursor == 0 && end == chunk.count ? chunk : Data(chunk[cursor..<end])
                let offset = writeOffset
                writeOffset += UInt64(slice.count)
                let task = Task<Void, Error> { [self] in
                    try await self.write(handle: handle, offset: offset, data: slice)
                }
                inFlight.append((slice.count, task))
                cursor = end

                if inFlight.count >= maxInFlight {
                    let oldest = inFlight.removeFirst()
                    try await oldest.task.value
                    try await onAcknowledged(oldest.length)
                }
            }
        }

        while !inFlight.isEmpty {
            let oldest = inFlight.removeFirst()
            try await oldest.task.value
            try await onAcknowledged(oldest.length)
        }
        return writeOffset
    }

    func closeConnection() {
        stateLock.lock()
        let wasClosed = closed
        closed = true
        connected = false
        let initPending = initSlot
        initSlot = nil
        let slots = Array(pending.values)
        pending.removeAll()
        stateLock.unlock()

        guard !wasClosed else { return }
        transport.close()
        initPending?.resume(throwing: SftpProtocolError.notConnected)
        for slot in slots {
            slot.resume(throwing: SftpProtocolError.notConnected)
        }
    }

    deinit {
        closeConnection()
    }

    private func parseAttrsOrStatus(_ packet: SftpRawPacket) throws -> SftpAttributes {
        switch packet.type {
        case SftpPacketType.attrs.rawValue:
            var reader = SftpPacketReader(packet.payload)
            return try reader.readAttributes()
        case SftpPacketType.status.rawValue:
            let (code, msg) = try decodeStatus(packet.payload)
            throw SftpProtocolError.status(code, msg)
        default:
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
    }

    private func parseHandleOrStatus(_ packet: SftpRawPacket) throws -> SftpHandle {
        switch packet.type {
        case SftpPacketType.handle.rawValue:
            var reader = SftpPacketReader(packet.payload)
            return SftpHandle(raw: try reader.readBytes())
        case SftpPacketType.status.rawValue:
            let (code, msg) = try decodeStatus(packet.payload)
            throw SftpProtocolError.status(code, msg)
        default:
            throw SftpProtocolError.unexpectedPacket(packet.type)
        }
    }
}

private func withTimeout<T: Sendable>(
    seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(max(0.05, seconds) * 1_000_000_000))
            throw SftpProtocolError.timedOut
        }
        guard let result = try await group.next() else {
            throw SftpProtocolError.timedOut
        }
        group.cancelAll()
        return result
    }
}
