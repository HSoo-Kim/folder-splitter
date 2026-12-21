import Foundation
import Darwin
import CryptoKit
import Testing

struct SftpProtocolAndSessionTests {

    // MARK: - 1. Binary SFTP v3 Protocol & OpenSSH Extensions against real /usr/libexec/sftp-server

    @Test func binaryProtocolAllOperationsAndOpenSshExtensions() async throws {
        let sandbox = try SftpTestSandbox(name: "proto")
        defer { sandbox.cleanup() }

        let (_, client) = try await sandbox.openSite()
        #expect(client.isConnected)
        #expect(client.protocolVersion == 3)
        #expect(client.supportsPosixRename)
        #expect(client.supportsStatVFS)
        #expect(client.supportsCopyData)
        #expect(client.supportsLimits)

        // limits@openssh.com & statvfs@openssh.com
        let limits = try await client.limits()
        #expect(limits.maxPacketLength > 0)
        #expect(limits.maxReadLength > 0)
        #expect(limits.maxWriteLength > 0)

        let vfs = try await client.statvfs(sandbox.remoteRootPath)
        #expect(vfs.blockSize > 0)
        #expect(vfs.maxNameLength >= 255)

        // MKDIR, REALPATH, STAT, LSTAT, SETSTAT
        let dirPath = sandbox.remotePath("한글 폴더 #1 100%")
        try await client.mkdir(dirPath)
        let resolved = try await client.realpath(dirPath)
        #expect(resolved == dirPath)

        try await client.setstat(dirPath, attrs: SftpAttributes(permissions: 0o750))
        let dirAttrs = try await client.lstat(dirPath)
        #expect(dirAttrs.isDirectory)
        #expect(!dirAttrs.isSymbolicLink)
        #expect(dirAttrs.permissionBits == 0o750)

        // OPEN, pipelined WRITE (>512 KB), FSTAT, FSETSTAT, pipelined READ, CLOSE
        var payload = Data(count: 600_000)
        for i in 0..<payload.count {
            payload[i] = UInt8((i &* 31 &+ 17) & 0xFF)
        }
        let expectedDigest = SHA256.hash(data: payload)

        let filePath = dirPath + "/binary data.bin"
        let wHandle = try await client.open(filePath, flags: [.write, .creat, .excl])
        var writeCursor = 0
        var totalAcked = 0
        let written = try await client.writePipelined(
            handle: wHandle,
            chunkSize: 65536,
            pipelineDepth: 8,
            nextChunk: {
                guard writeCursor < payload.count else { return nil }
                let end = min(writeCursor + 65536, payload.count)
                let slice = Data(payload[writeCursor..<end])
                writeCursor = end
                return slice
            },
            onAcknowledged: { acked in
                totalAcked += acked
            }
        )
        #expect(Int(written) == payload.count)
        #expect(totalAcked == payload.count)

        let fstatAttrs = try await client.fstat(wHandle)
        #expect(fstatAttrs.isRegularFile)
        #expect(fstatAttrs.signedSize == Int64(payload.count))
        try await client.fsetstat(wHandle, attrs: SftpAttributes(permissions: 0o640))
        try await client.close(wHandle)

        let statAfter = try await client.stat(filePath)
        #expect(statAfter.permissionBits == 0o640)

        let rHandle = try await client.open(filePath, flags: [.read])
        var received = Data()
        let readBytes = try await client.readPipelined(
            handle: rHandle,
            totalLength: UInt64(payload.count),
            chunkSize: 65536,
            pipelineDepth: 8
        ) { chunk in
            received.append(chunk)
        }
        try await client.close(rHandle)
        #expect(Int(readBytes) == payload.count)
        #expect(SHA256.hash(data: received) == expectedDigest)

        // copy-data OpenSSH extension
        let copyPath = dirPath + "/server-copy.bin"
        let srcH = try await client.open(filePath, flags: [.read])
        let dstH = try await client.open(copyPath, flags: [.write, .creat, .excl])
        try await client.copyData(from: srcH, readOffset: 0, length: UInt64(payload.count), to: dstH, writeOffset: 0)
        try await client.close(srcH)
        try await client.close(dstH)
        let copiedData = try Data(contentsOf: URL(fileURLWithPath: copyPath))
        #expect(copiedData == payload)

        // READLINK & LSTAT on a real symlink
        let linkPath = dirPath + "/sym-link"
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: filePath)
        let linkAttrs = try await client.lstat(linkPath)
        #expect(linkAttrs.isSymbolicLink)
        let target = try await client.readlink(linkPath)
        #expect(target == filePath)

        // OPENDIR / READDIR
        let listedNames = Set((try await client.listDirectory(dirPath)).map(\.filename))
        #expect(listedNames.contains("binary data.bin"))
        #expect(listedNames.contains("server-copy.bin"))
        #expect(listedNames.contains("sym-link"))

        // Non-overwriting RENAME vs atomic posix-rename@openssh.com
        await #expect(throws: SftpProtocolError.self) {
            try await client.rename(from: copyPath, to: filePath, posix: false)
        }
        try await client.rename(from: copyPath, to: filePath, posix: true)
        #expect(try await !client.exists(copyPath))
        #expect(try await client.exists(filePath))

        // REMOVE & RMDIR
        try await client.remove(linkPath)
        try await client.remove(filePath)
        try await client.rmdir(dirPath)
        #expect(try await !client.exists(dirPath))
    }

    // MARK: - 2. Askpass IPC, ControlPath & SSH Argument Policy

    @Test func askpassUnixSocketProtocolAndPermissions() throws {
        let receivedPrompt = TestBox<String?>(nil)
        let server = try SftpAskpassServer { prompt in
            receivedPrompt.value = prompt
            return "s3cr3t-p@ss!"
        }
        defer { server.stop() }

        // Socket path stays well under macOS 104-byte sun_path limit.
        #expect(server.socketPath.utf8.count < 104)
        #expect(server.socketPath.hasPrefix("/tmp/fs-ssh-\(getuid())/"))

        var dirSt = stat()
        let dirPath = (server.socketPath as NSString).deletingLastPathComponent
        #expect(Darwin.lstat(dirPath, &dirSt) == 0)
        #expect((dirSt.st_mode & 0o777) == 0o700)

        var sockSt = stat()
        #expect(Darwin.lstat(server.socketPath, &sockSt) == 0)
        #expect((sockSt.st_mode & 0o777) == 0o600)

        var scriptSt = stat()
        #expect(Darwin.lstat(server.wrapperScriptPath, &scriptSt) == 0)
        #expect((scriptSt.st_mode & 0o777) == 0o700)

        // Valid token delivers secret and forwards prompt.
        let secret = try SftpAskpassWire.requestSecret(
            socketPath: server.socketPath,
            token: server.token,
            prompt: "alice@example.com's password:"
        )
        #expect(secret == "s3cr3t-p@ss!")
        #expect(receivedPrompt.value == "alice@example.com's password:")

        // Wrong token is rejected cleanly.
        let denied = try SftpAskpassWire.requestSecret(
            socketPath: server.socketPath,
            token: "wrong-token",
            prompt: "password:"
        )
        #expect(denied == nil)
    }

    @Test func controlPathAndOpenSshAuthPolicyArguments() throws {
        let controlPath = try SftpSession.makeControlPath(alias: "Lab-01", host: "192.0.2.10", port: 2222, user: "alice")
        #expect(controlPath.utf8.count < 104)
        #expect(controlPath.hasPrefix("/tmp/fs-ssh-\(getuid())/"))

        let keyProfile = SftpProfile(
            alias: "Lab-01",
            host: "192.0.2.10",
            port: 2222,
            user: "alice",
            startPath: "/srv",
            keyFile: "/Users/alice/.ssh/id_ed25519"
        )
        let keyArgs = SftpSession.buildSshArguments(
            profile: keyProfile,
            controlPath: controlPath,
            knownHostsPath: "/tmp/kh-test",
            hostKeyAlgorithm: "ssh-ed25519"
        )
        #expect(keyArgs.contains("ControlMaster=auto"))
        #expect(keyArgs.contains("ControlPersist=300"))
        #expect(keyArgs.contains("ControlPath=\(controlPath)"))
        #expect(keyArgs.contains("ServerAliveInterval=30"))
        #expect(keyArgs.contains("ConnectTimeout=30"))
        #expect(keyArgs.contains("BatchMode=no"))
        #expect(keyArgs.contains("IdentityFile=/Users/alice/.ssh/id_ed25519"))
        #expect(keyArgs.contains("IdentitiesOnly=yes"))
        #expect(keyArgs.contains("IdentityAgent=none"))
        #expect(keyArgs.contains("PasswordAuthentication=no"))

        let pwProfile = SftpProfile(alias: "Lab-02", host: "192.0.2.11", port: 22, user: "bob")
        let pwArgs = SftpSession.buildSshArguments(
            profile: pwProfile,
            controlPath: controlPath,
            knownHostsPath: "/tmp/kh-test",
            hostKeyAlgorithm: "ssh-rsa"
        )
        #expect(pwArgs.contains("PubkeyAuthentication=no"))
        #expect(pwArgs.contains("PasswordAuthentication=yes"))
        #expect(pwArgs.contains("IdentityAgent=none"))
        #expect(pwArgs.contains("HostKeyAlgorithms=rsa-sha2-512,rsa-sha2-256,ssh-rsa"))
    }

    // MARK: - 3. Host Key Verification (TOFU + Fail-Closed Mismatch + Real ssh-keygen Cross-Check)

    @Test func hostKeyVerificationMatchesSshKeygenAndBlocksMismatch() async throws {
        let sandbox = try SftpTestSandbox(name: "hostkey")
        defer { sandbox.cleanup() }

        // Generate a real Ed25519 key pair with /usr/bin/ssh-keygen to cross-check SHA-256 format.
        let keyFile = sandbox.baseURL.appendingPathComponent("test_ed25519")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        proc.arguments = ["-t", "ed25519", "-N", "", "-f", keyFile.path, "-q"]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let pubText = try String(contentsOf: URL(fileURLWithPath: keyFile.path + ".pub"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let keyscanLine = "192.0.2.10 \(pubText)"
        let parsed = SftpHostKeyVerifier.parseKeyscanOutput("# comment\n\(keyscanLine)\n")
        #expect(parsed.count == 1)
        let scanned = parsed[0]
        #expect(scanned.algorithm == "ssh-ed25519")
        #expect(SftpProfileValidation.isValidFingerprint(scanned.fingerprint))

        // Cross-check against /usr/bin/ssh-keygen -E sha256 -lf -
        let keygenFP = SftpHostKeyVerifier.verifyWithSshKeygen(keyLine: keyscanLine)
        #expect(keygenFP == scanned.fingerprint)

        // Mismatch MUST block unconditionally even if verifyHostKey tries to return .trustAndConnect!
        let wrongPin = "SHA256:" + String(Data(repeating: 0x00, count: 32).base64EncodedString().dropLast())
        let pinnedProfile = SftpProfile(
            alias: "PinSrv",
            host: "192.0.2.10",
            port: 22,
            user: "alice",
            fingerprint: wrongPin
        )
        var observedChallenge: SftpHostKeyChallenge?
        await #expect(throws: SftpSessionError.self) {
            _ = try await SftpSession.connect(
                profile: pinnedProfile,
                promptSecret: { _, _ in "pw" },
                verifyHostKey: { challenge in
                    observedChallenge = challenge
                    return .trustAndConnect // Must STILL fail closed!
                },
                scanHostKeys: { _, _ in parsed }
            )
        }
        #expect(observedChallenge?.isMismatch == true)
        #expect(observedChallenge?.savedFingerprint == wrongPin)
        #expect(observedChallenge?.receivedFingerprint == scanned.fingerprint)

        // TOFU rejection cancels cleanly without connecting.
        let freshProfile = SftpProfile(alias: "FreshSrv", host: "192.0.2.10", port: 22, user: "alice")
        await #expect(throws: SftpSessionError.hostKeyRejected) {
            _ = try await SftpSession.connect(
                profile: freshProfile,
                promptSecret: { _, _ in "pw" },
                verifyHostKey: { challenge in
                    #expect(!challenge.isMismatch)
                    return .cancel
                },
                scanHostKeys: { _, _ in parsed }
            )
        }
    }

    // MARK: - 4. OpenSSH Config Parser & Atomic Sidecar Profile Store

    @Test func openSshConfigParserMatchesWindowsRules() {
        let config = """
        # Global defaults ignored
        Host *
            User globaluser

        Host lab-01
            HostName 192.0.2.10
            User alice
            Port 2222
            IdentityFile ~/.ssh/id_ed25519

        Host lab-01
            HostName 198.51.100.99
            User ignored-duplicate
            Port 9999

        Host ipv6-box
            HostName [::1]
            User bob
            ProxyJump none

        Host proxied
            HostName 10.0.0.5
            User carol
            ProxyJump bastion

        Host with-include
            HostName 10.0.0.6
            Include conf.d/*

        Host web-*
            HostName 10.0.0.7

        Match host 10.0.0.8
            User dave

        Host multi-a multi-b
            HostName 10.0.0.9

        Host bad-port
            HostName 10.0.0.10
            Port 99999
        """

        let entries = SftpOpenSshConfig.parse(config, userHome: "/Users/alice")
        #expect(entries.count == 2)
        #expect(entries[0] == SftpOpenSshHostEntry(
            alias: "lab-01",
            host: "192.0.2.10",
            port: 2222,
            user: "alice",
            identityFile: "/Users/alice/.ssh/id_ed25519"
        ))
        #expect(entries[1] == SftpOpenSshHostEntry(
            alias: "ipv6-box",
            host: "::1",
            port: 22,
            user: "bob",
            identityFile: ""
        ))
    }

    @Test func profileStoreAtomicSaveLoadAndStrictValidation() throws {
        let sandbox = try SftpTestSandbox(name: "profiles")
        defer { sandbox.cleanup() }

        let fp = "SHA256:" + String(Data(repeating: 0xAB, count: 32).base64EncodedString().dropLast())
        let p1 = SftpProfile(
            alias: "Alpha",
            host: "192.0.2.1",
            port: 22,
            user: "alice",
            startPath: "/srv/data",
            keyFile: "/Users/alice/.ssh/id_ed25519",
            fingerprint: fp,
            indexEnabled: true,
            searchPaths: "/srv/data\n/var/log"
        )
        let p2 = SftpProfile(alias: "Beta", host: "example.org", port: 2222, user: "bob")

        try SftpProfileStore.save(sessionURL: sandbox.sessionURL, profiles: [p1, p2])
        let loaded = try SftpProfileStore.load(sessionURL: sandbox.sessionURL)
        #expect(loaded == [p1, p2])

        // Verify sidecar path naming & strict JSON schema.
        let sidecar = SftpProfileStore.sidecarURL(for: sandbox.sessionURL)
        #expect(sidecar.lastPathComponent == "session.sftp.json")

        // Reject duplicate aliases (case-insensitive).
        let dup = SftpProfile(alias: "alpha", host: "192.0.2.2", port: 22, user: "carol")
        #expect(throws: SftpProfileStoreError.self) {
            try SftpProfileStore.save(sessionURL: sandbox.sessionURL, profiles: [p1, dup])
        }

        // Strict JSON parser rejects unknown fields and unsupported version.
        let unknownField = Data("""
        {"Version":1,"Profiles":[],"Extra":true}
        """.utf8)
        #expect(throws: SftpProfileStoreError.self) {
            _ = try SftpProfileStore.parseStrictDocument(unknownField)
        }
        let wrongVersion = Data("""
        {"Version":2,"Profiles":[]}
        """.utf8)
        #expect(throws: SftpProfileStoreError.self) {
            _ = try SftpProfileStore.parseStrictDocument(wrongVersion)
        }
    }
}
