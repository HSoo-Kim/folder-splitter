import CryptoKit
import Foundation
import UniformTypeIdentifiers

enum RemotePreviewKind: Equatable, Sendable {
    case image
    case pdf
    case text
    case unsupported
}

enum RemotePreviewCacheError: Error, LocalizedError, Equatable, Sendable {
    case exceedsCapacity(byteCount: Int64, maxBytes: Int64)
    case unreadableSource

    var errorDescription: String? {
        switch self {
        case .exceedsCapacity(let byteCount, let maxBytes):
            return "File (\(byteCount) bytes) exceeds remote preview cache capacity (\(maxBytes) bytes)."
        case .unreadableSource:
            return "Could not read downloaded preview file."
        }
    }
}

/// Bounded LRU disk cache for SFTP remote file previews (default 15 MB under
/// `~/Library/Caches/Folder Splitter/sftp-preview/`). Safe to share across tasks;
/// cache root and byte limit are injectable for headless unit tests.
actor RemotePreviewCache {
    static let defaultMaxBytes: Int64 = 15 * 1024 * 1024
    static let shared = RemotePreviewCache()

    struct Entry: Sendable {
        let filename: String
        let size: Int64
        var lastAccess: UInt64
    }

    let rootURL: URL
    let maxBytes: Int64

    private var entries: [String: Entry] = [:]
    private var totalBytes: Int64 = 0
    private var clock: UInt64 = 0
    private var bootstrapped = false

    init(rootURL: URL? = nil, maxBytes: Int64 = RemotePreviewCache.defaultMaxBytes) {
        if let rootURL {
            self.rootURL = rootURL.standardizedFileURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootURL = caches.appendingPathComponent("Folder Splitter/sftp-preview", isDirectory: true)
        }
        self.maxBytes = max(0, maxBytes)
    }

    // MARK: - Keying & File-Type Classification

    /// Deterministic SHA-256 hex digest incorporating case-insensitive alias, exact POSIX path,
    /// file size, and millisecond-precision modification timestamp so server edits auto-invalidate.
    static func cacheKey(alias: String, posixPath: String, size: Int64, modifiedUTC: Date) -> String {
        let millis = Int64((modifiedUTC.timeIntervalSince1970 * 1000.0).rounded())
        let payload = "\(alias.lowercased())\0\(posixPath)\0\(size)\0\(millis)"
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Cache filename `<sha256>[.<sanitizedExt>]` so PDFKit/ImageIO/QuickLook retain type hints.
    static func cacheFilename(alias: String, posixPath: String, size: Int64, modifiedUTC: Date) -> String {
        let key = cacheKey(alias: alias, posixPath: posixPath, size: size, modifiedUTC: modifiedUTC)
        let leaf = SftpPath.leaf(posixPath)
        let ext = sanitizedExtension(from: leaf)
        return ext.isEmpty ? key : "\(key).\(ext)"
    }

    static func sanitizedExtension(from filename: String) -> String {
        let raw = (filename as NSString).pathExtension.lowercased()
        guard !raw.isEmpty, raw.count <= 16 else { return "" }
        let valid = raw.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57) || (s.value >= 97 && s.value <= 122)
        }
        return valid ? raw : ""
    }

    /// Classifies whether an SFTP file is previewable natively as image, PDF, or text.
    static func previewKind(for filename: String) -> RemotePreviewKind {
        let leaf = (filename as NSString).lastPathComponent
        let ext = (leaf as NSString).pathExtension.lowercased()
        if ext == "pdf" { return .pdf }
        if !ext.isEmpty {
            if knownImageExtensions.contains(ext) { return .image }
            if knownTextExtensions.contains(ext) { return .text }
            if let utType = UTType(filenameExtension: ext) {
                if utType.conforms(to: .pdf) { return .pdf }
                if utType.conforms(to: .image) { return .image }
                if utType.conforms(to: .text) || utType.conforms(to: .sourceCode)
                    || utType.conforms(to: .json) || utType.conforms(to: .xml)
                    || utType.conforms(to: .yaml) || utType.conforms(to: .propertyList)
                {
                    return .text
                }
            }
        }
        if knownTextFilenames.contains(leaf.lowercased()) {
            return .text
        }
        return .unsupported
    }

    static func isPreviewable(_ filename: String) -> Bool {
        previewKind(for: filename) != .unsupported
    }

    private static let knownImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff",
        "bmp", "ico", "icns", "svg", "avif", "jp2", "jxl"
    ]

    private static let knownTextExtensions: Set<String> = [
        "txt", "md", "markdown", "rst", "log", "csv", "tsv", "json", "jsonl", "jsonc",
        "xml", "yaml", "yml", "toml", "ini", "cfg", "conf", "env", "properties",
        "swift", "cs", "c", "h", "cpp", "cc", "cxx", "hpp", "m", "mm",
        "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx",
        "py", "pyi", "rb", "go", "rs", "java", "kt", "kts", "scala", "php", "lua", "r",
        "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd",
        "html", "htm", "css", "scss", "sass", "less", "sql", "graphql", "gql",
        "plist", "xcconfig", "gradle", "cmake", "mk", "diff", "patch",
        "gitignore", "gitattributes", "editorconfig", "dockerignore", "npmrc", "eslintrc"
    ]

    private static let knownTextFilenames: Set<String> = [
        "readme", "license", "licence", "makefile", "dockerfile", "vagrantfile",
        "gemfile", "podfile", "procfile", "justfile", "changelog", "authors",
        "contributing", ".gitignore", ".gitattributes", ".editorconfig", ".env"
    ]

    // MARK: - Cache Operations

    func cachedFile(alias: String, posixPath: String, size: Int64, modifiedUTC: Date) -> URL? {
        ensureBootstrapped()
        let filename = Self.cacheFilename(alias: alias, posixPath: posixPath, size: size, modifiedUTC: modifiedUTC)
        let target = rootURL.appendingPathComponent(filename, isDirectory: false)
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.path) else {
            if let removed = entries.removeValue(forKey: filename) {
                totalBytes = max(0, totalBytes - removed.size)
            }
            return nil
        }
        clock &+= 1
        if var existing = entries[filename] {
            existing.lastAccess = clock
            entries[filename] = existing
        } else {
            let diskSize = Self.fileSize(at: target)
            entries[filename] = Entry(filename: filename, size: diskSize, lastAccess: clock)
            totalBytes += diskSize
        }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
        return target
    }

    @discardableResult
    func store(data: Data, alias: String, posixPath: String, size: Int64, modifiedUTC: Date) throws -> URL {
        let byteCount = Int64(data.count)
        guard byteCount <= maxBytes else {
            throw RemotePreviewCacheError.exceedsCapacity(byteCount: byteCount, maxBytes: maxBytes)
        }
        ensureBootstrapped()
        try ensureDirectory()
        let filename = Self.cacheFilename(alias: alias, posixPath: posixPath, size: size, modifiedUTC: modifiedUTC)
        let destination = rootURL.appendingPathComponent(filename, isDirectory: false)
        let temp = rootURL.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: false)
        do {
            try data.write(to: temp, options: .atomic)
            try replaceFile(at: destination, with: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        recordStored(filename: filename, size: byteCount)
        evictIfNeeded(protecting: filename)
        return destination
    }

    @discardableResult
    func store(fromFile sourceURL: URL, alias: String, posixPath: String, size: Int64, modifiedUTC: Date, removeSource: Bool = false) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw RemotePreviewCacheError.unreadableSource
        }
        let diskSize = Self.fileSize(at: sourceURL)
        guard diskSize <= maxBytes else {
            if removeSource { try? fm.removeItem(at: sourceURL) }
            throw RemotePreviewCacheError.exceedsCapacity(byteCount: diskSize, maxBytes: maxBytes)
        }
        ensureBootstrapped()
        try ensureDirectory()
        let filename = Self.cacheFilename(alias: alias, posixPath: posixPath, size: size, modifiedUTC: modifiedUTC)
        let destination = rootURL.appendingPathComponent(filename, isDirectory: false)
        let temp = rootURL.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: false)
        do {
            if removeSource {
                do {
                    try fm.moveItem(at: sourceURL, to: temp)
                } catch {
                    try fm.copyItem(at: sourceURL, to: temp)
                    try? fm.removeItem(at: sourceURL)
                }
            } else {
                try fm.copyItem(at: sourceURL, to: temp)
            }
            try replaceFile(at: destination, with: temp)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        recordStored(filename: filename, size: diskSize)
        evictIfNeeded(protecting: filename)
        return destination
    }

    func currentTotalBytes() -> Int64 {
        ensureBootstrapped()
        return totalBytes
    }

    func entryCount() -> Int {
        ensureBootstrapped()
        return entries.count
    }

    func contains(alias: String, posixPath: String, size: Int64, modifiedUTC: Date) -> Bool {
        ensureBootstrapped()
        let filename = Self.cacheFilename(alias: alias, posixPath: posixPath, size: size, modifiedUTC: modifiedUTC)
        let target = rootURL.appendingPathComponent(filename, isDirectory: false)
        return entries[filename] != nil && FileManager.default.fileExists(atPath: target.path)
    }

    func clear() {
        let fm = FileManager.default
        if let contents = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) {
            for item in contents { try? fm.removeItem(at: item) }
        }
        entries.removeAll()
        totalBytes = 0
        bootstrapped = true
    }

    // MARK: - Internals

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    private func ensureBootstrapped() {
        guard !bootstrapped else { return }
        bootstrapped = true
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else { return }

        struct DiskEntry {
            let name: String
            let size: Int64
            let date: Date
        }
        var found: [DiskEntry] = []
        for url in items {
            let name = url.lastPathComponent
            if name.hasPrefix(".tmp-") {
                try? fm.removeItem(at: url)
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            found.append(DiskEntry(
                name: name,
                size: Int64(values.fileSize ?? 0),
                date: values.contentModificationDate ?? .distantPast
            ))
        }
        found.sort { $0.date < $1.date }
        for item in found {
            clock &+= 1
            entries[item.name] = Entry(filename: item.name, size: item.size, lastAccess: clock)
            totalBytes += item.size
        }
        evictIfNeeded(protecting: nil)
    }

    private func replaceFile(at destination: URL, with temp: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: destination)
        }
    }

    private func recordStored(filename: String, size: Int64) {
        if let previous = entries[filename] {
            totalBytes = max(0, totalBytes - previous.size)
        }
        clock &+= 1
        entries[filename] = Entry(filename: filename, size: size, lastAccess: clock)
        totalBytes += size
    }

    private func evictIfNeeded(protecting protectedFilename: String?) {
        guard totalBytes > maxBytes else { return }
        let fm = FileManager.default
        let ordered = entries.values
            .filter { $0.filename != protectedFilename }
            .sorted { $0.lastAccess < $1.lastAccess }
        for victim in ordered {
            guard totalBytes > maxBytes else { break }
            let url = rootURL.appendingPathComponent(victim.filename, isDirectory: false)
            try? fm.removeItem(at: url)
            entries.removeValue(forKey: victim.filename)
            totalBytes = max(0, totalBytes - victim.size)
        }
    }

    private static func fileSize(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
            return Int64(size)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            return size.int64Value
        }
        return 0
    }
}
