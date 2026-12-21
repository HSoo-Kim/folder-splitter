import Foundation
import Darwin

// Shared SFTP contracts matching Windows Folder Splitter v0.10.1 (`Remote/Sftp*.cs`).
// Foundation-only so Core/SFTP, Core/Models, App slices, and Swift Testing suites share them
// without circular dependencies. Secrets are NEVER stored in SftpProfile or on disk.

// MARK: - Profile & Sidecar Schema

struct SftpProfile: Codable, Hashable, Sendable, Identifiable {
    var id: String { alias.lowercased() }

    var alias: String
    var host: String
    var port: Int
    var user: String
    var startPath: String
    var keyFile: String
    var fingerprint: String
    var indexEnabled: Bool
    var searchPaths: String

    init(alias: String, host: String, port: Int = 22, user: String,
         startPath: String = ".", keyFile: String = "", fingerprint: String = "",
         indexEnabled: Bool = false, searchPaths: String = "") {
        self.alias = alias
        self.host = host
        self.port = port
        self.user = user
        self.startPath = startPath
        self.keyFile = keyFile
        self.fingerprint = fingerprint
        self.indexEnabled = indexEnabled
        self.searchPaths = searchPaths
    }

    /// Matches Windows `<session>.sftp.json` PascalCase keys verbatim.
    enum CodingKeys: String, CodingKey {
        case alias = "Alias"
        case host = "Host"
        case port = "Port"
        case user = "User"
        case startPath = "StartPath"
        case keyFile = "KeyFile"
        case fingerprint = "Fingerprint"
        case indexEnabled = "IndexEnabled"
        case searchPaths = "SearchPaths"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alias = try c.decode(String.self, forKey: .alias)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(Int.self, forKey: .port)
        user = try c.decode(String.self, forKey: .user)
        startPath = try c.decode(String.self, forKey: .startPath)
        keyFile = try c.decode(String.self, forKey: .keyFile)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        indexEnabled = (try? c.decode(Bool.self, forKey: .indexEnabled)) ?? false
        searchPaths = (try? c.decodeIfPresent(String.self, forKey: .searchPaths)) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(alias, forKey: .alias)
        try c.encode(host, forKey: .host)
        try c.encode(port, forKey: .port)
        try c.encode(user, forKey: .user)
        try c.encode(startPath, forKey: .startPath)
        try c.encode(keyFile, forKey: .keyFile)
        try c.encode(fingerprint, forKey: .fingerprint)
        try c.encode(indexEnabled, forKey: .indexEnabled)
        if !searchPaths.isEmpty {
            try c.encode(searchPaths, forKey: .searchPaths)
        }
    }

    func resolveSearchRoots(start: String) throws -> [String] {
        guard let normalized = SftpProfileValidation.normalizeSearchPaths(searchPaths) else {
            throw SftpProfileValidation.ValidationError.invalidSearchPaths
        }
        return normalized.isEmpty ? [start] : normalized.split(separator: "\n").map(String.init)
    }
}

/// Top-level JSON document in `<session-stem>.sftp.json`: `{ "Version": 1, "Profiles": [...] }`.
struct SftpProfileDocument: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let maxDocumentBytes = 4 * 1024 * 1024

    var version: Int = currentVersion
    var profiles: [SftpProfile] = []

    enum CodingKeys: String, CodingKey {
        case version = "Version"
        case profiles = "Profiles"
    }
}

/// Exact validation rules matching Windows `SftpProfileStore.cs` (adapted for macOS POSIX key paths).
enum SftpProfileValidation {
    enum ValidationError: Error, LocalizedError, Equatable {
        case invalidAlias
        case invalidHost
        case invalidPort
        case invalidUser
        case invalidStartPath
        case invalidSearchPaths
        case invalidKeyFile
        case invalidFingerprint
        case duplicateAlias(String)

        var errorDescription: String? {
            switch self {
            case .invalidAlias:
                return tr("Alias must be 2–48 characters using letters, digits, '.', '-' or '_'.",
                          "별칭은 문자와 숫자, 마침표(.), 붙임표(-), 밑줄(_)로 2~48자까지 쓸 수 있습니다.",
                          "别名必须为 2–48 个字符，仅限字母、数字、'.'、'-' 或 '_'。",
                          "エイリアスは 2〜48 文字で、英数字と '.'、'-'、'_' のみ使用できます。")
            case .invalidHost:
                return tr("Enter a valid host name or IP address.",
                          "올바른 호스트 이름이나 IP 주소를 입력하세요.",
                          "请输入有效的主机名或 IP 地址。",
                          "有効なホスト名または IP アドレスを入力してください。")
            case .invalidPort:
                return tr("Port must be a number between 1 and 65535.",
                          "포트는 1에서 65535 사이의 숫자여야 합니다.",
                          "端口必须是 1 到 65535 之间的数字。",
                          "ポートは 1〜65535 の数値で入力してください。")
            case .invalidUser:
                return tr("Enter a username.", "사용자 이름을 입력하세요.", "请输入用户名。", "ユーザー名を入力してください。")
            case .invalidStartPath:
                return tr("Start folder must be '.' for home or an absolute path starting with '/'.",
                          "시작 폴더는 홈을 뜻하는 '.' 또는 '/'로 시작하는 절대 경로여야 합니다.",
                          "起始文件夹必须为表示主目录的 '.' 或以 '/' 开头的绝对路径。",
                          "開始フォルダーはホームを表す '.' または '/' で始まる絶対パスにしてください。")
            case .invalidSearchPaths:
                return tr("Each search folder must be on its own line, start with '/', and not contain '..'.",
                          "검색 폴더는 한 줄에 하나씩 '/'로 시작하는 경로로 입력해야 하며 '..'는 사용할 수 없습니다.",
                          "每个搜索文件夹必须单独占一行，以 '/' 开头，且不能包含 '..'。",
                          "検索フォルダーは 1 行に 1 つずつ '/' で始まるパスで入力し、'..' を含めないでください。")
            case .invalidKeyFile:
                return tr("Private key path must be a valid local file path.",
                          "개인 키 경로는 올바른 로컬 파일 경로여야 합니다.",
                          "私钥路径必须是有效的本地文件路径。",
                          "秘密鍵のパスは有効なローカルファイルパスにしてください。")
            case .invalidFingerprint:
                return tr("Paste the new SHA256: fingerprint supplied by your administrator.",
                          "관리자에게 받은 새 지문을 SHA256:부터 붙여 넣으세요.",
                          "请粘贴管理员提供的新指纹（含 SHA256:）。",
                          "管理者から受け取った新しい指紋を SHA256: から貼り付けてください。")
            case .duplicateAlias:
                return tr("An SFTP site with this alias already exists.",
                          "이미 사용 중인 서버 별칭입니다.",
                          "已存在相同别名的 SFTP 站点。",
                          "同じエイリアスの SFTP サイトが既に存在します。")
            }
        }
    }

    static func sidecarURL(for sessionURL: URL) -> URL {
        let full = sessionURL.standardizedFileURL
        let dir = full.deletingLastPathComponent()
        let fileName = full.lastPathComponent
        let sidecarName: String
        if full.pathExtension.lowercased() == "json" {
            sidecarName = full.deletingPathExtension().lastPathComponent + ".sftp.json"
        } else {
            sidecarName = fileName + ".sftp.json"
        }
        return dir.appendingPathComponent(sidecarName)
    }

    static func validate(_ profile: SftpProfile) -> ValidationError? {
        if !SftpPath.isValidAlias(profile.alias) { return .invalidAlias }
        if !isValidHost(profile.host) { return .invalidHost }
        if !(1...65535).contains(profile.port) { return .invalidPort }
        if !isValidUser(profile.user) { return .invalidUser }
        if !isValidStartPath(profile.startPath) { return .invalidStartPath }
        if normalizeSearchPaths(profile.searchPaths) == nil { return .invalidSearchPaths }
        if !isValidKeyFile(profile.keyFile) { return .invalidKeyFile }
        if !isValidFingerprint(profile.fingerprint) { return .invalidFingerprint }
        return nil
    }

    /// Strips optional IPv6 `[::1]` brackets before validation.
    static func cleanHost(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("["), value.hasSuffix("]"), value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }

    static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 255,
              host.trimmingCharacters(in: .whitespacesAndNewlines) == host,
              !host.hasPrefix("-") else { return false }
        let forbidden: Set<Character> = ["/", "\\", "@", "?", "#", "[", "]"]
        for ch in host {
            if ch.isWhitespace || forbidden.contains(ch) { return false }
            if ch.unicodeScalars.contains(where: SftpPath.isControlScalar) { return false }
        }
        if host.contains(":") {
            // IPv6 (optional non-empty %zone stripped for inet_pton check)
            let parts = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                let zone = parts[1]
                guard !zone.isEmpty, !zone.contains("%") else { return false }
            }
            let addressPart = String(parts[0])
            var addr6 = in6_addr()
            return addressPart.withCString { inet_pton(AF_INET6, $0, &addr6) } == 1
        }
        return !host.contains("%")
    }

    static func isValidUser(_ user: String) -> Bool {
        guard !user.isEmpty, user.count <= 128,
              user.trimmingCharacters(in: .whitespacesAndNewlines) == user else { return false }
        return !user.unicodeScalars.contains(where: SftpPath.isControlScalar)
    }

    static func isValidStartPath(_ startPath: String) -> Bool {
        guard !startPath.isEmpty, startPath.count <= 4096 else { return false }
        if startPath == "." { return true }
        guard startPath.hasPrefix("/") else { return false }
        return !startPath.unicodeScalars.contains(where: SftpPath.isControlScalar)
    }

    /// Exact port of Windows `TryNormalizeSearchPaths` (preserves legal POSIX spaces inside lines).
    static func normalizeSearchPaths(_ input: String) -> String? {
        if input.isEmpty { return "" }
        guard input.count <= 32767 else { return nil }
        let normalizedNewlines = input.replacingOccurrences(of: "\r\n", with: "\n")
        var paths: [String] = []
        for rawLine in normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            guard line.hasPrefix("/"), isValidStartPath(line),
                  !line.split(separator: "/").contains(".."),
                  let normalized = try? SftpPath.normalize(line),
                  !SftpPath.inTrash(normalized) else { return nil }
            if !paths.contains(normalized) { paths.append(normalized) }
        }
        return paths.joined(separator: "\n")
    }

    /// On macOS, a valid local key file path is empty or an absolute POSIX path (`/...`) ≤ 1024 chars.
    static func isValidKeyFile(_ keyFile: String) -> Bool {
        if keyFile.isEmpty { return true }
        guard keyFile.count <= 1024,
              keyFile.trimmingCharacters(in: .whitespacesAndNewlines) == keyFile,
              keyFile.hasPrefix("/"),
              !keyFile.contains("\0"),
              !keyFile.unicodeScalars.contains(where: SftpPath.isControlScalar) else { return false }
        return true
    }

    /// Empty or `"SHA256:"` + 43-char unpadded standard Base64 decoding to exactly 32 bytes.
    static func isValidFingerprint(_ fingerprint: String) -> Bool {
        if fingerprint.isEmpty { return true }
        let prefix = "SHA256:"
        guard fingerprint.hasPrefix(prefix) else { return false }
        let payload = String(fingerprint.dropFirst(prefix.count))
        guard payload.count == 43 else { return false }
        let validBase64 = payload.utf8.allSatisfy { b in
            (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57)
                || b == UInt8(ascii: "+") || b == UInt8(ascii: "/")
        }
        guard validBase64, let data = Data(base64Encoded: payload + "="), data.count == 32 else { return false }
        return true
    }
}

// MARK: - SFTP Entries, State, Transfers, Editing & Catalog Models

struct SftpEntry: Hashable, Sendable {
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modifiedUTC: Date
    let isLink: Bool
    let permissions: UInt32?

    init(name: String, isDirectory: Bool, size: Int64, modifiedUTC: Date,
         isLink: Bool = false, permissions: UInt32? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedUTC = modifiedUTC
        self.isLink = isLink
        self.permissions = permissions
    }
}

enum SftpConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case expired
    case error(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

struct SftpHostKeyChallenge: Equatable, Sendable {
    let alias: String
    let host: String
    let port: Int
    let algorithm: String
    let receivedFingerprint: String
    let savedFingerprint: String?

    var isMismatch: Bool { savedFingerprint != nil }
}

enum SftpHostKeyDecision: Equatable, Sendable {
    case trustAndConnect
    case cancel
    case editServer
}

enum SftpSecretKind: Equatable, Sendable {
    case password
    case passphrase
}

enum SftpTransferDirection: Equatable, Sendable {
    case upload
    case download
    case serverToServer
    case sameServerCopy
}

struct SftpTransferRequest: Equatable, Sendable {
    let sourceAlias: String?
    let sourcePaths: [String]
    let destinationAlias: String?
    let destinationDirectory: String
    let direction: SftpTransferDirection
}

struct SftpTransferProgress: Equatable, Sendable {
    let currentName: String
    let completedItems: Int
    let totalItems: Int
    let bytesTransferred: Int64
    let totalBytes: Int64?
    let isScanning: Bool

    init(currentName: String, completedItems: Int, totalItems: Int,
         bytesTransferred: Int64, totalBytes: Int64?, isScanning: Bool = false) {
        self.currentName = currentName
        self.completedItems = completedItems
        self.totalItems = totalItems
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
        self.isScanning = isScanning
    }

    var percentage: Int? {
        if isScanning { return nil }
        if let totalBytes, totalBytes > 0 {
            return Int(min(max(Double(bytesTransferred) * 100.0 / Double(totalBytes), 0), 100))
        }
        if totalItems > 0 {
            return Int(min(max(Double(completedItems) * 100.0 / Double(totalItems), 0), 100))
        }
        return nil
    }
}

struct SftpTransferSummary: Equatable, Sendable {
    var transferredCount: Int = 0
    var skippedCount: Int = 0
    var createdDestinationFolder: Bool = false
    var cancelled: Bool = false
    var errorMessage: String? = nil
    var retryablePaths: [String] = []
    var nonRetryableFailure: Bool = false
    var backupPaths: [String] = []

    var succeeded: Bool { errorMessage == nil && !cancelled }
}

struct SftpVersionStamp: Equatable, Hashable, Sendable {
    let size: Int64
    let modifiedUTC: Date
    let sha256Hex: String?

    init(size: Int64, modifiedUTC: Date, sha256Hex: String? = nil) {
        self.size = size
        self.modifiedUTC = modifiedUTC
        self.sha256Hex = sha256Hex
    }
}

struct SftpConflictInfo: Equatable, Sendable {
    let index: Int
    let name: String
    let alternativeName: String
    let sourcePath: String
    let targetPath: String
    let incoming: SftpVersionStamp?
    let existing: SftpVersionStamp?
    let backupName: String?
    let remainingCount: Int

    var isFileReplaceable: Bool { backupName != nil }
}

enum SftpConflictChoice: Equatable, Sendable {
    case keepBoth
    case skip
    case backupAndReplace
    case cancel
}

struct SftpConflictResolution: Equatable, Sendable {
    let choice: SftpConflictChoice
    var applyToRemaining: Bool = false
}

struct SftpTrashBatch: Hashable, Codable, Sendable {
    let directory: String
    let batchID: String
}

enum SftpFileIssue: Equatable, Sendable {
    case invalidName, conflict, changed, unsafe, recursive, tooLarge, unsupported
}

enum SftpEditAppKind: Equatable, Sendable {
    case none, text, document
}

enum SftpAutoSaveState: Equatable, Sendable {
    case watching
    case reading
    case waiting
    case uploading(percent: Int)
    case verifying(percent: Int)
    case saved(at: Date)
    case empty
    case offline
    case failed(String)
    case cancelled
    case conflict
}

enum SftpTextEncoding: String, Equatable, Hashable, Sendable {
    case utf8 = "UTF-8"
    case utf8BOM = "UTF-8 BOM"
    case utf16LE = "UTF-16 LE"
    case utf16BE = "UTF-16 BE"
}

enum SftpLineEnding: String, Equatable, Hashable, Sendable {
    case lf = "LF"
    case crlf = "CRLF"
    case cr = "CR"
    case mixed = "Mixed"
}

struct SftpCatalogStatus: Equatable, Sendable {
    var isBuilding: Bool = false
    var scanned: Int = 0
    var count: Int = 0
    var unreadableCount: Int = 0
    var limitReached: Bool = false
    var failure: String? = nil
    var watches: Int = 0
    var tracked: Int = 0
}

struct SftpSearchHit: Hashable, Sendable {
    let alias: String
    let path: String
    let isDirectory: Bool

    var location: SftpPath { SftpPath(alias: alias, path: path) }
    var url: URL? { LocationURL.sftpURL(location) }
    var name: String { SftpPath.leaf(path) }
}

// MARK: - Notifications & Service Protocols

extension Notification.Name {
    static let sftpProfilesDidChange = Notification.Name("FolderSplitter.sftpProfilesDidChange")
    static let sftpStateDidChange = Notification.Name("FolderSplitter.sftpStateDidChange")
    static let sftpCatalogDidChange = Notification.Name("FolderSplitter.sftpCatalogDidChange")
}

@MainActor
protocol SftpProfileProviding: AnyObject {
    var profiles: [SftpProfile] { get }
    var profileError: String? { get }
    func find(alias: String) -> SftpProfile?
    func save(_ profile: SftpProfile) throws
    func remove(alias: String) throws
}

enum SftpWorkingCopyUploadResult: Equatable, Sendable {
    case unchanged
    case empty
    case busy
    case saved(SftpVersionStamp)
}

@MainActor
protocol SftpWorkspaceProviding: SftpProfileProviding {
    var showDotfiles: Bool { get set }
    var hasActiveEditors: Bool { get }
    var hasActiveTransfers: Bool { get }

    func connectionState(for alias: String) -> SftpConnectionState
    func rootPath(for alias: String) -> String?
    func searchRoots(for alias: String) -> [String]
    func isPathInSearchScope(alias: String, path: String) -> Bool

    func connect(
        alias: String,
        replacing: SftpProfile?,
        promptSecret: @escaping @MainActor (SftpProfile, SftpSecretKind) async -> String?,
        verifyHostKey: @escaping @MainActor (SftpHostKeyChallenge) async -> SftpHostKeyDecision
    ) async throws
    func disconnect(alias: String, forgetIndex: Bool)

    func listDirectory(alias: String, path: String) async throws -> [SftpEntry]
    func stat(alias: String, path: String) async throws -> SftpEntry?
    func createDirectory(alias: String, in directory: String, name: String) async throws
    func rename(alias: String, in directory: String, entry: SftpEntry, to newName: String) async throws
    func move(alias: String, from directory: String, entries: [SftpEntry], to destination: String) async throws
    func moveToTrash(alias: String, in directory: String, entries: [SftpEntry]) async throws -> SftpTrashBatch
    func lastTrashBatch(alias: String, in directory: String) -> SftpTrashBatch?
    func restoreTrashBatch(alias: String, in directory: String, batchID: String) async throws
    func deletePermanently(alias: String, in directory: String, entries: [SftpEntry]) async throws
    func cancelPendingOperation(alias: String)

    func transfer(
        _ request: SftpTransferRequest,
        progress: @escaping @Sendable (SftpTransferProgress) -> Void,
        resolveConflict: @escaping @MainActor (SftpConflictInfo) async -> SftpConflictResolution
    ) async -> SftpTransferSummary

    func readTextFile(alias: String, path: String, maxBytes: Int) async throws -> (data: Data, stamp: SftpVersionStamp)
    func writeTextFile(alias: String, path: String, data: Data, expectedBaseline: SftpVersionStamp) async throws -> SftpVersionStamp
    func downloadToWorkingCopy(
        alias: String,
        path: String,
        progress: @escaping @Sendable (Int) -> Void
    ) async throws -> (localURL: URL, stamp: SftpVersionStamp)
    func uploadWorkingCopy(
        alias: String,
        path: String,
        localFileURL: URL,
        expectedBaseline: SftpVersionStamp,
        allowEmpty: Bool,
        progress: @escaping @Sendable (_ verifying: Bool, _ percent: Int) -> Void
    ) async throws -> SftpWorkingCopyUploadResult

    func catalogStatus(for alias: String) -> SftpCatalogStatus
    func refreshCatalog(alias: String)
    func checkFolder(alias: String, path: String, changed: Bool)
    func includeFolderInSearch(alias: String, path: String) throws
    func search(_ query: String, alias: String?, limit: Int) async -> [SftpSearchHit]

    func serverBadgeColor(for alias: String) -> RGBColor
}

extension SftpWorkspaceProviding {
    func serverBadgeColor(for alias: String) -> RGBColor {
        ServerBadgePalette.color(for: alias)
    }

    func uploadWorkingCopy(
        alias: String,
        path: String,
        localFileURL: URL,
        expectedBaseline: SftpVersionStamp,
        allowEmpty: Bool,
        progress: @escaping @Sendable (_ verifying: Bool, _ percent: Int) -> Void
    ) async throws -> SftpWorkingCopyUploadResult {
        let data = try await Task.detached(priority: .userInitiated) {
            try Data(contentsOf: localFileURL)
        }.value
        if data.isEmpty && !allowEmpty { return .empty }
        progress(false, 0)
        let stamp = try await writeTextFile(alias: alias, path: path, data: data, expectedBaseline: expectedBaseline)
        progress(true, 100)
        return .saved(stamp)
    }
}
