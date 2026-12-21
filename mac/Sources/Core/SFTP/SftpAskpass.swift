import Foundation
import Darwin
import CryptoKit

// Per-attempt Unix domain socket askpass server for OpenSSH (`SSH_ASKPASS_REQUIRE=force`).
// Secrets stay strictly in RAM for a single connect attempt and are never written to disk,
// argv, environment variables, or Keychain.

enum SftpSocketDirectory {
    /// Short, user-private directory under `/tmp` that stays well below macOS's 104-byte
    /// `sockaddr_un.sun_path` limit (e.g., `/tmp/fs-ssh-501/<16hex>` = 32 bytes).
    static func ensureDirectory() throws -> String {
        let uid = getuid()
        let path = "/tmp/fs-ssh-\(uid)"
        if mkdir(path, 0o700) != 0 && errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var st = stat()
        guard lstat(path, &st) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        guard isDir, st.st_uid == uid else {
            throw SftpAskpassError.unsafeSocketDirectory(path)
        }
        if (st.st_mode & 0o777) != 0o700 {
            guard chmod(path, 0o700) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        return path
    }

    static func randomHex(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            bytes[i] = UInt8.random(in: 0...255)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func fixedTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhs.count {
            diff |= lhs[lhs.startIndex + i] ^ rhs[rhs.startIndex + i]
        }
        return diff == 0
    }

    static func fixedTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        fixedTimeEquals(Data(lhs.utf8), Data(rhs.utf8))
    }
}

enum SftpAskpassError: Error, LocalizedError, Equatable {
    case unsafeSocketDirectory(String)
    case socketPathTooLong(String)
    case bindFailed(Int32)
    case connectFailed(Int32)
    case protocolError

    var errorDescription: String? {
        switch self {
        case .unsafeSocketDirectory(let path):
            return "SSH socket directory is unsafe: \(path)"
        case .socketPathTooLong(let path):
            return "SSH socket path exceeds 104-byte limit: \(path)"
        case .bindFailed(let code):
            return "Failed to bind askpass socket (errno \(code))."
        case .connectFailed(let code):
            return "Failed to connect to askpass socket (errno \(code))."
        case .protocolError:
            return "Invalid askpass IPC message."
        }
    }
}

/// Wire protocol shared verbatim with `main.swift`'s early `--ssh-askpass` handler.
/// Request:  `[uint32 BE tokenLen][token][uint32 BE promptLen][prompt]`
/// Response: `[uint8 ok (1=secret, 0=cancel)]` + (if ok) `[uint32 BE secretLen][secret]`
enum SftpAskpassWire {
    static let maxTokenBytes = 256
    static let maxPromptBytes = 4096
    static let maxSecretBytes = 65536

    static func readExact(fd: Int32, count: Int) -> Data? {
        guard count >= 0 else { return nil }
        if count == 0 { return Data() }
        var data = Data(count: count)
        var offset = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while offset < count {
                let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        return ok ? data : nil
    }

    static func writeAll(fd: Int32, data: Data) -> Bool {
        if data.isEmpty { return true }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < data.count {
                let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    static func readUInt32(fd: Int32) -> UInt32? {
        guard let bytes = readExact(fd: fd, count: 4) else { return nil }
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    static func encodeUInt32(_ value: UInt32) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    /// Client helper used both by tests and matching `main.swift` verbatim.
    static func requestSecret(socketPath: String, token: String, prompt: String) throws -> String? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SftpAskpassError.connectFailed(errno) }
        defer { Darwin.close(fd) }
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathUTF8 = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathUTF8.count < maxLen else {
            throw SftpAskpassError.socketPathTooLong(socketPath)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<pathUTF8.count { buf[i] = pathUTF8[i] }
            buf[pathUTF8.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, addrLen)
            }
        }
        guard connected == 0 else { throw SftpAskpassError.connectFailed(errno) }

        let tokenData = Data(token.utf8)
        let promptData = Data(prompt.utf8)
        var payload = Data()
        payload.append(encodeUInt32(UInt32(tokenData.count)))
        payload.append(tokenData)
        payload.append(encodeUInt32(UInt32(promptData.count)))
        payload.append(promptData)
        guard writeAll(fd: fd, data: payload) else {
            throw SftpAskpassError.protocolError
        }

        guard let statusByte = readExact(fd: fd, count: 1)?.first else {
            throw SftpAskpassError.protocolError
        }
        guard statusByte == 1 else { return nil }
        guard let secretLen = readUInt32(fd: fd), Int(secretLen) <= maxSecretBytes,
              let secretData = readExact(fd: fd, count: Int(secretLen)),
              let secret = String(data: secretData, encoding: .utf8) else {
            throw SftpAskpassError.protocolError
        }
        return secret
    }
}

/// Ephemeral Unix socket askpass server + `0700` wrapper script for one SSH connect attempt.
final class SftpAskpassServer: @unchecked Sendable {
    let socketPath: String
    let token: String
    let wrapperScriptPath: String

    private let listenFD: Int32
    private let lock = NSLock()
    private var stopped = false
    private let handler: @Sendable (String) -> String?
    private var acceptThread: Thread?

    /// Creates and starts an askpass server listening on a `0600` socket inside `/tmp/fs-ssh-<uid>`.
    /// `executablePath` defaults to the running binary (`--ssh-askpass` in `main.swift`).
    init(
        executablePath: String? = Bundle.main.executablePath,
        handler: @escaping @Sendable (String) -> String?
    ) throws {
        let dir = try SftpSocketDirectory.ensureDirectory()
        let id = SftpSocketDirectory.randomHex(bytes: 8)
        let sockPath = "\(dir)/ap-\(id).sock"
        let scriptPath = "\(dir)/ap-\(id).sh"
        let tok = SftpSocketDirectory.randomHex(bytes: 32)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SftpAskpassError.bindFailed(errno) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = Array(sockPath.utf8)
        guard utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            throw SftpAskpassError.socketPathTooLong(sockPath)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<utf8.count { buf[i] = utf8[i] }
            buf[utf8.count] = 0
        }

        _ = Darwin.unlink(sockPath)
        // Parent directory `/tmp/fs-ssh-<uid>` is already mode 0700 (owner-only), so we
        // never mutate process-global `umask` (which would race with other threads' mkdir/open).
        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw SftpAskpassError.bindFailed(err)
        }
        _ = chmod(sockPath, 0o600)

        guard Darwin.listen(fd, 4) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(sockPath)
            throw SftpAskpassError.bindFailed(err)
        }

        // Write a tiny mode-0700 wrapper script that passes `--ssh-askpass` to the app binary.
        let escapedExec = (executablePath ?? "/usr/bin/false").replacingOccurrences(of: "'", with: "'\\''")
        let script = "#!/bin/sh\nexec '\(escapedExec)' --ssh-askpass \"$@\"\n"
        let scriptFD = Darwin.open(scriptPath, O_CREAT | O_EXCL | O_WRONLY, 0o700)
        guard scriptFD >= 0 else {
            let err = errno
            Darwin.close(fd)
            _ = Darwin.unlink(sockPath)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
        let wrote = SftpAskpassWire.writeAll(fd: scriptFD, data: Data(script.utf8))
        Darwin.close(scriptFD)
        guard wrote else {
            Darwin.close(fd)
            _ = Darwin.unlink(sockPath)
            _ = Darwin.unlink(scriptPath)
            throw SftpAskpassError.protocolError
        }
        _ = chmod(scriptPath, 0o700)

        self.socketPath = sockPath
        self.token = tok
        self.wrapperScriptPath = scriptPath
        self.listenFD = fd
        self.handler = handler

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "SftpAskpassServer"
        self.acceptThread = thread
        thread.start()
    }

    var environmentOverrides: [String: String] {
        [
            "SSH_ASKPASS": wrapperScriptPath,
            "SSH_ASKPASS_REQUIRE": "force",
            "FS_ASKPASS_SOCK": socketPath,
            "FS_ASKPASS_TOKEN": token
        ]
    }

    private func acceptLoop() {
        let myUID = getuid()
        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFD, sa, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            handleClient(fd: clientFD, expectedUID: myUID)
            Darwin.close(clientFD)
        }
    }

    private func handleClient(fd: Int32, expectedUID: uid_t) {
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == expectedUID else {
            _ = SftpAskpassWire.writeAll(fd: fd, data: Data([0]))
            return
        }

        guard let tokenLen = SftpAskpassWire.readUInt32(fd: fd),
              Int(tokenLen) <= SftpAskpassWire.maxTokenBytes,
              let tokenData = SftpAskpassWire.readExact(fd: fd, count: Int(tokenLen)),
              let promptLen = SftpAskpassWire.readUInt32(fd: fd),
              Int(promptLen) <= SftpAskpassWire.maxPromptBytes,
              let promptData = SftpAskpassWire.readExact(fd: fd, count: Int(promptLen)) else {
            _ = SftpAskpassWire.writeAll(fd: fd, data: Data([0]))
            return
        }

        guard SftpSocketDirectory.fixedTimeEquals(tokenData, Data(token.utf8)),
              let prompt = String(data: promptData, encoding: .utf8) else {
            _ = SftpAskpassWire.writeAll(fd: fd, data: Data([0]))
            return
        }

        if let secret = handler(prompt) {
            let secretBytes = Data(secret.utf8)
            var response = Data(capacity: 5 + secretBytes.count)
            response.append(1)
            response.append(SftpAskpassWire.encodeUInt32(UInt32(secretBytes.count)))
            response.append(secretBytes)
            _ = SftpAskpassWire.writeAll(fd: fd, data: response)
        } else {
            _ = SftpAskpassWire.writeAll(fd: fd, data: Data([0]))
        }
    }

    func stop() {
        lock.lock()
        let wasStopped = stopped
        stopped = true
        lock.unlock()
        guard !wasStopped else { return }

        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
        _ = Darwin.unlink(socketPath)
        _ = Darwin.unlink(wrapperScriptPath)
    }

    deinit {
        stop()
    }
}
