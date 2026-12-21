import AppKit

/// Tracks explicit `⌘`-clicked selections across multiple visible `FileListViewController` panes
/// so the user can drag selected files and folders from several panes together, matching
/// Windows `FolderSplitterApplicationContext.FileDrag.cs`.
@MainActor
final class FileDragAccumulator {
    static let shared = FileDragAccumulator()

    private struct Snapshot {
        weak var controller: FileListViewController?
        let urls: [URL]
    }

    private var snapshots: [ObjectIdentifier: Snapshot] = [:]
    private var order: [ObjectIdentifier] = []
    private var isDragging = false

    private init() {}

    /// Call on mouse-down inside a file list view before `super.mouseDown`.
    func mouseDown(in controller: FileListViewController, commandHeld: Bool, hitSelectedItem: Bool) {
        guard !isDragging else { return }
        if commandHeld { return }
        prune()
        let id = ObjectIdentifier(controller)
        // A plain click on an already-selected item inside a participating pane may start a drag;
        // wait until mouse-up before clearing. Any other plain click starts a fresh selection.
        if !hitSelectedItem || snapshots.count < 2 || snapshots[id] == nil {
            clear()
        }
    }

    /// Call after mouse-down/up settles inside a file list view.
    func mouseUp(in controller: FileListViewController, commandClickOnItem: Bool) {
        guard !isDragging else { return }
        if commandClickOnItem {
            record(controller)
        } else {
            clear()
        }
    }

    /// Snapshots the controller's current selection as participating in a cross-pane drag session.
    func record(_ controller: FileListViewController) {
        prune()
        let id = ObjectIdentifier(controller)
        guard isVisible(controller), !controller.selectedURLs.isEmpty else {
            remove(id)
            return
        }
        snapshots[id] = Snapshot(controller: controller, urls: controller.selectedURLs)
        if !order.contains(id) {
            order.append(id)
        }
    }

    func clear() {
        snapshots.removeAll()
        order.removeAll()
    }

    /// Returns additional URLs from other participating visible panes that should be appended to a
    /// drag starting in `source`. Validates every pane's recorded snapshot against its live selection
    /// so stale selections from other panes are never dragged unintentionally.
    func additionalURLs(for source: FileListViewController, draggedURLs: [URL]) -> [URL] {
        prune()
        let sourceID = ObjectIdentifier(source)
        guard !isDragging, snapshots.count >= 2, snapshots[sourceID] != nil, isVisible(source) else {
            return []
        }

        // Verify that every participating pane still holds the exact selection recorded when ⌘-clicked.
        for id in order {
            guard let snap = snapshots[id], let vc = snap.controller, isVisible(vc) else {
                clear()
                return []
            }
            let current = Set(vc.selectedURLs.map(\.standardizedFileURL))
            let recorded = Set(snap.urls.map(\.standardizedFileURL))
            if current != recorded {
                clear()
                return []
            }
        }

        var seen = Set(draggedURLs.map(\.standardizedFileURL))
        var extras: [URL] = []
        for id in order where id != sourceID {
            guard let snap = snapshots[id] else { continue }
            for url in snap.urls {
                let normalized = url.standardizedFileURL
                if seen.insert(normalized).inserted {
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

    private func isVisible(_ controller: FileListViewController) -> Bool {
        guard controller.isViewLoaded,
              let window = controller.view.window,
              window.isVisible,
              !window.isMiniaturized,
              !controller.view.isHiddenOrHasHiddenAncestor else {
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
            guard let snap = snapshots[id], let vc = snap.controller, isVisible(vc) else {
                snapshots.removeValue(forKey: id)
                continue
            }
            validOrder.append(id)
        }
        order = validOrder
    }
}
