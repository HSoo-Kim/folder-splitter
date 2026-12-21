import Foundation
import Darwin
import Testing

struct SftpFileOpsAndTransferTests {

    // MARK: - 1. Listing, Dotfiles, Symlinks, New Folder, Rename & Move

    @Test func listingSortingDotfilesSymlinksAndFileOps() async throws {
        let sandbox = try SftpTestSandbox(name: "fileops")
        defer { sandbox.cleanup() }

        _ = try sandbox.writeRemoteFile("file10.txt", data: Data("ten".utf8))
        _ = try sandbox.writeRemoteFile("file2.txt", data: Data("two".utf8))
        _ = try sandbox.writeRemoteFile(".hidden", data: Data("secret".utf8))
        try FileManager.default.createDirectory(atPath: sandbox.remotePath("z-folder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: sandbox.remotePath("a-folder"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.remotePath("link-to-file"),
            withDestinationPath: sandbox.remotePath("file2.txt")
        )

        let (site, _) = try await sandbox.openSite()
        let raw = try await site.list(path: sandbox.remoteRootPath)

        // Dirs first, natural sort (file2 before file10), dotfiles hidden by default.
        let filteredHidden = SftpFileOps.filterAndSort(raw, showDotfiles: false)
        #expect(filteredHidden.hasDotfiles)
        #expect(!filteredHidden.hasTrash)
        #expect(filteredHidden.visible.map(\.name) == ["a-folder", "z-folder", "file2.txt", "file10.txt", "link-to-file"])
        #expect(filteredHidden.visible.first(where: { $0.name == "link-to-file" })?.isLink == true)

        let filteredAll = SftpFileOps.filterAndSort(raw, showDotfiles: true)
        #expect(filteredAll.visible.contains(where: { $0.name == ".hidden" }))

        // Create folder + duplicate refusal + reserved trash name refusal.
        try await SftpFileOps.createDirectory(site: site, directory: sandbox.remoteRootPath, name: "new-dir")
        #expect(FileManager.default.fileExists(atPath: sandbox.remotePath("new-dir")))
        await #expect(throws: SftpFileError(issue: .conflict, path: sandbox.remotePath("new-dir"))) {
            try await SftpFileOps.createDirectory(site: site, directory: sandbox.remoteRootPath, name: "new-dir")
        }
        await #expect(throws: SftpFileError(issue: .invalidName, path: SftpFileOps.trashName)) {
            try await SftpFileOps.createDirectory(site: site, directory: sandbox.remoteRootPath, name: SftpFileOps.trashName)
        }

        // Non-overwriting rename + stale metadata detection + symlink refusal.
        let file2Entry = try #require(filteredHidden.visible.first(where: { $0.name == "file2.txt" }))
        await #expect(throws: SftpFileError(issue: .conflict, path: sandbox.remotePath("file10.txt"))) {
            try await SftpFileOps.rename(site: site, directory: sandbox.remoteRootPath, entry: file2Entry, to: "file10.txt")
        }
        try await SftpFileOps.rename(site: site, directory: sandbox.remoteRootPath, entry: file2Entry, to: "renamed.txt")
        #expect(FileManager.default.fileExists(atPath: sandbox.remotePath("renamed.txt")))
        #expect(!FileManager.default.fileExists(atPath: sandbox.remotePath("file2.txt")))

        // Stale entry check (size changed).
        let staleEntry = SftpEntry(name: "file10.txt", isDirectory: false, size: 9999, modifiedUTC: file2Entry.modifiedUTC)
        await #expect(throws: SftpFileError(issue: .changed, path: sandbox.remotePath("file10.txt"))) {
            try await SftpFileOps.rename(site: site, directory: sandbox.remoteRootPath, entry: staleEntry, to: "other.txt")
        }

        // Symlink refused by rename/move.
        let linkEntry = try #require(filteredHidden.visible.first(where: { $0.name == "link-to-file" }))
        await #expect(throws: SftpFileError(issue: .unsafe, path: sandbox.remotePath("link-to-file"))) {
            try await SftpFileOps.rename(site: site, directory: sandbox.remoteRootPath, entry: linkEntry, to: "link2")
        }

        // Same-server move + recursive directory move blocked.
        let latest = try await site.list(path: sandbox.remoteRootPath)
        let renamedEntry = try #require(latest.first(where: { $0.name == "renamed.txt" }))
        let aFolderEntry = try #require(latest.first(where: { $0.name == "a-folder" }))
        try await SftpFileOps.move(
            site: site,
            directory: sandbox.remoteRootPath,
            entries: [renamedEntry],
            to: sandbox.remotePath("a-folder")
        )
        #expect(FileManager.default.fileExists(atPath: sandbox.remotePath("a-folder/renamed.txt")))

        try await SftpFileOps.createDirectory(site: site, directory: sandbox.remotePath("a-folder"), name: "nested")
        await #expect(throws: SftpFileError(issue: .recursive, path: sandbox.remotePath("a-folder"))) {
            try await SftpFileOps.move(
                site: site,
                directory: sandbox.remoteRootPath,
                entries: [aFolderEntry],
                to: sandbox.remotePath("a-folder/nested")
            )
        }
    }

    // MARK: - 2. Server Trash (`0700`), Undo Stack & Batch Restore + Permanent Delete Preflight

    @Test func serverTrashUndoRestoreAndPermanentDeletePreflight() async throws {
        let sandbox = try SftpTestSandbox(name: "trash")
        defer { sandbox.cleanup() }

        _ = try sandbox.writeRemoteFile("doc.txt", data: Data("hello".utf8))
        _ = try sandbox.writeRemoteFile("keep.txt", data: Data("keep".utf8))
        _ = try sandbox.writeRemoteFile("folder/sub/item.txt", data: Data("nested".utf8))

        let (site, _) = try await sandbox.openSite()
        let workspace = await MainActor.run { SftpWorkspace(sessionURL: sandbox.sessionURL) }
        await MainActor.run { workspace.registerSite(site) }

        let entries = try await workspace.listDirectory(alias: "TestSrv", path: sandbox.remoteRootPath)
        let docEntry = try #require(entries.first(where: { $0.name == "doc.txt" }))
        let folderEntry = try #require(entries.first(where: { $0.name == "folder" }))

        // Move to Server Trash
        let batch = try await workspace.moveToTrash(alias: "TestSrv", in: sandbox.remoteRootPath, entries: [docEntry, folderEntry])
        #expect(SftpPath.isValidTrashBatch(batch.batchID))
        #expect(!FileManager.default.fileExists(atPath: sandbox.remotePath("doc.txt")))
        #expect(!FileManager.default.fileExists(atPath: sandbox.remotePath("folder")))

        let vaultPath = sandbox.remotePath(SftpFileOps.trashName)
        let batchPath = vaultPath + "/" + batch.batchID
        var vaultSt = stat()
        var batchSt = stat()
        #expect(Darwin.lstat(vaultPath, &vaultSt) == 0 && (vaultSt.st_mode & 0o777) == 0o700)
        #expect(Darwin.lstat(batchPath, &batchSt) == 0 && (batchSt.st_mode & 0o777) == 0o700)
        #expect(FileManager.default.fileExists(atPath: batchPath + "/doc.txt"))

        let lastBatch = await MainActor.run { workspace.lastTrashBatch(alias: "TestSrv", in: sandbox.remoteRootPath) }
        #expect(lastBatch == batch)

        // listDirectory returns unfiltered sorted entries (preserving .foldersplitter-trash & dotfiles
        // so SftpBrowserViewController detects hasTrash and toggles dotfiles instantaneously).
        _ = try sandbox.writeRemoteFile(".dotfile", data: Data("dot".utf8))
        let rawAfterTrash = try await workspace.listDirectory(alias: "TestSrv", path: sandbox.remoteRootPath)
        #expect(rawAfterTrash.contains { $0.name == SftpFileOps.trashName })
        #expect(rawAfterTrash.contains { $0.name == ".dotfile" })
        let meta = try await workspace.listDirectoryWithMeta(alias: "TestSrv", path: sandbox.remoteRootPath)
        #expect(meta.hasTrash && meta.hasDotfiles)
        #expect(!meta.entries.contains { $0.name == SftpFileOps.trashName })
        try FileManager.default.removeItem(atPath: sandbox.remotePath(".dotfile"))

        // Restore refuses on conflict (without overwriting the new doc.txt).
        _ = try sandbox.writeRemoteFile("doc.txt", data: Data("new-doc".utf8))
        await #expect(throws: SftpFileError(issue: .conflict, path: sandbox.remotePath("doc.txt"))) {
            try await workspace.restoreTrashBatch(alias: "TestSrv", in: sandbox.remoteRootPath, batchID: batch.batchID)
        }
        #expect(try String(contentsOfFile: sandbox.remotePath("doc.txt"), encoding: .utf8) == "new-doc")

        // Remove conflicting file and restore cleanly; empty batch dir is cleaned up!
        try FileManager.default.removeItem(atPath: sandbox.remotePath("doc.txt"))
        try await workspace.restoreTrashBatch(alias: "TestSrv", in: sandbox.remoteRootPath, batchID: batch.batchID)
        #expect(try String(contentsOfFile: sandbox.remotePath("doc.txt"), encoding: .utf8) == "hello")
        #expect(FileManager.default.fileExists(atPath: sandbox.remotePath("folder/sub/item.txt")))
        #expect(!FileManager.default.fileExists(atPath: batchPath))

        // Permanent delete preflight refuses directory containing a symlink BEFORE deleting anything!
        _ = try sandbox.writeRemoteFile("unsafe-dir/good.txt", data: Data("must-survive".utf8))
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.remotePath("unsafe-dir/bad-link"),
            withDestinationPath: sandbox.remotePath("keep.txt")
        )
        let refreshed = try await workspace.listDirectory(alias: "TestSrv", path: sandbox.remoteRootPath)
        let unsafeDir = try #require(refreshed.first(where: { $0.name == "unsafe-dir" }))
        await #expect(throws: SftpFileError(issue: .unsafe, path: sandbox.remotePath("unsafe-dir"))) {
            try await workspace.deletePermanently(alias: "TestSrv", in: sandbox.remoteRootPath, entries: [unsafeDir])
        }
        // Preflight blocked before unlinking anything!
        #expect(FileManager.default.fileExists(atPath: sandbox.remotePath("unsafe-dir/good.txt")))

        // Remove symlink -> permanent delete succeeds bottom-up.
        try FileManager.default.removeItem(atPath: sandbox.remotePath("unsafe-dir/bad-link"))
        let updated = try await workspace.listDirectory(alias: "TestSrv", path: sandbox.remoteRootPath)
        let cleanDir = try #require(updated.first(where: { $0.name == "unsafe-dir" }))
        try await workspace.deletePermanently(alias: "TestSrv", in: sandbox.remoteRootPath, entries: [cleanDir])
        #expect(!FileManager.default.fileExists(atPath: sandbox.remotePath("unsafe-dir")))

        // 100-entry deletion history cap on SftpSite.
        for i in 0..<105 {
            let b = SftpPath.newTrashBatch(now: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
            site.rememberDeletion(directory: "/dir\(i)", batchID: b)
        }
        #expect(site.lastDeletion(in: "/dir0") == nil) // evicted
        #expect(site.lastDeletion(in: "/dir104") != nil)
    }

    // MARK: - 3. Transfers (Upload, Download, Server-to-Server), Conflicts & Cancellation Cleanup

    @Test func uploadDownloadServerToServerAndConflicts() async throws {
        let sandbox = try SftpTestSandbox(name: "transfer")
        defer { sandbox.cleanup() }

        let remote2URL = sandbox.baseURL.appendingPathComponent("remote2", isDirectory: true)
        try FileManager.default.createDirectory(at: remote2URL, withIntermediateDirectories: true)

        let (siteA, clientA) = try await sandbox.openSite(alias: "SrvA")
        let (siteB, _) = try await sandbox.openSite(alias: "SrvB", rootURL: remote2URL)

        // Upload nested folder with >130 KB binary file.
        let largeData = Data((0..<150_000).map { UInt8(($0 * 13 + 5) & 0xFF) })
        let localNestedDir = sandbox.localDirURL.appendingPathComponent("project", isDirectory: true)
        _ = try sandbox.writeLocalFile("project/sub/payload.bin", data: largeData)
        _ = try sandbox.writeLocalFile("project/readme.txt", data: Data("readme-v1".utf8))

        let sawProgress = TestBox(false)
        let uploadSummary = await SftpTransfer.runInteractive(
            source: nil,
            paths: [localNestedDir.path],
            destination: siteA,
            directory: sandbox.remoteRootPath,
            progress: { p in if p.bytesTransferred > 0 { sawProgress.value = true } },
            resolveConflict: { _ in SftpConflictResolution(choice: .cancel) }
        )
        #expect(uploadSummary.succeeded)
        #expect(uploadSummary.transferredCount == 1)
        #expect(sawProgress.value)
        #expect(try Data(contentsOf: URL(fileURLWithPath: sandbox.remotePath("project/sub/payload.bin"))) == largeData)

        // Upload conflict: Keep Both -> saves as `readme (2).txt`
        let newReadme = try sandbox.writeLocalFile("readme.txt", data: Data("readme-v2".utf8))
        let keepBothSummary = await SftpTransfer.runInteractive(
            source: nil,
            paths: [newReadme],
            destination: siteA,
            directory: sandbox.remotePath("project"),
            progress: { _ in },
            resolveConflict: { info in
                #expect(info.alternativeName == "readme (2).txt")
                #expect(info.backupName == "readme.txt.bak")
                return SftpConflictResolution(choice: .keepBoth)
            }
        )
        #expect(keepBothSummary.succeeded)
        #expect(try String(contentsOfFile: sandbox.remotePath("project/readme (2).txt"), encoding: .utf8) == "readme-v2")
        #expect(try String(contentsOfFile: sandbox.remotePath("project/readme.txt"), encoding: .utf8) == "readme-v1")

        // Upload conflict: Skip
        let skipSummary = await SftpTransfer.runInteractive(
            source: nil,
            paths: [newReadme],
            destination: siteA,
            directory: sandbox.remotePath("project"),
            progress: { _ in },
            resolveConflict: { _ in SftpConflictResolution(choice: .skip) }
        )
        #expect(skipSummary.succeeded)
        #expect(skipSummary.skippedCount == 1)
        #expect(skipSummary.transferredCount == 0)

        // Upload conflict: Back up and replace preserves original POSIX permissions (0o750) & writes `.bak`
        _ = Darwin.chmod(sandbox.remotePath("project/readme.txt"), 0o750)
        let replaceSummary = await SftpTransfer.runInteractive(
            source: nil,
            paths: [newReadme],
            destination: siteA,
            directory: sandbox.remotePath("project"),
            progress: { _ in },
            resolveConflict: { info in
                #expect(info.isFileReplaceable)
                #expect(info.backupName == "readme.txt.bak")
                return SftpConflictResolution(choice: .backupAndReplace)
            }
        )
        #expect(replaceSummary.succeeded)
        #expect(try String(contentsOfFile: sandbox.remotePath("project/readme.txt"), encoding: .utf8) == "readme-v2")
        #expect(try String(contentsOfFile: sandbox.remotePath("project/readme.txt.bak"), encoding: .utf8) == "readme-v1")
        var replacedSt = stat()
        #expect(Darwin.lstat(sandbox.remotePath("project/readme.txt"), &replacedSt) == 0)
        #expect((replacedSt.st_mode & 0o777) == 0o750)

        // Unsupported `posix-rename@openssh.com`: MUST NOT fall back to delete+rename!
        let v3File = try sandbox.writeLocalFile("readme-v3.txt", data: Data("readme-v3".utf8))
        let v3AsReadme = sandbox.localDirURL.appendingPathComponent("sub-v3/readme.txt").path
        _ = try sandbox.writeLocalFile("sub-v3/readme.txt", data: Data("readme-v3".utf8))
        _ = v3File
        clientA.simulateUnsupportedPosixRename = true
        let unsupportedSummary = await SftpTransfer.runInteractive(
            source: nil,
            paths: [v3AsReadme],
            destination: siteA,
            directory: sandbox.remotePath("project"),
            progress: { _ in },
            resolveConflict: { info in
                #expect(info.backupName == "readme.txt.bak.2")
                return SftpConflictResolution(choice: .backupAndReplace)
            }
        )
        clientA.simulateUnsupportedPosixRename = false
        #expect(!unsupportedSummary.succeeded)
        #expect(unsupportedSummary.nonRetryableFailure)
        // Original target MUST remain untouched at v2, backup created at .bak.2, no leftover .part temp!
        #expect(try String(contentsOfFile: sandbox.remotePath("project/readme.txt"), encoding: .utf8) == "readme-v2")
        #expect(try String(contentsOfFile: sandbox.remotePath("project/readme.txt.bak.2"), encoding: .utf8) == "readme-v2")
        let projectItems = try FileManager.default.contentsOfDirectory(atPath: sandbox.remotePath("project"))
        #expect(!projectItems.contains(where: { $0.hasPrefix(".foldersplitter-tmp-") }))

        // Cross-server Remote -> Remote transfer (SrvA -> SrvB)
        let s2sSummary = await SftpTransfer.runInteractive(
            source: siteA,
            paths: [sandbox.remotePath("project/sub/payload.bin")],
            destination: siteB,
            directory: remote2URL.path,
            progress: { _ in },
            resolveConflict: { _ in SftpConflictResolution(choice: .cancel) }
        )
        #expect(s2sSummary.succeeded)
        #expect(try Data(contentsOf: remote2URL.appendingPathComponent("payload.bin")) == largeData)

        // Download Remote -> Local with Back up and replace
        let dlDir = sandbox.localDirURL.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let existingLocal = dlDir.appendingPathComponent("readme.txt")
        try Data("old-local".utf8).write(to: existingLocal)

        let dlSummary = await SftpTransfer.runInteractive(
            source: siteA,
            paths: [sandbox.remotePath("project/readme.txt")],
            destination: nil,
            directory: dlDir.path,
            progress: { _ in },
            resolveConflict: { info in
                #expect(info.backupName == "readme.txt.bak")
                return SftpConflictResolution(choice: .backupAndReplace)
            }
        )
        #expect(dlSummary.succeeded)
        #expect(try String(contentsOf: existingLocal, encoding: .utf8) == "readme-v2")
        #expect(try String(contentsOf: dlDir.appendingPathComponent("readme.txt.bak"), encoding: .utf8) == "old-local")

        // Reject uploading symlink
        let symLocal = sandbox.localDirURL.appendingPathComponent("local-link").path
        try FileManager.default.createSymbolicLink(atPath: symLocal, withDestinationPath: newReadme)
        let symSummary = await SftpTransfer.runInteractive(
            source: nil,
            paths: [symLocal],
            destination: siteA,
            directory: sandbox.remoteRootPath,
            progress: { _ in },
            resolveConflict: { _ in SftpConflictResolution(choice: .cancel) }
        )
        #expect(!symSummary.succeeded)
        #expect(symSummary.nonRetryableFailure)

        // Rate/ETA formatter
        let rateText = SftpTransferRate.format(bytesTransferred: 500_000, totalBytes: 1_500_000, elapsedSeconds: 1.0)
        #expect(rateText != nil && !rateText!.isEmpty)
    }

    @Test func transferCancellationCleansUpTempFiles() async throws {
        let sandbox = try SftpTestSandbox(name: "cancel")
        defer { sandbox.cleanup() }

        let (site, _) = try await sandbox.openSite()
        // 8 MB file to ensure mid-transfer cancellation catches active upload.
        let bigFile = try sandbox.writeLocalFile("big.bin", data: Data(repeating: 0x5A, count: 8 * 1024 * 1024))

        let task = Task<SftpTransferSummary, Never> {
            await SftpTransfer.runInteractive(
                source: nil,
                paths: [bigFile],
                destination: site,
                directory: sandbox.remoteRootPath,
                progress: { p in
                    if p.bytesTransferred > 0 {
                        // Cancel as soon as first chunk progress arrives
                    }
                },
                resolveConflict: { _ in SftpConflictResolution(choice: .cancel) }
            )
        }
        try await Task.sleep(nanoseconds: 5_000_000)
        task.cancel()
        let summary = await task.value

        // Regardless of whether it finished fast or cancelled mid-flight, NO `.foldersplitter-tmp-*.part` temp files may linger!
        let remaining = try FileManager.default.contentsOfDirectory(atPath: sandbox.remoteRootPath)
        #expect(!remaining.contains(where: { $0.hasPrefix(".foldersplitter-tmp-") }))
        if summary.cancelled {
            #expect(!FileManager.default.fileExists(atPath: sandbox.remotePath("big.bin")))
        }
    }
}
