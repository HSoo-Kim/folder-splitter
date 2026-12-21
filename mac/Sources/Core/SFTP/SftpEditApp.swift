import Foundation
import Darwin

// Exact 1:1 port of Windows `SftpEditApp.cs`.
// Classifies remote filenames into `.text`, `.document`, or `.none`, rejecting bidi/zero-width
// spoof characters and unsafe names. Launches text files strictly as data in a trusted text
// editor (never executing scripts) and documents via macOS default app (`/usr/bin/open`).

enum SftpEditApp {
    /// Strict allowlist for non-macro, non-script editable documents, data, images,
    /// drawings, media, CAD, design, and engineering formats opened via OS default app.
    static let documentExtensions: Set<String> = [
        // Microsoft Office (legacy & modern; keep macro-enabled formats out)
        ".doc", ".docx", ".dotx",
        ".xls", ".xlsx", ".xltx",
        ".ppt", ".pptx", ".potx", ".ppsx",
        ".vsdx", ".vssx", ".vstx",
        ".pub",

        // Hancom Office
        ".hwp", ".hwpx", ".hwt", ".hwtx", ".cell", ".show",

        // OpenDocument, Apple iWork, rich & portable documents
        ".odt", ".ods", ".odp", ".odg", ".odf", ".ott", ".ots", ".otp", ".otg",
        ".pages", ".numbers",
        ".rtf", ".pdf", ".epub", ".xps", ".oxps", ".djvu", ".wps", ".wpd", ".abw",

        // Tabular, scientific, statistical & GIS data
        ".csv", ".parquet", ".feather", ".arrow", ".h5", ".hdf5", ".nc", ".fits",
        ".sav", ".dta", ".sas7bdat", ".dbf", ".sqlite", ".sqlite3", ".db",
        ".gpkg", ".shp", ".kmz",

        // Raster & RAW images
        ".png", ".jpg", ".jpeg", ".jpe", ".jfif", ".gif", ".bmp", ".dib",
        ".tif", ".tiff", ".webp", ".avif", ".heic", ".heif", ".ico", ".icns",
        ".tga", ".dds", ".exr", ".hdr", ".jp2", ".j2k", ".jxl", ".qoi",
        ".pcx", ".ppm", ".pgm", ".pbm", ".pnm",
        ".raw", ".cr2", ".cr3", ".nef", ".arw", ".dng", ".orf", ".rw2", ".raf", ".pef", ".srw",

        // Design, illustration, layout & diagrams
        ".psd", ".psb", ".ai", ".indd", ".idml", ".xd", ".fig", ".sketch",
        ".afdesign", ".afphoto", ".afpub", ".cdr", ".xcf", ".kra", ".clip", ".ora",
        ".pdn", ".ase", ".aseprite", ".drawio", ".dia", ".xmind", ".mmap",

        // CAD, 3D, BIM, engineering & EDA
        ".dwg", ".dxf", ".dgn", ".dwf", ".dwfx",
        ".step", ".stp", ".iges", ".igs", ".sat", ".brep", ".x_t", ".x_b",
        ".stl", ".obj", ".fbx", ".gltf", ".glb", ".3ds", ".3mf", ".amf", ".ply",
        ".dae", ".usdz", ".usda", ".usdc", ".abc",
        ".3dm", ".skp", ".rvt", ".rfa", ".ifc", ".f3d", ".fcstd",
        ".sldprt", ".sldasm", ".slddrw", ".ipt", ".iam", ".idw", ".catpart", ".catproduct",
        ".kicad_pcb", ".kicad_sch", ".kicad_pro", ".brd", ".sch", ".gbr",

        // Audio, video & media editing
        ".mp3", ".wav", ".flac", ".aac", ".m4a", ".ogg", ".oga", ".opus", ".wma",
        ".aiff", ".aif", ".mid", ".midi", ".alac", ".amr", ".ac3", ".mka", ".aup3",
        ".mp4", ".m4v", ".mkv", ".mov", ".avi", ".wmv", ".webm", ".mpeg", ".mpg",
        ".m2ts", ".flv", ".3gp", ".ogv", ".vob", ".asf", ".rmvb",
        ".prproj", ".aep", ".drp", ".veg"
    ]

    /// Plain text, config, markup, data-text, and source/script formats opened strictly
    /// as data via a trusted fixed-path text editor (never executed).
    static let textExtensions: Set<String> = [
        // Plain text, docs, logs, diffs, subtitles & text data
        ".txt", ".text", ".md", ".markdown", ".mdown", ".mkd", ".mdx",
        ".rst", ".adoc", ".asciidoc", ".org", ".tex", ".latex", ".bib", ".cls", ".sty",
        ".log", ".diff", ".patch", ".nfo", ".man", ".pod", ".wiki", ".textile",
        ".srt", ".vtt", ".ass", ".ssa", ".tsv", ".psv", ".ics", ".vcf",
        ".m3u", ".m3u8", ".pls", ".pem", ".asc",

        // Config, serialization, schemas, markup, styles & templates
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

        // Code & scripts (data-only in trusted text editor)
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

    /// Well-known extensionless text filenames and dotfiles (stored lowercased for O(1) case-insensitive lookup).
    static let wellKnownTextFilenames: Set<String> = Set([
        // Project documentation & metadata
        "README", "LICENSE", "LICENCE", "COPYING", "NOTICE", "AUTHORS", "CONTRIBUTORS",
        "MAINTAINERS", "CHANGELOG", "CHANGES", "HISTORY", "NEWS", "TODO", "NOTES",
        "INSTALL", "BUILDING", "CONTRIBUTING", "SECURITY", "CODEOWNERS", "OWNERS",
        "PATENTS", "VERSION", "RELEASE", "FAQ", "CREDITS", "ACKNOWLEDGEMENTS",
        "THANKS", "ROADMAP", "BUGS", "HACKING", "MANIFEST", "CITATION", "FUNDING", "SUPPORT",

        // Build, container & automation files
        "Makefile", "GNUmakefile", "BSDmakefile", "Dockerfile", "Containerfile",
        "Vagrantfile", "Jenkinsfile", "Procfile", "Justfile", "Rakefile", "Gemfile",
        "Podfile", "Brewfile", "Fastfile", "Appfile", "Matchfile", "Deliverfile",
        "Gymfile", "Scanfile", "Snapfile", "Snakefile", "Cakefile", "Capfile",
        "Guardfile", "Thorfile", "Berksfile", "Cheffile", "Puppetfile", "Earthfile",
        "Tiltfile", "Taskfile", "Caddyfile", "Doxyfile", "SConstruct", "SConscript",
        "BUILD", "WORKSPACE", "MODULE", "BUCK", "TARGETS", "Kbuild", "Kconfig",
        "PKGBUILD", "APKBUILD",

        // Common Unix/server plain-text configs
        "hosts", "fstab", "crontab", "passwd", "group", "sudoers", "profile",
        "known_hosts", "authorized_keys", "config",

        // Well-known dotfiles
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
        guard !name.isEmpty, name.utf16.count <= 255 else { return .none }
        if let last = name.last, last.isWhitespace { return .none }
        if name.unicodeScalars.contains(where: isBidiOrSpoofScalar) { return .none }
        guard isSafeEditableFileName(name) else { return .none }

        let lower = name.lowercased()
        if wellKnownTextFilenames.contains(lower) { return .text }

        guard let dot = lower.lastIndex(of: "."), dot > lower.startIndex else { return .none }
        let stem = lower[..<dot]
        guard !stem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .none }

        let ext = String(lower[dot...])
        if textExtensions.contains(ext) { return .text }
        return documentExtensions.contains(ext) ? .document : .none
    }

    static func isBidiOrSpoofScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x00AD: return true                 // Soft hyphen
        case 0x061C: return true                 // Arabic letter mark
        case 0x200B, 0x200C, 0x200E, 0x200F: return true // Zero-width & LRM/RLM
        case 0x2028, 0x2029: return true         // Line / paragraph separators
        case 0x202A...0x202E: return true        // Bidi embedding & override (incl. RLO)
        case 0x2060: return true                 // Word joiner
        case 0x2066...0x2069: return true        // Bidi isolates
        case 0xFEFF: return true                 // BOM / ZWNBSP
        default: return false
        }
    }

    /// Matches Windows `SftpTransfer.ValidateWindowsName` rules so editable names stay safe across OSes.
    static func isSafeEditableFileName(_ name: String) -> Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != ".." else { return false }
        if name.hasSuffix(" ") || name.hasSuffix(".") { return false }
        let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        for ch in name {
            if forbidden.contains(ch) { return false }
            if ch.unicodeScalars.contains(where: SftpPath.isControlScalar) { return false }
        }
        let stemPart: Substring
        if let firstDot = name.firstIndex(of: ".") {
            stemPart = name[..<firstDot]
        } else {
            stemPart = name[...]
        }
        let trimmedStem = stemPart.reversed().drop(while: { $0 == " " }).reversed()
        let upperStem = String(trimmedStem).uppercased()
        if ["CON", "PRN", "AUX", "NUL"].contains(upperStem) { return false }
        if upperStem.count == 4 {
            let prefix = upperStem.prefix(3)
            let lastScalar = upperStem.unicodeScalars.last!.value
            let isPortDigit = (lastScalar >= 48 && lastScalar <= 57)
                || lastScalar == 0x00B9 || lastScalar == 0x00B2 || lastScalar == 0x00B3
            if (prefix == "COM" || prefix == "LPT") && isPortDigit { return false }
        }
        return true
    }

    /// Safe macOS local app launch (AppKit-free using `/usr/bin/open`).
    /// Never executes scripts; text files open strictly in a known trusted text editor bundle.
    static func launchArguments(for url: URL, kind: SftpEditAppKind) throws -> [String] {
        let path = url.path
        guard kind != .none,
              url.isFileURL,
              path.hasPrefix("/"),
              classify(url.lastPathComponent) == kind else {
            throw SftpTransferError.nonRetryable("Unsupported file type for local editing.")
        }
        var st = stat()
        guard Darwin.lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw SftpTransferError.nonRetryable("Only regular files can be opened for editing.")
        }

        switch kind {
        case .none:
            throw SftpTransferError.nonRetryable("Unsupported file type for local editing.")
        case .document:
            return ["--", path]
        case .text:
            let editorApp = resolveTextEditorBundle()
            return ["-a", editorApp, "--", path]
        }
    }

    static func openLocalFile(at url: URL, kind: SftpEditAppKind) throws {
        let args = try launchArguments(for: url, kind: kind)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    static func resolveTextEditorBundle() -> String {
        let fm = FileManager.default
        let candidates = [
            "/Applications/Visual Studio Code.app",
            "/Applications/Cursor.app",
            "/Applications/Sublime Text.app",
            "/Applications/BBEdit.app",
            "/Applications/CotEditor.app",
            "/Applications/Nova.app",
            "/System/Applications/TextEdit.app"
        ]
        for app in candidates where fm.fileExists(atPath: app) {
            return app
        }
        return "/System/Applications/TextEdit.app"
    }
}
