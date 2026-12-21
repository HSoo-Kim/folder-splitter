import Foundation

struct NameFilter {
    private let words: [String]

    init(_ text: String) {
        words = PathText.nfc(text).lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var isEmpty: Bool { words.isEmpty }

    func matches(_ name: String) -> Bool {
        let normalized = PathText.nfc(name).lowercased()
        return words.allSatisfy { normalized.contains($0) }
    }
}

struct BulkRenameOptions: Equatable, Sendable {
    var find = ""
    var replace = ""
    var useRegex = false
    var caseSensitive = false
    /// Optional Windows-style output pattern using `{name}` and `{n}` (padded to `digits`).
    /// When empty, `replace` is applied directly (existing macOS `{n}` / `{n:3}` syntax).
    var pattern = ""
    var startNumber = 1
    var digits = 1
}

struct BulkRenamePreview: Equatable, Sendable {
    enum Problem: Equatable, Sendable {
        case empty, invalidCharacter, duplicate, exists, invalidPattern(String)
    }

    let item: URL
    let oldName: String
    let newName: String
    let problem: Problem?
    var changes: Bool { oldName != newName }
}

enum BulkRenamePlanner {
    private struct Target: Hashable {
        let parent: String
        let name: String
    }

    private struct InputItem {
        let url: URL
        let name: String
        let isDirectory: Bool
    }

    private static let numbering = try! NSRegularExpression(pattern: #"\{n(?::([0-9]+))?\}"#)

    /// Local URL convenience overload (preserves existing callers & tests).
    static func preview(_ items: [URL], options: BulkRenameOptions,
                        existingNames: Set<String>) -> [BulkRenamePreview] {
        let inputs = items.map { item -> InputItem in
            let oldName = PathText.nfc(LocationURL.leafName(of: item))
            let isDir: Bool
            if LocationURL.isLocal(item) {
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                isDir = (values?.isDirectory ?? item.hasDirectoryPath) && values?.isPackage != true
            } else {
                isDir = item.hasDirectoryPath
            }
            return InputItem(url: item, name: oldName, isDirectory: isDir)
        }
        return buildPreview(inputs, options: options, existingNames: existingNames)
    }

    /// Abstract `FileItem` overload supporting both local and remote `sftp://` items without disk I/O.
    static func preview(items: [FileItem], options: BulkRenameOptions,
                        existingNames: Set<String>) -> [BulkRenamePreview] {
        let inputs = items.map { item in
            InputItem(url: item.url, name: PathText.nfc(item.name), isDirectory: item.isDirectory && !item.isPackage)
        }
        return buildPreview(inputs, options: options, existingNames: existingNames)
    }

    private static func buildPreview(_ items: [InputItem], options: BulkRenameOptions,
                                     existingNames: Set<String>) -> [BulkRenamePreview] {
        let find = PathText.nfc(options.find)
        let pattern = PathText.nfc(options.pattern)
        let digits = min(9, max(1, options.digits))
        var expression: NSRegularExpression?
        var patternProblem: BulkRenamePreview.Problem?
        if options.useRegex && !find.isEmpty {
            do {
                expression = try NSRegularExpression(pattern: find,
                    options: options.caseSensitive ? [] : [.caseInsensitive])
            } catch {
                patternProblem = .invalidPattern(tr("The regular expression is not valid.",
                                                    "정규 표현식이 올바르지 않습니다.",
                                                    "正则表达式无效。",
                                                    "正規表現が正しくありません。"))
            }
        }

        var oldTargets: [Target] = []
        var targets: [Target] = []
        var names: [(old: String, new: String)] = []
        var problems: [BulkRenamePreview.Problem?] = []
        oldTargets.reserveCapacity(items.count)
        targets.reserveCapacity(items.count)
        names.reserveCapacity(items.count)
        problems.reserveCapacity(items.count)

        let normalizedExisting = Set(existingNames.map(normalized))

        for (index, entry) in items.enumerated() {
            let oldName = entry.name
            let ext = entry.isDirectory ? "" : (oldName as NSString).pathExtension
            let stem = ext.isEmpty ? oldName : (oldName as NSString).deletingPathExtension
            let replacement = expandNumber(PathText.nfc(options.replace), start: options.startNumber, offset: index, defaultDigits: 0)
            var renamed = stem
            if patternProblem == nil {
                if find.isEmpty {
                    if !replacement.isEmpty { renamed = replacement }
                } else if let expression {
                    renamed = expression.stringByReplacingMatches(in: stem,
                        range: NSRange(stem.startIndex..., in: stem), withTemplate: replacement)
                } else {
                    renamed = stem.replacingOccurrences(of: find, with: replacement,
                        options: options.caseSensitive ? [] : [.caseInsensitive])
                }
                if !pattern.isEmpty {
                    let substituted = pattern.replacingOccurrences(of: "{name}", with: renamed)
                    renamed = expandNumber(substituted, start: options.startNumber, offset: index, defaultDigits: digits)
                }
            }
            let newName = PathText.nfc(renamed + (ext.isEmpty ? "" : "." + ext))
            let parentString = LocationURL.parent(of: entry.url).map(LocationURL.serialize(_:)) ?? ""
            let parentKey = LocationURL.isSFTP(entry.url) ? ModelPath.key(parentString) : normalized(parentString)
            let isRemote = LocationURL.isSFTP(entry.url)
            let oldKey = isRemote ? oldName : normalized(oldName)
            let newKey = isRemote ? newName : normalized(newName)
            oldTargets.append(Target(parent: parentKey, name: oldKey))
            targets.append(Target(parent: parentKey, name: newKey))
            names.append((oldName, newName))
            let problem: BulkRenamePreview.Problem?
            if let patternProblem { problem = patternProblem }
            else if newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newName == "." || newName == ".." {
                problem = .empty
            } else if newName.contains("/") || newName.contains("\0")
                || newName.unicodeScalars.contains(where: SftpPath.isControlScalar) {
                problem = .invalidCharacter
            } else { problem = nil }
            problems.append(problem)
        }

        // Unchanged items still occupy their final names. Swaps and longer cycles are legal.
        var destinations: [Target: [Int]] = [:]
        for index in items.indices where problems[index] == nil {
            destinations[targets[index], default: []].append(index)
        }
        for indices in destinations.values where indices.count > 1 {
            for index in indices { problems[index] = .duplicate }
        }
        let occupied = Set(oldTargets)
        var vacated = Set(items.indices.compactMap { index -> Target? in
            problems[index] == nil && oldTargets[index] != targets[index] ? oldTargets[index] : nil
        })
        var blocked: [Target] = []
        for index in items.indices where problems[index] == nil && oldTargets[index] != targets[index] {
            let target = targets[index]
            let isRemote = LocationURL.isSFTP(items[index].url)
            let existsInDir = isRemote ? existingNames.contains(names[index].new) : normalizedExisting.contains(target.name)
            if (existsInDir || occupied.contains(target)) && !vacated.contains(target) {
                problems[index] = .exists
                if vacated.remove(oldTargets[index]) != nil { blocked.append(oldTargets[index]) }
            }
        }
        // If a move cannot happen, its source cannot be taken by another move either.
        var cursor = 0
        while cursor < blocked.count {
            let target = blocked[cursor]
            cursor += 1
            for index in destinations[target] ?? [] where problems[index] == nil && oldTargets[index] != target {
                problems[index] = .exists
                if vacated.remove(oldTargets[index]) != nil { blocked.append(oldTargets[index]) }
            }
        }
        return items.indices.map {
            BulkRenamePreview(item: items[$0].url, oldName: names[$0].old,
                              newName: names[$0].new, problem: problems[$0])
        }
    }

    private static func normalized(_ text: String) -> String {
        PathText.nfc(PathText.nfc(text).lowercased())
    }

    private static func expandNumber(_ replacement: String, start: Int, offset: Int, defaultDigits: Int) -> String {
        let matches = numbering.matches(in: replacement, range: NSRange(replacement.startIndex..., in: replacement))
        guard !matches.isEmpty else { return replacement }
        let sum = start.addingReportingOverflow(offset)
        let digits = sum.overflow ? String(UInt(start) + UInt(offset)) : String(sum.partialValue)
        let negative = digits.hasPrefix("-")
        let digitCount = digits.count - (negative ? 1 : 0)
        var result = replacement
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let width = Range(match.range(at: 1), in: replacement).map {
                min(9, max(1, Int(replacement[$0]) ?? 9))
            } ?? defaultDigits
            let padding = String(repeating: "0", count: max(0, width - digitCount))
            let value = negative ? "-" + padding + digits.dropFirst() : padding + digits
            result.replaceSubrange(range, with: value)
        }
        return result
    }
}

/// Exact Windows `FolderComparison.Kind` classification.
enum FolderComparisonKind: String, Hashable, Sendable {
    case onlyLeft
    case onlyRight
    case leftNewer
    case rightNewer
    case sizeDiffers
    case different
    case same
}

/// Exact Windows `FolderComparison.Entry` row (supports both local and remote `FileItem`s).
struct FolderComparisonEntry: Hashable, Sendable {
    let name: String
    let kind: FolderComparisonKind
    let left: FileItem?
    let right: FileItem?
}

struct FolderComparisonResult: Equatable, Sendable {
    var onlyLeft: [URL] = []
    var onlyRight: [URL] = []
    var leftNewer: [URL] = []
    var rightNewer: [URL] = []
    var leftSizeDiffers: [URL] = []
    var rightSizeDiffers: [URL] = []
}

enum FolderComparison {
    static let maxItemsPerSide = 20_000
    /// FAT / remote filesystems can round timestamps to 2-second granularity.
    static let modifiedToleranceSeconds: TimeInterval = 2

    /// Compares two in-memory `FileItem` snapshots (works identically for Local↔Local,
    /// Local↔SFTP, and SFTP↔SFTP). Respects the 2-second mtime tolerance and 20k/side cap.
    static func compare(leftItems: [FileItem], rightItems: [FileItem],
                        limit: Int = maxItemsPerSide) -> [FolderComparisonEntry] {
        func bucket(_ items: [FileItem]) -> [String: [FileItem]] {
            var map: [String: [FileItem]] = [:]
            let sorted = items.prefix(limit).sorted {
                $0.name.utf8.lexicographicallyPrecedes($1.name.utf8)
            }
            for item in sorted {
                let key = PathText.nfc(PathText.nfc(item.name).lowercased())
                map[key, default: []].append(item)
            }
            return map
        }
        let lhs = bucket(leftItems)
        let rhs = bucket(rightItems)
        var entries: [FolderComparisonEntry] = []
        for key in Set(lhs.keys).union(rhs.keys).sorted() {
            let a = lhs[key] ?? []
            let b = rhs[key] ?? []
            for index in 0..<max(a.count, b.count) {
                let leftItem = index < a.count ? a[index] : nil
                let rightItem = index < b.count ? b[index] : nil
                let name = leftItem?.name ?? rightItem?.name ?? key
                let kind = classify(left: leftItem, right: rightItem)
                entries.append(FolderComparisonEntry(name: name, kind: kind, left: leftItem, right: rightItem))
            }
        }
        return entries
    }

    static func classify(left: FileItem?, right: FileItem?) -> FolderComparisonKind {
        guard let right else { return .onlyLeft }
        guard let left else { return .onlyRight }
        if left.isDirectory != right.isDirectory { return .different }
        if left.isDirectory && right.isDirectory { return .same }
        if let lm = left.modified, let rm = right.modified {
            let delta = lm.timeIntervalSince(rm)
            if abs(delta) > modifiedToleranceSeconds {
                return delta > 0 ? .leftNewer : .rightNewer
            }
        }
        if (left.size ?? 0) != (right.size ?? 0) { return .sizeDiffers }
        return .same
    }

    /// Async comparison over any `DirectoryListingProviding` (local or remote SFTP).
    static func compare(left: URL, right: URL, provider: any DirectoryListingProviding,
                        showHidden: Bool = true, limit: Int = maxItemsPerSide) async throws -> [FolderComparisonEntry] {
        async let lhs = provider.listItems(in: left, showHidden: showHidden)
        async let rhs = provider.listItems(in: right, showHidden: showHidden)
        return compare(leftItems: try await lhs, rightItems: try await rhs, limit: limit)
    }

    /// Converts detailed entries into the bucketed `FolderComparisonResult` used by existing callers.
    static func summarize(_ entries: [FolderComparisonEntry]) -> FolderComparisonResult {
        var result = FolderComparisonResult()
        for entry in entries {
            switch entry.kind {
            case .onlyLeft:
                if let url = entry.left?.url { result.onlyLeft.append(url) }
            case .onlyRight:
                if let url = entry.right?.url { result.onlyRight.append(url) }
            case .leftNewer:
                if let url = entry.left?.url { result.leftNewer.append(url) }
            case .rightNewer:
                if let url = entry.right?.url { result.rightNewer.append(url) }
            case .sizeDiffers, .different:
                if let l = entry.left?.url { result.leftSizeDiffers.append(l) }
                if let r = entry.right?.url { result.rightSizeDiffers.append(r) }
            case .same:
                break
            }
        }
        return result
    }

    /// Synchronous local convenience wrapper preserving existing callers & unit tests.
    static func compare(left: URL, right: URL) throws -> FolderComparisonResult {
        let lhs = try readLocalItems(in: left)
        let rhs = try readLocalItems(in: right)
        return summarize(compare(leftItems: lhs, rightItems: rhs))
    }

    private static func readLocalItems(in folder: URL) throws -> [FileItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        return try urls.prefix(maxItemsPerSide).map { url in
            let values = try url.resourceValues(forKeys: keys)
            let isDir = values.isDirectory == true
            return FileItem(
                url: url,
                name: PathText.nfc(url.lastPathComponent),
                isDirectory: isDir,
                size: isDir ? nil : Int64(values.fileSize ?? 0),
                modified: values.contentModificationDate
            )
        }
    }
}

enum FinderFavorites {
    static func read() -> [URL] {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.sharedfilelist", isDirectory: true)
        for ext in ["sfl3", "sfl2"] {
            let archive = directory.appendingPathComponent("com.apple.LSSharedFileList.FavoriteItems." + ext)
            guard let data = try? Data(contentsOf: archive), let items = archivedItems(data) else { continue }
            var result: [URL] = []
            var seen: Set<String> = []
            for item in items {
                guard let bookmark = item["Bookmark"] as? Data else { continue }
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                    relativeTo: nil, bookmarkDataIsStale: &stale), url.isFileURL,
                    let values = try? url.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true else { continue }
                let normalized = url.standardizedFileURL
                if seen.insert(PathText.nfc(normalized.path).lowercased()).inserted { result.append(normalized) }
            }
            return result
        }
        return []
    }

    private static func archivedItems(_ data: Data) -> [[String: Any]]? {
        do {
            let decoder = try NSKeyedUnarchiver(forReadingFrom: data)
            decoder.requiresSecureCoding = true
            decoder.decodingFailurePolicy = .setErrorAndReturn
            defer { decoder.finishDecoding() }
            let classes: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self, NSNumber.self,
                                       NSData.self, NSDate.self, NSURL.self, NSUUID.self]
            guard let root = decoder.decodeObject(of: classes, forKey: NSKeyedArchiveRootObjectKey) as? [String: Any],
                  decoder.error == nil else { return nil }
            return root["items"] as? [[String: Any]]
        } catch { return nil }
    }
}
