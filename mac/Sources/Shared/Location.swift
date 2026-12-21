import Foundation

// Exact Windows `SftpPath` + unified `LocationURL` utilities for local `file://` and remote
// `sftp://<alias><posix-path>` addresses. Application strings preserve literal spaces, `#`
// and `%` without URI percent-encoding; Foundation `URL` transport encodes them losslessly.

struct SftpPath: Hashable, Codable, Sendable, CustomStringConvertible {
    static let trashFolderName = ".foldersplitter-trash"
    private static let batchStampFormat = "yyyyMMdd'T'HHmmssSSS'Z'"

    let alias: String
    let path: String

    init(alias: String, path: String) {
        self.alias = alias
        self.path = (try? Self.normalize(path)) ?? "/"
    }

    /// Exact Windows application address string: `sftp://Alias/exact/posix/path`.
    var description: String { "sftp://\(alias)\(path)" }

    /// Case-insensitive alias, case-sensitive POSIX path key for equality/dedup lookups.
    var canonicalKey: String { "sftp://\(alias.lowercased())\(path)" }

    static func hasScheme(_ value: String) -> Bool {
        value.count >= 7 && value.prefix(7).lowercased() == "sftp://"
    }

    /// 2–48 chars using ASCII letters, digits, `.`, `-`, `_`, and never `".."`.
    static func isValidAlias(_ alias: String) -> Bool {
        guard alias.count >= 2, alias.count <= 48, alias != ".." else { return false }
        return alias.unicodeScalars.allSatisfy { s in
            let v = s.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
                || v == 46 || v == 45 || v == 95
        }
    }

    static func parse(_ value: String) -> SftpPath? {
        guard hasScheme(value) else { return nil }
        guard !value.unicodeScalars.contains(where: isControlScalar) else { return nil }
        let rest = value.dropFirst(7)
        let alias: String
        let rawPath: String
        if let slash = rest.firstIndex(of: "/") {
            alias = String(rest[..<slash])
            rawPath = String(rest[slash...])
        } else {
            alias = String(rest)
            rawPath = "/"
        }
        guard isValidAlias(alias), let normalized = try? normalize(rawPath) else { return nil }
        return SftpPath(alias: alias, path: normalized)
    }

    enum PathError: Error, LocalizedError {
        case notAbsolute
        case invalidName

        var errorDescription: String? {
            switch self {
            case .notAbsolute: return "Expected an absolute server path."
            case .invalidName: return "Invalid server file name."
            }
        }
    }

    static func normalize(_ path: String) throws -> String {
        guard path.hasPrefix("/") else { throw PathError.notAbsolute }
        var segments: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == ".." {
                if !segments.isEmpty { segments.removeLast() }
            } else if part != "." {
                segments.append(part)
            }
        }
        return "/" + segments.joined(separator: "/")
    }

    static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return false }
        return !name.unicodeScalars.contains(where: isControlScalar)
    }

    static func inTrash(_ path: String) -> Bool {
        path.hasSuffix("/" + trashFolderName) || path.contains("/" + trashFolderName + "/")
    }

    static func isTrashRoot(_ path: String) -> Bool {
        path.hasSuffix("/" + trashFolderName)
    }

    static func join(_ parent: String, _ name: String) throws -> String {
        guard isValidName(name) else { throw PathError.invalidName }
        let base = parent == "/" ? "" : (parent.hasSuffix("/") ? String(parent.dropLast()) : parent)
        return base + "/" + name
    }

    static func parent(_ path: String) -> String {
        guard path != "/", let index = path.lastIndex(of: "/") else { return "/" }
        return index == path.startIndex ? "/" : String(path[..<index])
    }

    static func leaf(_ path: String) -> String {
        guard let index = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: index)...])
    }

    static func isSameOrDescendant(_ ancestor: String, _ candidate: String) -> Bool {
        if ancestor == "/" { return candidate.hasPrefix("/") }
        return candidate == ancestor || candidate.hasPrefix(ancestor + "/")
    }

    // MARK: - Server trash batch timestamps (`yyyyMMdd'T'HHmmssfff'Z'-<32hex>`)

    static func newTrashBatch(now: Date = Date()) -> String {
        let stamp = utcBatchFormatter.string(from: now)
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "\(stamp)-\(hex)"
    }

    static func isValidTrashBatch(_ name: String) -> Bool {
        trashBatchDate(name) != nil
    }

    static func trashBatchDate(_ name: String) -> Date? {
        let utf8 = Array(name.utf8)
        guard utf8.count == 52, utf8[19] == UInt8(ascii: "-") else { return nil }
        for byte in utf8[20..<52] {
            let isHex = (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
            guard isHex else { return nil }
        }
        let prefix = String(name.prefix(19))
        return utcBatchFormatter.date(from: prefix)
    }

    static func trashBatchLabel(_ name: String, timeZone: TimeZone = .current) -> String {
        guard let date = trashBatchDate(name) else { return name }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(formatter.string(from: date)) · \(name.suffix(6))"
    }

    private static let utcBatchFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = batchStampFormat
        return formatter
    }()

    static func isControlScalar(_ scalar: UnicodeScalar) -> Bool {
        scalar.value < 0x20 || (scalar.value >= 0x7F && scalar.value <= 0x9F)
    }
}

/// Unified helpers for local `file://` and remote `sftp://` `URL`s across all slices.
enum LocationURL {
    static func isSFTP(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "sftp"
    }

    static func isLocal(_ url: URL) -> Bool {
        url.isFileURL
    }

    static func isRemote(_ url: URL) -> Bool {
        isSFTP(url)
    }

    static func isArchive(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "fs-archive"
    }

    static func isRecent(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "fs-recent"
    }

    static func isVirtual(_ url: URL) -> Bool {
        isArchive(url) || isRecent(url)
    }

    /// Parses a virtual `fs-archive:///<encoded-archive>[#<encoded-inner>]` URL into its local
    /// archive file URL and normalized inner path.
    static func archiveComponents(from url: URL) -> (archive: URL, innerPath: String)? {
        guard isArchive(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let archivePath = PathText.nfc(components.path)
        guard archivePath.hasPrefix("/"), !archivePath.contains("\0") else { return nil }
        let inner = PathText.nfc(components.fragment ?? "")
            .split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
            .joined(separator: "/")
        return (URL(fileURLWithPath: archivePath).standardizedFileURL, inner)
    }

    /// Builds a canonical `fs-archive:///<encoded-archive>[#<encoded-inner>]` virtual URL.
    static func archiveURL(file: URL, innerPath: String = "") -> URL {
        let normalizedArchivePath = PathText.nfc(file.standardizedFileURL.path)
        var components = URLComponents()
        components.scheme = "fs-archive"
        components.host = ""
        components.percentEncodedPath = percentEncodePosixPath(normalizedArchivePath)
        let normalizedInner = PathText.nfc(innerPath)
            .split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
            .joined(separator: "/")
        if !normalizedInner.isEmpty {
            components.percentEncodedFragment = percentEncodePosixPath(normalizedInner)
        }
        return components.url ?? URL(string: "fs-archive:///")!
    }

    /// Losslessly converts an `SftpPath` into a Foundation `URL`, percent-encoding path segments
    /// so literal spaces, `#`, `%`, and `?` survive `URL` transport and decode back identically.
    static func sftpURL(_ location: SftpPath) -> URL? {
        sftpURL(alias: location.alias, posixPath: location.path)
    }

    static func sftpURL(alias: String, posixPath: String) -> URL? {
        guard SftpPath.isValidAlias(alias), let normalized = try? SftpPath.normalize(posixPath) else { return nil }
        var components = URLComponents()
        components.scheme = "sftp"
        components.host = alias
        components.percentEncodedPath = percentEncodePosixPath(normalized)
        return components.url
    }

    static func sftpPath(from url: URL) -> SftpPath? {
        guard isSFTP(url), let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let alias = components.host, SftpPath.isValidAlias(alias) else { return nil }
        let raw = components.path.isEmpty ? "/" : components.path
        guard let normalized = try? SftpPath.normalize(raw) else { return nil }
        return SftpPath(alias: alias, path: normalized)
    }

    static func sftpAlias(of url: URL) -> String? {
        sftpPath(from: url)?.alias
    }

    static func sftpPosixPath(of url: URL) -> String? {
        sftpPath(from: url)?.path
    }

    static func normalize(_ url: URL) -> URL {
        if url.isFileURL { return url.standardizedFileURL }
        if let remote = sftpPath(from: url), let rebuilt = sftpURL(remote) { return rebuilt }
        return url
    }

    /// Persisted string format: `/local/path` for local URLs (backward compatible), literal
    /// `sftp://Alias/exact/posix/path` for remote URLs, and full URL string for virtual views.
    static func serialize(_ url: URL) -> String {
        if let remote = sftpPath(from: url) { return remote.description }
        if isVirtual(url) { return url.absoluteString }
        return PathText.nfc(url.standardizedFileURL.path)
    }

    /// Parses a persisted string (`/local/path`, `sftp://Alias/path`, or virtual `fs-*://`) back into a `URL`.
    static func parse(_ string: String, isDirectory: Bool = true) -> URL? {
        if SftpPath.hasScheme(string) {
            return SftpPath.parse(string).flatMap(sftpURL(_:))
        }
        if string.hasPrefix("fs-archive://") || string.hasPrefix("fs-recent://") {
            return URL(string: string)
        }
        guard string.hasPrefix("/"), !string.contains("\0") else { return nil }
        return URL(fileURLWithPath: string, isDirectory: isDirectory).standardizedFileURL
    }

    static func parent(of url: URL) -> URL? {
        if let remote = sftpPath(from: url) {
            guard remote.path != "/" else { return nil }
            return sftpURL(alias: remote.alias, posixPath: SftpPath.parent(remote.path))
        }
        if isRecent(url) { return nil }
        if let (archive, innerPath) = archiveComponents(from: url) {
            if innerPath.isEmpty {
                return archive.deletingLastPathComponent().standardizedFileURL
            }
            let parts = innerPath.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count <= 1 {
                return archiveURL(file: archive, innerPath: "")
            }
            return archiveURL(file: archive, innerPath: parts.dropLast().joined(separator: "/"))
        }
        let std = url.standardizedFileURL
        guard std.path != "/" else { return nil }
        return std.deletingLastPathComponent().standardizedFileURL
    }

    static func appendingComponent(_ name: String, to url: URL, isDirectory: Bool = false) -> URL? {
        if let remote = sftpPath(from: url) {
            guard let joined = try? SftpPath.join(remote.path, name) else { return nil }
            return sftpURL(alias: remote.alias, posixPath: joined)
        }
        return url.standardizedFileURL.appendingPathComponent(name, isDirectory: isDirectory).standardizedFileURL
    }

    static func leafName(of url: URL) -> String {
        if let remote = sftpPath(from: url) {
            let leaf = SftpPath.leaf(remote.path)
            return leaf.isEmpty ? remote.alias : leaf
        }
        return PathText.nfc(url.lastPathComponent)
    }

    /// User-facing name for tabs, breadcrumbs and menus (handles server trash, batch folders, and virtual views).
    static func displayName(of url: URL) -> String {
        if let remote = sftpPath(from: url) {
            let leaf = SftpPath.leaf(remote.path)
            if leaf.isEmpty { return remote.alias }
            if leaf == SftpPath.trashFolderName {
                return tr("Server trash", "서버 휴지통", "服务器回收站", "サーバーのごみ箱")
            }
            if SftpPath.inTrash(remote.path), SftpPath.isValidTrashBatch(leaf) {
                return SftpPath.trashBatchLabel(leaf)
            }
            return leaf
        }
        if isRecent(url) {
            return uiText("Recent items")
        }
        if let (archive, innerPath) = archiveComponents(from: url) {
            if innerPath.isEmpty { return PathText.nfc(archive.lastPathComponent) }
            let leaf = innerPath.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init)
            return PathText.nfc(leaf ?? archive.lastPathComponent)
        }
        return PathText.nfc(url.lastPathComponent)
    }

    static func abbreviated(_ url: URL) -> String {
        if let remote = sftpPath(from: url) { return remote.description }
        if isRecent(url) { return uiText("Recent items") }
        if let (archive, innerPath) = archiveComponents(from: url) {
            let base = PathText.abbreviated(archive)
            return innerPath.isEmpty ? base : "\(base)/\(innerPath)"
        }
        return PathText.abbreviated(url)
    }

    static func sameLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        if let a = sftpPath(from: lhs), let b = sftpPath(from: rhs) {
            return a.canonicalKey == b.canonicalKey
        }
        if isVirtual(lhs) || isVirtual(rhs) {
            return lhs.absoluteString == rhs.absoluteString
        }
        guard lhs.isFileURL && rhs.isFileURL else { return false }
        return lhs.standardizedFileURL == rhs.standardizedFileURL
    }

    static func isWithin(_ url: URL, _ folder: URL) -> Bool {
        if let a = sftpPath(from: url), let b = sftpPath(from: folder) {
            return a.alias.caseInsensitiveCompare(b.alias) == .orderedSame
                && SftpPath.isSameOrDescendant(b.path, a.path)
        }
        guard url.isFileURL && folder.isFileURL else { return false }
        return PathText.isWithin(url, folder)
    }

    private static func percentEncodePosixPath(_ path: String) -> String {
        let hex: [UInt8] = Array("0123456789ABCDEF".utf8)
        var out = String()
        out.reserveCapacity(path.utf8.count + 8)
        for byte in path.utf8 {
            // Keep RFC 3986 unreserved + `/` literal; percent-encode everything else (spaces, `#`, `%`, `?`, UTF-8).
            let isUnreserved = (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
                || (byte >= 48 && byte <= 57) || byte == 45 || byte == 46 || byte == 95 || byte == 126 || byte == 47
            if isUnreserved {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append("%")
                out.append(Character(UnicodeScalar(hex[Int(byte >> 4)])))
                out.append(Character(UnicodeScalar(hex[Int(byte & 0x0F)])))
            }
        }
        return out
    }
}
