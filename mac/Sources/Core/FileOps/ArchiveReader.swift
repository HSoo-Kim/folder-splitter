import Foundation
import UniformTypeIdentifiers

enum ArchiveReaderError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedFormat(String)
    case archiveNotFound(URL)
    case unsafePath(String)
    case symlinkNotAllowed(String)
    case entryNotFound(String)
    case notAFile(String)
    case corruptOrUnreadable(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let name):
            return tr("“\(name)” cannot be browsed as an archive.",
                      "‘\(name)’은(는) 탐색할 수 있는 압축 형식이 아닙니다.",
                      "无法浏览压缩文件“\(name)”。",
                      "「\(name)」は閲覧に対応していない圧縮形式です。")
        case .archiveNotFound(let url):
            return tr("The archive “\(url.lastPathComponent)” could not be found.",
                      "압축 파일 ‘\(url.lastPathComponent)’을(를) 찾을 수 없습니다.",
                      "找不到压缩文件“\(url.lastPathComponent)”。",
                      "圧縮ファイル「\(url.lastPathComponent)」が見つかりません。")
        case .unsafePath(let path):
            return tr("Refused to access unsafe archive path “\(path)”.",
                      "안전하지 않은 압축 경로 ‘\(path)’에 대한 접근이 거부되었습니다.",
                      "已拒绝访问不安全的压缩路径“\(path)”。",
                      "安全でないアーカイブパス「\(path)」へのアクセスを拒否しました。")
        case .symlinkNotAllowed(let path):
            return tr("Symbolic links inside archives (“\(path)”) cannot be opened or extracted directly.",
                      "압축 파일 안의 심볼릭 링크(‘\(path)’)는 직접 열거나 추출할 수 없습니다.",
                      "无法直接打开或提取压缩文件中的符号链接（“\(path)”）。",
                      "アーカイブ内のシンボリックリンク（「\(path)」）は直接開いたり展開したりできません。")
        case .entryNotFound(let path):
            return tr("“\(path)” was not found inside the archive.",
                      "압축 파일 안에서 ‘\(path)’을(를) 찾을 수 없습니다.",
                      "在压缩文件中找不到“\(path)”。",
                      "アーカイブ内に「\(path)」が見つかりません。")
        case .notAFile(let path):
            return tr("“\(path)” is a folder inside the archive, not a file.",
                      "‘\(path)’은(는) 파일이 아니라 압축 파일 안의 폴더입니다.",
                      "“\(path)”是压缩文件中的文件夹，而不是文件。",
                      "「\(path)」はアーカイブ内のファイルではなくフォルダーです。")
        case .corruptOrUnreadable(let name):
            return tr("The archive “\(name)” is empty, damaged, or cannot be read.",
                      "압축 파일 ‘\(name)’이(가) 비어 있거나 손상되어 읽을 수 없습니다.",
                      "压缩文件“\(name)”为空、已损坏或无法读取。",
                      "圧縮ファイル「\(name)」が空、破損している、または読み取れません。")
        case .failed(let detail):
            return tr("Couldn’t read archive: \(detail)",
                      "압축 파일을 읽을 수 없습니다: \(detail)",
                      "无法读取压缩文件：\(detail)",
                      "アーカイブを読み取れませんでした: \(detail)")
        }
    }
}

/// AppKit-free virtual archive browser and safe single-entry extractor.
/// Virtual URLs use the lossless form:
/// `fs-archive:///<percent-encoded-archive-path>[#<percent-encoded-inner-path>]`
enum ArchiveReader {
    static let scheme = "fs-archive"

    /// Archive container formats supported for inline directory browsing.
    static func isBrowsableFormat(_ format: ArchiveFormat) -> Bool {
        switch format {
        case .zip, .tar, .tarGz, .tarBz2, .tarXz, .cpio, .xar:
            return true
        case .tarZst:
            return ArchiveExtractor.findExternalTool(["zstd", "unzstd"]) != nil
        case .sevenZip, .rar, .gz, .bz2, .xz, .zst:
            return false
        }
    }

    static func isBrowsableArchive(_ url: URL) -> Bool {
        guard let fmt = ArchiveExtractor.format(for: url) else { return false }
        return isBrowsableFormat(fmt)
    }

    /// True only when `url` is an existing regular file with a browsable archive format.
    static func isBrowsableArchiveFile(_ url: URL) -> Bool {
        isBrowsableArchive(url) && ArchiveExtractor.isSupportedArchiveFile(url)
    }

    static func isArchiveLocation(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme
    }

    /// Constructs a lossless virtual URL pointing to the archive root or an inner folder/file.
    static func archiveURL(file: URL, innerPath: String = "") -> URL {
        let normalizedArchivePath = PathText.nfc(file.standardizedFileURL.path)
        var components = URLComponents()
        components.scheme = scheme
        components.host = ""
        components.percentEncodedPath = percentEncodePath(normalizedArchivePath)
        let normalizedInner = normalizeInnerPathPreservingTraversal(innerPath)
        if !normalizedInner.isEmpty {
            components.percentEncodedFragment = percentEncodePath(normalizedInner)
        }
        return components.url ?? URL(string: "\(scheme):///")!
    }

    /// Decodes a virtual archive URL back into its local archive `URL` and normalized inner path.
    static func parse(_ url: URL) -> (archive: URL, innerPath: String)? {
        guard isArchiveLocation(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let archivePath = PathText.nfc(components.path)
        guard archivePath.hasPrefix("/"), !archivePath.contains("\0") else { return nil }
        let inner = normalizeInnerPathPreservingTraversal(components.fragment ?? "")
        return (URL(fileURLWithPath: archivePath).standardizedFileURL, inner)
    }

    /// Parent of a virtual archive location:
    /// - inside a subfolder: parent subfolder (or archive root)
    /// - at archive root: the local directory containing the archive file
    static func parent(of url: URL) -> URL? {
        guard let (archive, innerPath) = parse(url) else { return nil }
        if innerPath.isEmpty {
            return archive.deletingLastPathComponent().standardizedFileURL
        }
        let parts = innerPath.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count <= 1 {
            return archiveURL(file: archive, innerPath: "")
        }
        let parentInner = parts.dropLast().joined(separator: "/")
        return archiveURL(file: archive, innerPath: parentInner)
    }

    static func displayName(of url: URL) -> String? {
        guard let (archive, innerPath) = parse(url) else { return nil }
        if innerPath.isEmpty {
            return PathText.nfc(archive.lastPathComponent)
        }
        let last = innerPath.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init)
        return PathText.nfc(last ?? archive.lastPathComponent)
    }

    /// Lists direct children (files and folders, synthesizing intermediate folders as needed)
    /// at `innerPath` inside `archive`.
    static func listEntries(in archive: URL, innerPath: String) throws -> [FileItem] {
        let stdArchive = archive.standardizedFileURL
        let format = try validateArchive(stdArchive)

        let targetPrefix: String
        if innerPath.isEmpty || innerPath == "/" {
            targetPrefix = ""
        } else {
            targetPrefix = try validateSafeInnerPath(innerPath, allowLeadingSlash: true)
        }

        let entries = try readTableOfContents(of: stdArchive, format: format)

        var byName: [String: (item: FileItem, explicit: Bool)] = [:]
        var folderExists = targetPrefix.isEmpty
        let prefixWithSlash = targetPrefix.isEmpty ? "" : targetPrefix + "/"

        for entry in entries {
            guard !entry.hasUnsafePath else { continue }
            let path = entry.normalizedPath
            guard !path.isEmpty else { continue }

            if !targetPrefix.isEmpty && path == targetPrefix {
                if entry.isDirectory { folderExists = true }
                continue
            }

            let relative: String
            if targetPrefix.isEmpty {
                relative = path
            } else if path.hasPrefix(prefixWithSlash) {
                folderExists = true
                relative = String(path.dropFirst(prefixWithSlash.count))
            } else {
                continue
            }
            guard !relative.isEmpty else { continue }

            if let slash = relative.firstIndex(of: "/") {
                let childName = String(relative[..<slash])
                guard !childName.isEmpty, childName != ".", childName != ".." else { continue }
                if byName[childName] == nil {
                    let childInner = targetPrefix.isEmpty ? childName : "\(targetPrefix)/\(childName)"
                    let synthetic = FileItem(
                        url: archiveURL(file: stdArchive, innerPath: childInner),
                        name: FileName.display(childName),
                        isDirectory: true,
                        isHidden: childName.hasPrefix("."),
                        size: nil,
                        modified: entry.modified,
                        kind: folderKindLabel(),
                        typeIdentifier: UTType.folder.identifier
                    )
                    byName[childName] = (synthetic, false)
                }
            } else {
                let childName = relative
                guard !childName.isEmpty, childName != ".", childName != ".." else { continue }
                let childInner = targetPrefix.isEmpty ? childName : "\(targetPrefix)/\(childName)"
                let item = FileItem(
                    url: archiveURL(file: stdArchive, innerPath: childInner),
                    name: FileName.display(childName),
                    isDirectory: entry.isDirectory,
                    isPackage: false,
                    isHidden: childName.hasPrefix("."),
                    isSymbolicLink: entry.isSymbolicLink,
                    isAlias: false,
                    size: entry.isDirectory ? nil : entry.size,
                    modified: entry.modified,
                    created: nil,
                    added: nil,
                    kind: entry.isDirectory ? folderKindLabel() : fileKindLabel(for: childName),
                    typeIdentifier: entry.isDirectory ? UTType.folder.identifier : fileTypeIdentifier(for: childName),
                    tags: [],
                    cloud: .none,
                    permissions: entry.permissions,
                    linkTarget: entry.linkTarget,
                    isRemote: false
                )
                if let existing = byName[childName] {
                    // Explicit entry upgrades a synthesized placeholder, and a directory entry wins if duplicated.
                    if !existing.explicit || (item.isDirectory && !existing.item.isDirectory) {
                        byName[childName] = (item, true)
                    }
                } else {
                    byName[childName] = (item, true)
                }
            }
        }

        guard folderExists else {
            throw ArchiveReaderError.entryNotFound(targetPrefix)
        }

        return byName.values.map(\.item).sorted { lhs, rhs in
            let cmp = lhs.name.localizedStandardCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.url.absoluteString < rhs.url.absoluteString
        }
    }

    /// Safely extracts a single regular file `innerPath` from `archive` into `destinationDir`,
    /// rejecting `..` traversal, absolute paths, and symlinks/hardlinks.
    @discardableResult
    static func extractEntry(_ innerPath: String, from archive: URL, to destinationDir: URL) throws -> URL {
        let stdArchive = archive.standardizedFileURL
        let format = try validateArchive(stdArchive)
        let safeInner = try validateSafeInnerPath(innerPath, allowLeadingSlash: false)
        guard !safeInner.isEmpty else { throw ArchiveReaderError.unsafePath(innerPath) }

        let entries = try readTableOfContents(of: stdArchive, format: format)
        guard let entry = entries.first(where: { $0.normalizedPath == safeInner }) else {
            throw ArchiveReaderError.entryNotFound(safeInner)
        }
        guard !entry.hasUnsafePath else {
            throw ArchiveReaderError.unsafePath(innerPath)
        }
        if entry.isSymbolicLink || entry.isHardLink {
            throw ArchiveReaderError.symlinkNotAllowed(safeInner)
        }
        if entry.isDirectory {
            throw ArchiveReaderError.notAFile(safeInner)
        }

        let leafName = PathText.nfc((safeInner as NSString).lastPathComponent)
        guard !leafName.isEmpty, leafName != ".", leafName != "..",
              !leafName.contains("/"), !leafName.contains("\0") else {
            throw ArchiveReaderError.unsafePath(innerPath)
        }

        let stdDest = destinationDir.standardizedFileURL
        try FileManager.default.createDirectory(at: stdDest, withIntermediateDirectories: true)
        let outputURL = stdDest.appendingPathComponent(FileName.disk(leafName), isDirectory: false).standardizedFileURL
        guard outputURL.deletingLastPathComponent().standardizedFileURL == stdDest else {
            throw ArchiveReaderError.unsafePath(innerPath)
        }

        try streamEntryToFile(entry: entry, from: stdArchive, format: format, outputURL: outputURL)
        return outputURL
    }

    /// Safely extracts a nested folder inside `archive` into `destinationDir/<folderName>`,
    /// skipping any unsafe traversal entries or symlinks/hardlinks.
    @discardableResult
    static func extractDirectory(_ innerPath: String, from archive: URL, to destinationDir: URL) throws -> URL {
        let stdArchive = archive.standardizedFileURL
        let format = try validateArchive(stdArchive)
        let safeInner = try validateSafeInnerPath(innerPath, allowLeadingSlash: false)
        guard !safeInner.isEmpty else { throw ArchiveReaderError.unsafePath(innerPath) }

        let entries = try readTableOfContents(of: stdArchive, format: format)
        let prefix = safeInner + "/"
        let folderName = PathText.nfc((safeInner as NSString).lastPathComponent)
        guard !folderName.isEmpty, folderName != ".", folderName != "..",
              !folderName.contains("/"), !folderName.contains("\0") else {
            throw ArchiveReaderError.unsafePath(innerPath)
        }

        let matching = entries.filter {
            !$0.hasUnsafePath && ($0.normalizedPath == safeInner || $0.normalizedPath.hasPrefix(prefix))
        }
        guard !matching.isEmpty else {
            throw ArchiveReaderError.entryNotFound(safeInner)
        }

        let stdDest = destinationDir.standardizedFileURL
        let rootDir = stdDest.appendingPathComponent(FileName.disk(folderName), isDirectory: true).standardizedFileURL
        guard rootDir.deletingLastPathComponent().standardizedFileURL == stdDest else {
            throw ArchiveReaderError.unsafePath(innerPath)
        }
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)

        for entry in matching {
            if entry.isSymbolicLink || entry.isHardLink { continue }
            guard entry.normalizedPath.hasPrefix(prefix) else { continue }
            let relative = String(entry.normalizedPath.dropFirst(prefix.count))
            guard !relative.isEmpty else { continue }
            let components = relative.split(separator: "/").map(String.init)
            guard !components.contains(".."), !components.contains("."), !components.isEmpty else { continue }

            var target = rootDir
            for part in components {
                target = target.appendingPathComponent(FileName.disk(part))
            }
            target = target.standardizedFileURL
            guard PathText.isWithin(target, rootDir) else { continue }

            if entry.isDirectory {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try streamEntryToFile(entry: entry, from: stdArchive, format: format, outputURL: target)
            }
        }

        return rootDir
    }

    // MARK: - Internal TOC & Extraction

    private enum TOCBackend: Sendable {
        case bsdtar
        case zipinfo
        case xar
    }

    private struct RawEntry: Sendable {
        let rawPath: String
        let normalizedPath: String
        let isDirectory: Bool
        let isSymbolicLink: Bool
        let isHardLink: Bool
        let hasUnsafePath: Bool
        let size: Int64?
        let modified: Date?
        let permissions: UInt32?
        let linkTarget: String?
        let backend: TOCBackend
    }

    private static func validateArchive(_ archive: URL) throws -> ArchiveFormat {
        guard let format = ArchiveExtractor.format(for: archive), isBrowsableFormat(format) else {
            throw ArchiveReaderError.unsupportedFormat(archive.lastPathComponent)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: archive.path, isDirectory: &isDir), !isDir.boolValue else {
            throw ArchiveReaderError.archiveNotFound(archive)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: archive.path),
           let size = attrs[.size] as? NSNumber, size.int64Value == 0 {
            throw ArchiveReaderError.corruptOrUnreadable(archive.lastPathComponent)
        }
        return format
    }

    private static func readTableOfContents(of archive: URL, format: ArchiveFormat) throws -> [RawEntry] {
        do {
            return try readWithBsdtar(archive: archive, format: format)
        } catch let tarError {
            if format == .zip {
                if let entries = try? readWithZipInfo(archive: archive) {
                    return entries
                }
            } else if format == .xar {
                if let entries = try? readWithXar(archive: archive) {
                    return entries
                }
            }
            throw tarError
        }
    }

    private static func readWithBsdtar(archive: URL, format: ArchiveFormat) throws -> [RawEntry] {
        var args: [String] = []
        if format == .tarZst {
            guard let zstd = ArchiveExtractor.findExternalTool(["zstd", "unzstd"]) else {
                throw ArchiveReaderError.unsupportedFormat(archive.lastPathComponent)
            }
            args.append(contentsOf: ["--use-compress-program", zstd.path])
        }
        args.append(contentsOf: ["-tvf", archive.path])

        let result = try runProcess(executable: "/usr/bin/tar", arguments: args)
        guard result.status == 0 else {
            let detail = String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if detail.isEmpty {
                throw ArchiveReaderError.corruptOrUnreadable(archive.lastPathComponent)
            }
            throw ArchiveReaderError.corruptOrUnreadable(archive.lastPathComponent)
        }

        guard let text = String(data: result.stdout, encoding: .utf8)
                ?? String(data: result.stdout, encoding: .isoLatin1) else {
            throw ArchiveReaderError.corruptOrUnreadable(archive.lastPathComponent)
        }

        let now = Date()
        var entries: [RawEntry] = []
        for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            if let entry = parseBsdtarVerboseLine(String(rawLine), now: now) {
                entries.append(entry)
            }
        }
        return entries
    }

    private static func readWithZipInfo(archive: URL) throws -> [RawEntry] {
        let result = try runProcess(executable: "/usr/bin/zipinfo", arguments: ["-l", "-T", archive.path])
        guard result.status == 0 else {
            throw ArchiveReaderError.corruptOrUnreadable(archive.lastPathComponent)
        }
        guard let text = String(data: result.stdout, encoding: .utf8)
                ?? String(data: result.stdout, encoding: .isoLatin1) else {
            throw ArchiveReaderError.corruptOrUnreadable(archive.lastPathComponent)
        }

        var entries: [RawEntry] = []
        for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            if let entry = parseZipInfoLine(String(rawLine)) {
                entries.append(entry)
            }
        }
        return entries
    }

    private static func readWithXar(archive: URL) throws -> [RawEntry] {
        let result = try runProcess(executable: "/usr/bin/xar", arguments: ["-tf", archive.path])
        guard result.status == 0 else {
            throw ArchiveReaderError.corruptOrUnreadable(archive.lastPathComponent)
        }
        guard let text = String(data: result.stdout, encoding: .utf8) else {
            throw ArchiveReaderError.corruptOrUnreadable(archive.lastPathComponent)
        }

        let rawPaths = text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).map(String.init)
        let normalizedSet = Set(rawPaths.map { normalizeArchiveMemberPath($0).normalized })
        var parentPrefixes = Set<String>()
        for path in normalizedSet {
            let parts = path.split(separator: "/")
            if parts.count > 1 {
                for count in 1..<parts.count {
                    parentPrefixes.insert(parts.prefix(count).joined(separator: "/"))
                }
            }
        }

        return rawPaths.compactMap { raw in
            let parsed = normalizeArchiveMemberPath(raw)
            guard !parsed.normalized.isEmpty else { return nil }
            let isDir = raw.hasSuffix("/") || parentPrefixes.contains(parsed.normalized)
            return RawEntry(
                rawPath: raw,
                normalizedPath: parsed.normalized,
                isDirectory: isDir,
                isSymbolicLink: false,
                isHardLink: false,
                hasUnsafePath: parsed.unsafe,
                size: nil,
                modified: nil,
                permissions: nil,
                linkTarget: nil,
                backend: .xar
            )
        }
    }

    private static func streamEntryToFile(
        entry: RawEntry,
        from archive: URL,
        format: ArchiveFormat,
        outputURL: URL
    ) throws {
        let tempURL = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".extract-\(UUID().uuidString).tmp", isDirectory: false)
        let fm = FileManager.default
        fm.createFile(atPath: tempURL.path, contents: nil)
        defer { try? fm.removeItem(at: tempURL) }

        let executable: String
        var arguments: [String] = []
        switch entry.backend {
        case .bsdtar:
            executable = "/usr/bin/tar"
            if format == .tarZst {
                guard let zstd = ArchiveExtractor.findExternalTool(["zstd", "unzstd"]) else {
                    throw ArchiveReaderError.unsupportedFormat(archive.lastPathComponent)
                }
                arguments.append(contentsOf: ["--use-compress-program", zstd.path])
            }
            arguments.append(contentsOf: ["-xOf", archive.path, "--", escapeBsdtarPattern(entry.rawPath)])
        case .zipinfo:
            executable = "/usr/bin/unzip"
            arguments = ["-p", archive.path, escapeBsdtarPattern(entry.rawPath)]
        case .xar:
            // Fallback for xar when bsdtar wasn't used: extract into isolated temp dir and copy file out.
            try extractXarSingleEntry(rawPath: entry.rawPath, from: archive, to: outputURL)
            return
        }

        let handle = try FileHandle(forWritingTo: tempURL)
        let stderrPipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = utf8Environment()
        process.standardOutput = handle
        process.standardError = stderrPipe

        let stderrBox = LockedData()
        let drainGroup = DispatchGroup()
        try process.run()
        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            drainGroup.leave()
        }
        process.waitUntilExit()
        drainGroup.wait()
        try? handle.close()

        guard process.terminationStatus == 0 else {
            let detail = String(data: stderrBox.value, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ArchiveReaderError.failed(detail.isEmpty ? "exit \(process.terminationStatus)" : detail)
        }

        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }
        try fm.moveItem(at: tempURL, to: outputURL)
    }

    private static func extractXarSingleEntry(rawPath: String, from archive: URL, to outputURL: URL) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("ArchiveXar-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let result = try runProcess(
            executable: "/usr/bin/xar",
            arguments: ["-xf", archive.path, rawPath, "-C", staging.path]
        )
        guard result.status == 0 else {
            let detail = String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ArchiveReaderError.failed(detail.isEmpty ? "xar exit \(result.status)" : detail)
        }
        let extracted = staging.appendingPathComponent(rawPath).standardizedFileURL
        guard PathText.isWithin(extracted, staging) else {
            throw ArchiveReaderError.unsafePath(rawPath)
        }
        let values = try extracted.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if values.isSymbolicLink == true {
            throw ArchiveReaderError.symlinkNotAllowed(rawPath)
        }
        if values.isDirectory == true {
            throw ArchiveReaderError.notAFile(rawPath)
        }
        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }
        try fm.moveItem(at: extracted, to: outputURL)
    }

    // MARK: - Line Parsers

    /// Parses a `bsdtar -tvf` line such as:
    /// `-rw-r--r--  0 501    20          7 Dec 21 13:51 한글 폴더/문서.txt`
    /// `lrwxr-xr-x  0 0      0           0 Dec 21 13:51 link -> /etc/passwd`
    private static func parseBsdtarVerboseLine(_ line: String, now: Date) -> RawEntry? {
        var idx = line.startIndex
        func skipSpaces() {
            while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
                idx = line.index(after: idx)
            }
        }
        func nextToken() -> Substring? {
            skipSpaces()
            guard idx < line.endIndex else { return nil }
            let start = idx
            while idx < line.endIndex, line[idx] != " " && line[idx] != "\t" {
                idx = line.index(after: idx)
            }
            return line[start..<idx]
        }

        guard let modeToken = nextToken(), modeToken.count >= 10 else { return nil }
        let modeStr = String(modeToken)
        let typeChar = modeStr.first!
        guard ["-", "d", "l", "h", "c", "b", "p", "s"].contains(typeChar) else { return nil }

        guard nextToken() != nil else { return nil } // link count
        guard nextToken() != nil else { return nil } // owner
        guard nextToken() != nil else { return nil } // group
        guard let sizeToken = nextToken() else { return nil }
        var sizeValue = Int64(sizeToken)
        if sizeValue == nil && sizeToken.hasSuffix(",") {
            // Character/block device: `major, minor`
            _ = nextToken()
            sizeValue = 0
        }

        guard let monthToken = nextToken(),
              let dayToken = nextToken(),
              let timeOrYearToken = nextToken() else { return nil }

        // Exactly one space separates the timestamp column from the raw path (preserving leading spaces in names).
        guard idx < line.endIndex, line[idx] == " " else { return nil }
        idx = line.index(after: idx)
        var rawPath = String(line[idx...])
        guard !rawPath.isEmpty else { return nil }

        let isSymlink = typeChar == "l"
        let isHardLink = typeChar == "h"
        var linkTarget: String? = nil

        if isSymlink, let arrow = rawPath.range(of: " -> ") {
            linkTarget = String(rawPath[arrow.upperBound...])
            rawPath = String(rawPath[..<arrow.lowerBound])
        } else if isHardLink, let marker = rawPath.range(of: " link to ") {
            linkTarget = String(rawPath[marker.upperBound...])
            rawPath = String(rawPath[..<marker.lowerBound])
        }

        let isDirectory = typeChar == "d" || (!isSymlink && !isHardLink && rawPath.hasSuffix("/"))
        let normalized = normalizeArchiveMemberPath(rawPath)
        guard !normalized.normalized.isEmpty || normalized.unsafe else { return nil }

        return RawEntry(
            rawPath: rawPath,
            normalizedPath: normalized.normalized,
            isDirectory: isDirectory,
            isSymbolicLink: isSymlink,
            isHardLink: isHardLink,
            hasUnsafePath: normalized.unsafe,
            size: isDirectory ? nil : sizeValue,
            modified: parseTarDate(month: String(monthToken), day: String(dayToken), timeOrYear: String(timeOrYearToken), now: now),
            permissions: parsePermissions(modeStr),
            linkTarget: linkTarget,
            backend: .bsdtar
        )
    }

    /// Parses a `zipinfo -l -T` line such as:
    /// `-rw-r--r--  2.1 unx        7 bX        9 defN 20261221.135100 path/file.txt`
    private static func parseZipInfoLine(_ line: String) -> RawEntry? {
        var idx = line.startIndex
        func skipSpaces() {
            while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
                idx = line.index(after: idx)
            }
        }
        func nextToken() -> Substring? {
            skipSpaces()
            guard idx < line.endIndex else { return nil }
            let start = idx
            while idx < line.endIndex, line[idx] != " " && line[idx] != "\t" {
                idx = line.index(after: idx)
            }
            return line[start..<idx]
        }

        guard let modeToken = nextToken(), modeToken.count >= 10 else { return nil }
        let modeStr = String(modeToken)
        let typeChar = modeStr.first!
        guard ["-", "d", "l"].contains(typeChar) else { return nil }
        guard nextToken() != nil, // version
              nextToken() != nil, // host OS
              let sizeToken = nextToken(),
              nextToken() != nil, // file type flags
              nextToken() != nil, // compressed size
              nextToken() != nil, // method
              let stampToken = nextToken() else { return nil }

        guard idx < line.endIndex, line[idx] == " " else { return nil }
        idx = line.index(after: idx)
        let rawPath = String(line[idx...])
        guard !rawPath.isEmpty else { return nil }

        let isSymlink = typeChar == "l"
        let isDirectory = typeChar == "d" || (!isSymlink && rawPath.hasSuffix("/"))
        let normalized = normalizeArchiveMemberPath(rawPath)
        guard !normalized.normalized.isEmpty || normalized.unsafe else { return nil }

        return RawEntry(
            rawPath: rawPath,
            normalizedPath: normalized.normalized,
            isDirectory: isDirectory,
            isSymbolicLink: isSymlink,
            isHardLink: false,
            hasUnsafePath: normalized.unsafe,
            size: isDirectory ? nil : Int64(sizeToken),
            modified: parseZipInfoTimestamp(String(stampToken)),
            permissions: parsePermissions(modeStr),
            linkTarget: nil,
            backend: .zipinfo
        )
    }

    // MARK: - Path Normalization, Safety & Formatting Helpers

    /// Normalizes slashes and NFC while keeping any `..` segments intact so validation can reject them.
    private static func normalizeInnerPathPreservingTraversal(_ raw: String) -> String {
        let nfc = PathText.nfc(raw)
        let parts = nfc.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        return parts.joined(separator: "/")
    }

    private static func validateSafeInnerPath(_ raw: String, allowLeadingSlash: Bool) throws -> String {
        guard !raw.contains("\0") else { throw ArchiveReaderError.unsafePath(raw) }
        if !allowLeadingSlash && raw.hasPrefix("/") {
            throw ArchiveReaderError.unsafePath(raw)
        }
        let nfc = PathText.nfc(raw)
        let segments = nfc.split(separator: "/", omittingEmptySubsequences: true)
        var cleaned: [Substring] = []
        for seg in segments {
            if seg == ".." {
                throw ArchiveReaderError.unsafePath(raw)
            }
            if seg != "." {
                cleaned.append(seg)
            }
        }
        return cleaned.joined(separator: "/")
    }

    private static func normalizeArchiveMemberPath(_ raw: String) -> (normalized: String, unsafe: Bool) {
        if raw.contains("\0") || raw.hasPrefix("/") {
            return ("", true)
        }
        var working = PathText.nfc(raw)
        while working.hasPrefix("./") {
            working.removeFirst(2)
        }
        while working.hasSuffix("/") {
            working.removeLast()
        }
        if working.isEmpty || working == "." {
            return ("", false)
        }
        let segments = working.split(separator: "/", omittingEmptySubsequences: true)
        if segments.contains("..") {
            return ("", true)
        }
        let cleaned = segments.filter { $0 != "." }.joined(separator: "/")
        return (cleaned, false)
    }

    /// Escapes glob metacharacters (`\`, `[`, `]`, `*`, `?`) so `bsdtar`/`unzip` match the exact member name.
    private static func escapeBsdtarPattern(_ raw: String) -> String {
        var out = String()
        out.reserveCapacity(raw.count + 8)
        for ch in raw {
            switch ch {
            case "\\", "[", "]", "*", "?":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    private static func percentEncodePath(_ path: String) -> String {
        let hex: [UInt8] = Array("0123456789ABCDEF".utf8)
        var out = String()
        out.reserveCapacity(path.utf8.count + 8)
        for byte in path.utf8 {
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

    private static func parsePermissions(_ mode: String) -> UInt32? {
        let chars = Array(mode)
        guard chars.count >= 10 else { return nil }
        var perm: UInt32 = 0
        if chars[1] == "r" { perm |= 0o400 }
        if chars[2] == "w" { perm |= 0o200 }
        if chars[3] == "x" || chars[3] == "s" { perm |= 0o100 }
        if chars[3] == "s" || chars[3] == "S" { perm |= 0o4000 }
        if chars[4] == "r" { perm |= 0o040 }
        if chars[5] == "w" { perm |= 0o020 }
        if chars[6] == "x" || chars[6] == "s" { perm |= 0o010 }
        if chars[6] == "s" || chars[6] == "S" { perm |= 0o2000 }
        if chars[7] == "r" { perm |= 0o004 }
        if chars[8] == "w" { perm |= 0o002 }
        if chars[9] == "x" || chars[9] == "t" { perm |= 0o001 }
        if chars[9] == "t" || chars[9] == "T" { perm |= 0o1000 }
        return perm
    }

    private static let monthMap: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12
    ]

    private static func parseTarDate(month: String, day: String, timeOrYear: String, now: Date) -> Date? {
        guard let m = monthMap[month.lowercased()], let d = Int(day) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        if timeOrYear.contains(":") {
            let parts = timeOrYear.split(separator: ":")
            guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
            let currentYear = cal.component(.year, from: now)
            var comps = DateComponents(year: currentYear, month: m, day: d, hour: hour, minute: minute)
            guard var date = cal.date(from: comps) else { return nil }
            // `tar -tv` omits year only for entries within ~6 months of now.
            if date.timeIntervalSince(now) > 180 * 86_400 {
                comps.year = currentYear - 1
                date = cal.date(from: comps) ?? date
            }
            return date
        } else if let year = Int(timeOrYear) {
            return cal.date(from: DateComponents(year: year, month: m, day: d))
        }
        return nil
    }

    private static func parseZipInfoTimestamp(_ stamp: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd.HHmmss"
        return formatter.date(from: stamp)
    }

    private static func folderKindLabel() -> String {
        tr("Folder", "폴더", "文件夹", "フォルダー")
    }

    private static func fileTypeIdentifier(for name: String) -> String? {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return UTType.data.identifier }
        return UTType(filenameExtension: ext)?.identifier
    }

    private static func fileKindLabel(for name: String) -> String {
        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, let desc = UTType(filenameExtension: ext)?.localizedDescription, !desc.isEmpty {
            return PathText.nfc(desc)
        }
        return tr("File", "파일", "文件", "ファイル")
    }

    private static func utf8Environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        return env
    }

    private struct ProcessOutput {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private static func runProcess(executable: String, arguments: [String]) throws -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = utf8Environment()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        let outBox = LockedData()
        let errBox = LockedData()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        process.waitUntilExit()
        group.wait()
        return ProcessOutput(status: process.terminationStatus, stdout: outBox.value, stderr: errBox.value)
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        func set(_ data: Data) { lock.lock(); storage = data; lock.unlock() }
        var value: Data { lock.lock(); defer { lock.unlock() }; return storage }
    }
}
