import Foundation
import Darwin
import CryptoKit
import Testing

struct SftpEditingAndCatalogTests {

    // MARK: - 1. SftpEditApp Classification & Bidi Spoof Rejection

    @Test func editAppClassificationAndBidiSpoofRejection() throws {
        // Text extensions
        #expect(SftpEditApp.classify("notes.txt") == .text)
        #expect(SftpEditApp.classify("App.swift") == .text)
        #expect(SftpEditApp.classify("deploy.sh") == .text)
        #expect(SftpEditApp.classify("config.YAML") == .text)
        #expect(SftpEditApp.classify("schema.proto") == .text)

        // Well-known extensionless & dotfiles
        #expect(SftpEditApp.classify("Makefile") == .text)
        #expect(SftpEditApp.classify("Dockerfile") == .text)
        #expect(SftpEditApp.classify("README") == .text)
        #expect(SftpEditApp.classify(".gitignore") == .text)
        #expect(SftpEditApp.classify(".env.production") == .text)
        #expect(SftpEditApp.classify(".zshrc") == .text)

        // Document extensions
        #expect(SftpEditApp.classify("report.pdf") == .document)
        #expect(SftpEditApp.classify("deck.pptx") == .document)
        #expect(SftpEditApp.classify("letter.hwpx") == .document)
        #expect(SftpEditApp.classify("photo.heic") == .document)
        #expect(SftpEditApp.classify("design.psd") == .document)
        #expect(SftpEditApp.classify("model.step") == .document)

        // Disallowed formats (macros, executables, archives, unknown)
        #expect(SftpEditApp.classify("macro.docm") == .none)
        #expect(SftpEditApp.classify("macro.xlsm") == .none)
        #expect(SftpEditApp.classify("installer.dmg") == .none)
        #expect(SftpEditApp.classify("archive.zip") == .none)
        #expect(SftpEditApp.classify("binary.exe") == .none)
        #expect(SftpEditApp.classify("CON.txt") == .none)
        #expect(SftpEditApp.classify("NUL.md") == .none)
        #expect(SftpEditApp.classify("trailing.txt ") == .none)
        #expect(SftpEditApp.classify("trailing.") == .none)
        #expect(SftpEditApp.classify(".unknown-dotfile") == .none)

        // Bidi / zero-width spoofing rejected unconditionally
        #expect(SftpEditApp.classify("invoice\u{202E}txt.exe") == .none)
        #expect(SftpEditApp.classify("notes\u{200B}.txt") == .none)
        #expect(SftpEditApp.classify("\u{FEFF}readme.md") == .none)
        #expect(SftpEditApp.classify("doc\u{2066}.pdf") == .none)

        // Launch arguments open scripts strictly inside a trusted text editor (-a)
        let sandbox = try SftpTestSandbox(name: "launch")
        defer { sandbox.cleanup() }
        let shPath = try sandbox.writeLocalFile("run.sh", data: Data("#!/bin/sh\necho hi\n".utf8))
        let pdfPath = try sandbox.writeLocalFile("doc.pdf", data: Data("%PDF-1.4\n".utf8))

        let textArgs = try SftpEditApp.launchArguments(for: URL(fileURLWithPath: shPath), kind: .text)
        #expect(textArgs.count == 4 && textArgs[0] == "-a" && textArgs[2] == "--" && textArgs[3] == shPath)

        let docArgs = try SftpEditApp.launchArguments(for: URL(fileURLWithPath: pdfPath), kind: .document)
        #expect(docArgs == ["--", pdfPath])
    }

    // MARK: - 2. SftpEditText Encodings, EOL Preservation & Binary Rejection

    @Test func editTextPreservesEncodingsAndLineEndingsAndRejectsBinary() throws {
        // UTF-8 LF
        let utf8LF = Data("alpha\nbeta\ngamma\n".utf8)
        let d1 = try #require(SftpEditText.decode(utf8LF))
        #expect(d1.encoding == .utf8 && d1.lineEnding == .lf && d1.format == "UTF-8 · LF")
        #expect(d1.encode(d1.text) == utf8LF)

        // UTF-8 BOM CRLF
        var utf8BomCRLF = Data([0xEF, 0xBB, 0xBF])
        utf8BomCRLF.append(contentsOf: "한글\r\n두번째\r\n".utf8)
        let d2 = try #require(SftpEditText.decode(utf8BomCRLF))
        #expect(d2.encoding == .utf8BOM && d2.lineEnding == .crlf && d2.format == "UTF-8 BOM · CRLF")
        #expect(d2.encode(d2.text) == utf8BomCRLF)
        // Edits using LF encode back to CRLF + BOM
        let d2Edited = d2.encode("한글\n수정됨\n")
        #expect(d2Edited.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(String(data: d2Edited.dropFirst(3), encoding: .utf8) == "한글\r\n수정됨\r\n")

        // UTF-16 LE CR
        var utf16LE = Data([0xFF, 0xFE])
        for u in "one\rtwo\rthree".utf16 {
            utf16LE.append(UInt8(u & 0xFF))
            utf16LE.append(UInt8(u >> 8))
        }
        let d3 = try #require(SftpEditText.decode(utf16LE))
        #expect(d3.encoding == .utf16LE && d3.lineEnding == .cr)
        #expect(d3.encode(d3.text) == utf16LE)

        // UTF-16 BE LF
        var utf16BE = Data([0xFE, 0xFF])
        for u in "hello\n世界".utf16 {
            utf16BE.append(UInt8(u >> 8))
            utf16BE.append(UInt8(u & 0xFF))
        }
        let d4 = try #require(SftpEditText.decode(utf16BE))
        #expect(d4.encoding == .utf16BE && d4.lineEnding == .lf)
        #expect(d4.encode(d4.text) == utf16BE)

        // Mixed EOL preservation across edits to a middle line!
        let mixedData = Data("line1\r\nline2\nline3\rline4\r\n".utf8)
        let dMixed = try #require(SftpEditText.decode(mixedData))
        #expect(dMixed.lineEnding == .mixed && dMixed.format == "UTF-8 · Mixed")
        #expect(dMixed.encode(dMixed.text) == mixedData)
        let editedMixed = dMixed.encode("line1\nLINE2-EDITED\nline3\nline4\n")
        #expect(String(decoding: editedMixed, as: UTF8.self) == "line1\r\nLINE2-EDITED\nline3\rline4\r\n")

        // Rejections: NUL, control chars, invalid UTF-8, odd UTF-16, lone surrogate, UTF-32 BOM, >4 MB
        #expect(SftpEditText.decode(Data([0x41, 0x00, 0x42])) == nil)
        #expect(SftpEditText.decode(Data([0x41, 0x07, 0x42])) == nil)
        #expect(SftpEditText.decode(Data([0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00, 0x00, 0x00])) == nil)
        #expect(SftpEditText.decode(Data([0xC0, 0xAF])) == nil) // overlong UTF-8
        #expect(SftpEditText.decode(Data([0xFF, 0xFE, 0x41])) == nil) // odd UTF-16
        #expect(SftpEditText.decode(Data([0xFF, 0xFE, 0x00, 0xD8])) == nil) // lone high surrogate
        #expect(SftpEditText.decode(Data(repeating: 0x41, count: SftpEditText.maxBytes + 1)) == nil)
    }

    // MARK: - 3. SftpEditStore SHA-256 Conflict Detection & SftpServerHash

    @Test func editStoreSha256ConflictDetectionAndServerHash() async throws {
        let sandbox = try SftpTestSandbox(name: "editstore")
        defer { sandbox.cleanup() }

        let initialContent = Data("version-1\n".utf8)
        let remoteFile = try sandbox.writeRemoteFile("app.conf", data: initialContent, permissions: 0o640)

        let (site, client) = try await sandbox.openSite()
        let (readData, stamp) = try await SftpEditStore.read(site: site, path: remoteFile)
        #expect(readData == initialContent)
        #expect(stamp.size == Int64(initialContent.count))
        #expect(stamp.sha256Hex == SftpEditVersion.of(initialContent).sha256)

        // Successful write-back preserves POSIX permissions (0o640).
        let updated = Data("version-2\n".utf8)
        let newStamp = try await SftpEditStore.save(site: site, path: remoteFile, original: initialContent, updated: updated)
        #expect(try Data(contentsOf: URL(fileURLWithPath: remoteFile)) == updated)
        #expect(newStamp.sha256Hex == SftpEditVersion.of(updated).sha256)
        var st = stat()
        #expect(Darwin.lstat(remoteFile, &st) == 0 && (st.st_mode & 0o777) == 0o640)

        // Concurrent SAME-SIZE remote modification MUST raise SftpEditConflictError (caught by SHA-256)!
        try Data("VERSION-X\n".utf8).write(to: URL(fileURLWithPath: remoteFile))
        await #expect(throws: SftpEditConflictError.self) {
            _ = try await SftpEditStore.save(site: site, path: remoteFile, original: updated, updated: Data("version-3\n".utf8))
        }
        // Remote file untouched on conflict, zero temp files left behind.
        #expect(try String(contentsOfFile: remoteFile, encoding: .utf8) == "VERSION-X\n")
        let files = try FileManager.default.contentsOfDirectory(atPath: sandbox.remoteRootPath)
        #expect(!files.contains(where: { $0.hasPrefix(".foldersplitter-tmp-") }))

        // Unsupported `posix-rename@openssh.com` refuses write-back cleanly without delete+rename!
        client.simulateUnsupportedPosixRename = true
        await #expect(throws: SftpProtocolError.self) {
            _ = try await SftpEditStore.save(
                site: site,
                path: remoteFile,
                original: Data("VERSION-X\n".utf8),
                updated: Data("version-4\n".utf8)
            )
        }
        client.simulateUnsupportedPosixRename = false
        #expect(try String(contentsOfFile: remoteFile, encoding: .utf8) == "VERSION-X\n")

        // SftpServerHash output parser validation
        let digestHex = String(repeating: "a1", count: 32)
        #expect(try SftpServerHash.parseOutput("\(digestHex)  -\n") == digestHex.uppercased())
        #expect(try SftpServerHash.parseOutput("\(digestHex) *-\r\n") == digestHex.uppercased())
        #expect(throws: SftpProtocolError.self) {
            _ = try SftpServerHash.parseOutput("\(digestHex)  /etc/passwd\n")
        }
        #expect(throws: SftpProtocolError.self) {
            _ = try SftpServerHash.parseOutput("not-a-hash  -\n")
        }
    }

    // MARK: - 4. SftpWorkingCopy, SftpEditWatch (Atomic Rename Save) & SftpAutoSave State Machine

    @Test @MainActor func autoSaveStateTransitionsAtomicSaveEmptyGuardConflictAndOffline() async throws {
        let sandbox = try SftpTestSandbox(name: "autosave")
        defer { sandbox.cleanup() }

        let initial = Data("hello world\n".utf8)
        let remoteFile = try sandbox.writeRemoteFile("draft.md", data: initial)
        let (site, _) = try await sandbox.openSite()

        let copy = try await SftpWorkingCopy.download(
            site: site,
            remotePath: remoteFile,
            baseDirectory: sandbox.localDirURL
        )
        #expect(copy.initial == SftpEditVersion.of(initial))

        var observedStates: [SftpAutoSaveState] = []
        let autoSave = SftpAutoSave(
            site: site,
            remotePath: remoteFile,
            copy: copy,
            debounceMs: 60,
            fallbackPollMs: 150
        )
        defer { autoSave.stop(); _ = copy.remove() }
        autoSave.onStateChanged = { state in observedStates.append(state) }

        #expect(autoSave.state == .watching)
        #expect(await autoSave.canRemove())

        func waitForState(timeout: TimeInterval = 5, _ predicate: (SftpAutoSaveState) -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if predicate(autoSave.state) { return true }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            return predicate(autoSave.state)
        }

        // Simulate atomic editor save (write temp file + rename over working copy!).
        // Verify SftpEditWatch (FSEvents + debounce + fallback poll) AUTOMATICALLY triggers
        // reading -> uploading -> verifying -> saved!
        let atomicTmp = copy.folderURL.appendingPathComponent(".atomic.tmp")
        let editedV2 = Data("hello atomic editor!\n".utf8)
        try editedV2.write(to: atomicTmp)
        #expect(Darwin.rename(atomicTmp.path, copy.fileURL.path) == 0)

        let savedV2 = await waitForState { if case .saved = $0 { return true }; return false }
        #expect(savedV2)
        #expect(observedStates.contains(.reading))
        let sawUploading = observedStates.contains { if case .uploading = $0 { return true }; return false }
        #expect(sawUploading)
        #expect(try Data(contentsOf: URL(fileURLWithPath: remoteFile)) == editedV2)
        #expect(await autoSave.canRemove())

        // Empty-file truncation guard -> enters `.empty` automatically without erasing remote!
        try Data().write(to: copy.fileURL)
        let enteredEmpty = await waitForState { $0 == .empty }
        #expect(enteredEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: remoteFile)) == editedV2)

        // Explicit retry from `.empty` confirms saving 0-byte file!
        await autoSave.retry(findProfile: { _ in site.profile }, reconnect: { _ in site })
        let savedEmpty = await waitForState { if case .saved = $0 { return true }; return false }
        #expect(savedEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: remoteFile)).isEmpty)

        // Remote concurrent modification -> `.conflict` stops Auto Save!
        try Data("server-side-edit\n".utf8).write(to: URL(fileURLWithPath: remoteFile))
        try Data("local-conflicting-edit\n".utf8).write(to: copy.fileURL)
        let enteredConflict = await waitForState { $0 == .conflict }
        #expect(enteredConflict)
        #expect(!(await autoSave.canRemove()))
        #expect(try String(contentsOfFile: remoteFile, encoding: .utf8) == "server-side-edit\n")

        // Disconnected site enters `.offline` on new AutoSave instance.
        site.dispose()
        try await Task.sleep(nanoseconds: 50_000_000)
        let offlineAutoSave = SftpAutoSave(site: site, remotePath: remoteFile, copy: copy)
        defer { offlineAutoSave.stop() }
        #expect(offlineAutoSave.state == .offline)
    }

    // MARK: - 5. SftpCatalog Multi-Folder Search, SFTP Fallback, Binary Disk Cache & Embedded `catalog.py`

    @Test func catalogSftpFallbackDiskCacheAndMultiFolderSearch() async throws {
        let sandbox = try SftpTestSandbox(name: "catalog-sftp")
        defer { sandbox.cleanup() }

        let rootA = sandbox.remotePath("projA")
        let rootB = sandbox.remotePath("projB")
        _ = try sandbox.writeRemoteFile("projA/src/Engine.swift", data: Data("a".utf8))
        _ = try sandbox.writeRemoteFile("projA/.env", data: Data("SECRET=1".utf8))
        _ = try sandbox.writeRemoteFile("projA/.foldersplitter-trash/old.txt", data: Data("trash".utf8))
        _ = try sandbox.writeRemoteFile("projB/docs/Architecture.md", data: Data("b".utf8))
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.remotePath("projA/sym-link.txt"),
            withDestinationPath: sandbox.remotePath("projB/docs/Architecture.md")
        )

        let searchPaths = "\(rootA)\n\(rootB)"
        let (site, _) = try await sandbox.openSite(
            alias: "Lab-01",
            indexEnabled: true,
            searchPaths: searchPaths,
            commandRunner: nil // Force SFTP-only fallback + SftpCatalogPoller!
        )

        let workspace = await MainActor.run { SftpWorkspace(sessionURL: sandbox.sessionURL) }
        try await MainActor.run {
            try workspace.save(site.profile)
            workspace.registerSite(site)
        }
        defer { Task { @MainActor in workspace.dispose() } }

        // Wait for initial SFTP-only scan to complete and populate index.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let st = await MainActor.run { workspace.catalogStatus(for: "Lab-01") }
            if !st.isBuilding && st.count > 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let status = await MainActor.run { workspace.catalogStatus(for: "Lab-01") }
        #expect(!status.isBuilding)
        #expect(status.count >= 4)

        // Unscoped query finds files across BOTH roots, excludes `.foldersplitter-trash` and dotfiles by default.
        let engineHits = await workspace.search("Engine", alias: nil, limit: 20)
        let expectedEnginePath = rootA + "/src/Engine.swift"
        let hasEngineHit = engineHits.contains { $0.path == expectedEnginePath && $0.alias == "Lab-01" }
        #expect(hasEngineHit)

        let scopedHits = await workspace.search("Lab-01:docs/Arch", alias: nil, limit: 20)
        let expectedArchPath = rootB + "/docs/Architecture.md"
        let hasArchHit = scopedHits.contains { $0.path == expectedArchPath }
        #expect(hasArchHit)

        // Trash folder never appears in search results.
        let trashHits = await workspace.search("old.txt", alias: nil, limit: 20)
        #expect(trashHits.isEmpty)

        // Dotfile respects `showDotfiles` toggle.
        let hiddenOff = await workspace.search(".env", alias: nil, limit: 20)
        #expect(hiddenOff.isEmpty)
        await MainActor.run { workspace.showDotfiles = true }
        let hiddenOn = await workspace.search(".env", alias: nil, limit: 20)
        let expectedEnvPath = rootA + "/.env"
        let hasEnvHit = hiddenOn.contains { $0.path == expectedEnvPath }
        #expect(hasEnvHit)

        // Urgent folder check picks up newly created file via SftpCatalogPoller!
        _ = try sandbox.writeRemoteFile("projB/docs/LiveAdded.txt", data: Data("live".utf8))
        await MainActor.run { workspace.checkFolder(alias: "Lab-01", path: rootB + "/docs", changed: true) }
        let pollDeadline = Date().addingTimeInterval(5)
        var foundLive = false
        while Date() < pollDeadline {
            let hits = await workspace.search("LiveAdded", alias: nil, limit: 10)
            if hits.contains(where: { $0.path == rootB + "/docs/LiveAdded.txt" }) {
                foundLive = true
                break
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        #expect(foundLive)

        // Binary `.v2.catalog` disk cache verification + SHA-256 tamper rejection!
        let identity = SftpCatalogIdentity.create(sessionURL: sandbox.sessionURL, site: site)
        #expect(FileManager.default.fileExists(atPath: identity.cacheURL.path))
        let loadedCache = SftpCatalogStore.load(identity: identity)
        #expect(loadedCache != nil && loadedCache!.count >= 4)

        // Corrupt 1 byte -> trailing SHA-256 verification rejects cache cleanly!
        var rawCache = try Data(contentsOf: identity.cacheURL)
        rawCache[rawCache.count - 40] ^= 0xFF
        try rawCache.write(to: identity.cacheURL)
        #expect(SftpCatalogStore.load(identity: identity) == nil)

        // Removing / disconnecting with `forgetIndex: true` deletes cache file from disk.
        await MainActor.run { workspace.disconnect(alias: "Lab-01", forgetIndex: true) }
        #expect(!FileManager.default.fileExists(atPath: identity.cacheURL.path))
    }

    @Test func catalogEmbeddedPythonFSC3StreamingAndLiveDeltas() async throws {
        guard let pythonPath = findLocalPython3() else {
            return // Skip only if host environment lacks python3
        }
        let sandbox = try SftpTestSandbox(name: "catalog-py")
        defer { sandbox.cleanup() }

        _ = try sandbox.writeRemoteFile("alpha/one.txt", data: Data("1".utf8))
        _ = try sandbox.writeRemoteFile("alpha/.foldersplitter-trash/skip.txt", data: Data("skip".utf8))

        let runner = LocalShCommandRunner()
        let (site, _) = try await sandbox.openSite(
            alias: "PySrv",
            indexEnabled: true,
            searchPaths: sandbox.remoteRootPath,
            commandRunner: runner
        )
        defer { runner.close() }

        let scan = SftpCatalogScan(
            roots: [sandbox.remoteRootPath],
            pythonExecutable: pythonPath,
            progress: { _, _ in }
        )
        defer { scan.close() }

        let initialSnap = try await scan.run(site: site, allowExec: true)
        #expect(scan.isStreaming)
        #expect(scan.tracked >= 2)

        var locations: [String: Int] = [:]
        var paged = try initialSnap.forChanges(locations: &locations)

        let q1 = SftpPosixQuery.parse("one.txt")
        let top1 = SftpTopMatches(limit: 10)
        paged.searchInto(alias: "PySrv", query: q1, top: top1, showDotfiles: true)
        let expectedOnePath = sandbox.remotePath("alpha/one.txt")
        let hasOne = top1.results().contains { $0.path == expectedOnePath }
        #expect(hasOne)

        // Trash skipped by catalog.py
        let qTrash = SftpPosixQuery.parse("skip.txt")
        let topTrash = SftpTopMatches(limit: 10)
        paged.searchInto(alias: "PySrv", query: qTrash, top: topTrash, showDotfiles: true)
        #expect(topTrash.results().isEmpty)

        // Create a new file and poll urgent folder via FSC3 protocol!
        _ = try sandbox.writeRemoteFile("alpha/two.txt", data: Data("2".utf8))
        let changes = try await scan.poll(urgent: [sandbox.remotePath("alpha")])
        paged = try paged.apply(locations: &locations, changes: changes, roots: [sandbox.remoteRootPath], gaps: scan.gaps)

        let q2 = SftpPosixQuery.parse("two.txt")
        let top2 = SftpTopMatches(limit: 10)
        paged.searchInto(alias: "PySrv", query: q2, top: top2, showDotfiles: true)
        let expectedTwoPath = sandbox.remotePath("alpha/two.txt")
        let hasTwo = top2.results().contains { $0.path == expectedTwoPath }
        #expect(hasTwo)
    }
}
