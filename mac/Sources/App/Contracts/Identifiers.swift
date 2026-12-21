import AppKit

/// Accessibility identifiers. VoiceOver ignores them; the built-in QA harness finds views by them.
/// Panes are numbered 1…4 in reading order.
enum AccessibilityID {
    static func pane(_ number: Int) -> String { "fs.pane.\(number)" }
    static func tabBar(_ number: Int) -> String { "fs.pane.\(number).tabs" }
    static func address(_ number: Int) -> String { "fs.pane.\(number).address" }
    static func commandBar(_ number: Int) -> String { "fs.pane.\(number).commands" }
    static func fileList(_ number: Int) -> String { "fs.pane.\(number).list" }
    static func sftpBrowser(_ number: Int) -> String { "fs.pane.\(number).sftp" }
    static func filter(_ number: Int) -> String { "fs.pane.\(number).filter" }
    static func status(_ number: Int) -> String { "fs.pane.\(number).status" }
    static func closePane(_ number: Int) -> String { "fs.pane.\(number).closePane" }
    static let sidebar = "fs.sidebar"
    static let sidebarServers = "fs.sidebar.servers"
    static let sidebarSavedGroups = "fs.sidebar.savedGroups"
    static let folderTree = "fs.sidebar.tree"
    static let preview = "fs.preview"
    static let searchResults = "fs.search.results"
    static let dockOverlay = "fs.dock.overlay"
    static let toolbar = "fs.toolbar"
}

extension Notification.Name {
    static let fileListItemsProduced = Notification.Name("FolderSplitter.fileListItemsProduced")
}

extension NSPasteboard.PasteboardType {
    /// A tab (or multi-selected tabs) being dragged. Payload: `TabDragPayload` as JSON.
    static let folderSplitterTab = NSPasteboard.PasteboardType("io.github.hsoo-kim.FolderSplitter.tab")
    /// A tab group chip being dragged. Payload: `TabGroupDragPayload` as JSON.
    static let folderSplitterTabGroup = NSPasteboard.PasteboardType("io.github.hsoo-kim.FolderSplitter.tabGroup")
    /// Present alongside file URLs when the user chose Cut, so Paste moves instead of copying.
    static let folderSplitterCut = NSPasteboard.PasteboardType("io.github.hsoo-kim.FolderSplitter.cut")
    /// Remote SFTP items for in-app drag/drop and clipboard copy/cut/paste.
    /// Payload: JSON-encoded `[String]` of canonical `sftp://Alias/path` addresses.
    static let folderSplitterRemoteItems = NSPasteboard.PasteboardType("io.github.hsoo-kim.FolderSplitter.remoteItems")
}

struct TabDragPayload: Codable, Equatable {
    let windowNumber: Int
    let paneID: UUID
    let tabID: UUID
    /// Optional additional selected tab IDs when dragging a multi-selection.
    let additionalTabIDs: [UUID]?

    init(windowNumber: Int, paneID: UUID, tabID: UUID, additionalTabIDs: [UUID]? = nil) {
        self.windowNumber = windowNumber
        self.paneID = paneID
        self.tabID = tabID
        self.additionalTabIDs = additionalTabIDs
    }
}

struct TabGroupDragPayload: Codable, Equatable {
    let windowNumber: Int
    let paneID: UUID
    let groupID: UUID
}
