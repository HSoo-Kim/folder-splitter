import Foundation

// Cross-slice contracts. Foundation-only so Core and its tests compile without AppKit.
// Concrete implementations live in Core (models, search, file operations, SFTP) and are wired
// together by App/Main.

// MARK: - Files

/// Available sync metadata only; legacy Finder Sync extension state is not publicly queryable.
enum CloudStatus: Hashable, Sendable {
    case none, dropboxSynced, dropboxOnlineOnly, dropboxIgnored
    case cloudNotDownloaded, cloudDownloading, cloudUploading, cloudConflict
}

/// One row of a folder listing (local or remote SFTP). Names are NFC so Korean text compares
/// and filters correctly regardless of how the file system stored it.
struct FileItem: Hashable, Sendable, Identifiable {
    var id: URL { url }
    let url: URL
    let name: String
    /// True for folders and volumes. Packages (.app, .rtfd …) are files from the UI's point of view.
    let isDirectory: Bool
    let isPackage: Bool
    let isHidden: Bool
    let isSymbolicLink: Bool
    let isAlias: Bool
    /// Logical size in bytes; nil for folders.
    let size: Int64?
    let modified: Date?
    let created: Date?
    let added: Date?
    /// Localized kind, e.g. "PDF document" / "PDF 문서".
    let kind: String
    let typeIdentifier: String?
    let tags: [String]
    let cloud: CloudStatus
    /// Optional POSIX permissions (e.g. `0o644`) for remote SFTP or detailed local listings.
    let permissions: UInt32?
    /// Optional symlink target string when known.
    let linkTarget: String?
    /// True when this item resides on a remote location (e.g. `sftp://`).
    let isRemote: Bool
    /// Explicit hidden-item flag (mirrors `isHidden` for remote dotfile filtering parity).
    let isHiddenItem: Bool

    init(url: URL, name: String, isDirectory: Bool, isPackage: Bool = false, isHidden: Bool = false,
         isSymbolicLink: Bool = false, isAlias: Bool = false, size: Int64? = nil,
         modified: Date? = nil, created: Date? = nil, added: Date? = nil,
         kind: String = "", typeIdentifier: String? = nil, tags: [String] = [],
         cloud: CloudStatus = .none, permissions: UInt32? = nil, linkTarget: String? = nil,
         isRemote: Bool = false, isHiddenItem: Bool? = nil) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.isSymbolicLink = isSymbolicLink
        self.isAlias = isAlias
        self.size = size
        self.modified = modified
        self.created = created
        self.added = added
        self.kind = kind
        self.typeIdentifier = typeIdentifier
        self.tags = tags
        self.cloud = cloud
        self.permissions = permissions
        self.linkTarget = linkTarget
        self.isRemote = isRemote
        self.isHiddenItem = isHiddenItem ?? isHidden
    }

    /// Name with the extension removed when extensions are hidden (folders keep their name).
    func displayName(showExtension: Bool) -> String {
        guard !showExtension, !isDirectory else { return name }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, name.count > ext.count + 1 else { return name }
        return (name as NSString).deletingPathExtension
    }
}

/// Abstract directory listing provider so comparison, bulk rename, and browsing can target
/// both local folders and remote `sftp://` locations cleanly.
protocol DirectoryListingProviding: Sendable {
    func listItems(in folder: URL, showHidden: Bool) async throws -> [FileItem]
}

// MARK: - Search

struct SearchHit: Hashable, Sendable {
    let path: String
    let isDirectory: Bool
    var url: URL { LocationURL.parse(path, isDirectory: isDirectory) ?? URL(fileURLWithPath: path, isDirectory: isDirectory) }
    var name: String {
        if let remote = SftpPath.parse(path) { return SftpPath.leaf(remote.path) }
        return (path as NSString).lastPathComponent
    }
    var sftpAlias: String? { SftpPath.parse(path)?.alias }
}

enum SearchIndexState: Equatable, Sendable {
    case disabled
    case loading
    case building(scanned: Int)
    case ready(entries: Int)
    case failed(String)

    var isSearchable: Bool {
        if case .ready = self { return true }
        return false
    }
}

extension Notification.Name {
    /// Posted on the main thread whenever `PathSearching.state` changes or the index content changes.
    static let searchIndexDidChange = Notification.Name("FolderSplitter.searchIndexDidChange")
}

protocol PathSearching: AnyObject, Sendable {
    var state: SearchIndexState { get }
    /// File-name fragment search. Runs off the main thread and honours task cancellation.
    /// `priorityRoots` (current folder, open tabs, favorites, frequent folders) rank first.
    func search(_ text: String, priorityRoots: [String], limit: Int) async -> [SearchHit]
}

// MARK: - Layout

enum SplitEdge: String, Codable, CaseIterable, Sendable { case left, right, top, bottom }

// MARK: - File operations

enum TransferMode: Sendable { case copy, move }

struct FileOperationFailure: Hashable, Sendable {
    let url: URL
    let message: String
}

struct FileOperationOutcome: Sendable {
    /// Items that now exist because of the operation (copies, moved items, new archive …).
    var produced: [URL] = []
    var skipped: [URL] = []
    var failures: [FileOperationFailure] = []
    var cancelled = false

    var succeeded: Bool { failures.isEmpty && !cancelled }
}

struct FileRename: Hashable, Sendable {
    let item: URL
    let newName: String
}

/// Everything that changes files on disk (or remotely) goes through this, so progress, name
/// conflicts and undo behave the same from the list, the sidebar, drag and drop and menus.
@MainActor
protocol FileOperating: AnyObject {
    /// App-wide undo stack for file operations (Finder-style: Undo Move, Undo Trash …).
    var undoManager: UndoManager { get }
    /// True while a copy, move, duplicate, compress, extract or Move to Trash is in progress
    /// (quit and update wait for it).
    var hasRunningOperations: Bool { get }
    /// Copies or moves items into `folder`, asking about name conflicts and showing progress.
    func transfer(_ items: [URL], to folder: URL, mode: TransferMode) async -> FileOperationOutcome
    func moveToTrash(_ items: [URL]) async -> FileOperationOutcome
    /// Permanently deletes items without Trash (used for Shift+Delete / remote SFTP delete).
    func deletePermanently(_ items: [URL]) async -> FileOperationOutcome
    /// Throws a localized error for empty names, "/" (a ":" on disk is shown as "/"), or an existing item.
    func rename(_ item: URL, to newName: String) throws -> URL
    /// All-or-nothing; one undo reverts the batch. Handles swaps (a→b, b→a).
    func rename(_ renames: [FileRename]) throws -> [URL]
    /// Async remote-safe rename variants (never block main thread on network RPCs).
    func renameAsync(_ item: URL, to newName: String) async throws -> URL
    func renameAsync(_ renames: [FileRename]) async throws -> [URL]
    /// Creates "untitled folder" / "무제 폴더" (numbered if taken) and returns it.
    func newFolder(in folder: URL) throws -> URL
    /// Async remote-safe new folder variant.
    func newFolderAsync(in folder: URL) async throws -> URL
    /// Creates a new folder in the items' parent and moves the items into it.
    func newFolder(containing items: [URL]) async -> FileOperationOutcome
    func duplicate(_ items: [URL]) async -> FileOperationOutcome
    /// Finder-compatible zip ("Archive.zip" for several items, "<name>.zip" for one).
    func compress(_ items: [URL]) async -> FileOperationOutcome
    /// Extracts a supported archive (`zip`, `tar`, `tgz`, `bz2`, `xz`, `cpio`, `xar`, etc.) into `destination`.
    func extract(_ archive: URL, to destination: URL) async -> FileOperationOutcome
    func makeAlias(_ items: [URL]) -> FileOperationOutcome
    func supportsTrash(for url: URL) -> Bool
}

extension FileOperating {
    func deletePermanently(_ items: [URL]) async -> FileOperationOutcome {
        FileOperationOutcome(failures: items.map {
            FileOperationFailure(url: $0, message: tr("Permanent delete is not available for this location.", "이 위치에서는 영구 삭제를 사용할 수 없습니다."))
        })
    }

    func renameAsync(_ item: URL, to newName: String) async throws -> URL {
        try rename(item, to: newName)
    }

    func renameAsync(_ renames: [FileRename]) async throws -> [URL] {
        try rename(renames)
    }

    func newFolderAsync(in folder: URL) async throws -> URL {
        try newFolder(in: folder)
    }

    func extract(_ archive: URL, to destination: URL) async -> FileOperationOutcome {
        FileOperationOutcome(failures: [
            FileOperationFailure(url: archive, message: tr("Archive extraction is not available.", "압축 풀기를 사용할 수 없습니다."))
        ])
    }

    func supportsTrash(for url: URL) -> Bool {
        LocationURL.isLocal(url)
    }
}

// MARK: - Saved Tab Groups

struct SavedGroup: Codable, Equatable, Hashable, Identifiable, Sendable {
    static let maxCount = 30
    static let maxTabs = 12
    static let maxNameLength = 40

    var id: UUID = UUID()
    var name: String = ""
    var color: TabGroupColor = .grey
    var paths: [String] = []

    init(id: UUID = UUID(), name: String = "", color: TabGroupColor = .grey, paths: [String] = []) {
        self.id = id
        self.name = name
        self.color = color
        self.paths = paths
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        color = (try? c.decode(TabGroupColor.self, forKey: .color)) ?? .grey
        paths = (try? c.decode([String].self, forKey: .paths)) ?? []
    }
}

// MARK: - Persistent stores used by UI slices

extension Notification.Name {
    static let favoritesDidChange = Notification.Name("FolderSplitter.favoritesDidChange")
    static let folderHistoryDidChange = Notification.Name("FolderSplitter.folderHistoryDidChange")
    static let savedGroupsDidChange = Notification.Name("FolderSplitter.savedGroupsDidChange")
}

@MainActor
protocol FavoritesProviding: AnyObject {
    var favorites: [URL] { get }
    var deletedFavorites: [URL] { get }
    func contains(_ url: URL) -> Bool
    /// Appends when `index` is nil. Ignores duplicates; keeps at most 100.
    func add(_ url: URL, at index: Int?)
    func remove(_ url: URL)
    func removeAll()
    func restore(_ urls: [URL])
    func move(from source: Int, to destination: Int)
    @discardableResult func importPaths(_ paths: [String]) -> Int
    func exportPaths() -> [String]
}

extension FavoritesProviding {
    var deletedFavorites: [URL] { [] }
    func removeAll() {}
    func restore(_ urls: [URL]) {}
    @discardableResult func importPaths(_ paths: [String]) -> Int { 0 }
    func exportPaths() -> [String] { favorites.map(LocationURL.serialize(_:)) }
}

@MainActor
protocol FolderHistoryProviding: AnyObject {
    func recordVisit(_ folder: URL)
    /// Most recent first, at most 20.
    var recentFolders: [URL] { get }
    /// Paths opened three or more times (decaying counts), used to rank search results.
    var frequentFolders: [String] { get }
    func forgetAll()
}

@MainActor
protocol FolderViewMemory: AnyObject {
    func viewSettings(for folder: URL) -> FolderViewSettings?
    func setViewSettings(_ settings: FolderViewSettings, for folder: URL)
}

@MainActor
protocol SavedGroupsProviding: AnyObject {
    var groups: [SavedGroup] { get }
    func group(id: UUID) -> SavedGroup?
    func save(_ group: SavedGroup) throws
    func delete(id: UUID)
    func rename(id: UUID, to newName: String) throws
    func update(id: UUID, name: String?, color: TabGroupColor?, paths: [String]?)
}
