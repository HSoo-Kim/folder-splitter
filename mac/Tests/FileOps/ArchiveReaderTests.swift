import Foundation
import Testing

private final class ArchiveReaderSandbox {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveReaderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func folder(_ relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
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
struct ArchiveReaderTests {
    @Test func virtualURLParseAndParentRoundTrip() {
        let archive = URL(fileURLWithPath: "/tmp/한글 폴더 #1 %20/my archive?.zip")

        let rootURL = ArchiveReader.archiveURL(file: archive, innerPath: "")
        #expect(ArchiveReader.isArchiveLocation(rootURL))
        #expect(!rootURL.isFileURL)
        #expect(rootURL.standardizedFileURL == rootURL)

        let parsedRoot = ArchiveReader.parse(rootURL)
        #expect(parsedRoot?.archive.standardizedFileURL == archive.standardizedFileURL)
        #expect(parsedRoot?.innerPath == "")
        #expect(ArchiveReader.parent(of: rootURL) == archive.deletingLastPathComponent().standardizedFileURL)

        let nestedURL = ArchiveReader.archiveURL(file: archive, innerPath: "폴더 #2/하위 %50/문서?.txt")
        let parsedNested = ArchiveReader.parse(nestedURL)
        #expect(parsedNested?.archive.standardizedFileURL == archive.standardizedFileURL)
        #expect(parsedNested?.innerPath == "폴더 #2/하위 %50/문서?.txt")

        let parent1 = ArchiveReader.parent(of: nestedURL)
        #expect(parent1 == ArchiveReader.archiveURL(file: archive, innerPath: "폴더 #2/하위 %50"))
        let parent2 = parent1.flatMap(ArchiveReader.parent(of:))
        #expect(parent2 == ArchiveReader.archiveURL(file: archive, innerPath: "폴더 #2"))
        let parent3 = parent2.flatMap(ArchiveReader.parent(of:))
        #expect(parent3 == rootURL)
        let parent4 = parent3.flatMap(ArchiveReader.parent(of:))
        #expect(parent4 == archive.deletingLastPathComponent().standardizedFileURL)

        #expect(!ArchiveReader.isArchiveLocation(archive))
        #expect(ArchiveReader.parse(archive) == nil)
    }

    @Test func listsZipWithKoreanUTF8AndNestedSubfolders() throws {
        let box = try ArchiveReaderSandbox()
        let payload = try box.folder("payload")
        try box.file("payload/루트 문서.txt", contents: "루트 내용")
        try box.file("payload/한글 폴더/중간/깊은 파일 [1].txt", contents: "깊은 내용")
        try box.file("payload/한글 폴더/안내.md", contents: "# 안내")

        let archive = box.root.appendingPathComponent("한글 아카이브.zip")
        try box.runTool("/usr/bin/ditto", arguments: ["-c", "-k", payload.path, archive.path])

        #expect(ArchiveReader.isBrowsableArchiveFile(archive))

        let rootEntries = try ArchiveReader.listEntries(in: archive, innerPath: "")
        #expect(rootEntries.map(\.name).sorted() == ["루트 문서.txt", "한글 폴더"])
        let korFolder = try #require(rootEntries.first { $0.name == "한글 폴더" })
        #expect(korFolder.isDirectory)
        #expect(korFolder.url == ArchiveReader.archiveURL(file: archive, innerPath: "한글 폴더"))

        let level1 = try ArchiveReader.listEntries(in: archive, innerPath: "한글 폴더")
        #expect(level1.map(\.name).sorted() == ["안내.md", "중간"])
        #expect(level1.first { $0.name == "중간" }?.isDirectory == true)
        #expect(level1.first { $0.name == "안내.md" }?.isDirectory == false)

        let level2 = try ArchiveReader.listEntries(in: archive, innerPath: "한글 폴더/중간")
        #expect(level2.map(\.name) == ["깊은 파일 [1].txt"])
        #expect(level2[0].size == Int64("깊은 내용".utf8.count))

        // Extract single entry with Korean characters and glob metacharacters `[1]`
        let outDir = try box.folder("extracted")
        let extracted = try ArchiveReader.extractEntry("한글 폴더/중간/깊은 파일 [1].txt", from: archive, to: outDir)
        #expect(extracted.deletingLastPathComponent().standardizedFileURL == outDir.standardizedFileURL)
        #expect(extracted.lastPathComponent == "깊은 파일 [1].txt")
        #expect(try String(contentsOf: extracted, encoding: .utf8) == "깊은 내용")
    }

    @Test func listsAndExtractsTarGzWithSyntheticIntermediateFolders() throws {
        let box = try ArchiveReaderSandbox()
        let payload = try box.folder("src")
        try box.file("src/alpha.txt", contents: "alpha-body")
        try box.file("src/docs/한글/readme.txt", contents: "tar-korean-ok")

        let archive = box.root.appendingPathComponent("bundle.tar.gz")
        // Pass only the leaf file paths so intermediate folders must be synthesized cleanly if absent.
        try box.runTool("/usr/bin/tar", arguments: ["-czf", archive.path, "-C", payload.path, "alpha.txt", "docs/한글/readme.txt"])

        let rootEntries = try ArchiveReader.listEntries(in: archive, innerPath: "")
        #expect(rootEntries.map(\.name).sorted() == ["alpha.txt", "docs"])
        #expect(rootEntries.first { $0.name == "docs" }?.isDirectory == true)

        let docsEntries = try ArchiveReader.listEntries(in: archive, innerPath: "docs")
        #expect(docsEntries.map(\.name) == ["한글"])
        #expect(docsEntries[0].isDirectory)

        let korEntries = try ArchiveReader.listEntries(in: archive, innerPath: "docs/한글")
        #expect(korEntries.map(\.name) == ["readme.txt"])
        #expect(!korEntries[0].isDirectory)

        let outDir = try box.folder("tar-extracted")
        let extracted = try ArchiveReader.extractEntry("docs/한글/readme.txt", from: archive, to: outDir)
        #expect(try String(contentsOf: extracted, encoding: .utf8) == "tar-korean-ok")
    }

    @Test func rejectsPathTraversalAndSymlinksOnExtraction() throws {
        let box = try ArchiveReaderSandbox()
        let payload = try box.folder("src")
        try box.file("src/safe.txt", contents: "safe-data")
        let linkURL = payload.appendingPathComponent("evil-link")
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: "/etc/passwd")

        let tarArchive = box.root.appendingPathComponent("with-link.tar.gz")
        try box.runTool("/usr/bin/tar", arguments: ["-czf", tarArchive.path, "-C", payload.path, "."])

        let outDir = try box.folder("out")

        // Traversal paths must be refused.
        for badPath in ["../etc/passwd", "sub/../../etc/passwd", "/etc/passwd", ".."] {
            do {
                _ = try ArchiveReader.extractEntry(badPath, from: tarArchive, to: outDir)
                Issue.record("Expected unsafePath error for \(badPath)")
            } catch let error as ArchiveReaderError {
                #expect(error == .unsafePath(badPath))
            }
        }

        // Symlink inside archive must be refused.
        do {
            _ = try ArchiveReader.extractEntry("evil-link", from: tarArchive, to: outDir)
            Issue.record("Expected symlinkNotAllowed error for evil-link")
        } catch let error as ArchiveReaderError {
            #expect(error == .symlinkNotAllowed("evil-link"))
        }

        // Safe sibling still extracts cleanly.
        let safeOut = try ArchiveReader.extractEntry("safe.txt", from: tarArchive, to: outDir)
        #expect(try String(contentsOf: safeOut, encoding: .utf8) == "safe-data")
    }

    @Test func listsAndExtractsXarAndDirectorySkippingSymlinks() throws {
        let box = try ArchiveReaderSandbox()
        let payload = try box.folder("xar-src")
        try box.file("xar-src/pkg/sub/note.txt", contents: "xar-hello")
        let xarArchive = box.root.appendingPathComponent("demo.xar")
        try box.runTool("/usr/bin/xar", arguments: ["-cf", xarArchive.path, "pkg"], workingDirectory: payload)

        let xarRoot = try ArchiveReader.listEntries(in: xarArchive, innerPath: "")
        #expect(xarRoot.map(\.name) == ["pkg"])
        #expect(xarRoot[0].isDirectory)
        let xarSub = try ArchiveReader.listEntries(in: xarArchive, innerPath: "pkg/sub")
        #expect(xarSub.map(\.name) == ["note.txt"])
        let xarOut = try box.folder("xar-out")
        let extractedXar = try ArchiveReader.extractEntry("pkg/sub/note.txt", from: xarArchive, to: xarOut)
        #expect(try String(contentsOf: extractedXar, encoding: .utf8) == "xar-hello")

        // Directory extraction skips embedded symlinks while extracting normal nested files.
        let dirPayload = try box.folder("dir-src")
        try box.file("dir-src/folder/keep.txt", contents: "kept")
        let badLink = dirPayload.appendingPathComponent("folder/skip-link")
        try FileManager.default.createSymbolicLink(atPath: badLink.path, withDestinationPath: "/etc/hosts")
        let zipArchive = box.root.appendingPathComponent("dir-test.zip")
        try box.runTool("/usr/bin/ditto", arguments: ["-c", "-k", dirPayload.path, zipArchive.path])

        let dirOut = try box.folder("dir-out")
        let extractedDir = try ArchiveReader.extractDirectory("folder", from: zipArchive, to: dirOut)
        #expect(extractedDir.lastPathComponent == "folder")
        #expect(try String(contentsOf: extractedDir.appendingPathComponent("keep.txt"), encoding: .utf8) == "kept")
        #expect(!FileManager.default.fileExists(atPath: extractedDir.appendingPathComponent("skip-link").path))

        // Missing inner path throws entryNotFound.
        do {
            _ = try ArchiveReader.listEntries(in: zipArchive, innerPath: "does-not-exist")
            Issue.record("Expected entryNotFound for missing inner folder")
        } catch let error as ArchiveReaderError {
            #expect(error == .entryNotFound("does-not-exist"))
        }
    }

    @Test func recentItemsReaderDeduplicatesAndSortsNewestFirst() throws {
        let box = try ArchiveReaderSandbox()
        let dirA = try box.folder("RecentA")
        let dirB = try box.folder("DesktopSim")
        let oldFile = try box.file("RecentA/old.txt", contents: "old")
        let newFile = try box.file("DesktopSim/new.txt", contents: "new")
        let hiddenFile = try box.file("DesktopSim/.secret", contents: "hidden")

        let now = Date()
        let oldDate = now.addingTimeInterval(-7200)
        let midDate = now.addingTimeInterval(-3600)
        let newDate = now.addingTimeInterval(-60)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldFile.path)
        try FileManager.default.setAttributes([.modificationDate: midDate], ofItemAtPath: dirA.path)
        try FileManager.default.setAttributes([.modificationDate: newDate], ofItemAtPath: newFile.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: hiddenFile.path)

        #expect(RecentItemsReader.isRecentLocation(RecentItemsReader.locationURL))
        #expect(!RecentItemsReader.isRecentLocation(dirA))

        let visible = RecentItemsReader.read(
            recentFolders: [dirA, dirA], // duplicate input
            showHidden: false,
            limit: 20,
            standardRoots: [dirB]
        )
        let paths = visible.map { $0.url.standardizedFileURL.path }
        #expect(Set(paths).count == paths.count) // deduplicated
        #expect(paths.contains(newFile.standardizedFileURL.path))
        #expect(paths.contains(oldFile.standardizedFileURL.path))
        #expect(paths.contains(dirA.standardizedFileURL.path))
        #expect(!paths.contains(hiddenFile.standardizedFileURL.path))
        // Newest modified appears before older modified
        let newIdx = try #require(paths.firstIndex(of: newFile.standardizedFileURL.path))
        let oldIdx = try #require(paths.firstIndex(of: oldFile.standardizedFileURL.path))
        #expect(newIdx < oldIdx)

        let withHidden = RecentItemsReader.read(
            recentFolders: [dirA],
            showHidden: true,
            limit: 20,
            standardRoots: [dirB]
        )
        #expect(withHidden.contains { $0.url.standardizedFileURL == hiddenFile.standardizedFileURL })
    }
}
