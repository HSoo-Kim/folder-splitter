import Foundation

/// Archive format classification matching Windows Folder Splitter `ArchiveFile.cs`.
enum ArchiveFormat: String, Equatable, Hashable, CaseIterable, Sendable {
    case zip
    case sevenZip = "7z"
    case rar
    case tar
    case tarGz = "tar.gz"
    case tarBz2 = "tar.bz2"
    case tarXz = "tar.xz"
    case tarZst = "tar.zst"
    case gz
    case bz2
    case xz
    case zst
    case cpio
    case xar
}

enum ArchiveExtractionError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedFormat(String)
    case archiveNotFound(URL)
    case invalidDestination(String)
    case missingExternalTool(format: String, tools: [String])
    case emptyOrCorrupt(String)
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let name):
            return tr("“\(name)” is not a supported archive format.",
                      "‘\(name)’은(는) 지원하는 압축 형식이 아닙니다.",
                      "“\(name)”不是受支持的压缩格式。",
                      "「\(name)」は対応していない圧縮形式です。")
        case .archiveNotFound(let url):
            return tr("The archive “\(url.lastPathComponent)” could not be found.",
                      "압축 파일 ‘\(url.lastPathComponent)’을(를) 찾을 수 없습니다.",
                      "找不到压缩文件“\(url.lastPathComponent)”。",
                      "圧縮ファイル「\(url.lastPathComponent)」が見つかりません。")
        case .invalidDestination(let path):
            return tr("“\(path)” is not a valid extraction folder.",
                      "‘\(path)’은(는) 올바른 압축 해제 위치가 아닙니다.",
                      "“\(path)”不是有效的解压文件夹。",
                      "「\(path)」は有効な展開先フォルダーではありません。")
        case .missingExternalTool(let format, let tools):
            let list = tools.joined(separator: ", ")
            return tr("Extracting \(format) archives requires an external tool (\(list)). Install it (for example with Homebrew) and try again.",
                      "\(format) 압축을 풀려면 외부 도구(\(list))가 필요합니다. Homebrew 등으로 설치한 뒤 다시 시도하세요.",
                      "解压 \(format) 压缩文件需要外部工具（\(list)）。请安装（例如通过 Homebrew）后重试。",
                      "\(format) の展開には外部ツール（\(list)）が必要です。Homebrew などでインストールしてから再試行してください。")
        case .emptyOrCorrupt:
            return tr("This archive is empty or cannot be read.",
                      "압축 파일이 비어 있거나 읽을 수 없습니다.",
                      "压缩文件为空或无法读取。",
                      "圧縮ファイルが空か、読み取れません。")
        case .cancelled:
            return uiText("Extraction cancelled.")
        case .failed(let detail):
            return uiText("Could not extract: {0}", detail)
        }
    }
}

/// AppKit-free archive detection, destination computation, and safe async extraction.
enum ArchiveExtractor {
    /// Exact Windows-supported archive extensions (lowercase, without leading dot).
    static let supportedExtensions: Set<String> = [
        "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz2",
        "xz", "txz", "zst", "tzst", "cpio", "xar"
    ]

    private static let doubleTarOuterExtensions: Set<String> = ["gz", "bz2", "xz", "zst"]

    static var defaultToolSearchPaths: [String] {
        var paths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for component in envPath.split(separator: ":").map(String.init) where !component.isEmpty {
                if !paths.contains(component) { paths.append(component) }
            }
        }
        return paths
    }

    static func format(for url: URL) -> ArchiveFormat? {
        guard url.isFileURL else { return nil }
        return format(forFileName: url.lastPathComponent)
    }

    static func format(forFileName fileName: String) -> ArchiveFormat? {
        let lower = PathText.nfc(fileName).lowercased()
        // A bare dotfile such as ".zip" is a hidden file, not an archive with an extension.
        guard let dotIndex = lower.lastIndex(of: "."), dotIndex > lower.startIndex else { return nil }
        if lower.hasSuffix(".tar.gz"), lower.count > 7 { return .tarGz }
        if lower.hasSuffix(".tar.bz2"), lower.count > 8 { return .tarBz2 }
        if lower.hasSuffix(".tar.xz"), lower.count > 7 { return .tarXz }
        if lower.hasSuffix(".tar.zst"), lower.count > 8 { return .tarZst }

        let ext = String(lower[lower.index(after: dotIndex)...])
        switch ext {
        case "zip": return .zip
        case "7z": return .sevenZip
        case "rar": return .rar
        case "tar": return .tar
        case "tgz": return .tarGz
        case "tbz2": return .tarBz2
        case "txz": return .tarXz
        case "tzst": return .tarZst
        case "gz": return .gz
        case "bz2": return .bz2
        case "xz": return .xz
        case "zst": return .zst
        case "cpio": return .cpio
        case "xar": return .xar
        default: return nil
        }
    }

    static func isSupportedArchive(_ url: URL) -> Bool {
        format(for: url) != nil
    }

    /// True only when `url` is a supported archive AND an existing regular file on disk
    /// (a directory named "photos.zip" is never treated as an archive).
    static func isSupportedArchiveFile(_ url: URL) -> Bool {
        guard isSupportedArchive(url) else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        return !isDirectory.boolValue
    }

    /// Mirrors Windows `ArchiveFile.Find`: returns `selected` if it is an archive file,
    /// or an enclosing archive file along `location`.
    static func findArchive(location: URL?, selected: URL?) -> URL? {
        if let selected, isSupportedArchiveFile(selected) { return selected.standardizedFileURL }
        guard var current = location?.standardizedFileURL, current.isFileURL else { return nil }
        while current.path != "/" {
            if isSupportedArchiveFile(current) { return current }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent == current { break }
            current = parent
        }
        return nil
    }

    /// Exact port of Windows `ArchiveFile.DefaultDestination`: computes sibling folder
    /// stripping double extensions (`.tar.gz`, `.tar.bz2`, `.tar.xz`, `.tar.zst`).
    static func defaultDestination(for archive: URL) -> URL {
        let std = archive.standardizedFileURL
        let fileName = std.lastPathComponent
        let ext = std.pathExtension.lowercased()
        var stem = (fileName as NSString).deletingPathExtension
        if stem.lowercased().hasSuffix(".tar") && doubleTarOuterExtensions.contains(ext) {
            stem = (stem as NSString).deletingPathExtension
        }
        while let last = stem.last, last == " " || last == "." {
            stem.removeLast()
        }
        if stem.isEmpty {
            stem = fileName + " (1)"
        }
        return std.deletingLastPathComponent().appendingPathComponent(stem, isDirectory: true).standardizedFileURL
    }

    /// Validates a user-entered destination path (matching Windows `ExtractDialog.ValidDestination`).
    static func validDestination(_ input: String, for archive: URL) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              !trimmed.unicodeScalars.contains(where: SftpPath.isControlScalar),
              !SftpPath.hasScheme(trimmed) else { return nil }
        guard trimmed.hasPrefix("/") || trimmed == "~" || trimmed.hasPrefix("~/") else { return nil }
        guard let resolved = PathText.resolve(trimmed), resolved.isFileURL else { return nil }
        let normalizedDest = resolved.standardizedFileURL
        let normalizedArchive = archive.standardizedFileURL
        if normalizedDest.path.caseInsensitiveCompare(normalizedArchive.path) == .orderedSame {
            return nil
        }
        return normalizedDest
    }

    static func findExternalTool(_ candidates: [String], searchPaths: [String]? = nil) -> URL? {
        let dirs = searchPaths ?? defaultToolSearchPaths
        let fm = FileManager.default
        for name in candidates {
            for dir in dirs {
                let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Safely extracts `archive` into `destination`, creating `destination` if needed and
    /// cleaning up a newly created destination if extraction fails or is cancelled.
    @discardableResult
    static func extract(
        _ archive: URL,
        to destination: URL,
        cancellation: FileOperationCancellation = FileOperationCancellation(),
        toolSearchPaths: [String]? = nil
    ) async throws -> URL {
        try checkCancelled(cancellation)
        let source = archive.standardizedFileURL
        let dest = destination.standardizedFileURL
        guard let archiveFormat = format(for: source) else {
            throw ArchiveExtractionError.unsupportedFormat(source.lastPathComponent)
        }
        let fm = FileManager.default
        var sourceIsDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &sourceIsDir), !sourceIsDir.boolValue else {
            throw ArchiveExtractionError.archiveNotFound(source)
        }
        if let attrs = try? fm.attributesOfItem(atPath: source.path),
           let size = attrs[.size] as? NSNumber, size.int64Value == 0 {
            throw ArchiveExtractionError.emptyOrCorrupt(source.lastPathComponent)
        }
        if dest.path.caseInsensitiveCompare(source.path) == .orderedSame {
            throw ArchiveExtractionError.invalidDestination(dest.path)
        }
        var destIsDir: ObjCBool = false
        let destExisted = fm.fileExists(atPath: dest.path, isDirectory: &destIsDir)
        if destExisted && !destIsDir.boolValue {
            throw ArchiveExtractionError.invalidDestination(dest.path)
        }

        try checkCancelled(cancellation)
        let plan = try makePlan(format: archiveFormat, source: source, destination: dest, toolSearchPaths: toolSearchPaths)

        if !destExisted {
            do {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            } catch {
                throw ArchiveExtractionError.failed(error.localizedDescription)
            }
        }

        do {
            try await execute(plan: plan, format: archiveFormat, source: source, cancellation: cancellation)
            try checkCancelled(cancellation)
            return dest
        } catch {
            if !destExisted {
                try? fm.removeItem(at: dest)
            }
            if error is CancellationError {
                throw ArchiveExtractionError.cancelled
            }
            throw error
        }
    }

    private enum ExecutionPlan: Sendable {
        case directoryCommand(executable: URL, arguments: [String])
        case streamToFile(executable: URL, arguments: [String], outputFile: URL)
    }

    private static func makePlan(
        format: ArchiveFormat,
        source: URL,
        destination: URL,
        toolSearchPaths: [String]?
    ) throws -> ExecutionPlan {
        let singleOutputName = singleFileOutputName(for: source)
        let singleOutput = destination.appendingPathComponent(singleOutputName)

        switch format {
        case .zip:
            return .directoryCommand(
                executable: URL(fileURLWithPath: "/usr/bin/ditto"),
                arguments: ["-x", "-k", source.path, destination.path]
            )
        case .tar, .tarGz, .tarBz2, .tarXz, .cpio:
            return .directoryCommand(
                executable: URL(fileURLWithPath: "/usr/bin/tar"),
                arguments: ["-xf", source.path, "-C", destination.path]
            )
        case .xar:
            return .directoryCommand(
                executable: URL(fileURLWithPath: "/usr/bin/xar"),
                arguments: ["-xf", source.path, "-C", destination.path]
            )
        case .tarZst:
            if let zstd = findExternalTool(["zstd", "unzstd"], searchPaths: toolSearchPaths) {
                return .directoryCommand(
                    executable: URL(fileURLWithPath: "/usr/bin/tar"),
                    arguments: ["--use-compress-program", zstd.path, "-xf", source.path, "-C", destination.path]
                )
            }
            throw ArchiveExtractionError.missingExternalTool(format: ".tar.zst", tools: ["zstd"])
        case .gz:
            return .streamToFile(
                executable: URL(fileURLWithPath: "/usr/bin/gunzip"),
                arguments: ["-c", source.path],
                outputFile: singleOutput
            )
        case .bz2:
            return .streamToFile(
                executable: URL(fileURLWithPath: "/usr/bin/bunzip2"),
                arguments: ["-c", source.path],
                outputFile: singleOutput
            )
        case .xz:
            if let tool = findExternalTool(["xz", "unxz"], searchPaths: toolSearchPaths) {
                return .streamToFile(executable: tool, arguments: ["-dc", source.path], outputFile: singleOutput)
            }
            throw ArchiveExtractionError.missingExternalTool(format: ".xz", tools: ["xz"])
        case .zst:
            if let tool = findExternalTool(["zstd", "unzstd"], searchPaths: toolSearchPaths) {
                return .streamToFile(executable: tool, arguments: ["-dc", source.path], outputFile: singleOutput)
            }
            throw ArchiveExtractionError.missingExternalTool(format: ".zst", tools: ["zstd"])
        case .sevenZip:
            guard let tool = findExternalTool(["7zz", "7z", "unar"], searchPaths: toolSearchPaths) else {
                throw ArchiveExtractionError.missingExternalTool(format: ".7z", tools: ["7zz", "7z", "unar"])
            }
            if tool.lastPathComponent == "unar" {
                return .directoryCommand(executable: tool, arguments: ["-f", "-o", destination.path, source.path])
            }
            return .directoryCommand(executable: tool, arguments: ["x", "-y", "-o\(destination.path)", source.path])
        case .rar:
            guard let tool = findExternalTool(["unrar", "unar", "7zz", "7z"], searchPaths: toolSearchPaths) else {
                throw ArchiveExtractionError.missingExternalTool(format: ".rar", tools: ["unrar", "unar"])
            }
            let name = tool.lastPathComponent
            if name == "unrar" {
                return .directoryCommand(executable: tool, arguments: ["x", "-o+", "-y", source.path, destination.path + "/"])
            }
            if name == "unar" {
                return .directoryCommand(executable: tool, arguments: ["-f", "-o", destination.path, source.path])
            }
            return .directoryCommand(executable: tool, arguments: ["x", "-y", "-o\(destination.path)", source.path])
        }
    }

    private static func singleFileOutputName(for source: URL) -> String {
        var name = (source.lastPathComponent as NSString).deletingPathExtension
        while let last = name.last, last == " " || last == "." {
            name.removeLast()
        }
        return name.isEmpty ? source.lastPathComponent + ".out" : name
    }

    private static func execute(
        plan: ExecutionPlan,
        format: ArchiveFormat,
        source: URL,
        cancellation: FileOperationCancellation
    ) async throws {
        let processBox = ProcessHolder()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try checkCancelled(cancellation)
                        let process = Process()
                        let stderrPipe = Pipe()
                        process.standardError = stderrPipe
                        var outputHandle: FileHandle?
                        var outputFileURL: URL?
                        var stdoutPipe: Pipe?

                        switch plan {
                        case .directoryCommand(let executable, let arguments):
                            process.executableURL = executable
                            process.arguments = arguments
                            let outPipe = Pipe()
                            process.standardOutput = outPipe
                            stdoutPipe = outPipe
                        case .streamToFile(let executable, let arguments, let outputFile):
                            process.executableURL = executable
                            process.arguments = arguments
                            let fm = FileManager.default
                            fm.createFile(atPath: outputFile.path, contents: nil)
                            let handle = try FileHandle(forWritingTo: outputFile)
                            process.standardOutput = handle
                            outputHandle = handle
                            outputFileURL = outputFile
                        }

                        processBox.set(process)
                        if Task.isCancelled || cancellation.isCancelled {
                            try? outputHandle?.close()
                            if let outputFileURL { try? FileManager.default.removeItem(at: outputFileURL) }
                            continuation.resume(throwing: ArchiveExtractionError.cancelled)
                            return
                        }

                        try process.run()
                        let monitor = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                        monitor.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
                        monitor.setEventHandler {
                            if cancellation.isCancelled && process.isRunning {
                                process.terminate()
                            }
                        }
                        monitor.resume()

                        let drainGroup = DispatchGroup()
                        let stderrBox = DataHolder()
                        drainGroup.enter()
                        DispatchQueue.global(qos: .utility).async {
                            stderrBox.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                            drainGroup.leave()
                        }
                        if let stdoutPipe {
                            drainGroup.enter()
                            DispatchQueue.global(qos: .utility).async {
                                _ = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                                drainGroup.leave()
                            }
                        }

                        process.waitUntilExit()
                        monitor.cancel()
                        drainGroup.wait()
                        try? outputHandle?.close()

                        if Task.isCancelled || cancellation.isCancelled {
                            if let outputFileURL { try? FileManager.default.removeItem(at: outputFileURL) }
                            continuation.resume(throwing: ArchiveExtractionError.cancelled)
                            return
                        }

                        guard process.terminationStatus == 0 else {
                            if let outputFileURL { try? FileManager.default.removeItem(at: outputFileURL) }
                            let stderrText = String(data: stderrBox.value, encoding: .utf8)?
                                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            continuation.resume(throwing: classifyFailure(stderr: stderrText, format: format, source: source))
                            return
                        }
                        continuation.resume(returning: ())
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
            processBox.terminateIfRunning()
        }
    }

    private static func classifyFailure(stderr: String, format: ArchiveFormat, source: URL) -> ArchiveExtractionError {
        let lower = stderr.lowercased()
        let corruptIndicators = [
            "not in gzip format", "not a bzip2", "unrecognized archive format",
            "truncated", "corrupt", "couldn't read pkzip", "end-of-central-directory",
            "error reading archive", "invalid", "unexpected end", "damaged",
            "can't open", "no such file", "unable to unarchive", "failed to open"
        ]
        if stderr.isEmpty || corruptIndicators.contains(where: { lower.contains($0) }) {
            return .emptyOrCorrupt(source.lastPathComponent)
        }
        return .failed(stderr)
    }

    private static func checkCancelled(_ cancellation: FileOperationCancellation) throws {
        if Task.isCancelled || cancellation.isCancelled {
            throw ArchiveExtractionError.cancelled
        }
    }

    private final class ProcessHolder: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?

        func set(_ process: Process) {
            lock.lock()
            self.process = process
            lock.unlock()
        }

        func terminateIfRunning() {
            lock.lock()
            let current = process
            lock.unlock()
            if let current, current.isRunning {
                current.terminate()
            }
        }
    }

    private final class DataHolder: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func set(_ value: Data) {
            lock.lock()
            data = value
            lock.unlock()
        }

        var value: Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }
}
