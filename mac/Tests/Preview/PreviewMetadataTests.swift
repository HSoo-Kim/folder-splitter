import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing

private struct PreviewFixture {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PreviewMetadata-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func recursivePreviewSizeCountsHiddenItemsWithoutFollowingLinks() throws {
    let fixture = try PreviewFixture(); defer { fixture.remove() }
    let folder = fixture.root.appendingPathComponent("선택 폴더", isDirectory: true)
    let child = folder.appendingPathComponent("Nested", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try Data(repeating: 1, count: 19).write(to: child.appendingPathComponent("report.txt"))
    try Data(repeating: 2, count: 7).write(to: folder.appendingPathComponent(".hidden"))
    let outside = fixture.root.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data(repeating: 3, count: 1000).write(to: outside.appendingPathComponent("not-counted"))
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
    let size = PreviewMetadata.recursiveSize(folder)
    #expect(size.bytes == 26)
    #expect(size.count == 4)
    #expect(size.error == nil)
}

@Test func previewMetadataReadsImageDimensionsAndDownsampledPoster() async throws {
    let fixture = try PreviewFixture(); defer { fixture.remove() }
    let url = fixture.root.appendingPathComponent("서울 사진.png")
    let context = try #require(CGContext(data: nil, width: 2400, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    let metadata = await PreviewMetadata.read(url, includePoster: true)
    #expect(metadata.dimensions == CGSize(width: 2400, height: 1200))
    #expect(metadata.poster != nil)
    #expect(metadata.isFolder == false)
    #expect(metadata.size > 0)
    #expect(metadata.error == nil)
    let summaryOnly = await PreviewMetadata.read(url, richDetails: false)
    #expect(summaryOnly.dimensions == nil)
    #expect(summaryOnly.poster == nil)
    #expect(summaryOnly.size == metadata.size)
}

@Test func previewMetadataPreservesPDFPageCount() async throws {
    let fixture = try PreviewFixture(); defer { fixture.remove() }
    let url = fixture.root.appendingPathComponent("문서.pdf")
    let context = try #require(CGContext(url as CFURL, mediaBox: nil, nil))
    for _ in 0..<3 { context.beginPDFPage(nil); context.endPDFPage() }
    context.closePDF()
    let metadata = await PreviewMetadata.read(url, includePoster: true)
    #expect(metadata.pages == 3)
    #expect(metadata.poster != nil)
    #expect(metadata.error == nil)
}

@Test func previewMetadataReportsMissingItemsInsteadOfInventingValues() async throws {
    let fixture = try PreviewFixture(); defer { fixture.remove() }
    let metadata = await PreviewMetadata.read(fixture.root.appendingPathComponent("missing.txt"))
    #expect(metadata.error != nil)
    #expect(metadata.pages == nil)
    #expect(metadata.dimensions == nil)
    #expect(metadata.poster == nil)
}

@Test func posixPermissionsFormattingMatchesOctalAndSymbolicNotation() {
    #expect(PreviewMetadata.formatPosixPermissions(0o644) == "rw-r--r-- (0644)")
    #expect(PreviewMetadata.formatPosixPermissions(0o755) == "rwxr-xr-x (0755)")
    #expect(PreviewMetadata.formatPosixPermissions(0o100600) == "rw------- (0600)")
    #expect(PreviewMetadata.formatPosixPermissions(0o4755) == "rwsr-xr-x (4755)")
    #expect(PreviewMetadata.formatPosixPermissions(0o1777) == "rwxrwxrwt (1777)")
}

@Test func durationFormattingHandlesShortAndHourLengths() {
    #expect(PreviewMetadata.formatDuration(0) == "0:00")
    #expect(PreviewMetadata.formatDuration(65) == "1:05")
    #expect(PreviewMetadata.formatDuration(3661) == "1:01:01")
}

@Suite(.serialized)
struct RemotePreviewMetadataTests {
    @Test func remotePreviewMetadataFormatsServerAliasPathAndPermissionsWithoutLocalFS() throws {
        let previousLang = Loc.language
        Loc.language = .english
        defer { Loc.language = previousLang }

        let url = try #require(LocationURL.sftpURL(alias: "prod-web", posixPath: "/var/log/app #1.log"))
        let mtime = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = SftpEntry(name: "app #1.log", isDirectory: false, size: 2048, modifiedUTC: mtime, isLink: false, permissions: 0o640)
        let metadata = PreviewMetadata.fromRemote(url: url, alias: "prod-web", posixPath: "/var/log/app #1.log", entry: entry)

        #expect(metadata.isRemote == true)
        #expect(metadata.isFolder == false)
        #expect(metadata.name == "app #1.log")
        #expect(metadata.serverAlias == "prod-web")
        #expect(metadata.remotePath == "/var/log/app #1.log")
        #expect(metadata.size == 2048)
        #expect(metadata.posixPermissions == 0o640)

        let rows = Dictionary(uniqueKeysWithValues: metadata.detailRows)
        #expect(rows["Name"] == "app #1.log")
        #expect(rows["Server"] == "Server · prod-web")
        #expect(rows["Path"] == "/var/log/app #1.log")
        #expect(rows["Size"] == "2 KB")
        #expect(rows["Permissions"] == "rw-r----- (0640)")

        // Verify recursiveSize never touches local FS for sftp:// URLs
        let remoteFolderSize = PreviewMetadata.recursiveSize(url)
        #expect(remoteFolderSize.bytes == 0)
        #expect(remoteFolderSize.count == 0)
        #expect(remoteFolderSize.error == nil)
    }

    @Test func remotePreviewMetadataHandlesRemoteFoldersAndSymlinks() throws {
        let previousLang = Loc.language
        Loc.language = .english
        defer { Loc.language = previousLang }

        let folderURL = try #require(LocationURL.sftpURL(alias: "dev", posixPath: "/srv/releases"))
        let folderEntry = SftpEntry(name: "releases", isDirectory: true, size: 4096, modifiedUTC: Date(), isLink: false, permissions: 0o755)
        let folderMeta = PreviewMetadata.fromRemote(url: folderURL, alias: "dev", posixPath: "/srv/releases", entry: folderEntry)
        #expect(folderMeta.isFolder == true)
        #expect(folderMeta.kind == "Folder")
        #expect(!folderMeta.detailRows.contains(where: { $0.0 == "Size" }))

        let linkURL = try #require(LocationURL.sftpURL(alias: "dev", posixPath: "/srv/current"))
        let linkEntry = SftpEntry(name: "current", isDirectory: false, size: 12, modifiedUTC: Date(), isLink: true, permissions: 0o777)
        let linkMeta = PreviewMetadata.fromRemote(url: linkURL, alias: "dev", posixPath: "/srv/current", entry: linkEntry)
        #expect(linkMeta.isLink == true)
        #expect(linkMeta.kind == "Symbolic link")
    }
}

@MainActor @Test func dockablePreviewDropZoneMatchesRightThirdThreshold() {
    let host = NSRect(x: 100, y: 100, width: 1200, height: 800)
    // Right edge zone width = min(320, 1200 / 3) = 320 -> x in [980, 1300]
    #expect(PreviewDockableWindowController.shouldDock(at: NSPoint(x: 1150, y: 500), hostFrame: host, previewWidth: 320) == true)
    #expect(PreviewDockableWindowController.shouldDock(at: NSPoint(x: 985, y: 500), hostFrame: host, previewWidth: 320) == true)
    #expect(PreviewDockableWindowController.shouldDock(at: NSPoint(x: 900, y: 500), hostFrame: host, previewWidth: 320) == false)
    // Capped at host.width / 3 = 400 even when previewWidth is huge
    #expect(PreviewDockableWindowController.shouldDock(at: NSPoint(x: 850, y: 500), hostFrame: host, previewWidth: 700) == false)
    #expect(PreviewDockableWindowController.shouldDock(at: NSPoint(x: 950, y: 500), hostFrame: host, previewWidth: 700) == true)
}
