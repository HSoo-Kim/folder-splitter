import Foundation

// Exact 1:1 port of Windows `SftpProfileDialog.ParseOpenSshConfig`.
// Pure parser for simple literal OpenSSH config Host blocks (HostName, User, Port, IdentityFile).
// Never executes processes, expands Include files, imports wildcards/Match/proxy blocks, or reads key files.

struct SftpOpenSshHostEntry: Equatable, Hashable, Sendable {
    let alias: String
    let host: String
    let port: Int
    let user: String
    let identityFile: String
}

enum SftpOpenSshConfig {
    static let maxConfigBytes: Int = 1 * 1024 * 1024

    enum ReadError: Error, LocalizedError {
        case fileTooLarge

        var errorDescription: String? {
            switch self {
            case .fileTooLarge: return "Config file is too large."
            }
        }
    }

    static func load(from url: URL, userHome: String? = nil) throws -> [SftpOpenSshHostEntry] {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > maxConfigBytes {
            throw ReadError.fileTooLarge
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maxConfigBytes else { throw ReadError.fileTooLarge }
        let content = String(decoding: data, as: UTF8.self)
        return parse(content, userHome: userHome)
    }

    static func parse(_ content: String, userHome: String? = nil) -> [SftpOpenSshHostEntry] {
        guard !content.isEmpty else { return [] }
        let home = userHome ?? FileManager.default.homeDirectoryForCurrentUser.path

        var order: [String] = []
        var blocks: [String: MutableHostBlock] = [:]
        var active: MutableHostBlock? = nil

        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            guard let (keyword, argument) = splitDirective(line) else { continue }
            let lowerKeyword = keyword.lowercased()

            if lowerKeyword == "host" {
                let patterns = tokenizeArguments(argument)
                guard patterns.count == 1, isSimpleLiteralHostPattern(patterns[0]) else {
                    active = nil
                    continue
                }
                let alias = patterns[0]
                let key = alias.lowercased()
                if let existing = blocks[key] {
                    active = existing
                } else {
                    let block = MutableHostBlock(alias: alias)
                    blocks[key] = block
                    order.append(key)
                    active = block
                }
                continue
            }

            if lowerKeyword == "match" {
                active = nil
                continue
            }

            if lowerKeyword == "include" {
                active?.excluded = true
                continue
            }

            guard let block = active, !block.excluded else { continue }

            let value = unquoteSingleArgument(argument)
            if lowerKeyword == "proxyjump" || lowerKeyword == "proxycommand" || lowerKeyword == "proxyusefdpass" {
                let lowerValue = value.lowercased()
                if lowerValue != "none" && lowerValue != "no" {
                    block.excluded = true
                }
                continue
            }

            switch lowerKeyword {
            case "hostname":
                if block.hostName == nil { block.hostName = value }
            case "user":
                if block.user == nil { block.user = value }
            case "port":
                if !block.portSet {
                    block.portSet = true
                    if let port = Int(value), (1...65535).contains(port), value.allSatisfy(\.isASCII), value.allSatisfy(\.isNumber) {
                        block.port = port
                    } else {
                        block.excluded = true
                    }
                }
            case "identityfile":
                if block.identityFile == nil {
                    block.identityFile = expandTilde(value, userHome: home)
                }
            default:
                break
            }
        }

        var entries: [SftpOpenSshHostEntry] = []
        for key in order {
            guard let block = blocks[key], !block.excluded else { continue }
            let rawHost = block.hostName ?? block.alias
            let host = SftpProfileValidation.cleanHost(rawHost)
            guard SftpProfileValidation.isValidHost(host) else { continue }

            let user: String
            if let u = block.user, SftpProfileValidation.isValidUser(u) {
                user = u
            } else {
                user = ""
            }

            var identityFile = block.identityFile ?? ""
            if !identityFile.isEmpty && !SftpProfileValidation.isValidKeyFile(identityFile) {
                identityFile = ""
            }

            entries.append(SftpOpenSshHostEntry(
                alias: block.alias,
                host: host,
                port: block.port,
                user: user,
                identityFile: identityFile
            ))
        }
        return entries
    }

    private final class MutableHostBlock {
        let alias: String
        var hostName: String?
        var user: String?
        var port: Int = 22
        var portSet: Bool = false
        var identityFile: String?
        var excluded: Bool = false

        init(alias: String) { self.alias = alias }
    }

    private static func splitDirective(_ line: String) -> (keyword: String, argument: String)? {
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
        let forbidden: Set<Character> = ["*", "?", "!", ","]
        for ch in pattern {
            if ch.isWhitespace || forbidden.contains(ch) { return false }
            if ch.unicodeScalars.contains(where: SftpPath.isControlScalar) { return false }
        }
        return true
    }

    private static func expandTilde(_ path: String, userHome: String) -> String {
        guard !path.isEmpty, !userHome.isEmpty else { return path }
        let cleanHome = userHome.hasSuffix("/") && userHome != "/" ? String(userHome.dropLast()) : userHome
        if path == "~" { return cleanHome }
        if path.hasPrefix("~/") || path.hasPrefix("~\\") {
            let relative = String(path.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
            return cleanHome == "/" ? "/" + relative : cleanHome + "/" + relative
        }
        return path
    }
}
