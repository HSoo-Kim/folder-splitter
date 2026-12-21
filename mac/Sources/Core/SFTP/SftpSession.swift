import Foundation
import Darwin
import CryptoKit

// OpenSSH transport, host key TOFU + fail-closed SHA-256 verification, ControlMaster
// multiplexing (`/tmp/fs-ssh-<uid>/<16-char-hash>`), and injectable exec runner for
// remote `sha256sum` and `catalog.py` live indexing.

// MARK: - Secondary SSH Exec Channel Abstraction

/// Streams stdin/stdout of a remote command channel (SSH exec or local test harness).
protocol SftpExecChannel: AnyObject, Sendable {
    var isConnected: Bool { get }
    func writeStdin(_ data: Data) throws
    func closeStdin()
    /// Blocks until up to `maxBytes` are available or EOF (returns empty Data on EOF).
    func readStdout(maxBytes: Int) throws -> Data
    /// Blocks until exactly `count` bytes are read; returns nil on clean EOF before first byte.
    func readStdoutExact(_ count: Int) throws -> Data?
    /// Waits for process completion and returns exit status.
    func waitForExit() -> Int32
    func terminate()
}

/// Opens independent secondary exec channels on an authenticated, host-key-pinned connection.
protocol SftpCommandRunning: AnyObject, Sendable {
    var isConnected: Bool { get }
    func openExec(command: String) throws -> any SftpExecChannel
    func close()
}

/// Process-backed exec channel (used by OpenSSH ControlMaster exec and local test runners).
final class SftpProcessExecChannel: SftpExecChannel, @unchecked Sendable {
    private let process: Process
    private let stdinFD: Int32
    private let stdoutFD: Int32
    private let lock = NSLock()
    private var stdinClosed = false
    private var stdoutClosed = false
    private var terminated = false

    init(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil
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

        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(inPipe[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(outPipe[0], F_SETFD, FD_CLOEXEC)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let environment { proc.environment = environment }
        if let currentDirectoryURL { proc.currentDirectoryURL = currentDirectoryURL }

        let childIn = FileHandle(fileDescriptor: inPipe[0], closeOnDealloc: true)
        let childOut = FileHandle(fileDescriptor: outPipe[1], closeOnDealloc: true)
        proc.standardInput = childIn
        proc.standardOutput = childOut
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            Darwin.close(inPipe[1])
            Darwin.close(outPipe[0])
            throw error
        }

        try? childIn.close()
        try? childOut.close()

        self.process = proc
        self.stdinFD = inPipe[1]
        self.stdoutFD = outPipe[0]
    }

    var isConnected: Bool {
        lock.lock()
        let active = !terminated && !stdoutClosed
        lock.unlock()
        return active && process.isRunning
    }

    func writeStdin(_ data: Data) throws {
        if data.isEmpty { return }
        lock.lock()
        let closed = stdinClosed || terminated
        lock.unlock()
        guard !closed else { throw SftpProtocolError.connectionLost("stdin closed") }

        var err: Int32 = 0
        let ok = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < data.count {
                let n = Darwin.write(stdinFD, base.advanced(by: offset), data.count - offset)
                if n > 0 { offset += n }
                else if n < 0 && errno == EINTR { continue }
                else { err = errno; return false }
            }
            return true
        }
        if !ok {
            throw SftpProtocolError.connectionLost(String(cString: strerror(err)))
        }
    }

    func closeStdin() {
        lock.lock()
        let shouldClose = !stdinClosed
        stdinClosed = true
        lock.unlock()
        if shouldClose {
            Darwin.close(stdinFD)
        }
    }

    func readStdout(maxBytes: Int) throws -> Data {
        guard maxBytes > 0 else { return Data() }
        var buf = Data(count: maxBytes)
        var err: Int32 = 0
        let count = buf.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            while true {
                let n = Darwin.read(stdoutFD, base, maxBytes)
                if n >= 0 { return n }
                if errno == EINTR { continue }
                err = errno
                return -1
            }
        }
        if count < 0 {
            throw SftpProtocolError.connectionLost(String(cString: strerror(err)))
        }
        if count == 0 { return Data() }
        return Data(buf.prefix(count))
    }

    func readStdoutExact(_ count: Int) throws -> Data? {
        if count == 0 { return Data() }
        var buf = Data(count: count)
        var offset = 0
        var err: Int32 = 0
        let eof = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            while offset < count {
                let n = Darwin.read(stdoutFD, base.advanced(by: offset), count - offset)
                if n > 0 { offset += n }
                else if n == 0 { return true }
                else if errno == EINTR { continue }
                else { err = errno; return true }
            }
            return false
        }
        if err != 0 {
            throw SftpProtocolError.connectionLost(String(cString: strerror(err)))
        }
        if eof {
            if offset == 0 { return nil }
            throw SftpProtocolError.connectionLost("Unexpected EOF on exec channel")
        }
        return buf
    }

    func waitForExit() -> Int32 {
        process.waitUntilExit()
        return process.terminationStatus
    }

    func terminate() {
        lock.lock()
        let wasTerminated = terminated
        terminated = true
        let closeIn = !stdinClosed
        stdinClosed = true
        let closeOut = !stdoutClosed
        stdoutClosed = true
        lock.unlock()

        if closeIn { Darwin.close(stdinFD) }
        if closeOut { Darwin.close(stdoutFD) }
        if !wasTerminated && process.isRunning {
            process.terminate()
        }
        DispatchQueue.global(qos: .utility).async { [proc = self.process] in
            proc.waitUntilExit()
        }
    }

    deinit {
        terminate()
    }
}

/// Secondary SSH exec runner multiplexing over an already-authenticated ControlMaster socket.
final class SftpOpenSshCommandRunner: SftpCommandRunning, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let user: String
    private let controlPath: String
    private let knownHostsPath: String
    private let lock = NSLock()
    private var closed = false

    init(host: String, port: Int, user: String, controlPath: String, knownHostsPath: String) {
        self.host = host
        self.port = port
        self.user = user
        self.controlPath = controlPath
        self.knownHostsPath = knownHostsPath
    }

    var isConnected: Bool {
        lock.lock()
        let active = !closed
        lock.unlock()
        return active && FileManager.default.fileExists(atPath: controlPath)
    }

    func openExec(command: String) throws -> any SftpExecChannel {
        guard isConnected else { throw SftpProtocolError.notConnected }
        let args: [String] = [
            "-T",
            "-e", "none",
            "-F", "/dev/null",
            "-p", String(port),
            "-l", user,
            "-o", "ControlMaster=no",
            "-o", "ControlPath=\(controlPath)",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "UserKnownHostsFile=\(knownHostsPath)",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=30",
            "--",
            host,
            command
        ]
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "SSH_AUTH_SOCK")
        return try SftpProcessExecChannel(executablePath: "/usr/bin/ssh", arguments: args, environment: env)
    }

    func close() {
        lock.lock()
        let alreadyClosed = closed
        closed = true
        lock.unlock()
        guard !alreadyClosed else { return }

        // Ask the ControlMaster to exit cleanly and remove ephemeral socket/known_hosts.
        let control = controlPath
        let host = self.host
        let port = self.port
        let user = self.user
        let known = knownHostsPath
        DispatchQueue.global(qos: .utility).async {
            if FileManager.default.fileExists(atPath: control) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                proc.arguments = [
                    "-F", "/dev/null",
                    "-p", String(port),
                    "-l", user,
                    "-S", control,
                    "-O", "exit",
                    "--",
                    host
                ]
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
                proc.waitUntilExit()
            }
            _ = Darwin.unlink(control)
            _ = Darwin.unlink(known)
        }
    }

    deinit {
        close()
    }
}

// MARK: - Host Key Scanning & Pinning (TOFU + Fail-Closed SHA-256)

struct SftpScannedHostKey: Equatable, Hashable, Sendable {
    let algorithm: String
    let fingerprint: String
    let knownHostsLine: String
}

enum SftpHostKeyVerifier {
    static let algorithmPreference: [String] = [
        "ssh-ed25519",
        "ecdsa-sha2-nistp256",
        "ecdsa-sha2-nistp384",
        "ecdsa-sha2-nistp521",
        "rsa-sha2-512",
        "rsa-sha2-256",
        "ssh-rsa"
    ]

    /// Computes exact OpenSSH `SHA256:<43-char-unpadded-base64>` fingerprint from raw host key wire bytes.
    static func sha256Fingerprint(ofKeyBlob blob: Data) -> String {
        let digest = SHA256.hash(data: blob)
        let b64 = Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:\(b64)"
    }

    /// Parses `ssh-keyscan` output lines (`<host> <algorithm> <base64-blob>`), computing SHA-256 fingerprints
    /// and validating via `ssh-keygen -lf -` when needed.
    static func parseKeyscanOutput(_ output: String) -> [SftpScannedHostKey] {
        var results: [SftpScannedHostKey] = []
        var seen = Set<String>()
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 3 else { continue }
            let algo = String(parts[1])
            let b64 = String(parts[2])
            guard let blob = Data(base64Encoded: b64), !blob.isEmpty else { continue }
            let fingerprint = sha256Fingerprint(ofKeyBlob: blob)
            guard SftpProfileValidation.isValidFingerprint(fingerprint) else { continue }
            if seen.insert(fingerprint).inserted {
                results.append(SftpScannedHostKey(
                    algorithm: algo,
                    fingerprint: fingerprint,
                    knownHostsLine: line
                ))
            }
        }
        return results
    }

    /// Runs `/usr/bin/ssh-keygen -lf -` on a single key line to cross-verify fingerprint formatting.
    static func verifyWithSshKeygen(keyLine: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        proc.arguments = ["-E", "sha256", "-lf", "-"]
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            inPipe.fileHandleForWriting.write(Data((keyLine + "\n").utf8))
            try? inPipe.fileHandleForWriting.close()
            let output = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let text = String(decoding: output, as: UTF8.self)
            for token in text.split(whereSeparator: \.isWhitespace) {
                let str = String(token)
                if str.hasPrefix("SHA256:"), SftpProfileValidation.isValidFingerprint(str) {
                    return str
                }
            }
            return nil
        } catch {
            return nil
        }
    }

    /// Runs `/usr/bin/ssh-keyscan` with a bounded timeout to obtain the server's advertised public keys.
    static func scanHostKeys(host: String, port: Int, timeoutSeconds: Int = 10) async throws -> [SftpScannedHostKey] {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keyscan")
                proc.arguments = ["-p", String(port), "-T", String(max(1, timeoutSeconds)), "--", host]
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                do {
                    try proc.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    let keys = parseKeyscanOutput(String(decoding: outData, as: UTF8.self))
                    if keys.isEmpty {
                        let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        cont.resume(throwing: SftpSessionError.hostKeyScanFailed(
                            msg.isEmpty ? "Could not retrieve host key from \(host):\(port)." : msg
                        ))
                    } else {
                        cont.resume(returning: keys)
                    }
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    static func preferredKey(from keys: [SftpScannedHostKey]) -> SftpScannedHostKey? {
        for algo in algorithmPreference {
            if let match = keys.first(where: { $0.algorithm == algo }) {
                return match
            }
        }
        return keys.first
    }

    /// Matches a pinned `SHA256:...` fingerprint in fixed time against scanned host keys.
    static func matchPinnedKey(expectedFingerprint: String, in keys: [SftpScannedHostKey]) -> SftpScannedHostKey? {
        for key in keys {
            if SftpSocketDirectory.fixedTimeEquals(expectedFingerprint, key.fingerprint) {
                return key
            }
        }
        return nil
    }
}

// MARK: - OpenSSH Session Connector

enum SftpSessionError: Error, LocalizedError, Equatable {
    case cancelled
    case hostKeyRejected
    case hostKeyMismatch(expected: String, received: String, algorithm: String, editRequested: Bool)
    case hostKeyScanFailed(String)
    case missingPrivateKey(String)
    case authenticationFailed(String)
    case invalidStartDirectory(String)
    case connectionFailed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return uiText("Cancel")
        case .hostKeyRejected:
            return "Host key was not trusted."
        case .hostKeyMismatch(let expected, let received, _, _):
            return "Host key mismatch. Expected \(expected), received \(received)."
        case .hostKeyScanFailed(let msg):
            return msg
        case .missingPrivateKey(let path):
            return "Private key file could not be found: \(path)"
        case .authenticationFailed(let msg):
            return msg.isEmpty ? "Authentication failed." : msg
        case .invalidStartDirectory(let msg):
            return msg
        case .connectionFailed(let msg):
            return msg
        }
    }
}

/// Builds OpenSSH CLI arguments and connects an `SftpSite` with zero credential persistence.
enum SftpSession {
    static let connectTimeoutSeconds = 30
    static let serverAliveIntervalSeconds = 30
    static let controlPersistSeconds = 300
    static let commandProbeTimeoutSeconds = 5

    /// Computes a short deterministic-prefix per-connection ControlPath under `/tmp/fs-ssh-<uid>/`
    /// (well below macOS's 104-byte Unix socket path limit).
    static func makeControlPath(alias: String, host: String, port: Int, user: String) throws -> String {
        let dir = try SftpSocketDirectory.ensureDirectory()
        let seed = "\(alias.lowercased())\0\(host.lowercased())\0\(port)\0\(user)\0\(UUID().uuidString)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hash16 = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(dir)/\(hash16)"
    }

    /// Builds the exact `/usr/bin/ssh` argument list enforcing Windows auth policy and host-key pinning.
    static func buildSshArguments(
        profile: SftpProfile,
        controlPath: String,
        knownHostsPath: String,
        hostKeyAlgorithm: String? = nil
    ) -> [String] {
        var args: [String] = [
            "-T",
            "-e", "none",
            "-F", "/dev/null",
            "-p", String(profile.port),
            "-l", profile.user,
            "-o", "StrictHostKeyChecking=yes",
            "-o", "UserKnownHostsFile=\(knownHostsPath)",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "UpdateHostKeys=no",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=\(controlPersistSeconds)",
            "-o", "ControlPath=\(controlPath)",
            "-o", "ServerAliveInterval=\(serverAliveIntervalSeconds)",
            "-o", "ServerAliveCountMax=3",
            "-o", "ConnectTimeout=\(connectTimeoutSeconds)",
            "-o", "BatchMode=no",
            "-o", "NumberOfPasswordPrompts=1"
        ]
        if let algo = hostKeyAlgorithm, !algo.isEmpty {
            let negotiated = (algo == "ssh-rsa") ? "rsa-sha2-512,rsa-sha2-256,ssh-rsa" : algo
            args.append(contentsOf: ["-o", "HostKeyAlgorithms=\(negotiated)"])
        }
        if !profile.keyFile.isEmpty {
            args.append(contentsOf: [
                "-o", "IdentityFile=\(profile.keyFile)",
                "-o", "IdentitiesOnly=yes",
                "-o", "IdentityAgent=none",
                "-o", "PubkeyAuthentication=yes",
                "-o", "PasswordAuthentication=no",
                "-o", "KbdInteractiveAuthentication=no"
            ])
        } else {
            args.append(contentsOf: [
                "-o", "PubkeyAuthentication=no",
                "-o", "IdentityAgent=none",
                "-o", "IdentitiesOnly=yes",
                "-o", "PasswordAuthentication=yes",
                "-o", "KbdInteractiveAuthentication=yes"
            ])
        }
        args.append(contentsOf: ["-s", "--", profile.host, "sftp"])
        return args
    }

    static func connect(
        profile: SftpProfile,
        promptSecret: @escaping @MainActor (SftpProfile, SftpSecretKind) async -> String?,
        verifyHostKey: @escaping @MainActor (SftpHostKeyChallenge) async -> SftpHostKeyDecision,
        scanHostKeys: (@Sendable (String, Int) async throws -> [SftpScannedHostKey])? = nil
    ) async throws -> SftpSite {
        if let validationError = SftpProfileValidation.validate(profile) {
            throw validationError
        }
        if !profile.keyFile.isEmpty && !FileManager.default.fileExists(atPath: profile.keyFile) {
            throw SftpSessionError.missingPrivateKey(profile.keyFile)
        }

        // Prompt secret upfront matching Windows `SftpConnector.ConnectAsync` (zero persistence).
        let secretKind: SftpSecretKind = profile.keyFile.isEmpty ? .password : .passphrase
        guard var secret = await promptSecret(profile, secretKind) else {
            throw SftpSessionError.cancelled
        }
        defer { secret = "" }

        // Pre-flight host key verification (TOFU on first connect, fail-closed on mismatch).
        let scanner = scanHostKeys ?? { host, port in
            try await SftpHostKeyVerifier.scanHostKeys(host: host, port: port)
        }
        let scannedKeys = try await scanner(profile.host, profile.port)
        guard let preferred = SftpHostKeyVerifier.preferredKey(from: scannedKeys) else {
            throw SftpSessionError.hostKeyScanFailed("No valid SSH host keys received.")
        }

        let matchedKey: SftpScannedHostKey
        if !profile.fingerprint.isEmpty {
            if let pinned = SftpHostKeyVerifier.matchPinnedKey(expectedFingerprint: profile.fingerprint, in: scannedKeys) {
                matchedKey = pinned
            } else {
                let challenge = SftpHostKeyChallenge(
                    alias: profile.alias,
                    host: profile.host,
                    port: profile.port,
                    algorithm: preferred.algorithm,
                    receivedFingerprint: preferred.fingerprint,
                    savedFingerprint: profile.fingerprint
                )
                let decision = await verifyHostKey(challenge)
                // Mismatch is ALWAYS blocked unconditionally regardless of decision.
                throw SftpSessionError.hostKeyMismatch(
                    expected: profile.fingerprint,
                    received: preferred.fingerprint,
                    algorithm: preferred.algorithm,
                    editRequested: decision == .editServer
                )
            }
        } else {
            // Cross-verify fingerprint with `ssh-keygen -lf -` when available.
            if let keygenFP = SftpHostKeyVerifier.verifyWithSshKeygen(keyLine: preferred.knownHostsLine),
               !SftpSocketDirectory.fixedTimeEquals(keygenFP, preferred.fingerprint) {
                throw SftpSessionError.hostKeyScanFailed("Host key fingerprint verification failed.")
            }
            let challenge = SftpHostKeyChallenge(
                alias: profile.alias,
                host: profile.host,
                port: profile.port,
                algorithm: preferred.algorithm,
                receivedFingerprint: preferred.fingerprint,
                savedFingerprint: nil
            )
            let decision = await verifyHostKey(challenge)
            guard decision == .trustAndConnect else {
                throw SftpSessionError.hostKeyRejected
            }
            matchedKey = preferred
        }

        // Write single pinned host key into an ephemeral 0600 known_hosts file.
        let dir = try SftpSocketDirectory.ensureDirectory()
        let knownHostsPath = "\(dir)/kh-\(SftpSocketDirectory.randomHex(bytes: 8))"
        let khFD = Darwin.open(knownHostsPath, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard khFD >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let khData = Data((matchedKey.knownHostsLine + "\n").utf8)
        let khWrote = SftpAskpassWire.writeAll(fd: khFD, data: khData)
        Darwin.close(khFD)
        guard khWrote else {
            _ = Darwin.unlink(knownHostsPath)
            throw SftpSessionError.connectionFailed("Failed to write temporary known_hosts file.")
        }

        let controlPath = try makeControlPath(
            alias: profile.alias,
            host: profile.host,
            port: profile.port,
            user: profile.user
        )

        // Create teardown runner up front so failed connects after ControlMaster startup
        // (e.g. failed `resolveStartPath`) cleanly send `-O exit` instead of leaking a 300s master.
        let runner = SftpOpenSshCommandRunner(
            host: profile.host,
            port: profile.port,
            user: profile.user,
            controlPath: controlPath,
            knownHostsPath: knownHostsPath
        )

        // One-shot askpass server that releases the in-memory secret at most once per connect.
        let secretBox = OneShotSecretBox(secret: secret)
        let askpass = try SftpAskpassServer { _ in
            secretBox.take()
        }
        defer {
            secretBox.wipe()
            askpass.stop()
        }

        let sshArgs = buildSshArguments(
            profile: profile,
            controlPath: controlPath,
            knownHostsPath: knownHostsPath,
            hostKeyAlgorithm: matchedKey.algorithm
        )
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "SSH_AUTH_SOCK")
        for (k, v) in askpass.environmentOverrides { env[k] = v }

        let transport: SftpProcessTransport
        do {
            transport = try SftpProcessTransport(
                executablePath: "/usr/bin/ssh",
                arguments: sshArgs,
                environment: env,
                captureStderr: true
            )
        } catch {
            runner.close()
            throw error
        }
        let client = SftpClient(transport: transport)
        var transferredOwnership = false
        defer {
            if !transferredOwnership {
                client.closeConnection()
                runner.close()
            }
        }

        do {
            try await client.initialize(timeoutSeconds: TimeInterval(connectTimeoutSeconds))
        } catch {
            let stderr = sanitizeMessage(transport.stderrSummary(), secret: secret)
            if stderr.lowercased().contains("permission denied")
                || stderr.lowercased().contains("authentication") {
                throw SftpSessionError.authenticationFailed(stderr)
            }
            if !stderr.isEmpty {
                throw SftpSessionError.connectionFailed(stderr)
            }
            throw sanitizeError(error, secret: secret)
        }

        let resolvedRoot = try await resolveStartPath(client: client, startPath: profile.startPath)

        var connectedProfile = profile
        connectedProfile.fingerprint = matchedKey.fingerprint

        let usableRunner: (any SftpCommandRunning)? = await probeCommandRunner(runner) ? runner : nil
        if usableRunner == nil {
            // Keep knownHostsPath/controlPath owned by a teardown runner on disconnect.
            // If exec isn't available on the server, we still want ControlMaster exit on disconnect.
            let site = SftpSite(
                profile: connectedProfile,
                client: client,
                root: resolvedRoot,
                commandRunner: nil,
                onCloseCleanup: { runner.close() }
            )
            transferredOwnership = true
            return site
        }

        let site = SftpSite(
            profile: connectedProfile,
            client: client,
            root: resolvedRoot,
            commandRunner: usableRunner,
            onCloseCleanup: { runner.close() }
        )
        transferredOwnership = true
        return site
    }

    /// Resolves `.` or an absolute start path via `SSH_FXP_REALPATH` and verifies it is a directory.
    static func resolveStartPath(client: SftpClient, startPath: String) async throws -> String {
        let target = startPath.isEmpty ? "." : startPath
        let resolved = try await client.realpath(target)
        guard !resolved.isEmpty,
              resolved.hasPrefix("/"),
              !resolved.unicodeScalars.contains(where: SftpPath.isControlScalar) else {
            throw SftpSessionError.invalidStartDirectory("Server returned an invalid start directory.")
        }
        let attrs = try await client.stat(resolved)
        guard attrs.isDirectory else {
            throw SftpSessionError.invalidStartDirectory("Start path is not a directory: \(resolved)")
        }
        return try SftpPath.normalize(resolved)
    }

    /// Best-effort 5-second probe to check if secondary SSH exec is usable on this server.
    private static func probeCommandRunner(_ runner: SftpOpenSshCommandRunner) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                guard let channel = try? runner.openExec(command: "true") else {
                    cont.resume(returning: false)
                    return
                }
                let doneLock = NSLock()
                var finished = false
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + .seconds(commandProbeTimeoutSeconds))
                timer.setEventHandler {
                    doneLock.lock()
                    let needCancel = !finished
                    doneLock.unlock()
                    if needCancel { channel.terminate() }
                }
                timer.resume()

                let status = channel.waitForExit()
                timer.cancel()
                doneLock.lock()
                finished = true
                doneLock.unlock()
                channel.terminate()
                cont.resume(returning: status == 0)
            }
        }
    }

    private static func sanitizeMessage(_ message: String, secret: String) -> String {
        guard !secret.isEmpty, message.contains(secret) else { return message }
        return message.replacingOccurrences(of: secret, with: "[redacted]")
    }

    private static func sanitizeError(_ error: Error, secret: String) -> Error {
        guard !secret.isEmpty else { return error }
        let desc = error.localizedDescription
        guard desc.contains(secret) else { return error }
        return SftpSessionError.connectionFailed(sanitizeMessage(desc, secret: secret))
    }

    private final class OneShotSecretBox: @unchecked Sendable {
        private let lock = NSLock()
        private var secret: String?

        init(secret: String) { self.secret = secret }

        func take() -> String? {
            lock.lock()
            defer { lock.unlock() }
            let value = secret
            secret = nil
            return value
        }

        func wipe() {
            lock.lock()
            secret = nil
            lock.unlock()
        }
    }
}
