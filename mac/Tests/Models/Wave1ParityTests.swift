import Foundation
import Testing

struct Wave1ParityTests {

    // MARK: - 1. Layouts (all 4 three-pane 2:1 variants)

    @Test func allLayoutShapesRoundTripAndDistinguish() throws {
        let ids = (0..<4).map { _ in UUID() }
        #expect(LayoutShape.allCases.count == 9)
        var trees: Set<String> = []
        for shape in LayoutShape.allCases {
            let tree = PaneLayoutTree.preset(shape, panes: ids)
            #expect(tree.panes == Array(ids.prefix(shape.paneCount)))
            #expect(tree.shape == shape)
            let encoded = try JSONEncoder().encode(tree)
            let decoded = try JSONDecoder().decode(PaneLayoutTree.self, from: encoded)
            #expect(decoded == tree)
            trees.insert(String(decoding: encoded, as: UTF8.self))
        }
        // Every preset produces a distinct topology.
        #expect(trees.count == LayoutShape.allCases.count)
    }

    // MARK: - 2. Themes, OKLCH PaletteGenerator, TabGroupPalette, ServerBadgePalette

    @Test func all15BuiltInThemesExistAndMatchWindowsSpecs() {
        #expect(ThemeCatalog.builtInIDs.count == 15)
        for id in ThemeCatalog.builtInIDs {
            #expect(ThemeCatalog.builtInPalettes[id] != nil)
        }
        #expect(ThemeCatalog.light.canvas == RGBColor(246, 247, 249))
        #expect(ThemeCatalog.dark.isDark == true)
        #expect(ThemeCatalog.dim.isDark == true)
        #expect(ThemeCatalog.everforestDark.isDark == true)
        #expect(ThemeCatalog.nord.isDark == true)
        #expect(ThemeCatalog.mocha.isDark == true)
        #expect(ThemeCatalog.sky.sidebar == RGBColor(219, 231, 241))
        #expect(ThemeCatalog.sky.listBackground == RGBColor(248, 251, 253))
        #expect(ThemeCatalog.sky.sortColumn == RGBColor(238, 244, 249))
        #expect(ThemeCatalog.light.sidebar == ThemeCatalog.light.canvas)
        #expect(ThemeCatalog.light.listBackground == ThemeCatalog.light.surface)
        #expect(ThemeCatalog.customSwatchesValid())
    }

    @Test func oklchPaletteGeneratorEnforcesWCAGContrastAcrossSeeds() {
        let seeds: [(accent: String, bg: String, expectDark: Bool)] = [
            ("#0078D4", "#FFFFFF", false),
            ("#CC4545", "#F7F3E8", false),
            ("#7C8530", "#E6F2EA", false),
            ("#D97818", "#25282D", true),
            ("#8F57B5", "#000000", true),
            ("#FFFF00", "#808080", false),
            ("#123456", "#182638", true),
            ("#FFFFFF", "#302336", true)
        ]
        for seed in seeds {
            let accent = RGBColor(hex: seed.accent)!
            let bg = RGBColor(hex: seed.bg)!
            let p = PaletteGenerator.generate(accent: accent, background: bg)
            #expect(p.isDark == seed.expectDark)
            #expect(PaletteGenerator.contrast(p.text, p.canvas) >= PaletteGenerator.textContrast)
            #expect(PaletteGenerator.contrast(p.text, p.surface) >= PaletteGenerator.textContrast)
            #expect(PaletteGenerator.contrast(p.text, p.hover) >= PaletteGenerator.textContrast)
            #expect(PaletteGenerator.contrast(p.text, p.selected) >= PaletteGenerator.textContrast)
            #expect(PaletteGenerator.contrast(p.text, p.pressed) >= PaletteGenerator.pressedContrast)
            #expect(PaletteGenerator.contrast(p.muted, p.canvas) >= PaletteGenerator.mutedContrast)
            #expect(PaletteGenerator.contrast(p.muted, p.surface) >= PaletteGenerator.mutedContrast)
            #expect(PaletteGenerator.contrast(p.muted, p.hover) >= PaletteGenerator.mutedContrast)
            #expect(PaletteGenerator.contrast(p.muted, p.selected) >= PaletteGenerator.mutedContrast)
            #expect(PaletteGenerator.contrast(p.accent, p.canvas) >= PaletteGenerator.accentContrast)
            #expect(PaletteGenerator.contrast(p.accent, p.surface) >= PaletteGenerator.accentContrast)
            #expect(PaletteGenerator.contrast(p.accent, p.hover) >= PaletteGenerator.accentContrast)
            #expect(PaletteGenerator.contrast(p.accent, p.selected) >= PaletteGenerator.accentContrast)
            #expect(PaletteGenerator.contrast(p.errorText, p.canvas) >= PaletteGenerator.errorContrast)
            #expect(PaletteGenerator.contrast(p.errorText, p.surface) >= PaletteGenerator.errorContrast)
        }
    }

    @Test func tabGroupColorsAndServerBadges() {
        #expect(TabGroupColor.allCases.count == 9)
        for palette in [ThemeCatalog.light, ThemeCatalog.dark, ThemeCatalog.nord, ThemeCatalog.gruvbox] {
            for color in TabGroupColor.allCases {
                let swatch = TabGroupPalette.swatch(for: color, in: palette)
                #expect(PaletteGenerator.contrast(swatch.fill, palette.canvas) >= 3.0)
                #expect(PaletteGenerator.contrast(swatch.fill, palette.surface) >= 3.0)
                #expect(PaletteGenerator.contrast(swatch.text, swatch.pill) >= 4.5)
                #expect(PaletteGenerator.contrast(swatch.text, swatch.hover) >= 4.5)
                #expect(PaletteGenerator.contrast(swatch.text, swatch.pressed) >= 4.5)
            }
        }
        // Server badge hashing is case-insensitive and deterministic.
        #expect(ServerBadgePalette.colors.count == 6)
        #expect(ServerBadgePalette.color(for: "Lab-01") == ServerBadgePalette.color(for: "lab-01"))
        #expect(ActiveBorderPalette.color(for: .amber, in: ThemeCatalog.light) == RGBColor(150, 92, 36))
        #expect(ActiveBorderPalette.color(for: .amber, in: ThemeCatalog.dark) == RGBColor(245, 192, 66))

        // CustomColorPair recent list deduplication & 6-entry cap.
        var recent: [CustomColorPair] = []
        for i in 0..<8 {
            recent = CustomColorPair.remember(recent, background: RGBColor(i * 20, 240, 240), accent: RGBColor(0, 100, 200))
        }
        #expect(recent.count == 6)
        let first = recent[0]
        recent = CustomColorPair.remember(recent, background: RGBColor(hex: first.background)!, accent: RGBColor(hex: first.accent)!)
        #expect(recent.count == 6)
        #expect(recent[0] == first)
    }

    // MARK: - 3. SftpPath & LocationURL

    @Test func sftpPathPreservesLiteralSpacesHashPercentAndKorean() throws {
        let raw = "sftp://Lab_01/my folder/#1/100% file/한글 보고서.txt"
        let parsed = try #require(SftpPath.parse(raw))
        #expect(parsed.alias == "Lab_01")
        #expect(parsed.path == "/my folder/#1/100% file/한글 보고서.txt")
        #expect(parsed.description == raw)

        // Lossless URL round-trip
        let url = try #require(LocationURL.sftpURL(parsed))
        #expect(LocationURL.isSFTP(url))
        #expect(!LocationURL.isLocal(url))
        #expect(LocationURL.sftpPath(from: url) == parsed)
        #expect(LocationURL.serialize(url) == raw)
        #expect(LocationURL.parse(raw) == url)

        // Parent & appending
        let parent = try #require(LocationURL.parent(of: url))
        #expect(LocationURL.sftpPosixPath(of: parent) == "/my folder/#1/100% file")
        let root = try #require(LocationURL.sftpURL(alias: "Lab_01", posixPath: "/"))
        #expect(LocationURL.parent(of: root) == nil)
        #expect(LocationURL.isWithin(url, parent))
        #expect(LocationURL.isWithin(url, root))

        // Case-insensitive alias equality via LocationURL.sameLocation
        let upperAlias = try #require(LocationURL.sftpURL(alias: "LAB_01", posixPath: "/my folder/#1/100% file/한글 보고서.txt"))
        let diffCasePath = try #require(LocationURL.sftpURL(alias: "Lab_01", posixPath: "/MY FOLDER/#1/100% file/한글 보고서.txt"))
        #expect(LocationURL.sameLocation(url, upperAlias))
        #expect(!LocationURL.sameLocation(url, diffCasePath))

        // PathText resolution inside an SFTP base
        #expect(PathText.looksLikePath(raw))
        #expect(PathText.resolve("/var/log/../www", relativeTo: root).flatMap(LocationURL.serialize(_:)) == "sftp://Lab_01/var/www")
        #expect(PathText.resolve("sub/dir", relativeTo: parent).flatMap(LocationURL.serialize(_:)) == "sftp://Lab_01/my folder/#1/100% file/sub/dir")

        // Alias rules
        #expect(SftpPath.isValidAlias("ab"))
        #expect(SftpPath.isValidAlias("Lab-01.prod_2"))
        #expect(!SftpPath.isValidAlias("a"))
        #expect(!SftpPath.isValidAlias(".."))
        #expect(!SftpPath.isValidAlias("bad alias"))

        // Server trash & batch timestamps
        let batch = SftpPath.newTrashBatch(now: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(SftpPath.isValidTrashBatch(batch))
        #expect(SftpPath.inTrash("/data/.foldersplitter-trash"))
        #expect(SftpPath.inTrash("/data/.foldersplitter-trash/\(batch)"))
        #expect(!SftpPath.inTrash("/data/normal"))
        let label = SftpPath.trashBatchLabel(batch, timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(label.hasPrefix("2023-11-14 22:13:20 · "))
    }

    // MARK: - 4. SftpProfile Validation & Sidecar JSON

    @Test func sftpProfileValidationAndWindowsSidecarCompatibility() throws {
        let validFingerprint = "SHA256:" + String(Data(repeating: 0xAB, count: 32).base64EncodedString().dropLast())
        let profile = SftpProfile(
            alias: "Lab-01",
            host: "192.0.2.10",
            port: 22,
            user: "alice",
            startPath: "/srv/data",
            keyFile: "/Users/alice/.ssh/id_ed25519",
            fingerprint: validFingerprint,
            indexEnabled: true,
            searchPaths: "/srv/data\n/var/my folder"
        )
        #expect(SftpProfileValidation.validate(profile) == nil)
        #expect(try profile.resolveSearchRoots(start: "/home/alice") == ["/srv/data", "/var/my folder"])

        let doc = SftpProfileDocument(version: 1, profiles: [profile])
        let data = try JSONEncoder().encode(doc)
        let jsonString = String(decoding: data, as: UTF8.self)
        #expect(jsonString.contains("\"Version\""))
        #expect(jsonString.contains("\"Profiles\""))
        #expect(jsonString.contains("\"Alias\""))
        let decoded = try JSONDecoder().decode(SftpProfileDocument.self, from: data)
        #expect(decoded == doc)

        // Sidecar naming
        let session = URL(fileURLWithPath: "/tmp/test/session.json")
        #expect(SftpProfileValidation.sidecarURL(for: session).path == "/tmp/test/session.sftp.json")

        // Validation rejections
        #expect(!SftpProfileValidation.isValidHost("-bad.host"))
        #expect(!SftpProfileValidation.isValidHost("host/path"))
        #expect(!SftpProfileValidation.isValidHost("fe80::1%"))
        #expect(SftpProfileValidation.isValidHost("fe80::1%en0"))
        #expect(SftpProfileValidation.isValidHost("::1"))
        #expect(SftpProfileValidation.cleanHost("[::1]") == "::1")
        #expect(SftpProfileValidation.normalizeSearchPaths("/ok/path\n/bad/../path") == nil)
        #expect(SftpProfileValidation.normalizeSearchPaths("/ok/.foldersplitter-trash") == nil)
        #expect(SftpProfileValidation.normalizeSearchPaths("/a/ space path ") == "/a/ space path ")
        #expect(!SftpProfileValidation.isValidFingerprint("SHA256:short"))
        #expect(SftpProfileValidation.isValidFingerprint(""))
        #expect(SftpProfileValidation.isValidFingerprint(validFingerprint))
        #expect(!SftpProfileValidation.isValidKeyFile("relative/key"))
        #expect(SftpProfileValidation.isValidKeyFile("/Users/alice/.ssh/id_ed25519"))
    }

    // MARK: - 5. 4-Language Localization & Formatters

    @Test func fourLanguageLocalizationAndFormatters() {
        let saved = Loc.language
        defer { Loc.language = saved }

        #expect(AppLanguage.parse("zh-CN") == .chineseSimplified)
        #expect(AppLanguage.parse("zh-Hans") == .chineseSimplified)
        #expect(AppLanguage.parse("ja") == .japanese)

        Loc.language = .chineseSimplified
        #expect(tr("Folder tree", "폴더 트리") == "文件夹树")
        #expect(uiText("Connect to {0}", "Lab-01") == "连接到 Lab-01")
        #expect(uiText("Indexing · {0:N0} items", "12345") == "正在建立索引 · 已检查 12,345 项")
        #expect(GroupBy.none.title == "不分组")
        #expect(GroupBy.kind.title == "分组依据：类型")
        #expect(ViewMode.content.isListBased && ViewMode.content.defaultIconSize == 32)
        #expect(Format.bytes(512) == "512 字节")
        #expect(Format.items(3) == "3 个项目")

        Loc.language = .japanese
        #expect(tr("Folder tree", "폴더 트리") == "フォルダーツリー")
        #expect(uiText("Connect to {0}", "Lab-01") == "Lab-01 に接続")
        #expect(uiText("Indexing · {0:N0} items", "12345") == "索引作成中 · 12,345 件を確認済み")
        #expect(GroupBy.none.title == "グループなし")
        #expect(GroupBy.kind.title == "グループ: 種類")
        #expect(GroupBy.modified.title == "グループ: 更新日時")
        #expect(Format.bytes(512) == "512 バイト")
        #expect(Format.items(3) == "3 項目")

        Loc.language = .korean
        #expect(tr("Folder tree", "폴더 트리") == "폴더 트리")
        #expect(uiText("Indexing · {0:N0} items", "12345") == "색인 중 · 12,345개 확인")
        #expect(GroupBy.none.title == "그룹 없음")
        #expect(GroupBy.kind.title == "그룹: 유형")
        #expect(GroupBy.modified.title == "그룹: 수정한 날짜")
        #expect(Format.bytes(512) == "512바이트")

        Loc.language = .english
        #expect(tr("Folder tree", "폴더 트리") == "Folder tree")
        #expect(Format.bytes(1) == "1 byte")
    }

    // MARK: - 6. SessionState (SFTP, TabGroups, SavedGroups), FavoritesStore, CloseHistory Undo/Redo

    @Test func sessionPersistsSftpPathsTabGroupsAndBackwardCompatSettings() throws {
        // Legacy "orange" paneHighlight decodes to .amber.
        let legacySettings = try JSONDecoder().decode(AppSettings.self, from: Data("{\"paneHighlight\":\"orange\"}".utf8))
        #expect(legacySettings.paneHighlight == .amber)
        #expect(legacySettings.themeID == ThemeCatalog.systemID)
        #expect(legacySettings.showCommandBar == true)

        let tab1 = TabSnapshot(path: "/tmp", isPinned: true)
        let tab2 = TabSnapshot(path: "sftp://Lab-01/var/www")
        let tab3 = TabSnapshot(path: "sftp://Lab-01/srv/my folder/#1")
        let group = TabGroupSnapshot(name: "Servers", color: .blue, start: 1, count: 2)
        let overlap = TabGroupSnapshot(name: "Bad", color: .red, start: 2, count: 1)
        let pane = PaneSnapshot(tabs: [tab1, tab2, tab3], selectedTab: 1, tabGroups: [group, overlap])
        let savedGroup = SavedGroup(name: "Ops", color: .green, paths: ["sftp://Lab-01/etc", "/tmp"])
        let state = SessionState(
            windows: [WindowSnapshot(layout: .pane(pane.id), panes: [pane], activePane: pane.id)],
            favorites: ["sftp://Lab-01/var/www", "/tmp"],
            deletedFavorites: ["sftp://Lab-01/old"],
            savedGroups: [savedGroup]
        )
        let validated = SessionValidation.state(state)
        let vp = validated.windows[0].panes[0]
        #expect(vp.tabs[0].isPinned == true)
        #expect(vp.tabs[1].path == "sftp://Lab-01/var/www")
        #expect(vp.tabs[2].path == "sftp://Lab-01/srv/my folder/#1")
        #expect(vp.tabGroups.count == 1)
        #expect(vp.tabGroups[0].name == "Servers")
        #expect(vp.tabGroups[0].start == 1 && vp.tabGroups[0].count == 2)
        #expect(validated.favorites == ["sftp://Lab-01/var/www", "/tmp"])
        #expect(validated.deletedFavorites == ["sftp://Lab-01/old"])
        #expect(validated.savedGroups.count == 1)
        #expect(validated.savedGroups[0].paths == ["sftp://Lab-01/etc", "/tmp"])
    }

    @Test @MainActor func favoritesDeleteRestoreAndSavedGroupStoreLimits() throws {
        let fav = FavoritesStore(paths: ["/tmp", "sftp://Lab-01/Var"])
        // Case-sensitive POSIX path on SFTP vs case-insensitive alias
        let sftpUpper = LocationURL.sftpURL(alias: "LAB-01", posixPath: "/Var")!
        let sftpLower = LocationURL.sftpURL(alias: "Lab-01", posixPath: "/var")!
        #expect(fav.contains(sftpUpper))
        #expect(!fav.contains(sftpLower))
        fav.add(sftpLower, at: nil)
        #expect(fav.paths.count == 3)

        fav.remove(sftpUpper)
        #expect(!fav.contains(sftpUpper))
        #expect(fav.deletedPaths == ["sftp://Lab-01/Var"])

        fav.restore([sftpUpper])
        #expect(fav.contains(sftpUpper))
        #expect(fav.deletedPaths.isEmpty)

        fav.removeAll()
        #expect(fav.paths.isEmpty)
        #expect(fav.deletedPaths.count == 3)

        let imported = fav.importPaths(["/tmp", "sftp://Lab-01/a", "invalid"])
        #expect(imported == 2)
        #expect(fav.exportPaths().count == 2)

        // SavedGroupStore limits
        let store = SavedGroupStore()
        #expect(throws: SavedGroupStore.SavedGroupError.emptyPaths) {
            try store.save(SavedGroup(name: "Empty", paths: []))
        }
        for i in 0..<SavedGroup.maxCount {
            try store.save(SavedGroup(name: "G\(i)", color: .cyan, paths: ["/tmp"]))
        }
        #expect(store.groups.count == SavedGroup.maxCount)
        #expect(throws: SavedGroupStore.SavedGroupError.limitReached) {
            try store.save(SavedGroup(name: "Overflow", paths: ["/tmp"]))
        }
        let firstID = store.groups[0].id
        try store.rename(id: firstID, to: "Renamed")
        #expect(store.group(id: firstID)?.name == "Renamed")
        store.delete(id: firstID)
        #expect(store.groups.count == SavedGroup.maxCount - 1)
    }

    @Test func closeHistorySupportsGlobalAndPerPaneUndoRedo() {
        let paneA = UUID(), paneB = UUID()
        let tab1 = TabSnapshot(path: "/a")
        let tab2 = TabSnapshot(path: "/b")
        let batch = ClosedItem.tabsBatch(paneID: paneA, tabs: [.init(index: 0, tab: tab1), .init(index: 1, tab: tab2)])
        let grp = ClosedItem.group(paneID: paneB, group: TabGroupSnapshot(name: "Work", color: .purple, start: 0, count: 1), tabs: [tab2], selectedMember: 0)

        var history = CloseHistory()
        history.push(batch)
        history.push(grp)
        #expect(history.canUndo && !history.canRedo)
        #expect(history.canUndo(in: paneA) && history.canUndo(in: paneB))

        // Per-pane undo on paneA leaves paneB intact
        #expect(history.undo(in: paneA) == batch)
        #expect(!history.canUndo(in: paneA) && history.canRedo(in: paneA))
        #expect(history.redo(in: paneA) == batch)
        #expect(history.canUndo(in: paneA) && !history.canRedo(in: paneA))

        // Global undo/redo
        #expect(history.undoGlobal() == batch)
        #expect(history.undoGlobal() == grp)
        #expect(!history.canUndo && history.canRedo)
        #expect(history.redoGlobal() == grp)
        // New push clears redo stack
        history.push(.tab(paneID: paneA, index: 0, tab: tab1))
        #expect(!history.canRedo)
    }

    // MARK: - 7. Abstract FolderComparison & Remote BulkRename

    @Test func abstractFolderComparisonWorksAcrossLocalAndRemoteFileItems() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let lRoot = URL(fileURLWithPath: "/left")
        let rRoot = LocationURL.sftpURL(alias: "Lab-01", posixPath: "/right")!

        let leftItems: [FileItem] = [
            FileItem(url: lRoot.appendingPathComponent("only-left.txt"), name: "only-left.txt", isDirectory: false, size: 10, modified: t0),
            FileItem(url: lRoot.appendingPathComponent("same.txt"), name: "same.txt", isDirectory: false, size: 20, modified: t0.addingTimeInterval(1)),
            FileItem(url: lRoot.appendingPathComponent("newer.txt"), name: "newer.txt", isDirectory: false, size: 20, modified: t0.addingTimeInterval(5)),
            FileItem(url: lRoot.appendingPathComponent("size.txt"), name: "size.txt", isDirectory: false, size: 100, modified: t0),
            FileItem(url: lRoot.appendingPathComponent("mismatch"), name: "mismatch", isDirectory: true, modified: t0)
        ]
        let rightItems: [FileItem] = [
            FileItem(url: LocationURL.appendingComponent("only-right.txt", to: rRoot)!, name: "only-right.txt", isDirectory: false, size: 10, modified: t0, isRemote: true),
            FileItem(url: LocationURL.appendingComponent("same.txt", to: rRoot)!, name: "same.txt", isDirectory: false, size: 20, modified: t0, isRemote: true),
            FileItem(url: LocationURL.appendingComponent("newer.txt", to: rRoot)!, name: "newer.txt", isDirectory: false, size: 20, modified: t0, isRemote: true),
            FileItem(url: LocationURL.appendingComponent("size.txt", to: rRoot)!, name: "size.txt", isDirectory: false, size: 200, modified: t0, isRemote: true),
            FileItem(url: LocationURL.appendingComponent("mismatch", to: rRoot)!, name: "mismatch", isDirectory: false, size: 5, modified: t0, isRemote: true)
        ]

        let entries = FolderComparison.compare(leftItems: leftItems, rightItems: rightItems)
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0.kind) })
        #expect(byName["only-left.txt"] == .onlyLeft)
        #expect(byName["only-right.txt"] == .onlyRight)
        #expect(byName["same.txt"] == .same)
        #expect(byName["newer.txt"] == .leftNewer)
        #expect(byName["size.txt"] == .sizeDiffers)
        #expect(byName["mismatch"] == .different)
    }

    @Test func bulkRenameWorksOnRemoteFileItemsWithWindowsPattern() {
        let base = LocationURL.sftpURL(alias: "Lab-01", posixPath: "/logs")!
        let items = [
            FileItem(url: LocationURL.appendingComponent("app.log", to: base)!, name: "app.log", isDirectory: false, isRemote: true),
            FileItem(url: LocationURL.appendingComponent("worker.log", to: base)!, name: "worker.log", isDirectory: false, isRemote: true)
        ]
        var options = BulkRenameOptions()
        options.pattern = "{n}_{name}"
        options.startNumber = 5
        options.digits = 3
        let plans = BulkRenamePlanner.preview(items: items, options: options, existingNames: ["app.log", "worker.log"])
        #expect(plans.map(\.newName) == ["005_app.log", "006_worker.log"])
        #expect(plans.allSatisfy { $0.problem == nil && $0.changes })
    }
}

private extension ThemeCatalog {
    static func customSwatchesValid() -> Bool {
        backgroundSwatches.count == 12 && accentSwatches.count == 10
    }
}
