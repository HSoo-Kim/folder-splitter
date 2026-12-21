import Foundation

/// Translates HFS+/APFS on-disk `:` to user-facing `/` and back (Finder convention).
enum FileName {
    static func display(_ name: String) -> String { name.replacingOccurrences(of: ":", with: "/") }
    static func disk(_ name: String) -> String { name.replacingOccurrences(of: "/", with: ":") }
}

/// Parsing and display of paths typed or pasted by the user (local paths and `sftp://` locations).
enum PathText {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// NFC form used for every comparison and match (macOS often stores Korean names as NFD).
    @inline(__always)
    static func nfc(_ text: String) -> String { text.precomposedStringWithCanonicalMapping }

    /// True when the text is meant as a location rather than a name search:
    /// `/…`, `~`, `~/…`, `file://…`, `sftp://…`, or a quoted variant of those.
    static func looksLikePath(_ text: String) -> Bool {
        let value = unquoted(text)
        return value.hasPrefix("/") || value == "~" || value.hasPrefix("~/")
            || value.hasPrefix("file://") || SftpPath.hasScheme(value)
    }

    /// Resolves typed or pasted text to a local or SFTP `URL`. Accepts surrounding quotes,
    /// `sftp://Alias/path`, `file://` URLs, `~`, shell-escaped spaces (`My\ Folder`) and
    /// paths relative to `base` (including POSIX paths relative to an `sftp://` base!).
    /// Returns nil for empty text. Does not check existence.
    static func resolve(_ text: String, relativeTo base: URL? = nil) -> URL? {
        var value = unquoted(text)
        guard !value.isEmpty else { return nil }
        if SftpPath.hasScheme(value) {
            return SftpPath.parse(value).flatMap(LocationURL.sftpURL(_:))
        }
        if value.hasPrefix("file://"), let url = URL(string: value), url.isFileURL {
            return url.standardizedFileURL
        }
        // When navigating inside an SFTP folder, `/abs` or `sub/dir` resolves on that server.
        if let base, let remoteBase = LocationURL.sftpPath(from: base) {
            if value.hasPrefix("/") {
                return LocationURL.sftpURL(alias: remoteBase.alias, posixPath: value)
            }
            let joined = remoteBase.path == "/" ? "/\(value)" : "\(remoteBase.path)/\(value)"
            return LocationURL.sftpURL(alias: remoteBase.alias, posixPath: joined)
        }
        if value.contains("\\") {
            var unescaped = ""
            var escaping = false
            for ch in value {
                if escaping { unescaped.append(ch); escaping = false }
                else if ch == "\\" { escaping = true }
                else { unescaped.append(ch) }
            }
            value = unescaped
        }
        if value == "~" { return home }
        if value.hasPrefix("~/") { return home.appendingPathComponent(String(value.dropFirst(2))).standardizedFileURL }
        if value.hasPrefix("/") { return URL(fileURLWithPath: value).standardizedFileURL }
        guard let base else { return nil }
        return base.appendingPathComponent(value).standardizedFileURL
    }

    /// `~/Documents/Report` for paths inside the home folder, `sftp://Alias/path` for SFTP,
    /// or the full local path otherwise.
    static func abbreviated(_ url: URL) -> String {
        if let remote = LocationURL.sftpPath(from: url) { return remote.description }
        let path = url.standardizedFileURL.path
        let homePath = home.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }

    /// Is `url` equal to or inside `folder`?
    static func isWithin(_ url: URL, _ folder: URL) -> Bool {
        if LocationURL.isSFTP(url) || LocationURL.isSFTP(folder) {
            return LocationURL.isWithin(url, folder)
        }
        let path = url.standardizedFileURL.path
        let root = folder.standardizedFileURL.path
        return path == root || root == "/" || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    private static func unquoted(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’")]
        where value.count >= 2 && value.hasPrefix(open) && value.hasSuffix(close) {
            value = String(value.dropFirst().dropLast())
            break
        }
        return value
    }
}

/// Number and date formatting that follows the app language (EN, KO, ZH-CN, JA).
enum Format {
    /// Finder-style decimal file size in the active app language.
    /// ByteCountFormatter always follows the system locale, so we format explicitly.
    static func bytes(_ count: Int64) -> String {
        let lang = Loc.resolvedLanguage
        if count < 1000 {
            let n = max(count, 0)
            switch lang {
            case .korean: return "\(n)바이트"
            case .chineseSimplified: return "\(n) 字节"
            case .japanese: return "\(n) バイト"
            case .english, .system:
                return n <= 0 ? "Zero bytes" : n == 1 ? "1 byte" : "\(n) bytes"
            }
        }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var value = Double(count) / 1000
        var unit = 0
        while value >= 999.95 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let digits = unit == 0 ? 0 : unit == 1 ? 1 : 2
        var number = String(format: "%.\(digits)f", value)
        if digits > 0 {
            while number.hasSuffix("0") { number.removeLast() }
            if number.hasSuffix(".") { number.removeLast() }
        }
        return lang == .korean ? number + units[unit] : number + " " + units[unit]
    }

    /// Relative date + time formatted in the active app language.
    static func date(_ date: Date) -> String {
        switch Loc.resolvedLanguage {
        case .korean: return koreanDate.string(from: date)
        case .chineseSimplified: return chineseDate.string(from: date)
        case .japanese: return japaneseDate.string(from: date)
        case .english, .system: return englishDate.string(from: date)
        }
    }

    private static let koreanDate = makeDateFormatter("ko_KR")
    private static let englishDate = makeDateFormatter("en_US")
    private static let chineseDate = makeDateFormatter("zh_CN")
    private static let japaneseDate = makeDateFormatter("ja_JP")
    private static func makeDateFormatter(_ locale: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }

    /// "1 item" / "12 items" / "항목 12개" / "12 个项目" / "12 項目".
    static func items(_ count: Int) -> String {
        switch Loc.resolvedLanguage {
        case .korean: return "항목 \(count.formatted())개"
        case .chineseSimplified: return "\(count.formatted()) 个项目"
        case .japanese: return "\(count.formatted()) 項目"
        case .english, .system:
            return count == 1 ? "1 item" : "\(count.formatted()) items"
        }
    }
}
