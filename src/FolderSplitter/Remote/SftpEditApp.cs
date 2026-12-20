using System.Collections.Frozen;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace QuadExplorer;

internal enum SftpAppKind { None, Text, Document }

internal static class SftpEditApp
{
    // Strict allowlist for non-macro, non-script editable documents, data, images,
    // drawings, media, CAD, design, and engineering formats opened via OS default verb.
    private static readonly FrozenSet<string> DocumentExtensions = new[]
    {
        // Microsoft Office (legacy & modern; keep Office Protected View and macro policy intact)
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
    }.ToFrozenSet(StringComparer.OrdinalIgnoreCase);

    // Plain text, config, markup, data-text, and source/script formats opened strictly
    // as data via a trusted fixed-path text editor (never executed).
    private static readonly FrozenSet<string> TextExtensions = new[]
    {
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
    }.ToFrozenSet(StringComparer.OrdinalIgnoreCase);

    // Well-known extensionless text filenames and dotfiles.
    private static readonly FrozenSet<string> WellKnownTextFilenames = new[]
    {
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
    }.ToFrozenSet(StringComparer.OrdinalIgnoreCase);

    internal static SftpAppKind Classify(string name)
    {
        if (name.Length is 0 or > 255 || char.IsWhiteSpace(name[^1]) || name.Any(IsBidiOrSpoofChar))
            return SftpAppKind.None;
        try { SftpTransfer.ValidateWindowsName(name, null); }
        catch (IOException) { return SftpAppKind.None; }
        if (WellKnownTextFilenames.Contains(name)) return SftpAppKind.Text;
        int dot = name.LastIndexOf('.');
        if (dot <= 0 || name.AsSpan(0, dot).Trim().IsEmpty) return SftpAppKind.None;
        var ext = name[dot..];
        if (TextExtensions.Contains(ext)) return SftpAppKind.Text;
        return DocumentExtensions.Contains(ext) ? SftpAppKind.Document : SftpAppKind.None;
    }

    private static bool IsBidiOrSpoofChar(char c) => c switch
    {
        '\u00AD' => true, // Soft hyphen
        '\u061C' => true, // Arabic letter mark
        '\u200B' or '\u200C' or '\u200E' or '\u200F' => true, // Zero-width & LRM/RLM
        '\u2028' or '\u2029' => true, // Line / paragraph separators
        >= '\u202A' and <= '\u202E' => true, // Bidi embedding & override (incl. RLO)
        '\u2060' => true, // Word joiner
        >= '\u2066' and <= '\u2069' => true, // Bidi isolates
        '\uFEFF' => true, // BOM / ZWNBSP
        _ => false
    };

    internal static void Open(string path, SftpAppKind kind)
    {
        using var app = Process.Start(StartInfo(path, kind));
    }

    internal static ProcessStartInfo StartInfo(string path, SftpAppKind kind)
    {
        if (kind == SftpAppKind.None || Classify(Path.GetFileName(path)) != kind || !Path.IsPathFullyQualified(path) ||
            (File.GetAttributes(path) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new InvalidOperationException();
        if (kind == SftpAppKind.Document)
        {
            // Retain OS trust prompts and the working file's Zone.Identifier.
            return new ProcessStartInfo(path) { UseShellExecute = true, Verb = "open" };
        }
        // A script's association may invoke an interpreter. Only direct launches of
        // known text editors are allowed, with one absolute filename argument.
        var start = new ProcessStartInfo(ResolveTextEditor(Path.GetExtension(path))) { UseShellExecute = false };
        start.ArgumentList.Add(path);
        return start;
    }

    private static string ResolveTextEditor(string extension)
    {
        string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        string programs = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        string x86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
        string[] editors = [Path.Join(local, "Programs", "Microsoft VS Code", "Code.exe"),
            Path.Join(programs, "Microsoft VS Code", "Code.exe"), Path.Join(x86, "Microsoft VS Code", "Code.exe"),
            Path.Join(programs, "Notepad++", "notepad++.exe"), Path.Join(x86, "Notepad++", "notepad++.exe"),
            Path.Join(Environment.SystemDirectory, "notepad.exe")];
        if (extension.Length > 1)
        {
            var value = new StringBuilder(1024);
            int length = value.Capacity;
            if (AssocQueryStringW(0x420, 2, extension, "open", value, ref length) == 0)
            {
                string preferred = value.ToString();
                foreach (string path in editors)
                    if (path.Equals(preferred, StringComparison.OrdinalIgnoreCase) && File.Exists(path)) return path;
            }
        }
        return editors.FirstOrDefault(File.Exists) ?? throw new FileNotFoundException();
    }

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int AssocQueryStringW(uint flags, uint str, string association, string verb, StringBuilder buffer, ref int length);
}
