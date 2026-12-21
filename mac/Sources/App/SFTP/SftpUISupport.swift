import AppKit
import CryptoKit
import UniformTypeIdentifiers

// Shared visual primitives, OpenSSH config parser, 4 MB text codec, local editor classifier,
// and in-app remote clipboard helper for the macOS SFTP AppKit UI slice.
// All internal types are prefixed `Sftp...` to avoid cross-slice collisions in `FolderSplitter`.

// MARK: - Server Actions

enum SftpBrowserAction: Equatable, Sendable {
    case newFolder
    case rename
    case trash
    case delete
    case undo
    case restore
    case cut
    case copy
    case paste
    case cancel
    case toggleDotfiles
    case editText
}

// MARK: - In-App Remote Clipboard

/// App-private SFTP selection marker mirroring Windows `ServerSelection`.
/// Tracks `NSPasteboard.general.changeCount` so external clipboard changes invalidate it,
/// and never writes credentials or SSH state to the system pasteboard.
@MainActor
final class SftpUIClipboard {
    static let shared = SftpUIClipboard()

    struct Selection: Equatable {
        let alias: String
        let directory: String
        let entries: [SftpEntry]
        let isCut: Bool
    }

    private var stored: Selection?
    private var changeCount: Int = -1

    private init() {}

    var currentSelection: Selection? {
        guard let stored, NSPasteboard.general.changeCount == changeCount else {
            return nil
        }
        return stored
    }

    func store(_ selection: Selection) {
        let paths = selection.entries.compactMap { entry -> String? in
            guard let joined = try? SftpPath.join(selection.directory, entry.name) else { return nil }
            return SftpPath(alias: selection.alias, path: joined).description
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        if let data = try? JSONEncoder().encode(paths) {
            pb.setData(data, forType: .folderSplitterRemoteItems)
        }
        if selection.isCut {
            pb.setString("1", forType: .folderSplitterCut)
        }
        stored = selection
        changeCount = pb.changeCount
    }

    func clear(ifAlias alias: String? = nil) {
        if let alias {
            guard let stored, stored.alias.caseInsensitiveCompare(alias) == .orderedSame else { return }
        }
        stored = nil
        changeCount = -1
    }

    func hasPasteableContent() -> Bool {
        if currentSelection != nil { return true }
        let pb = NSPasteboard.general
        if pb.data(forType: .folderSplitterRemoteItems) != nil { return true }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return true
        }
        return false
    }

    func readLocalPasteboardPaths() -> [String] {
        let pb = NSPasteboard.general
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return []
        }
        return urls.filter(\.isFileURL).map(\.standardizedFileURL.path)
    }
}

// MARK: - OpenSSH Config Parser (1:1 Windows SftpProfileDialog.ParseOpenSshConfig)

struct SftpUIOpenSshHostEntry: Equatable, Hashable, Sendable {
    let alias: String
    let host: String
    let port: Int
    let user: String
    let identityFile: String
}

enum SftpUIOpenSshConfigParser {
    static let maxConfigBytes: Int64 = 1 * 1024 * 1024

    /// Pure parser for simple literal OpenSSH `Host` blocks (`HostName`, `User`, `Port`, `IdentityFile`).
    /// Never executes processes, expands `Include` files, imports wildcards/`Match`/proxy blocks, or reads keys.
    static func parse(_ content: String, userHome: String? = nil) -> [SftpUIOpenSshHostEntry] {
        guard !content.isEmpty else { return [] }
        let home = userHome ?? FileManager.default.homeDirectoryForCurrentUser.path

        final class MutableBlock {
            let alias: String
            var hostName: String?
            var user: String?
            var port: Int = 22
            var portSet = false
            var identityFile: String?
            var excluded = false
            init(alias: String) { self.alias = alias }
        }

        var order: [String] = []
        var blocks: [String: MutableBlock] = [:]
        var active: MutableBlock?

        content.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { return }
            guard let (keyword, argument) = splitDirective(line) else { return }

            let lower = keyword.lowercased()
            if lower == "host" {
                let patterns = tokenizeArguments(argument)
                guard patterns.count == 1, isSimpleLiteralHostPattern(patterns[0]) else {
                    active = nil
                    return
                }
                let alias = patterns[0]
                let key = alias.lowercased()
                if let existing = blocks[key] {
                    active = existing
                } else {
                    let block = MutableBlock(alias: alias)
                    blocks[key] = block
                    order.append(key)
                    active = block
                }
                return
            }

            if lower == "match" {
                active = nil
                return
            }

            if lower == "include" {
                active?.excluded = true
                return
            }

            guard let current = active, !current.excluded else { return }
            let value = unquoteSingleArgument(argument)

            if lower == "proxyjump" || lower == "proxycommand" || lower == "proxyusefdpass" {
                let v = value.lowercased()
                if v != "none" && v != "no" {
                    current.excluded = true
                }
                return
            }

            switch lower {
            case "hostname":
                if current.hostName == nil { current.hostName = value }
            case "user":
                if current.user == nil { current.user = value }
            case "port":
                if !current.portSet {
                    current.portSet = true
                    if let parsed = Int(value), (1...65535).contains(parsed),
                       value.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) {
                        current.port = parsed
                    } else {
                        current.excluded = true
                    }
                }
            case "identityfile":
                if current.identityFile == nil {
                    current.identityFile = expandTilde(value, userHome: home)
                }
            default:
                break
            }
        }

        var entries: [SftpUIOpenSshHostEntry] = []
        for key in order {
            guard let block = blocks[key], !block.excluded else { continue }
            let host = SftpProfileValidation.cleanHost(block.hostName ?? block.alias)
            guard SftpProfileValidation.isValidHost(host) else { continue }
            let user: String
            if let rawUser = block.user, SftpProfileValidation.isValidUser(rawUser) {
                user = rawUser
            } else {
                user = ""
            }
            var identityFile = block.identityFile ?? ""
            if !identityFile.isEmpty && !SftpProfileValidation.isValidKeyFile(identityFile) {
                identityFile = ""
            }
            entries.append(SftpUIOpenSshHostEntry(
                alias: block.alias,
                host: host,
                port: block.port,
                user: user,
                identityFile: identityFile
            ))
        }
        return entries
    }

    private static func splitDirective(_ line: String) -> (String, String)? {
        var idx = line.startIndex
        while idx < line.endIndex, !line[idx].isWhitespace, line[idx] != "=" {
            idx = line.index(after: idx)
        }
        guard idx > line.startIndex else { return nil }
        let keyword = String(line[..<idx])
        while idx < line.endIndex, line[idx].isWhitespace {
            idx = line.index(after: idx)
        }
        if idx < line.endIndex, line[idx] == "=" {
            idx = line.index(after: idx)
            while idx < line.endIndex, line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
        }
        guard idx < line.endIndex else { return nil }
        let argument = String(line[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !argument.isEmpty else { return nil }
        return (keyword, argument)
    }

    private static func tokenizeArguments(_ argument: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in argument {
            if ch == "\"" {
                inQuotes.toggle()
                continue
            }
            if !inQuotes && ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func unquoteSingleArgument(_ argument: String) -> String {
        let trimmed = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.first == "\"", trimmed.last == "\"" {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func isSimpleLiteralHostPattern(_ pattern: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        for ch in pattern {
            if ch.isWhitespace || ch == "*" || ch == "?" || ch == "!" || ch == "," { return false }
            if ch.unicodeScalars.contains(where: SftpPath.isControlScalar) { return false }
        }
        return true
    }

    private static func expandTilde(_ path: String, userHome: String) -> String {
        guard !path.isEmpty, !userHome.isEmpty else { return path }
        if path == "~" { return userHome }
        if path.hasPrefix("~/") {
            return (userHome as NSString).appendingPathComponent(String(path.dropFirst(2)))
        }
        return path
    }
}

// MARK: - 4 MB Text Editor Codec (1:1 Windows SftpEditText.cs)

struct SftpUITextCodec: Sendable {
    static let maxBytes = 4 * 1024 * 1024

    private enum EolKind: UInt8, Sendable { case lf = 0, crlf = 1, cr = 2 }

    let encoding: SftpTextEncoding
    let lineEnding: SftpLineEnding
    let text: String
    private let defaultEol: EolKind
    private let mixedEols: [EolKind]?

    var formatSummary: String {
        "\(encoding.rawValue) · \(lineEnding.rawValue)"
    }

    static func decode(_ data: Data) -> SftpUITextCodec? {
        guard data.count <= maxBytes else { return nil }
        let bytes = [UInt8](data)

        let encoding: SftpTextEncoding
        let bomLen: Int
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            encoding = .utf8BOM
            bomLen = 3
        } else if bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xFE, bytes[2] == 0x00, bytes[3] == 0x00 {
            return nil // UTF-32 LE unsupported
        } else if bytes.count >= 4, bytes[0] == 0x00, bytes[1] == 0x00, bytes[2] == 0xFE, bytes[3] == 0xFF {
            return nil // UTF-32 BE unsupported
        } else if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            encoding = .utf16LE
            bomLen = 2
        } else if bytes.count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            encoding = .utf16BE
            bomLen = 2
        } else {
            encoding = .utf8
            bomLen = 0
        }

        let payload = data.subdata(in: bomLen..<data.count)
        let decoded: String
        switch encoding {
        case .utf8, .utf8BOM:
            if payload.contains(0) { return nil }
            guard let str = String(data: payload, encoding: .utf8) else { return nil }
            decoded = str
        case .utf16LE:
            guard payload.count.isMultiple(of: 2),
                  let str = String(data: payload, encoding: .utf16LittleEndian) else { return nil }
            decoded = str
        case .utf16BE:
            guard payload.count.isMultiple(of: 2),
                  let str = String(data: payload, encoding: .utf16BigEndian) else { return nil }
            decoded = str
        }

        guard let scan = scanLineEndings(decoded, rejectControls: true) else { return nil }
        let kinds = (scan.lf > 0 ? 1 : 0) + (scan.crlf > 0 ? 1 : 0) + (scan.cr > 0 ? 1 : 0)
        let defaultEol: EolKind
        if scan.lf >= scan.crlf && scan.lf >= scan.cr { defaultEol = .lf }
        else if scan.crlf >= scan.cr { defaultEol = .crlf }
        else { defaultEol = .cr }

        let lineEnding: SftpLineEnding
        if kinds > 1 {
            lineEnding = .mixed
        } else {
            switch defaultEol {
            case .lf: lineEnding = .lf
            case .crlf: lineEnding = .crlf
            case .cr: lineEnding = .cr
            }
        }

        // Normalize text to LF for NSTextView while recording exact original breaks if mixed.
        var recorded: [EolKind]? = kinds > 1 ? [] : nil
        recorded?.reserveCapacity(scan.lf + scan.crlf + scan.cr)
        let normalized = rewriteBreaksToLF(decoded, record: &recorded)

        return SftpUITextCodec(
            encoding: encoding,
            lineEnding: lineEnding,
            text: normalized,
            defaultEol: defaultEol,
            mixedEols: recorded
        )
    }

    func encode(_ editedText: String) -> Data {
        let output: String
        if let origEols = mixedEols {
            output = rewriteMixed(editedText, origEols: origEols)
        } else {
            output = rewriteUniform(editedText, target: defaultEol)
        }

        var result = Data()
        switch encoding {
        case .utf8:
            result.append(Data(output.utf8))
        case .utf8BOM:
            result.append(contentsOf: [0xEF, 0xBB, 0xBF])
            result.append(Data(output.utf8))
        case .utf16LE:
            result.append(contentsOf: [0xFF, 0xFE])
            if let encoded = output.data(using: .utf16LittleEndian) { result.append(encoded) }
        case .utf16BE:
            result.append(contentsOf: [0xFE, 0xFF])
            if let encoded = output.data(using: .utf16BigEndian) { result.append(encoded) }
        }
        return result
    }

    private static func scanLineEndings(_ string: String, rejectControls: Bool) -> (lf: Int, crlf: Int, cr: Int)? {
        let scalars = Array(string.unicodeScalars)
        var lf = 0, crlf = 0, cr = 0
        var i = 0
        while i < scalars.count {
            let v = scalars[i].value
            if v == 0x0D {
                if i + 1 < scalars.count && scalars[i + 1].value == 0x0A {
                    crlf += 1
                    i += 2
                } else {
                    cr += 1
                    i += 1
                }
            } else if v == 0x0A {
                lf += 1
                i += 1
            } else {
                if rejectControls && v != 0x09 && SftpPath.isControlScalar(scalars[i]) {
                    return nil
                }
                i += 1
            }
        }
        return (lf, crlf, cr)
    }

    private static func rewriteBreaksToLF(_ source: String, record: inout [EolKind]?) -> String {
        let scalars = Array(source.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count)
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s.value == 0x0D {
                if i + 1 < scalars.count && scalars[i + 1].value == 0x0A {
                    record?.append(.crlf)
                    i += 2
                } else {
                    record?.append(.cr)
                    i += 1
                }
                out.append(UnicodeScalar(0x0A)!)
            } else if s.value == 0x0A {
                record?.append(.lf)
                out.append(s)
                i += 1
            } else {
                out.append(s)
                i += 1
            }
        }
        return String(out)
    }

    private func rewriteUniform(_ source: String, target: EolKind) -> String {
        let scalars = Array(source.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count + 16)
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s.value == 0x0D || s.value == 0x0A {
                if s.value == 0x0D && i + 1 < scalars.count && scalars[i + 1].value == 0x0A {
                    i += 2
                } else {
                    i += 1
                }
                appendBreak(&out, kind: target)
            } else {
                out.append(s)
                i += 1
            }
        }
        return String(out)
    }

    private func rewriteMixed(_ edited: String, origEols: [EolKind]) -> String {
        let origLines = splitLines(text)
        let newLines = splitLines(edited)
        let minLines = min(origLines.count, newLines.count)
        var prefix = 0
        while prefix < minLines && origLines[prefix] == newLines[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < minLines - prefix && origLines[origLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }

        let origBreaks = origEols.count
        let newBreaks = max(0, newLines.count - 1)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(edited.unicodeScalars.count + newBreaks)
        for i in 0..<newLines.count {
            out.append(contentsOf: newLines[i].unicodeScalars)
            if i == newBreaks { break }
            let eol: EolKind
            if i < prefix && i < origBreaks {
                eol = origEols[i]
            } else if suffix > 0 && i > newBreaks - suffix {
                eol = origEols[origBreaks - (newBreaks - i)]
            } else if suffix > 0 && i == newBreaks - suffix && origBreaks - suffix >= prefix {
                eol = origEols[origBreaks - suffix]
            } else if origBreaks == newBreaks {
                eol = origEols[i]
            } else {
                eol = defaultEol
            }
            appendBreak(&out, kind: eol)
        }
        return String(out)
    }

    private func appendBreak(_ view: inout String.UnicodeScalarView, kind: EolKind) {
        switch kind {
        case .lf:
            view.append(UnicodeScalar(0x0A)!)
        case .crlf:
            view.append(UnicodeScalar(0x0D)!)
            view.append(UnicodeScalar(0x0A)!)
        case .cr:
            view.append(UnicodeScalar(0x0D)!)
        }
    }

    private func splitLines(_ source: String) -> [String] {
        let scalars = Array(source.unicodeScalars)
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s.value == 0x0D || s.value == 0x0A {
                lines.append(String(current))
                current = String.UnicodeScalarView()
                if s.value == 0x0D && i + 1 < scalars.count && scalars[i + 1].value == 0x0A {
                    i += 2
                } else {
                    i += 1
                }
            } else {
                current.append(s)
                i += 1
            }
        }
        lines.append(String(current))
        return lines
    }
}

// MARK: - Local Edit App Classifier & Safe macOS Launcher (1:1 Windows SftpEditApp.cs)

enum SftpUILocalAppClassifier {
    private static let documentExtensions: Set<String> = [
        ".doc", ".docx", ".dotx", ".xls", ".xlsx", ".xltx", ".ppt", ".pptx", ".potx", ".ppsx",
        ".vsdx", ".vssx", ".vstx", ".pub",
        ".hwp", ".hwpx", ".hwt", ".hwtx", ".cell", ".show",
        ".odt", ".ods", ".odp", ".odg", ".odf", ".ott", ".ots", ".otp", ".otg",
        ".pages", ".numbers", ".key",
        ".rtf", ".pdf", ".epub", ".xps", ".oxps", ".djvu", ".wps", ".wpd", ".abw",
        ".csv", ".parquet", ".feather", ".arrow", ".h5", ".hdf5", ".nc", ".fits",
        ".sav", ".dta", ".sas7bdat", ".dbf", ".sqlite", ".sqlite3", ".db", ".gpkg", ".shp", ".kmz",
        ".png", ".jpg", ".jpeg", ".jpe", ".jfif", ".gif", ".bmp", ".dib",
        ".tif", ".tiff", ".webp", ".avif", ".heic", ".heif", ".ico", ".icns",
        ".tga", ".dds", ".exr", ".hdr", ".jp2", ".j2k", ".jxl", ".qoi",
        ".pcx", ".ppm", ".pgm", ".pbm", ".pnm",
        ".raw", ".cr2", ".cr3", ".nef", ".arw", ".dng", ".orf", ".rw2", ".raf", ".pef", ".srw",
        ".psd", ".psb", ".ai", ".indd", ".idml", ".xd", ".fig", ".sketch",
        ".afdesign", ".afphoto", ".afpub", ".cdr", ".xcf", ".kra", ".clip", ".ora",
        ".pdn", ".ase", ".aseprite", ".drawio", ".dia", ".xmind", ".mmap",
        ".dwg", ".dxf", ".dgn", ".dwf", ".dwfx",
        ".step", ".stp", ".iges", ".igs", ".sat", ".brep", ".x_t", ".x_b",
        ".stl", ".obj", ".fbx", ".gltf", ".glb", ".3ds", ".3mf", ".amf", ".ply",
        ".dae", ".usdz", ".usda", ".usdc", ".abc",
        ".3dm", ".skp", ".rvt", ".rfa", ".ifc", ".f3d", ".fcstd",
        ".sldprt", ".sldasm", ".slddrw", ".ipt", ".iam", ".idw", ".catpart", ".catproduct",
        ".kicad_pcb", ".kicad_sch", ".kicad_pro", ".brd", ".sch", ".gbr",
        ".mp3", ".wav", ".flac", ".aac", ".m4a", ".ogg", ".oga", ".opus", ".wma",
        ".aiff", ".aif", ".mid", ".midi", ".alac", ".amr", ".ac3", ".mka", ".aup3",
        ".mp4", ".m4v", ".mkv", ".mov", ".avi", ".wmv", ".webm", ".mpeg", ".mpg",
        ".m2ts", ".flv", ".3gp", ".ogv", ".vob", ".asf", ".rmvb",
        ".prproj", ".aep", ".drp", ".veg"
    ]

    private static let textExtensions: Set<String> = [
        ".txt", ".text", ".md", ".markdown", ".mdown", ".mkd", ".mdx",
        ".rst", ".adoc", ".asciidoc", ".org", ".tex", ".latex", ".bib", ".cls", ".sty",
        ".log", ".diff", ".patch", ".nfo", ".man", ".pod", ".wiki", ".textile",
        ".srt", ".vtt", ".ass", ".ssa", ".tsv", ".psv", ".ics", ".vcf",
        ".m3u", ".m3u8", ".pls", ".pem", ".asc",
        ".json", ".jsonc", ".json5", ".jsonl", ".ndjson", ".geojson", ".topojson", ".ipynb",
        ".yaml", ".yml", ".toml", ".ini", ".cfg", ".conf", ".config", ".properties", ".prop", ".prefs",
        ".env", ".dotenv", ".editorconfig", ".gitignore", ".gitattributes", ".gitmodules",
        ".dockerignore", ".npmignore", ".eslintignore", ".prettierignore", ".hgignore",
        ".htaccess", ".htpasswd", ".npmrc", ".yarnrc", ".nvmrc", ".pypirc",
        ".bashrc", ".zshrc", ".vimrc", ".gitconfig", ".mailmap",
        ".xml", ".xsd", ".xsl", ".xslt", ".dtd", ".plist", ".xaml", ".axaml", ".resx",
        ".svg", ".kml", ".gpx",
        ".html", ".htm", ".xhtml", ".css", ".scss", ".sass", ".less", ".styl", ".stylus", ".pcss", ".postcss",
        ".graphql", ".gql", ".proto", ".thrift", ".avsc", ".fbs", ".capnp",
        ".cue", ".dhall", ".hcl", ".tf", ".tfvars", ".nomad", ".nix", ".ron", ".kdl", ".edn",
        ".jinja", ".jinja2", ".j2", ".hbs", ".handlebars", ".mustache", ".ejs", ".pug", ".jade",
        ".twig", ".liquid", ".njk", ".erb", ".haml", ".slim", ".ftl", ".vm",
        ".razor", ".cshtml", ".vbhtml", ".jsp", ".asp", ".aspx", ".vue", ".svelte", ".astro",
        ".c", ".h", ".i", ".cc", ".cpp", ".cxx", ".hh", ".hpp", ".hxx", ".inl", ".ipp", ".tpp", ".m", ".mm",
        ".cs", ".csx", ".fs", ".fsi", ".fsx", ".vb", ".vbs", ".vba",
        ".java", ".kt", ".kts", ".scala", ".sc", ".groovy", ".gvy", ".gradle",
        ".clj", ".cljs", ".cljc", ".lisp", ".lsp", ".el", ".scm", ".rkt",
        ".js", ".mjs", ".cjs", ".jsx", ".ts", ".mts", ".cts", ".tsx",
        ".coffee", ".elm", ".purs", ".res", ".resi", ".dart", ".wat", ".wast",
        ".py", ".pyw", ".pyi", ".pyx", ".pxd",
        ".rb", ".rbw", ".gemspec", ".rake",
        ".php", ".phtml", ".pl", ".pm", ".t", ".raku", ".lua", ".luau", ".r", ".rmd", ".qmd", ".jl",
        ".sh", ".bash", ".zsh", ".fish", ".ksh", ".csh", ".tcsh", ".ash", ".dash",
        ".ps1", ".psm1", ".psd1", ".ps1xml", ".bat", ".cmd",
        ".awk", ".sed", ".tcl", ".ahk", ".au3", ".applescript",
        ".rs", ".go", ".mod", ".sum", ".zig", ".nim", ".nims", ".cr",
        ".v", ".sv", ".svh", ".vh", ".vhdl", ".swift", ".hs", ".lhs", ".ml", ".mli",
        ".ex", ".exs", ".erl", ".hrl", ".gleam", ".d", ".ada", ".adb", ".ads",
        ".f", ".for", ".f90", ".f95", ".f03", ".f08", ".cob", ".cbl", ".pas", ".pp", ".dpr",
        ".asm", ".s", ".nasm", ".masm", ".inc",
        ".sql", ".psql", ".plsql", ".tsql", ".ddl", ".dml", ".cql", ".hql", ".cypher", ".sparql", ".jq", ".yq",
        ".glsl", ".vert", ".frag", ".geom", ".comp", ".tesc", ".tese", ".hlsl", ".fx", ".wgsl", ".metal", ".cu", ".cuh", ".cl",
        ".cmake", ".mk", ".mak", ".make", ".ninja", ".bzl", ".bazel", ".star", ".sbt", ".cabal",
        ".scad", ".gv", ".puml", ".plantuml", ".mmd", ".mermaid", ".d2",
        ".sol", ".move", ".cairo", ".vy", ".odin", ".mojo", ".vala", ".hx", ".gd", ".tres", ".tscn", ".rpy"
    ]

    private static let wellKnownTextFilenames: Set<String> = Set([
        "README", "LICENSE", "LICENCE", "COPYING", "NOTICE", "AUTHORS", "CONTRIBUTORS",
        "MAINTAINERS", "CHANGELOG", "CHANGES", "HISTORY", "NEWS", "TODO", "NOTES",
        "INSTALL", "BUILDING", "CONTRIBUTING", "SECURITY", "CODEOWNERS", "OWNERS",
        "PATENTS", "VERSION", "RELEASE", "FAQ", "CREDITS", "ACKNOWLEDGEMENTS",
        "THANKS", "ROADMAP", "BUGS", "HACKING", "MANIFEST", "CITATION", "FUNDING", "SUPPORT",
        "Makefile", "GNUmakefile", "BSDmakefile", "Dockerfile", "Containerfile",
        "Vagrantfile", "Jenkinsfile", "Procfile", "Justfile", "Rakefile", "Gemfile",
        "Podfile", "Brewfile", "Fastfile", "Appfile", "Matchfile", "Deliverfile",
        "Gymfile", "Scanfile", "Snapfile", "Snakefile", "Cakefile", "Capfile",
        "Guardfile", "Thorfile", "Berksfile", "Cheffile", "Puppetfile", "Earthfile",
        "Tiltfile", "Taskfile", "Caddyfile", "Doxyfile", "SConstruct", "SConscript",
        "BUILD", "WORKSPACE", "MODULE", "BUCK", "TARGETS", "Kbuild", "Kconfig",
        "PKGBUILD", "APKBUILD",
        "hosts", "fstab", "crontab", "passwd", "group", "sudoers", "profile",
        "known_hosts", "authorized_keys", "config",
        ".gitignore", ".gitattributes", ".gitmodules", ".gitconfig", ".gitkeep",
        ".editorconfig", ".env", ".env.local", ".env.example", ".env.sample",
        ".env.template", ".env.development", ".env.production", ".env.staging", ".env.test",
        ".dockerignore", ".npmignore", ".npmrc", ".yarnrc", ".nvmrc",
        ".node-version", ".python-version", ".ruby-version", ".tool-versions",
        ".java-version", ".go-version", ".rust-toolchain",
        ".eslintrc", ".eslintignore", ".prettierrc", ".prettierignore",
        ".stylelintrc", ".stylelintignore", ".babelrc", ".browserslistrc",
        ".htaccess", ".htpasswd", ".bashrc", ".bash_profile", ".bash_logout", ".bash_aliases",
        ".zshrc", ".zprofile", ".zshenv", ".zlogin", ".profile",
        ".vimrc", ".gvimrc", ".exrc", ".tmux", ".screenrc", ".inputrc",
        ".curlrc", ".wgetrc", ".netrc", ".pypirc", ".pylintrc", ".flake8", ".coveragerc",
        ".clang-format", ".clang-tidy", ".gdbinit", ".lldbinit", ".mailmap",
        ".hgignore", ".cvsignore", ".p4ignore", ".terraformignore", ".helmignore",
        ".gcloudignore", ".vercelignore", ".cfignore", ".slugignore",
        ".watchmanconfig", ".flowconfig", ".luacheckrc", ".rubocop", ".rspec",
        ".irbrc", ".pryrc", ".gemrc", ".psqlrc", ".sequelizerc", ".nycrc",
        ".mocharc", ".hintrc", ".markdownlintrc", ".yamllint", ".shellcheckrc", ".hadolint"
    ].map { $0.lowercased() })

    static func classify(_ name: String) -> SftpEditAppKind {
        guard !name.isEmpty, name.count <= 255,
              SftpPath.isValidName(name),
              !name.contains("\\"),
              !(name.last?.isWhitespace ?? false),
              !name.unicodeScalars.contains(where: isBidiOrSpoofScalar) else {
            return .none
        }
        let lower = name.lowercased()
        if wellKnownTextFilenames.contains(lower) { return .text }
        guard let dot = lower.lastIndex(of: "."), dot > lower.startIndex else { return .none }
        let stem = lower[..<dot].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty else { return .none }
        let ext = String(lower[dot...])
        if textExtensions.contains(ext) { return .text }
        if documentExtensions.contains(ext) { return .document }
        return .none
    }

    static func safeLocalName(_ name: String) -> String {
        guard SftpPath.isValidName(name), !name.contains("\\"), !name.contains(":") else {
            return "document.txt"
        }
        return name
    }

    private static func isBidiOrSpoofScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x00AD, 0x061C, 0x200B, 0x200C, 0x200E, 0x200F, 0x2028, 0x2029,
             0x202A...0x202E, 0x2060, 0x2066...0x2069, 0xFEFF:
            return true
        default:
            return false
        }
    }

    /// Opens documents via macOS default app; opens text/script files strictly as data in a known
    /// text editor so shell/Python/AppleScript files are never executed.
    @MainActor
    static func openLocally(_ fileURL: URL, kind: SftpEditAppKind) async -> Bool {
        guard kind != .none, fileURL.isFileURL else { return false }
        let workspace = NSWorkspace.shared
        if kind == .document {
            return workspace.open(fileURL)
        }
        let knownEditors: [String] = [
            "/Applications/Visual Studio Code.app",
            "/Applications/Cursor.app",
            "/Applications/Zed.app",
            "/Applications/Sublime Text.app",
            "/Applications/BBEdit.app",
            "/Applications/CotEditor.app",
            "/System/Applications/TextEdit.app"
        ]
        // Prefer user's default app ONLY if it is one of the trusted known text editors.
        let editorAppURL: URL?
        if let preferred = workspace.urlForApplication(toOpen: fileURL),
           knownEditors.contains(where: { $0.caseInsensitiveCompare(preferred.path) == .orderedSame }),
           FileManager.default.fileExists(atPath: preferred.path) {
            editorAppURL = preferred
        } else {
            editorAppURL = knownEditors
                .first(where: { FileManager.default.fileExists(atPath: $0) })
                .map { URL(fileURLWithPath: $0) }
        }
        guard let editorAppURL else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        return await withCheckedContinuation { continuation in
            workspace.open([fileURL], withApplicationAt: editorAppURL, configuration: config) { app, error in
                continuation.resume(returning: app != nil && error == nil)
            }
        }
    }
}

// MARK: - Formatting, Contrast & Server Art

enum SftpUIFormat {
    /// Display name for a remote entry inside a directory (formats `.foldersplitter-trash` batch names).
    static func displayName(in directory: String, entry: SftpEntry) -> String {
        if entry.isDirectory && SftpPath.isTrashRoot(directory) {
            return SftpPath.trashBatchLabel(entry.name)
        }
        return entry.name
    }

    /// Windows `StrFormatKBSizeW`-style size label for the remote file list Size column:
    /// links -> "Link", folders -> "", files -> rounded up KB (or MB/GB for larger files).
    static func listSize(_ entry: SftpEntry) -> String {
        if entry.isLink { return uiText("Link") }
        if entry.isDirectory { return "" }
        let bytes = max(0, entry.size)
        if bytes == 0 { return "0 KB" }
        let kb = (bytes + 1023) / 1024
        if kb < 1024 {
            return "\(formatInteger(kb)) KB"
        }
        return Format.bytes(bytes)
    }

    static func modified(_ date: Date) -> String {
        guard date.timeIntervalSince1970 > 1 else { return "" }
        return Format.date(date)
    }

    static func fullDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Loc.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter.string(from: date)
    }

    static func timeOnly(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Loc.locale
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter.string(from: date)
    }

    static func formatInteger(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Loc.locale
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// Middle-compacts long paths cleanly to fit within `maxChars`.
    static func compactPath(_ path: String, maxChars: Int = 56) -> String {
        guard path.count > maxChars, maxChars >= 16 else { return path }
        let headCount = max(8, (maxChars - 3) / 2)
        let tailCount = max(8, maxChars - 3 - headCount)
        return String(path.prefix(headCount)) + "…" + String(path.suffix(tailCount))
    }

    static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    /// Maps macOS keyboard glyph hint inside Windows Ctrl+Shift+. / Ctrl+Z localized messages.
    static func macShortcutHint(_ localized: String) -> String {
        localized
            .replacingOccurrences(of: "Ctrl+Shift+.", with: "⌃⇧.")
            .replacingOccurrences(of: "Ctrl+Z", with: "⌘Z")
            .replacingOccurrences(of: "Ctrl+S", with: "⌘S")
            .replacingOccurrences(of: "Ctrl+K", with: "⌘K")
    }
}

@MainActor
enum SftpUIColor {
    static func mix(_ base: RGBColor, with other: RGBColor, amount: Double) -> NSColor {
        NSColor(rgb: base.mixed(with: other, amount: amount))
    }

    static func readableTint(surface: RGBColor, accent: RGBColor, text: RGBColor, amount: Double) -> RGBColor {
        var ratio = amount
        while ratio >= 0 {
            let candidate = surface.mixed(with: accent, amount: ratio)
            if PaletteGenerator.contrast(text, candidate) >= 4.5 {
                return candidate
            }
            ratio -= 0.02
        }
        return surface
    }

    static func ensureContrast(_ preferred: RGBColor, against background: RGBColor, minimum: Double, fallback: RGBColor) -> RGBColor {
        PaletteGenerator.contrast(preferred, background) >= minimum ? preferred : fallback
    }
}

@MainActor
enum SftpIconArt {
    /// Draws the exact Windows dual-rack server glyph into the current graphics context.
    static func drawServerGlyph(in rect: NSRect, color: NSColor) {
        let s = min(rect.width, rect.height) / 16.0
        let stroke = max(1.1, 1.2 * s)
        let x = rect.minX + 1.5 * s
        let w = rect.width - 3.0 * s
        let unitH = 5.2 * s
        // AppKit coordinates (handle both flipped & non-flipped cleanly by symmetric offsets)
        let topY = rect.minY + 2.0 * s
        let botY = rect.minY + 8.8 * s
        let radius = 1.4 * s
        let dot = max(1.5, 1.6 * s)

        color.setStroke()
        color.setFill()

        let topBox = NSBezierPath(roundedRect: NSRect(x: x, y: topY, width: w, height: unitH), xRadius: radius, yRadius: radius)
        topBox.lineWidth = stroke
        topBox.stroke()

        let botBox = NSBezierPath(roundedRect: NSRect(x: x, y: botY, width: w, height: unitH), xRadius: radius, yRadius: radius)
        botBox.lineWidth = stroke
        botBox.stroke()

        let topDot = NSBezierPath(ovalIn: NSRect(x: x + 2.2 * s, y: topY + (unitH - dot) / 2.0, width: dot, height: dot))
        topDot.fill()
        let botDot = NSBezierPath(ovalIn: NSRect(x: x + 2.2 * s, y: botY + (unitH - dot) / 2.0, width: dot, height: dot))
        botDot.fill()

        let lines = NSBezierPath()
        lines.lineWidth = stroke
        lines.lineCapStyle = .round
        lines.move(to: NSPoint(x: x + 6.0 * s, y: topY + unitH / 2.0))
        lines.line(to: NSPoint(x: x + w - 2.2 * s, y: topY + unitH / 2.0))
        lines.move(to: NSPoint(x: x + 6.0 * s, y: botY + unitH / 2.0))
        lines.line(to: NSPoint(x: x + w - 2.2 * s, y: botY + unitH / 2.0))
        lines.stroke()
    }

    static func serverBadgeImage(for alias: String, size: CGFloat = 16) -> NSImage {
        let color = Palette.serverBadgeColor(for: alias)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            drawServerGlyph(in: rect, color: color)
            return true
        }
        image.isTemplate = false
        return image
    }

    static func withSymlinkBadge(base: NSImage, size: CGFloat) -> NSImage {
        let surface = Palette.surface
        let muted = Palette.muted
        let accent = Palette.accent
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            base.draw(in: rect)
            let s = size / 16.0
            let box = 6.5 * s
            let x = 1.0 * s
            let y = size - box - 1.0 * s
            let badgeRect = NSRect(x: x, y: y, width: box, height: box)

            surface.setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 1.2 * s, yRadius: 1.2 * s).fill()

            muted.setStroke()
            let border = NSBezierPath(roundedRect: badgeRect, xRadius: 1.2 * s, yRadius: 1.2 * s)
            border.lineWidth = max(0.9, 0.9 * s)
            border.stroke()

            accent.setStroke()
            let arrow = NSBezierPath()
            arrow.lineWidth = max(1.1, 1.1 * s)
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.move(to: NSPoint(x: x + 1.5 * s, y: y + box - 1.5 * s))
            arrow.line(to: NSPoint(x: x + box - 1.5 * s, y: y + 1.5 * s))
            arrow.move(to: NSPoint(x: x + box - 4.0 * s, y: y + 1.5 * s))
            arrow.line(to: NSPoint(x: x + box - 1.5 * s, y: y + 1.5 * s))
            arrow.line(to: NSPoint(x: x + box - 1.5 * s, y: y + 4.0 * s))
            arrow.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }
}

// MARK: - Themed AppKit Building Blocks

@MainActor
final class SftpThemedView: NSView {
    var fillColor: NSColor? { didSet { needsDisplay = true } }
    var borderColor: NSColor? { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if let fillColor {
            fillColor.setFill()
            if cornerRadius > 0 {
                NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            } else {
                bounds.intersection(dirtyRect).fill()
            }
        }
        if let borderColor, borderWidth > 0 {
            borderColor.setStroke()
            let inset = bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
            let path = cornerRadius > 0
                ? NSBezierPath(roundedRect: inset, xRadius: cornerRadius, yRadius: cornerRadius)
                : NSBezierPath(rect: inset)
            path.lineWidth = borderWidth
            path.stroke()
        }
    }
}

/// Reusable themed drop overlay matching Windows `AddDownloadTarget` (`Theme.Selected` wash).
@MainActor
final class SftpDropOverlayView: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        label.alignment = .center
        label.font = Typography.title(14)
        label.maximumNumberOfLines = 4
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Metrics.l),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Metrics.l)
        ])
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func configure(text: String) {
        label.stringValue = text
        setAccessibilityLabel(text)
        applyTheme()
    }

    func applyTheme() {
        layer?.backgroundColor = Palette.selected.withAlphaComponent(0.92).cgColor
        layer?.borderColor = Palette.accent.cgColor
        layer?.borderWidth = 2
        layer?.cornerRadius = Metrics.mediumRadius
        label.textColor = Palette.text
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil // Pass drag tracking straight to the underlying drop target.
    }
}

@MainActor
enum SftpSheetTheme {
    enum ButtonTone {
        case standard
        case primary
        case destructive
    }

    static func applyAppearance(to window: NSWindow) {
        let palette = Palette.current
        window.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        window.backgroundColor = NSColor(rgb: palette.canvas)
    }

    static func makeLabel(_ text: String, font: NSFont? = nil, color: NSColor? = nil, wrapping: Bool = false) -> NSTextField {
        let field = wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        field.font = font ?? Typography.list(.medium)
        field.textColor = color ?? Palette.text
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.isBezeled = false
        return field
    }

    static func makeButton(_ title: String, target: AnyObject?, action: Selector?, tone: ButtonTone = .standard) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.font = Typography.list(.medium)
        button.setAccessibilityLabel(title)
        styleButton(button, tone: tone)
        return button
    }

    static func styleButton(_ button: NSButton, tone: ButtonTone) {
        switch tone {
        case .standard:
            button.contentTintColor = nil
            button.bezelColor = nil
        case .primary:
            button.bezelColor = Palette.accent
            button.contentTintColor = nil
        case .destructive:
            button.bezelColor = nil
            button.contentTintColor = Palette.errorText
        }
    }

    static func styleTextField(_ field: NSTextField, monospace: Bool = false) {
        field.font = monospace ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : Typography.list(.medium)
        field.textColor = Palette.text
        field.backgroundColor = Palette.surface
        field.drawsBackground = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .default
    }

    static func dismiss(_ window: NSWindow?, response: NSApplication.ModalResponse) {
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window, returnCode: response)
        } else if NSApp.modalWindow === window {
            NSApp.stopModal(withCode: response)
            window.orderOut(nil)
        } else {
            window.orderOut(nil)
        }
    }

    static func presentModal(_ sheet: NSWindow, in parent: NSWindow?) async -> NSApplication.ModalResponse {
        applyAppearance(to: sheet)
        if let parent {
            return await withCheckedContinuation { continuation in
                parent.beginSheet(sheet) { response in
                    continuation.resume(returning: response)
                }
            }
        }
        sheet.center()
        let response = NSApp.runModal(for: sheet)
        sheet.orderOut(nil)
        return response
    }

    static func showAlert(title: String, message: String, style: NSAlert.Style = .warning, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: uiText("OK"))
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

// MARK: - Error Classification Helper

enum SftpUIErrorClassifier {
    static func isConflict(_ error: Error) -> Bool {
        let lower = error.localizedDescription.lowercased()
        let domain = (error as NSError).domain.lowercased()
        return lower.contains("conflict")
            || lower.contains("changed")
            || lower.contains("modified")
            || domain.contains("conflict")
    }

    static func isPermissionDenied(_ error: Error) -> Bool {
        let lower = error.localizedDescription.lowercased()
        return lower.contains("permission") || lower.contains("access denied") || lower.contains("denied")
    }

    static func isNotFound(_ error: Error) -> Bool {
        let lower = error.localizedDescription.lowercased()
        return lower.contains("not found") || lower.contains("no such") || lower.contains("does not exist")
    }

    static func isTimeout(_ error: Error) -> Bool {
        let lower = error.localizedDescription.lowercased()
        return lower.contains("timeout") || lower.contains("timed out")
    }

    static func isDisconnected(_ error: Error) -> Bool {
        let lower = error.localizedDescription.lowercased()
        return lower.contains("disconnect") || lower.contains("closed") || lower.contains("broken pipe")
            || lower.contains("reset by peer") || lower.contains("eof")
    }

    static func browserErrorMessage(for error: Error) -> String {
        if isPermissionDenied(error) { return uiText("Access denied on the server.") }
        if isNotFound(error) { return uiText("This server folder does not exist.") }
        if isTimeout(error) { return uiText("The server did not respond in time.") }
        let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? uiText("Could not open server folder") : uiText("Could not read this folder: {0}", msg)
    }

    static func fileOpErrorMessage(for error: Error, isConnected: Bool) -> String {
        if error is CancellationError {
            return uiText("Server operation cancelled.")
        }
        if !isConnected || isDisconnected(error) {
            return uiText("The server connection was closed.")
        }
        let lower = error.localizedDescription.lowercased()
        if lower.contains("already exists") || lower.contains("conflict") {
            return uiText("An item with that name already exists.")
        }
        if lower.contains("invalid name") || lower.contains("not allowed") {
            return uiText("A name contains characters that are not allowed.")
        }
        if lower.contains("changed") || isNotFound(error) {
            return uiText("The selection changed. Refresh and select again.")
        }
        if lower.contains("recursive") || lower.contains("descendant") || lower.contains("outside") {
            return uiText("Choose a destination outside the selected folder.")
        }
        if lower.contains("too large") || lower.contains("deeply nested") {
            return uiText("The selection is too large or deeply nested.")
        }
        if lower.contains("protected") || lower.contains("unsafe") || lower.contains("symlink") || lower.contains("link") {
            return uiText("Protected folder, link or unsupported file type.")
        }
        if isPermissionDenied(error) {
            return uiText("Access denied on the server.")
        }
        return uiText("Server operation failed. Check your connection and folder permissions.")
    }
}
