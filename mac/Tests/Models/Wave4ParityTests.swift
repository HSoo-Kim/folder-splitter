import Foundation
import Testing

@Suite("Wave 4 Parity Regression Tests")
struct Wave4ParityTests {
    @Test func deleteGroupRecordsUndoWithClearedSavedIDAndSupportsRedo() {
        let paneID = UUID()
        let savedID = UUID()
        let tabs = [
            TabSnapshot(path: "/tmp/a"),
            TabSnapshot(path: "/tmp/b"),
            TabSnapshot(path: "/tmp/c")
        ]
        // Deleting a saved group deletes the SavedGroupStore entry and pushes Undo Close with savedID = nil.
        let deletedGroupSnap = TabGroupSnapshot(
            id: UUID(),
            name: "Deploy",
            color: .orange,
            savedID: nil,
            isCollapsed: false,
            start: 1,
            count: tabs.count
        )
        var history = CloseHistory()
        history.push(.group(paneID: paneID, group: deletedGroupSnap, tabs: tabs, selectedMember: 1))

        #expect(history.canUndo)
        #expect(history.canUndo(in: paneID))
        #expect(!history.canRedo)

        let undone = history.undoGlobal()
        guard case .group(let restoredPane, let restoredGroup, let restoredTabs, let selectedMember) = undone else {
            Issue.record("Expected closed group item on undo")
            return
        }
        #expect(restoredPane == paneID)
        #expect(restoredGroup.savedID == nil)
        #expect(restoredGroup.savedID != savedID)
        #expect(restoredGroup.name == "Deploy")
        #expect(restoredTabs.map(\.path) == ["/tmp/a", "/tmp/b", "/tmp/c"])
        #expect(selectedMember == 1)

        #expect(!history.canUndo)
        #expect(history.canRedo)
        #expect(history.canRedo(in: paneID))

        // Redo re-closes the same deleted group and puts it back on the undo stack.
        let redone = history.redo(in: paneID)
        #expect(redone == undone)
        #expect(history.canUndo(in: paneID))
        #expect(!history.canRedo(in: paneID))
    }

    @Test func tabGroupEnforcesTwelveTabLimitInValidationAndMutationHelper() {
        #expect(SavedGroup.maxTabs == 12)
        #expect(SessionValidation.canAddTabsToGroup(existingCount: 0, addingCount: 12))
        #expect(!SessionValidation.canAddTabsToGroup(existingCount: 0, addingCount: 13))
        #expect(SessionValidation.canAddTabsToGroup(existingCount: 11, addingCount: 1))
        #expect(!SessionValidation.canAddTabsToGroup(existingCount: 12, addingCount: 1))
        #expect(SessionValidation.canAddTabsToGroup(existingCount: 9, addingCount: 3))
        #expect(!SessionValidation.canAddTabsToGroup(existingCount: 9, addingCount: 4))
        #expect(!SessionValidation.canAddTabsToGroup(existingCount: -1, addingCount: 1))

        // SessionValidation.tabGroups clamps oversized groups to SavedGroup.maxTabs (12) and skips pinned tabs.
        let tabs = (0..<16).map { i in
            TabSnapshot(path: "/tmp/t\(i)", isPinned: i == 0)
        }
        let oversized = TabGroupSnapshot(
            id: UUID(),
            name: "Big",
            color: .purple,
            savedID: nil,
            isCollapsed: false,
            start: 0,
            count: 15
        )
        var usedPanes = Set<UUID>()
        var usedTabs = Set<UUID>()
        let validated = SessionValidation.panes(
            [PaneSnapshot(tabs: tabs, selectedTab: 2, tabGroups: [oversized])],
            usedPanes: &usedPanes,
            usedTabs: &usedTabs
        )
        #expect(validated.count == 1)
        #expect(validated[0].tabGroups.count == 1)
        #expect(validated[0].tabGroups[0].start == 1) // pinned tab 0 excluded
        #expect(validated[0].tabGroups[0].count <= SavedGroup.maxTabs)
        #expect(validated[0].tabGroups[0].count == 11) // clampedEnd = min(0 + 12, 16) = 12 -> [1..12) = 11
    }

    @Test @MainActor func staleSavedGroupIDIsClearedWhenDeletedOrAlreadyLiveElsewhere() throws {
        let store = SavedGroupStore()
        let saved = SavedGroup(id: UUID(), name: "Logs", color: .cyan, paths: ["/tmp"])
        try store.save(saved)

        let existing = Set(store.groups.map(\.id))
        // Live & exists in store -> preserved
        #expect(SessionValidation.liveSavedID(saved.id, existingSavedIDs: existing, alreadyLiveElsewhere: false) == saved.id)
        // Exists in store but another window already owns the live link -> cleared (single-link invariant)
        #expect(SessionValidation.liveSavedID(saved.id, existingSavedIDs: existing, alreadyLiveElsewhere: true) == nil)
        // Nil stays nil
        #expect(SessionValidation.liveSavedID(nil, existingSavedIDs: existing) == nil)

        // Deleted from store while closed -> cleared on ⇧⌘T restore
        store.delete(id: saved.id)
        let afterDelete = Set(store.groups.map(\.id))
        #expect(SessionValidation.liveSavedID(saved.id, existingSavedIDs: afterDelete) == nil)
    }

    @Test @MainActor func virtualArchiveAndRecentURLsRoundTripWithoutPollutingHistoryOrFavorites() {
        let recentURL = URL(string: "fs-recent://items")!
        let archiveFile = URL(fileURLWithPath: "/tmp/한글 폴더/demo #1.zip")
        let archiveRoot = LocationURL.archiveURL(file: archiveFile, innerPath: "")
        let archiveSub = LocationURL.archiveURL(file: archiveFile, innerPath: "sub/깊은 폴더")

        #expect(LocationURL.isRecent(recentURL))
        #expect(LocationURL.isVirtual(recentURL))
        #expect(LocationURL.isArchive(archiveRoot))
        #expect(LocationURL.isArchive(archiveSub))
        #expect(LocationURL.sameLocation(recentURL, URL(string: "fs-recent://items")!))
        #expect(LocationURL.sameLocation(archiveSub, LocationURL.archiveURL(file: archiveFile, innerPath: "sub/깊은 폴더")))
        #expect(!LocationURL.sameLocation(archiveRoot, archiveSub))

        // Serialize + Parse + ModelPath.clean round-trip
        let sRecent = LocationURL.serialize(recentURL)
        #expect(ModelPath.clean(sRecent) == sRecent)
        #expect(LocationURL.parse(sRecent) == recentURL)

        let sSub = LocationURL.serialize(archiveSub)
        #expect(ModelPath.clean(sSub) == sSub)
        #expect(LocationURL.parse(sSub) == archiveSub)

        // Parent stepping for archive URLs
        #expect(LocationURL.parent(of: recentURL) == nil)
        #expect(LocationURL.parent(of: archiveSub) == LocationURL.archiveURL(file: archiveFile, innerPath: "sub"))
        #expect(LocationURL.parent(of: LocationURL.archiveURL(file: archiveFile, innerPath: "sub")) == archiveRoot)
        #expect(LocationURL.parent(of: archiveRoot) == archiveFile.deletingLastPathComponent().standardizedFileURL)

        // Display names & abbreviated paths
        #expect(LocationURL.displayName(of: archiveRoot) == "demo #1.zip")
        #expect(LocationURL.displayName(of: archiveSub) == "깊은 폴더")
        #expect(LocationURL.abbreviated(archiveSub).hasSuffix("demo #1.zip/sub/깊은 폴더"))

        // Virtual URLs survive SessionValidation on tabs, while Favorites & VisitLog ignore them.
        var usedPanes = Set<UUID>()
        var usedTabs = Set<UUID>()
        let pane = PaneSnapshot(tabs: [TabSnapshot(path: sRecent), TabSnapshot(path: sSub)], selectedTab: 1)
        let validated = SessionValidation.panes([pane], usedPanes: &usedPanes, usedTabs: &usedTabs)
        #expect(validated[0].tabs.map(\.path) == [sRecent, sSub])

        let favs = FavoritesStore(paths: [])
        favs.add(recentURL, at: nil)
        favs.add(archiveSub, at: nil)
        #expect(favs.favorites.isEmpty)

        let visits = FolderVisitLog(snapshot: .init())
        visits.recordVisit(recentURL)
        visits.recordVisit(archiveSub)
        #expect(visits.recentFolders.isEmpty)
    }
}
