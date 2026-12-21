import Foundation
import Testing

private final class ArchiveSandbox {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveExtractorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func folder(_ relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func file(_ relativePath: String, contents: String = "hello") throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    func runTool(_ executable: String, arguments: [String], workingDirectory: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}

@Suite(.serialized)
struct ArchiveExtractorTests {
    @Test func detectsAllWindowsSupportedFormats() {
        let cases: [(String, ArchiveFormat)] = [
            ("photos.zip", .zip),
            ("PHOTOS.ZIP", .zip),
            ("backup.7z", .sevenZip),
            ("movie.rar", .rar),
            ("bundle.tar", .tar),
            ("notes.txt.gz", .gz),
            ("source.tar.gz", .tarGz),
            ("source.tgz", .tarGz),
            ("log.bz2", .bz2),
            ("source.tar.bz2", .tarBz2),
            ("source.tbz2", .tarBz2),
            ("dump.xz", .xz),
            ("source.tar.xz", .tarXz),
            ("source.txz", .tarXz),
            ("data.zst", .zst),
            ("source.tar.zst", .tarZst),
            ("source.tzst", .tarZst),
            ("initrd.cpio", .cpio),
            ("pkg.xar", .xar)
        ]
        for (name, expected) in cases {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            #expect(ArchiveExtractor.isSupportedArchive(url))
            #expect(ArchiveExtractor.format(for: url) == expected)
        }

        let unsupported = ["document.pdf", "readme.txt", "archive.dmg", ".zip", "noext", "folder.zip.txt"]
        for name in unsupported {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            #expect(!ArchiveExtractor.isSupportedArchive(url))
            #expect(ArchiveExtractor.format(for: url) == nil)
        }
    }

    @Test func directoryNamedLikeArchiveIsNotArchiveFile() throws {
        let box = try ArchiveSandbox()
        let fakeArchiveDir = try box.folder("photos.zip")
        #expect(ArchiveExtractor.isSupportedArchive(fakeArchiveDir))
        #expect(!ArchiveExtractor.isSupportedArchiveFile(fakeArchiveDir))
        #expect(ArchiveExtractor.findArchive(location: box.root, selected: fakeArchiveDir) == nil)
    }

    @Test func stripsDoubleExtensionsForDefaultDestination() {
        let dir = URL(fileURLWithPath: "/tmp/work", isDirectory: true)
        let expectations: [(String, String)] = [
            ("report.zip", "report"),
            ("release-1.0.tar.gz", "release-1.0"),
            ("release-1.0.TAR.GZ", "release-1.0"),
            ("backup.tar.bz2", "backup"),
            ("kernel.tar.xz", "kernel"),
            ("snapshot.tar.zst", "snapshot"),
            ("bundle.tgz", "bundle"),
            ("bundle.tbz2", "bundle"),
            ("bundle.txz", "bundle"),
            ("bundle.tzst", "bundle"),
            ("trailing.. .zip", "trailing"),
            (" .zip", " .zip (1)")
        ]
        for (archiveName, expectedFolder) in expectations {
            let archiveURL = dir.appendingPathComponent(archiveName)
            let dest = ArchiveExtractor.defaultDestination(for: archiveURL)
            #expect(dest.deletingLastPathComponent().path == dir.path)
            #expect(dest.lastPathComponent == expectedFolder)
        }
    }

    @Test func validatesDestinationPaths() {
        let archive = URL(fileURLWithPath: "/tmp/work/demo.zip")
        #expect(ArchiveExtractor.validDestination("/tmp/work/demo", for: archive)?.path == "/tmp/work/demo")
        #expect(ArchiveExtractor.validDestination(" \"/tmp/work/demo\" ", for: archive)?.path == "/tmp/work/demo")
        #expect(ArchiveExtractor.validDestination("~/Downloads/demo", for: archive) != nil)
        #expect(ArchiveExtractor.validDestination("", for: archive) == nil)
        #expect(ArchiveExtractor.validDestination("relative/path", for: archive) == nil)
        #expect(ArchiveExtractor.validDestination("/tmp/work/demo.zip", for: archive) == nil)
        #expect(ArchiveExtractor.validDestination("sftp://server/tmp/demo", for: archive) == nil)
    }

    @Test func extractsZipArchive() async throws {
        let box = try ArchiveSandbox()
        let payload = try box.folder("payload")
        _ = try box.file("payload/hello.txt", contents: "안녕 Folder Splitter")
        _ = try box.file("payload/sub/nested.txt", contents: "nested-ok")

        let archive = box.root.appendingPathComponent("sample.zip")
        try box.runTool("/usr/bin/ditto", arguments: ["-c", "-k", payload.path, archive.path])

        let dest = ArchiveExtractor.defaultDestination(for: archive)
        let extracted = try await ArchiveExtractor.extract(archive, to: dest)
        #expect(extracted == dest)
        let hello = try String(contentsOf: dest.appendingPathComponent("hello.txt"), encoding: .utf8)
        let nested = try String(contentsOf: dest.appendingPathComponent("sub/nested.txt"), encoding: .utf8)
        #expect(hello == "안녕 Folder Splitter")
        #expect(nested == "nested-ok")
    }

    @Test func extractsTarGzArchive() async throws {
        let box = try ArchiveSandbox()
        let payload = try box.folder("src")
        _ = try box.file("src/alpha.txt", contents: "tar-gz-content")
        _ = try box.file("src/dir/beta.txt", contents: "beta-value")

        let archive = box.root.appendingPathComponent("bundle.tar.gz")
        try box.runTool("/usr/bin/tar", arguments: ["-czf", archive.path, "-C", payload.path, "."])

        let dest = ArchiveExtractor.defaultDestination(for: archive)
        #expect(dest.lastPathComponent == "bundle")
        let extracted = try await ArchiveExtractor.extract(archive, to: dest)
        #expect(extracted == dest)
        let alpha = try String(contentsOf: dest.appendingPathComponent("alpha.txt"), encoding: .utf8)
        let beta = try String(contentsOf: dest.appendingPathComponent("dir/beta.txt"), encoding: .utf8)
        #expect(alpha == "tar-gz-content")
        #expect(beta == "beta-value")
    }

    @Test func extractsTarBz2TarXzAndXarArchives() async throws {
        let box = try ArchiveSandbox()
        let payload = try box.folder("src")
        _ = try box.file("src/doc.txt", contents: "multi-format-ok")

        let bz2Archive = box.root.appendingPathComponent("pack.tar.bz2")
        try box.runTool("/usr/bin/tar", arguments: ["-cjf", bz2Archive.path, "-C", payload.path, "."])
        let bz2Dest = ArchiveExtractor.defaultDestination(for: bz2Archive)
        #expect(bz2Dest.lastPathComponent == "pack")
        _ = try await ArchiveExtractor.extract(bz2Archive, to: bz2Dest)
        #expect(try String(contentsOf: bz2Dest.appendingPathComponent("doc.txt"), encoding: .utf8) == "multi-format-ok")

        let xzArchive = box.root.appendingPathComponent("pack2.tar.xz")
        try box.runTool("/usr/bin/tar", arguments: ["-cJf", xzArchive.path, "-C", payload.path, "."])
        let xzDest = ArchiveExtractor.defaultDestination(for: xzArchive)
        #expect(xzDest.lastPathComponent == "pack2")
        _ = try await ArchiveExtractor.extract(xzArchive, to: xzDest)
        #expect(try String(contentsOf: xzDest.appendingPathComponent("doc.txt"), encoding: .utf8) == "multi-format-ok")

        let xarArchive = box.root.appendingPathComponent("pack3.xar")
        try box.runTool("/usr/bin/xar", arguments: ["-cf", xarArchive.path, "doc.txt"], workingDirectory: payload)
        let xarDest = ArchiveExtractor.defaultDestination(for: xarArchive)
        #expect(xarDest.lastPathComponent == "pack3")
        _ = try await ArchiveExtractor.extract(xarArchive, to: xarDest)
        #expect(try String(contentsOf: xarDest.appendingPathComponent("doc.txt"), encoding: .utf8) == "multi-format-ok")
    }

    @Test func extractsSingleGzipFile() async throws {
        let box = try ArchiveSandbox()
        let original = try box.file("notes.txt", contents: "single-gzip-line")
        let archive = box.root.appendingPathComponent("notes.txt.gz")
        try box.runTool("/usr/bin/gzip", arguments: ["-k", original.path])

        let dest = box.root.appendingPathComponent("out", isDirectory: true)
        _ = try await ArchiveExtractor.extract(archive, to: dest)
        let extracted = try String(contentsOf: dest.appendingPathComponent("notes.txt"), encoding: .utf8)
        #expect(extracted == "single-gzip-line")
        #expect(FileManager.default.fileExists(atPath: archive.path))
    }

    @Test func rejectsCorruptEmptyAndMissingArchives() async throws {
        let box = try ArchiveSandbox()

        let emptyZip = try box.file("empty.zip", contents: "")
        do {
            _ = try await ArchiveExtractor.extract(emptyZip, to: box.root.appendingPathComponent("empty-out"))
            Issue.record("Expected empty zip to fail")
        } catch let error as ArchiveExtractionError {
            #expect(error == .emptyOrCorrupt("empty.zip"))
        }

        let corruptZip = try box.file("broken.zip", contents: "not a real zip archive payload")
        let corruptDest = box.root.appendingPathComponent("broken-out")
        do {
            _ = try await ArchiveExtractor.extract(corruptZip, to: corruptDest)
            Issue.record("Expected corrupt zip to fail")
        } catch let error as ArchiveExtractionError {
            #expect(error == .emptyOrCorrupt("broken.zip"))
        }
        // Newly created destination should be cleaned up on failure.
        #expect(!FileManager.default.fileExists(atPath: corruptDest.path))

        let corruptTarGz = try box.file("broken.tar.gz", contents: "garbage bytes")
        do {
            _ = try await ArchiveExtractor.extract(corruptTarGz, to: box.root.appendingPathComponent("tar-out"))
            Issue.record("Expected corrupt tar.gz to fail")
        } catch let error as ArchiveExtractionError {
            #expect(error == .emptyOrCorrupt("broken.tar.gz"))
        }

        let missing = box.root.appendingPathComponent("does-not-exist.zip")
        do {
            _ = try await ArchiveExtractor.extract(missing, to: box.root.appendingPathComponent("missing-out"))
            Issue.record("Expected missing archive to fail")
        } catch let error as ArchiveExtractionError {
            #expect(error == .archiveNotFound(missing.standardizedFileURL))
        }
    }

    @Test func reportsMissingExternalToolGracefully() async throws {
        let box = try ArchiveSandbox()
        let sevenZip = try box.file("bundle.7z", contents: "7z-placeholder")
        do {
            _ = try await ArchiveExtractor.extract(
                sevenZip,
                to: box.root.appendingPathComponent("out-7z"),
                toolSearchPaths: []
            )
            Issue.record("Expected missing external tool error for .7z")
        } catch let error as ArchiveExtractionError {
            #expect(error == .missingExternalTool(format: ".7z", tools: ["7zz", "7z", "unar"]))
            #expect(error.localizedDescription.contains(".7z"))
        }

        let rar = try box.file("bundle.rar", contents: "rar-placeholder")
        do {
            _ = try await ArchiveExtractor.extract(
                rar,
                to: box.root.appendingPathComponent("out-rar"),
                toolSearchPaths: []
            )
            Issue.record("Expected missing external tool error for .rar")
        } catch let error as ArchiveExtractionError {
            #expect(error == .missingExternalTool(format: ".rar", tools: ["unrar", "unar"]))
            #expect(error.localizedDescription.contains(".rar"))
        }
    }

    @Test func honorsPreCancelledToken() async throws {
        let box = try ArchiveSandbox()
        let archive = try box.file("demo.zip", contents: "stub")
        let token = FileOperationCancellation()
        token.cancel()
        do {
            _ = try await ArchiveExtractor.extract(archive, to: box.root.appendingPathComponent("cancelled"), cancellation: token)
            Issue.record("Expected cancellation error")
        } catch let error as ArchiveExtractionError {
            #expect(error == .cancelled)
        }
    }
}
