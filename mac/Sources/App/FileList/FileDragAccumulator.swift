import AppKit

/// Any visible pane list view controller (local `FileListViewController` or remote
/// `SftpBrowserViewController`) that participates in cross-pane `⌘`-click multi-drag.
@MainActor
protocol CrossPaneDragParticipant: AnyObject {
    var dragParticipantView: NSView? { get }
    var dragParticipantURLs: [URL] { get }
}

/// Tracks explicit `⌘`-clicked selections across multiple visible panes (local and SFTP)
/// so the user can drag selected files and folders from several panes together, matching
/// Windows `FolderSplitterApplicationContext.FileDrag.cs`.
@MainActor
final class FileDragAccumulator {
    static let shared = FileDragAccumulator()

    private struct Snapshot {
        weak var participant: (any CrossPaneDragParticipant)?
        let urls: [URL]
    }

    private var snapshots: [ObjectIdentifier: Snapshot] = [:]
    private var order: [ObjectIdentifier] = []
    private var isDragging = false

    private init() {}

    /// Call on mouse-down inside a file list or SFTP table view before `super.mouseDown`.
    func mouseDown(in participant: any CrossPaneDragParticipant, commandHeld: Bool, hitSelectedItem: Bool) {
        guard !isDragging else { return }
        if commandHeld { return }
        prune()
        let id = ObjectIdentifier(participant)
        // A plain click on an already-selected item inside a participating pane may start a drag;
        // wait until mouse-up before clearing. Any other plain click starts a fresh selection.
        if !hitSelectedItem || snapshots.count < 2 || snapshots[id] == nil {
            clear()
        }
    }

    /// Call after mouse-down/up settles inside a file list or SFTP table view.
    func mouseUp(in participant: any CrossPaneDragParticipant, commandClickOnItem: Bool) {
        guard !isDragging else { return }
        if commandClickOnItem {
            record(participant)
        } else {
            clear()
        }
    }

    /// Snapshots the participant's current selection as participating in a cross-pane drag session.
    func record(_ participant: any CrossPaneDragParticipant) {
        prune()
        let id = ObjectIdentifier(participant)
        let urls = participant.dragParticipantURLs
        guard isVisible(participant), !urls.isEmpty else {
            remove(id)
            return
        }
        snapshots[id] = Snapshot(participant: participant, urls: urls)
        if !order.contains(id) {
            order.append(id)
        }
    }

    func clear() {
        snapshots.removeAll()
        order.removeAll()
    }

    /// Returns additional URLs (local `file://` and/or remote `sftp://`) from other participating
    /// visible panes that should be appended to a drag starting in `source`. Validates every pane's
    /// recorded snapshot against its live selection so stale selections are never dragged unintentionally.
    func additionalURLs(for source: any CrossPaneDragParticipant, draggedURLs: [URL]) -> [URL] {
        prune()
        let sourceID = ObjectIdentifier(source)
        guard !isDragging, snapshots.count >= 2, snapshots[sourceID] != nil, isVisible(source) else {
            return []
        }

        // Verify that every participating pane still holds the exact selection recorded when ⌘-clicked.
        for id in order {
            guard let snap = snapshots[id], let participant = snap.participant, isVisible(participant) else {
                clear()
                return []
            }
            let current = Set(participant.dragParticipantURLs.map(Self.canonicalKey(_:)))
            let recorded = Set(snap.urls.map(Self.canonicalKey(_:)))
            if current != recorded {
                clear()
                return []
            }
        }

        var seen = Set(draggedURLs.map(Self.canonicalKey(_:)))
        var extras: [URL] = []
        for id in order where id != sourceID {
            guard let snap = snapshots[id] else { continue }
            for url in snap.urls {
                let key = Self.canonicalKey(url)
                if seen.insert(key).inserted {
                    extras.append(url)
                }
            }
        }
        return extras
    }

    func beginDrag() {
        isDragging = true
    }

    func endDrag(operation: NSDragOperation) {
        isDragging = false
        if operation.contains(.move) {
            clear()
        }
    }

    private static func canonicalKey(_ url: URL) -> String {
        if let remote = LocationURL.sftpPath(from: url) {
            return remote.canonicalKey
        }
        return LocationURL.serialize(url)
    }

    private func isVisible(_ participant: any CrossPaneDragParticipant) -> Bool {
        guard let view = participant.dragParticipantView,
              let window = view.window,
              window.isVisible,
              !window.isMiniaturized,
              !view.isHiddenOrHasHiddenAncestor else {
            return false
        }
        return true
    }

    private func remove(_ id: ObjectIdentifier) {
        snapshots.removeValue(forKey: id)
        order.removeAll { $0 == id }
    }

    private func prune() {
        var validOrder: [ObjectIdentifier] = []
        for id in order {
            guard let snap = snapshots[id], let participant = snap.participant, isVisible(participant) else {
                snapshots.removeValue(forKey: id)
                continue
            }
            validOrder.append(id)
        }
        order = validOrder
    }
}
