import Foundation
import Testing

private struct CacheFixture {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemotePreviewCache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func remotePreviewCacheKeyHashingIsDeterministicAndInvalidatesOnChange() {
    let t1 = Date(timeIntervalSince1970: 1_700_000_000.123)
    let t2 = Date(timeIntervalSince1970: 1_700_000_001.123)

    let k1 = RemotePreviewCache.cacheKey(alias: "Prod-Box", posixPath: "/var/img/photo.png", size: 1024, modifiedUTC: t1)
    let k1Lower = RemotePreviewCache.cacheKey(alias: "prod-box", posixPath: "/var/img/photo.png", size: 1024, modifiedUTC: t1)
    #expect(k1 == k1Lower)
    #expect(k1.count == 64)

    // Case-sensitive POSIX path
    let kDiffCase = RemotePreviewCache.cacheKey(alias: "prod-box", posixPath: "/var/img/Photo.png", size: 1024, modifiedUTC: t1)
    #expect(k1 != kDiffCase)

    // Size and mtime invalidation
    let kDiffSize = RemotePreviewCache.cacheKey(alias: "prod-box", posixPath: "/var/img/photo.png", size: 2048, modifiedUTC: t1)
    let kDiffTime = RemotePreviewCache.cacheKey(alias: "prod-box", posixPath: "/var/img/photo.png", size: 1024, modifiedUTC: t2)
    #expect(k1 != kDiffSize)
    #expect(k1 != kDiffTime)

    // Filename preserves safe alphanumeric extension only
    let namePDF = RemotePreviewCache.cacheFilename(alias: "prod", posixPath: "/docs/manual.PDF", size: 50, modifiedUTC: t1)
    #expect(namePDF.hasSuffix(".pdf"))

    #expect(RemotePreviewCache.sanitizedExtension(from: "archive.tar.gz") == "gz")
    #expect(RemotePreviewCache.sanitizedExtension(from: "weird.a-b") == "")
    #expect(RemotePreviewCache.sanitizedExtension(from: "noext") == "")
}

@Test func remotePreviewKindDetectsImagePdfTextAndUnsupported() {
    #expect(RemotePreviewCache.previewKind(for: "report.PDF") == .pdf)
    #expect(RemotePreviewCache.previewKind(for: "photo.png") == .image)
    #expect(RemotePreviewCache.previewKind(for: "camera.HEIC") == .image)
    #expect(RemotePreviewCache.previewKind(for: "banner.webp") == .image)
    #expect(RemotePreviewCache.previewKind(for: "Main.swift") == .text)
    #expect(RemotePreviewCache.previewKind(for: "config.json") == .text)
    #expect(RemotePreviewCache.previewKind(for: "README") == .text)
    #expect(RemotePreviewCache.previewKind(for: "Dockerfile") == .text)
    #expect(RemotePreviewCache.previewKind(for: "installer.dmg") == .unsupported)
    #expect(RemotePreviewCache.previewKind(for: "archive.zip") == .unsupported)
    #expect(RemotePreviewCache.isPreviewable("notes.md") == true)
    #expect(RemotePreviewCache.isPreviewable("blob.bin") == false)
}

@Test func remotePreviewCacheEnforcesSizeCapAndLRUEviction() async throws {
    let fixture = try CacheFixture(); defer { fixture.remove() }
    let cache = RemotePreviewCache(rootURL: fixture.root, maxBytes: 100)
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    let dataA = Data(repeating: 0x41, count: 40)
    let dataB = Data(repeating: 0x42, count: 40)
    let dataC = Data(repeating: 0x43, count: 40)

    _ = try await cache.store(data: dataA, alias: "srv", posixPath: "/a.txt", size: 40, modifiedUTC: now)
    _ = try await cache.store(data: dataB, alias: "srv", posixPath: "/b.txt", size: 40, modifiedUTC: now)
    #expect(await cache.currentTotalBytes() == 80)
    #expect(await cache.entryCount() == 2)

    // Touch /a.txt so /b.txt becomes least-recently-used.
    let hitA = await cache.cachedFile(alias: "srv", posixPath: "/a.txt", size: 40, modifiedUTC: now)
    #expect(hitA != nil)

    // Storing /c.txt (40 bytes -> total 120 > 100) must evict /b.txt and keep /a.txt + /c.txt.
    let urlC = try await cache.store(data: dataC, alias: "srv", posixPath: "/c.txt", size: 40, modifiedUTC: now)
    #expect(FileManager.default.fileExists(atPath: urlC.path))
    #expect(await cache.currentTotalBytes() == 80)
    #expect(await cache.entryCount() == 2)
    #expect(await cache.cachedFile(alias: "srv", posixPath: "/a.txt", size: 40, modifiedUTC: now) != nil)
    #expect(await cache.cachedFile(alias: "srv", posixPath: "/b.txt", size: 40, modifiedUTC: now) == nil)
    #expect(await cache.cachedFile(alias: "srv", posixPath: "/c.txt", size: 40, modifiedUTC: now) != nil)
}

@Test func remotePreviewCacheRejectsOversizedSingleFile() async throws {
    let fixture = try CacheFixture(); defer { fixture.remove() }
    let cache = RemotePreviewCache(rootURL: fixture.root, maxBytes: 64)
    let oversized = Data(repeating: 0xFF, count: 65)
    let now = Date()

    do {
        _ = try await cache.store(data: oversized, alias: "srv", posixPath: "/big.png", size: 65, modifiedUTC: now)
        Issue.record("Expected exceedsCapacity error")
    } catch let error as RemotePreviewCacheError {
        #expect(error == .exceedsCapacity(byteCount: 65, maxBytes: 64))
    }
    #expect(await cache.currentTotalBytes() == 0)
    #expect(await cache.entryCount() == 0)
}

@Test func remotePreviewCacheStoresFromFileRemovesSourceAndBootstrapsFromDisk() async throws {
    let fixture = try CacheFixture(); defer { fixture.remove() }
    let cacheDir = fixture.root.appendingPathComponent("cache", isDirectory: true)
    let tempFile = fixture.root.appendingPathComponent("download.pdf")
    let payload = Data(repeating: 0x50, count: 50)
    try payload.write(to: tempFile)

    let now = Date(timeIntervalSince1970: 1_700_000_500)
    let cache1 = RemotePreviewCache(rootURL: cacheDir, maxBytes: 120)
    let storedURL = try await cache1.store(
        fromFile: tempFile,
        alias: "media",
        posixPath: "/docs/guide.pdf",
        size: 50,
        modifiedUTC: now,
        removeSource: true
    )
    #expect(!FileManager.default.fileExists(atPath: tempFile.path))
    #expect(FileManager.default.fileExists(atPath: storedURL.path))
    #expect(storedURL.pathExtension == "pdf")

    // New actor instance pointing at the same cacheDir should bootstrap existing files and honor cap.
    let cache2 = RemotePreviewCache(rootURL: cacheDir, maxBytes: 120)
    let hit = await cache2.cachedFile(alias: "MEDIA", posixPath: "/docs/guide.pdf", size: 50, modifiedUTC: now)
    #expect(hit == storedURL)
    #expect(await cache2.currentTotalBytes() == 50)
    #expect(await cache2.entryCount() == 1)

    // Store another 80 bytes -> 130 > 120 -> evicts guide.pdf
    _ = try await cache2.store(data: Data(repeating: 0x77, count: 80), alias: "media", posixPath: "/docs/new.txt", size: 80, modifiedUTC: now)
    #expect(await cache2.currentTotalBytes() == 80)
    #expect(await cache2.cachedFile(alias: "media", posixPath: "/docs/guide.pdf", size: 50, modifiedUTC: now) == nil)
}
