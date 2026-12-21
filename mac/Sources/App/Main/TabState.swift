import AppKit

/// One tab: its folder (local or `sftp://`), back/forward history, pin/group state,
/// and (once shown) its local `FileListViewController` or remote `SftpBrowserViewController`.
@MainActor
final class TabState {
    static let historyLimit = 50

    let id: UUID
    private(set) var folder: URL?
    private(set) var back: [URL]
    private(set) var forward: [URL]
    var isPinned: Bool
    var groupID: UUID?
    /// Created the first time a local tab is shown, then kept so scroll and selection survive tab switches.
    var list: FileListViewController?
    /// Created the first time a remote `sftp://` tab is shown, then kept across tab switches.
    var sftpBrowser: SftpBrowserViewController?
    /// Small folder or server icon for the tab.
    var icon: NSImage?
    /// Finder display name of `folder`, resolved off the main thread (see `quickName` until then).
    var resolvedTitle: String?

    init(id: UUID = UUID(), folder: URL?, isPinned: Bool = false, groupID: UUID? = nil) {
        self.id = id
        self.folder = folder.map(LocationURL.normalize(_:))
        self.isPinned = isPinned
        self.groupID = isPinned ? nil : groupID
        back = []
        forward = []
    }

    init(snapshot: TabSnapshot, groupID: UUID? = nil) {
        id = snapshot.id
        folder = snapshot.path.flatMap { LocationURL.parse($0, isDirectory: true) }
        back = snapshot.back.suffix(Self.historyLimit).compactMap { LocationURL.parse($0, isDirectory: true) }
        forward = snapshot.forward.suffix(Self.historyLimit).compactMap { LocationURL.parse($0, isDirectory: true) }
        isPinned = snapshot.isPinned
        self.groupID = snapshot.isPinned ? nil : groupID
    }

    var snapshot: TabSnapshot {
        TabSnapshot(id: id, path: folder.map(LocationURL.serialize(_:)),
                    back: back.map(LocationURL.serialize(_:)),
                    forward: forward.map(LocationURL.serialize(_:)),
                    isPinned: isPinned)
    }

    var isBlank: Bool { folder == nil }
    var isRemote: Bool { folder.map(LocationURL.isSFTP(_:)) ?? false }
    var isArchive: Bool { folder.map(ArchiveReader.isArchiveLocation(_:)) ?? false }
    var isRecent: Bool { folder.map(RecentItemsReader.isRecentLocation(_:)) ?? false }
    var isVirtual: Bool { isArchive || isRecent }
    var sftpLocation: SftpPath? { folder.flatMap(LocationURL.sftpPath(from:)) }
    var serverAlias: String? { sftpLocation?.alias }

    var title: String {
        guard let folder else { return uiText("New tab") }
        if RecentItemsReader.isRecentLocation(folder) {
            return uiText("Recent items")
        }
        if let archiveTitle = ArchiveReader.displayName(of: folder) {
            return archiveTitle
        }
        if let remote = LocationURL.sftpPath(from: folder) {
            if remote.path == "/" { return remote.alias }
            return "\(remote.alias) / \(LocationURL.displayName(of: folder))"
        }
        return resolvedTitle ?? TabState.quickName(of: folder)
    }

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    /// Moves to `url`, recording the current folder in the back history.
    func navigate(to url: URL) {
        let target = LocationURL.normalize(url)
        if let folder, LocationURL.sameLocation(target, folder) { return }
        if let folder {
            back.append(folder)
            if back.count > Self.historyLimit { back.removeFirst(back.count - Self.historyLimit) }
        }
        forward.removeAll()
        folder = target
        icon = nil
        resolvedTitle = nil
    }

    /// Synchronizes `folder` when `SftpBrowserViewController` navigates internally (e.g. double-clicking a remote subfolder).
    func syncRemoteLocation(_ path: SftpPath, recordHistory: Bool = true) {
        guard let url = LocationURL.sftpURL(path) else { return }
        if recordHistory {
            navigate(to: url)
        } else {
            folder = url
            icon = nil
            resolvedTitle = nil
        }
    }

    /// Steps `steps` entries back (1 = previous folder). Returns the folder to show.
    func goBack(_ steps: Int = 1) -> URL? {
        guard steps >= 1, steps <= back.count, let current = folder else { return nil }
        var moved = [current]
        for _ in 1..<steps { moved.append(back.removeLast()) }
        let target = back.removeLast()
        forward.append(contentsOf: moved)
        folder = target
        icon = nil
        resolvedTitle = nil
        return target
    }

    func goForward(_ steps: Int = 1) -> URL? {
        guard steps >= 1, steps <= forward.count, let current = folder else { return nil }
        var moved = [current]
        for _ in 1..<steps { moved.append(forward.removeLast()) }
        let target = forward.removeLast()
        back.append(contentsOf: moved)
        folder = target
        icon = nil
        resolvedTitle = nil
        return target
    }

    /// Detaches hosted child view controllers so the tab can move cleanly to another pane or window.
    func detachControllers() {
        list?.view.removeFromSuperview()
        list?.removeFromParent()
        list = nil
        sftpBrowser?.view.removeFromSuperview()
        sftpBrowser?.removeFromParent()
        sftpBrowser = nil
    }

    /// Finder's display name: localized for standard folders, volume name for "/".
    /// Touches the disk — call it off the main thread for anything that may be a network volume.
    nonisolated static func displayName(of url: URL) -> String {
        if RecentItemsReader.isRecentLocation(url) { return uiText("Recent items") }
        if let archiveTitle = ArchiveReader.displayName(of: url) { return archiveTitle }
        if LocationURL.isSFTP(url) { return LocationURL.displayName(of: url) }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.isEmpty ? url.lastPathComponent : PathText.nfc(name)
    }

    /// A name that needs no disk access: localized titles for the standard folders, the file
    /// name otherwise. Used on the main thread for menus and until `displayName` is resolved.
    static func quickName(of url: URL) -> String {
        if RecentItemsReader.isRecentLocation(url) { return uiText("Recent items") }
        if let archiveTitle = ArchiveReader.displayName(of: url) { return archiveTitle }
        if let remote = LocationURL.sftpPath(from: url) {
            return remote.path == "/" ? remote.alias : "\(remote.alias) / \(LocationURL.displayName(of: url))"
        }
        let path = url.standardizedFileURL.path
        if let place = StandardFolder.allCases.first(where: { $0.url?.standardizedFileURL.path == path }) { return place.title }
        if path == "/" { return "Macintosh HD" }
        return PathText.nfc(url.lastPathComponent)
    }
}
