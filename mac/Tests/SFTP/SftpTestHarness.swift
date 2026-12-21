import Foundation
import Darwin

/// Isolated sandbox harness spawning real `/usr/libexec/sftp-server` instances over pipes
/// for genuine end-to-end SFTP v3 integration testing with zero network or sshd daemon.
final class SftpTestSandbox: @unchecked Sendable {
    let baseURL: URL
    let remoteRootURL: URL
    let remoteRootPath: String
    let localDirURL: URL
    let sessionURL: URL

    private var sites: [SftpSite] = []

    init(name: String = "sftp-test") throws {
        let rawBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("fs-\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: rawBase, withIntermediateDirectories: true)

        // Canonicalize base path so macOS `/var` -> `/private/var` matches `sftp-server` REALPATH.
        guard let cReal = Darwin.realpath(rawBase.path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { free(cReal) }
        let canonicalBase = URL(fileURLWithPath: String(cString: cReal), isDirectory: true)

        let remoteRoot = canonicalBase.appendingPathComponent("remote", isDirectory: true)
        let localDir = canonicalBase.appendingPathComponent("local", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)

        self.baseURL = canonicalBase
        self.remoteRootURL = remoteRoot
        self.remoteRootPath = remoteRoot.path
        self.localDirURL = localDir
        self.sessionURL = canonicalBase.appendingPathComponent("session.json")
    }

    func openSite(
        alias: String = "TestSrv",
        rootURL: URL? = nil,
        indexEnabled: Bool = false,
        searchPaths: String = "",
        commandRunner: (any SftpCommandRunning)? = nil
    ) async throws -> (site: SftpSite, client: SftpClient) {
        let targetRoot = rootURL ?? remoteRootURL
        let transport = try SftpProcessTransport.localSftpServer(workingDirectory: targetRoot)
        let client = SftpClient(transport: transport)
        try await client.initialize(timeoutSeconds: 10)
        let resolvedRoot = try await SftpSession.resolveStartPath(client: client, startPath: targetRoot.path)
        let profile = SftpProfile(
            alias: alias,
            host: "127.0.0.1",
            port: 22,
            user: "tester",
            startPath: resolvedRoot,
            keyFile: "",
            fingerprint: "SHA256:" + String(Data(repeating: 0x42, count: 32).base64EncodedString().dropLast()),
            indexEnabled: indexEnabled,
            searchPaths: searchPaths
        )
        let site = SftpSite(profile: profile, client: client, root: resolvedRoot, commandRunner: commandRunner)
        sites.append(site)
        return (site, client)
    }

    func remotePath(_ relative: String) -> String {
        if relative.isEmpty { return remoteRootPath }
        let trimmed = relative.hasPrefix("/") ? String(relative.dropFirst()) : relative
        return remoteRootPath + "/" + trimmed
    }

    func writeRemoteFile(_ relative: String, data: Data, permissions: mode_t? = nil) throws -> String {
        let full = remotePath(relative)
        let url = URL(fileURLWithPath: full)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let permissions {
            _ = Darwin.chmod(full, permissions)
        }
        return full
    }

    func writeLocalFile(_ relative: String, data: Data, permissions: mode_t? = nil) throws -> String {
        let url = localDirURL.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let permissions {
            _ = Darwin.chmod(url.path, permissions)
        }
        return url.path
    }

    func cleanup() {
        for site in sites { site.dispose() }
        sites.removeAll()
        try? FileManager.default.removeItem(at: baseURL)
    }
}

/// Local `/bin/sh -c` command runner simulating a secondary SSH exec channel for testing
/// `SftpServerHash` and embedded `catalog.py` `FSC3` streaming without an sshd server.
final class LocalShCommandRunner: SftpCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var open = true
    private let pathOverride: String?

    init(pathOverride: String? = nil) {
        self.pathOverride = pathOverride
    }

    var isConnected: Bool { lock.withLock { open } }

    func openExec(command: String) throws -> any SftpExecChannel {
        guard isConnected else { throw SftpProtocolError.notConnected }
        var env = ProcessInfo.processInfo.environment
        if let pathOverride {
            env["PATH"] = pathOverride
        }
        return try SftpProcessExecChannel(
            executablePath: "/bin/sh",
            arguments: ["-c", command],
            environment: env
        )
    }

    func close() {
        lock.withLock { open = false }
    }
}

/// Thread-safe value box for Sendable closures in tests.
final class TestBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ value: Value) { self.storage = value }
    var value: Value {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

/// Finds a working `python3` binary on macOS for testing embedded `catalog.py`.
func findLocalPython3() -> String? {
    let candidates = [
        "/usr/bin/python3",
        "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
        "/Library/Frameworks/Python.framework/Versions/3.10/bin/python3",
        "/Library/Frameworks/Python.framework/Versions/3.11/bin/python3",
        "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3",
        "/opt/homebrew/bin/python3",
        "/usr/local/bin/python3"
    ]
    for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["-c", "import sys; assert sys.version_info >= (3, 7)"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        if (try? proc.run()) != nil {
            proc.waitUntilExit()
            if proc.terminationStatus == 0 { return path }
        }
    }
    return nil
}
