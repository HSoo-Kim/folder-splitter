import Foundation

// Persistence keys use a single canonical spelling while preserving user-facing capitalization.
// Accepts both local `/...` paths and remote `sftp://Alias/posix/path` locations.
enum ModelPath {
    static func clean(_ path: String) -> String? {
        guard !path.isEmpty, !path.contains("\0"), path.count <= 4096 else { return nil }
        if SftpPath.hasScheme(path) {
            return SftpPath.parse(path)?.description
        }
        if path.hasPrefix("fs-archive://") || path.hasPrefix("fs-recent://") {
            return URL(string: path) != nil ? path : nil
        }
        guard path.hasPrefix("/") else { return nil }
        return PathText.nfc(URL(fileURLWithPath: path).standardizedFileURL.path)
    }

    static func key(_ path: String) -> String {
        if let remote = SftpPath.parse(path) { return remote.canonicalKey }
        return PathText.nfc(path).lowercased()
    }

    static func unique(_ paths: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        return Array(paths.compactMap { clean($0) }.filter { seen.insert(key($0)).inserted }.prefix(limit))
    }
}

extension Notification.Name {
    static let folderViewMemoryDidChange = Notification.Name("FolderSplitter.folderViewMemoryDidChange")
    static let workspacesDidChange = Notification.Name("FolderSplitter.workspacesDidChange")
}

@MainActor
final class FavoritesStore: FavoritesProviding {
    private(set) var paths: [String]
    private(set) var deletedPaths: [String]
    var onChange: (() -> Void)?

    init(paths: [String], deletedPaths: [String] = []) {
        self.paths = ModelPath.unique(paths, limit: 100)
        self.deletedPaths = ModelPath.unique(deletedPaths, limit: 100)
    }

    var favorites: [URL] { paths.compactMap { LocationURL.parse($0) } }
    var deletedFavorites: [URL] { deletedPaths.compactMap { LocationURL.parse($0) } }

    func contains(_ url: URL) -> Bool {
        guard let path = ModelPath.clean(LocationURL.serialize(url)) else { return false }
        return paths.contains { ModelPath.key($0) == ModelPath.key(path) }
    }

    func add(_ url: URL, at index: Int?) {
        guard (LocationURL.isLocal(url) || LocationURL.isSFTP(url)),
              let path = ModelPath.clean(LocationURL.serialize(url)),
              !contains(url), paths.count < 100 else { return }
        paths.insert(path, at: min(max(index ?? paths.count, 0), paths.count))
        deletedPaths.removeAll { ModelPath.key($0) == ModelPath.key(path) }
        changed()
    }

    func remove(_ url: URL) {
        let serialized = LocationURL.serialize(url)
        guard let index = paths.firstIndex(where: { ModelPath.key($0) == ModelPath.key(serialized) }) else { return }
        let removed = paths.remove(at: index)
        rememberDeleted(removed)
        changed()
    }

    func removeAll() {
        guard !paths.isEmpty else { return }
        for path in paths.reversed() { rememberDeleted(path) }
        paths.removeAll()
        changed()
    }

    func restore(_ urls: [URL]) {
        var modified = false
        for url in urls {
            guard paths.count < 100,
                  let path = ModelPath.clean(LocationURL.serialize(url)) else { continue }
            if !paths.contains(where: { ModelPath.key($0) == ModelPath.key(path) }) {
                paths.append(path)
                modified = true
            }
            let before = deletedPaths.count
            deletedPaths.removeAll { ModelPath.key($0) == ModelPath.key(path) }
            if deletedPaths.count != before { modified = true }
        }
        if modified { changed() }
    }

    @discardableResult
    func importPaths(_ rawPaths: [String]) -> Int {
        var added = 0
        for raw in rawPaths {
            guard paths.count < 100, let path = ModelPath.clean(raw) else { continue }
            if !paths.contains(where: { ModelPath.key($0) == ModelPath.key(path) }) {
                paths.append(path)
                deletedPaths.removeAll { ModelPath.key($0) == ModelPath.key(path) }
                added += 1
            }
        }
        if added > 0 { changed() }
        return added
    }

    func exportPaths() -> [String] { paths }

    func move(from source: Int, to destination: Int) {
        guard paths.indices.contains(source) else { return }
        let target = min(max(destination, 0), paths.count - 1)
        guard source != target else { return }
        paths.insert(paths.remove(at: source), at: target); changed()
    }

    private func rememberDeleted(_ path: String) {
        deletedPaths.removeAll { ModelPath.key($0) == ModelPath.key(path) }
        deletedPaths.insert(path, at: 0)
        if deletedPaths.count > 100 { deletedPaths.removeLast(deletedPaths.count - 100) }
    }

    private func changed() { onChange?(); NotificationCenter.default.post(name: .favoritesDidChange, object: self) }
}

@MainActor
final class FolderVisitLog: FolderHistoryProviding {
    struct Entry: Codable, Equatable, Sendable {
        var path: String
        var count: Int
        var lastVisited: Date
        init(path: String, count: Int, lastVisited: Date = .distantPast) {
            self.path = path; self.count = count; self.lastVisited = lastVisited
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            path = (try? c.decode(String.self, forKey: .path)) ?? ""
            count = (try? c.decode(Int.self, forKey: .count)) ?? 0
            lastVisited = (try? c.decode(Date.self, forKey: .lastVisited)) ?? .distantPast
        }
    }
    struct Snapshot: Codable, Equatable, Sendable {
        var entries: [Entry] = []
        init(entries: [Entry] = []) { self.entries = entries }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            entries = (try? c.decode([Entry].self, forKey: .entries)) ?? []
        }
        func normalized() -> Snapshot {
            var result: [Entry] = []
            for entry in entries {
                guard let path = ModelPath.clean(entry.path), path != "/", entry.count > 0 else { continue }
                if let i = result.firstIndex(where: { ModelPath.key($0.path) == ModelPath.key(path) }) {
                    result[i].count = max(result[i].count, min(entry.count, 100_000))
                } else if result.count < 100 {
                    result.append(Entry(path: path, count: min(entry.count, 100_000), lastVisited: entry.lastVisited))
                }
            }
            return Snapshot(entries: result)
        }
    }
    private var value: Snapshot
    private let now: () -> Date
    var onChange: (() -> Void)?
    init(snapshot: Snapshot, now: @escaping () -> Date = Date.init) { value = snapshot.normalized(); self.now = now }
    var snapshot: Snapshot { value }
    var recentFolders: [URL] { value.entries.prefix(20).compactMap { LocationURL.parse($0.path) } }
    var frequentFolders: [String] {
        value.entries.enumerated().filter { $0.element.count >= 3 }.sorted {
            $0.element.count == $1.element.count ? $0.offset < $1.offset : $0.element.count > $1.element.count
        }.prefix(24).map { $0.element.path }
    }
    func recordVisit(_ folder: URL) {
        guard LocationURL.isLocal(folder) || LocationURL.isSFTP(folder),
              let path = ModelPath.clean(LocationURL.serialize(folder)), path != "/" else { return }
        var count = 1
        if let i = value.entries.firstIndex(where: { ModelPath.key($0.path) == ModelPath.key(path) }) {
            count = min(value.entries.remove(at: i).count + 1, 100_000)
        }
        value.entries.insert(Entry(path: path, count: count, lastVisited: now()), at: 0)
        if value.entries.reduce(0, { $0 + $1.count }) > 1000 {
            for i in value.entries.indices.reversed() {
                value.entries[i].count /= 2
                if value.entries[i].count == 0 && i > 0 { value.entries.remove(at: i) }
            }
            value.entries[0].count = max(value.entries[0].count, 1)
        }
        while value.entries.count > 100 {
            var drop = 1
            for i in 2..<value.entries.count where value.entries[i].count <= value.entries[drop].count { drop = i }
            value.entries.remove(at: drop)
        }
        changed()
    }
    func forgetAll() { guard !value.entries.isEmpty else { return }; value.entries.removeAll(); changed() }
    private func changed() { onChange?(); NotificationCenter.default.post(name: .folderHistoryDidChange, object: self) }
}

@MainActor
final class FolderViewMemoryStore: FolderViewMemory {
    private(set) var entries: [String: FolderViewSettings] = [:]
    private var order: [String] = [] // Least recently used first; lookups refresh recency.
    var onChange: (() -> Void)?
    init(entries: [String: FolderViewSettings]) {
        for key in entries.keys.sorted().prefix(500) {
            guard let path = ModelPath.clean(key) else { continue }
            self.entries[path] = entries[key]; order.append(path)
        }
    }
    func viewSettings(for folder: URL) -> FolderViewSettings? {
        guard let path = ModelPath.clean(LocationURL.serialize(folder)), let settings = entries[path] else { return nil }
        touch(path); return settings
    }
    func setViewSettings(_ settings: FolderViewSettings, for folder: URL) {
        guard LocationURL.isLocal(folder) || LocationURL.isSFTP(folder),
              let path = ModelPath.clean(LocationURL.serialize(folder)) else { return }
        let changed = entries[path] != settings
        entries[path] = settings; touch(path)
        while order.count > 500 { entries.removeValue(forKey: order.removeFirst()) }
        if changed { onChange?(); NotificationCenter.default.post(name: .folderViewMemoryDidChange, object: self) }
    }
    private func touch(_ path: String) { order.removeAll { $0 == path }; order.append(path) }
}

@MainActor
final class WorkspaceStore {
    private(set) var workspaces: [Workspace]
    var onChange: (() -> Void)?
    init(workspaces: [Workspace]) { self.workspaces = SessionValidation.workspaces(workspaces) }
    func save(_ w: Workspace) {
        guard !w.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let normalized = SessionValidation.workspace(w)
        if let i = index(normalized.name) { workspaces[i] = normalized }
        else if workspaces.count < 20 { workspaces.append(normalized) }
        else { return }
        changed()
    }
    func delete(named name: String) { guard let i = index(name) else { return }; workspaces.remove(at: i); changed() }
    func rename(_ old: String, to new: String) throws {
        let name = PathText.nfc(new.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !name.isEmpty else { throw WorkspaceError.emptyName }
        guard let i = index(old) else { throw WorkspaceError.notFound }
        if let other = index(name), other != i { throw WorkspaceError.duplicateName }
        workspaces[i].name = name; changed()
    }
    private func index(_ name: String) -> Int? { workspaces.firstIndex { ModelPath.key($0.name) == ModelPath.key(name.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    private func changed() { onChange?(); NotificationCenter.default.post(name: .workspacesDidChange, object: self) }
    enum WorkspaceError: LocalizedError {
        case emptyName, duplicateName, notFound
        var errorDescription: String? {
            switch self {
            case .emptyName: return tr("Type a workspace name.", "작업 구성 이름을 입력하십시오.")
            case .duplicateName: return tr("A workspace with this name already exists.", "이 이름의 작업 구성이 이미 있습니다.")
            case .notFound: return tr("This workspace is no longer available.", "이 작업 구성을 더 이상 사용할 수 없습니다.")
            }
        }
    }
}

/// Persistent sidebar Saved Groups (max 30, 1–12 paths each, live-synced with linked open groups).
@MainActor
final class SavedGroupStore: SavedGroupsProviding {
    enum SavedGroupError: LocalizedError, Equatable {
        case limitReached, emptyPaths, notFound
        var errorDescription: String? {
            switch self {
            case .limitReached:
                return tr("Maximum 30 saved groups. Delete a saved group first.",
                          "그룹은 최대 30개까지 저장할 수 있습니다. 먼저 저장한 그룹을 삭제하세요.",
                          "最多可保存 30 个组。请先删除一个已保存的组。",
                          "保存できるグループは最大 30 個です。先に保存したグループを削除してください。")
            case .emptyPaths:
                return tr("Open a folder in this group before saving it.",
                          "저장하려면 먼저 이 그룹에서 폴더를 여세요.",
                          "请先在此组中打开文件夹，然后保存。",
                          "保存する前に、このグループでフォルダーを開いてください。")
            case .notFound:
                return tr("This group is no longer available.",
                          "더 이상 사용할 수 없는 그룹입니다.",
                          "此组已不可用。",
                          "このグループは使用できなくなりました。")
            }
        }
    }

    private(set) var groups: [SavedGroup]
    var onChange: (() -> Void)?

    init(groups: [SavedGroup] = []) {
        self.groups = SessionValidation.savedGroups(groups)
    }

    func group(id: UUID) -> SavedGroup? {
        groups.first { $0.id == id }
    }

    func save(_ group: SavedGroup) throws {
        let paths = Array(group.paths.compactMap(ModelPath.clean).prefix(SavedGroup.maxTabs))
        guard !paths.isEmpty else { throw SavedGroupError.emptyPaths }
        let trimmed = PathText.nfc(group.name.trimmingCharacters(in: .whitespacesAndNewlines))
        let normalized = SavedGroup(id: group.id, name: String(trimmed.prefix(SavedGroup.maxNameLength)),
                                    color: group.color, paths: paths)
        if let index = groups.firstIndex(where: { $0.id == normalized.id }) {
            groups[index] = normalized
        } else {
            guard groups.count < SavedGroup.maxCount else { throw SavedGroupError.limitReached }
            groups.append(normalized)
        }
        changed()
    }

    func delete(id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups.remove(at: index)
        changed()
    }

    func rename(id: UUID, to newName: String) throws {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { throw SavedGroupError.notFound }
        let trimmed = PathText.nfc(newName.trimmingCharacters(in: .whitespacesAndNewlines))
        groups[index].name = String(trimmed.prefix(SavedGroup.maxNameLength))
        changed()
    }

    func update(id: UUID, name: String?, color: TabGroupColor?, paths: [String]?) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        var updated = groups[index]
        if let name {
            let trimmed = PathText.nfc(name.trimmingCharacters(in: .whitespacesAndNewlines))
            updated.name = String(trimmed.prefix(SavedGroup.maxNameLength))
        }
        if let color { updated.color = color }
        if let paths {
            let cleaned = Array(paths.compactMap(ModelPath.clean).prefix(SavedGroup.maxTabs))
            if !cleaned.isEmpty { updated.paths = cleaned }
        }
        guard updated != groups[index] else { return }
        groups[index] = updated
        changed()
    }

    private func changed() { onChange?(); NotificationCenter.default.post(name: .savedGroupsDidChange, object: self) }
}

// MARK: - Undo / Redo Close History (per-pane & global)

struct ClosedIndexedTab: Codable, Equatable, Sendable {
    let index: Int
    let tab: TabSnapshot
}

enum ClosedItem: Equatable, Sendable {
    case tab(paneID: UUID, index: Int, tab: TabSnapshot)
    case tabsBatch(paneID: UUID, tabs: [ClosedIndexedTab])
    case group(paneID: UUID, group: TabGroupSnapshot, tabs: [TabSnapshot], selectedMember: Int)
    case pane(pane: PaneSnapshot, layoutBefore: PaneLayoutTree, layoutAfter: PaneLayoutTree)

    var paneID: UUID? {
        switch self {
        case .tab(let paneID, _, _), .tabsBatch(let paneID, _), .group(let paneID, _, _, _):
            return paneID
        case .pane:
            return nil
        }
    }
}

/// Undo & Redo close history supporting single tabs, multi-tab batches, tab groups, and closed
/// panes at both global and per-pane scopes (matching Windows Undo/Redo close buttons).
struct CloseHistory: Sendable {
    static let limit = 50

    private var undoItems: [ClosedItem] = []
    private var redoItems: [ClosedItem] = []

    var isEmpty: Bool { undoItems.isEmpty }
    var canUndo: Bool { !undoItems.isEmpty }
    var canRedo: Bool { !redoItems.isEmpty }

    func hasTabs(in pane: UUID) -> Bool {
        undoItems.contains { $0.paneID == pane }
    }

    func canUndo(in pane: UUID) -> Bool { hasTabs(in: pane) }

    func canRedo(in pane: UUID) -> Bool {
        redoItems.contains { $0.paneID == pane }
    }

    mutating func push(_ item: ClosedItem) {
        undoItems.append(item)
        if undoItems.count > Self.limit { undoItems.removeFirst() }
        redoItems.removeAll()
    }

    /// Legacy pop (removes from undo stack without pushing to redo).
    mutating func popLatest() -> ClosedItem? { undoItems.popLast() }

    mutating func popLatest(tabIn pane: UUID) -> ClosedItem? {
        guard let i = undoItems.lastIndex(where: { $0.paneID == pane }) else { return nil }
        return undoItems.remove(at: i)
    }

    /// Global Undo: pops latest closed tab/batch/group/pane and records it on the redo stack.
    mutating func undoGlobal() -> ClosedItem? {
        guard let item = undoItems.popLast() else { return nil }
        appendRedo(item)
        return item
    }

    /// Global Redo: re-closes the most recently undone item and puts it back on the undo stack.
    mutating func redoGlobal() -> ClosedItem? {
        guard let item = redoItems.popLast() else { return nil }
        appendUndo(item)
        return item
    }

    /// Per-pane Undo: pops latest closed tab/batch/group belonging to `pane` and records it on redo.
    mutating func undo(in pane: UUID) -> ClosedItem? {
        guard let i = undoItems.lastIndex(where: { $0.paneID == pane }) else { return nil }
        let item = undoItems.remove(at: i)
        appendRedo(item)
        return item
    }

    /// Per-pane Redo: pops latest undone item belonging to `pane` and puts it back on undo.
    mutating func redo(in pane: UUID) -> ClosedItem? {
        guard let i = redoItems.lastIndex(where: { $0.paneID == pane }) else { return nil }
        let item = redoItems.remove(at: i)
        appendUndo(item)
        return item
    }

    mutating func discardPaneRecords() {
        undoItems.removeAll { if case .pane = $0 { return true }; return false }
        redoItems.removeAll { if case .pane = $0 { return true }; return false }
    }

    mutating func clearRedo() { redoItems.removeAll() }

    private mutating func appendUndo(_ item: ClosedItem) {
        undoItems.append(item)
        if undoItems.count > Self.limit { undoItems.removeFirst() }
    }

    private mutating func appendRedo(_ item: ClosedItem) {
        redoItems.append(item)
        if redoItems.count > Self.limit { redoItems.removeFirst() }
    }
}
