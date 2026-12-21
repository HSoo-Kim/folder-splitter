import Foundation

enum AppearanceMode: String, Codable, CaseIterable, Sendable { case system, light, dark }

/// File list text size. Point sizes live in `Typography` (App).
enum TextSize: String, Codable, CaseIterable, Sendable { case small, medium, large }

enum RowDensity: String, Codable, CaseIterable, Sendable { case compact, comfortable }

/// Outline color of the active pane (matches Windows `ActivePaneColor`: default/blue/green/amber).
enum PaneHighlight: String, Codable, CaseIterable, Sendable {
    case accent, blue, green, amber

    /// Compatibility alias for macOS v0.1.x callers that referenced `.orange`.
    static let orange = PaneHighlight.amber

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = (try? c.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "accent"
        switch raw {
        case "blue": self = .blue
        case "green": self = .green
        case "amber", "orange": self = .amber
        default: self = .accent
        }
    }
}

enum GlobalHotKeyChoice: String, Codable, CaseIterable, Sendable {
    case off
    case controlOptionCommandF   // ⌃⌥⌘F
    case controlOptionCommandE   // ⌃⌥⌘E

    var displayName: String {
        switch self {
        case .off: return tr("Off", "끔", "关闭", "オフ")
        case .controlOptionCommandF: return "⌃⌥⌘F"
        case .controlOptionCommandE: return "⌃⌥⌘E"
        }
    }
}

/// View modes combining existing macOS `.list`/`.icons` with Windows' full 8-mode palette.
enum ViewMode: String, Codable, CaseIterable, Sendable {
    case list
    case icons
    case extraLargeIcons
    case largeIcons
    case mediumIcons
    case smallIcons
    case compactList
    case tiles
    case content

    var isIconBased: Bool {
        switch self {
        case .icons, .extraLargeIcons, .largeIcons, .mediumIcons, .smallIcons, .tiles:
            return true
        case .list, .compactList, .content:
            return false
        }
    }

    var isListBased: Bool { !isIconBased }

    var defaultIconSize: Double {
        switch self {
        case .extraLargeIcons: return 128
        case .largeIcons: return 96
        case .mediumIcons, .icons: return 72
        case .tiles: return 64
        case .smallIcons: return 48
        case .content: return 32
        case .list, .compactList: return 72
        }
    }

    var title: String {
        switch self {
        case .list: return uiText("Details")
        case .icons: return uiText("Icons view")
        case .extraLargeIcons: return uiText("Extra large icons")
        case .largeIcons: return uiText("Large icons")
        case .mediumIcons: return uiText("Medium icons")
        case .smallIcons: return uiText("Small icons")
        case .compactList: return uiText("List")
        case .tiles: return uiText("Tiles")
        case .content: return uiText("Content")
        }
    }
}

enum GroupBy: String, Codable, CaseIterable, Sendable {
    case none
    case kind
    case modified

    var title: String {
        switch self {
        case .none: return uiText("No grouping")
        case .kind: return uiText("Group by: {0}", uiText("Type"))
        case .modified: return uiText("Group by: {0}", uiText("Date modified"))
        }
    }
}

enum SortKey: String, Codable, CaseIterable, Sendable {
    case name, kind, modified, created, added, size

    var title: String {
        switch self {
        case .name: return tr("Name", "이름", "名称", "名前")
        case .kind: return tr("Kind", "종류", "种类", "種類")
        case .modified: return tr("Date Modified", "수정일", "修改日期", "変更日")
        case .created: return tr("Date Created", "생성일", "创建日期", "作成日")
        case .added: return tr("Date Added", "추가일", "添加日期", "追加日")
        case .size: return tr("Size", "크기", "大小", "サイズ")
        }
    }
}

/// View state remembered per folder (like Finder's per-folder view options).
struct FolderViewSettings: Codable, Hashable, Sendable {
    var viewMode: ViewMode = .list
    var sortKey: SortKey = .name
    var ascending: Bool = true
    /// Icon view tile edge in points (48...256).
    var iconSize: Double = 72
    var groupBy: GroupBy = .none

    static let `default` = FolderViewSettings()

    init(viewMode: ViewMode = .list, sortKey: SortKey = .name, ascending: Bool = true,
         iconSize: Double = 72, groupBy: GroupBy = .none) {
        self.viewMode = viewMode
        self.sortKey = sortKey
        self.ascending = ascending
        self.iconSize = iconSize
        self.groupBy = groupBy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        viewMode = (try? c.decode(ViewMode.self, forKey: .viewMode)) ?? .list
        sortKey = (try? c.decode(SortKey.self, forKey: .sortKey)) ?? .name
        ascending = (try? c.decode(Bool.self, forKey: .ascending)) ?? true
        let size = (try? c.decode(Double.self, forKey: .iconSize)) ?? 72
        iconSize = size.isFinite ? min(max(size, 16), 256) : 72
        groupBy = (try? c.decode(GroupBy.self, forKey: .groupBy)) ?? .none
    }
}

/// App-wide preferences. Decoding tolerates missing or invalid keys so older and newer
/// session files both load seamlessly.
struct AppSettings: Codable, Equatable, Sendable {
    var language: AppLanguage = .system
    var appearance: AppearanceMode = .system
    /// Theme ID: `"system"`, one of the 15 Windows built-in theme IDs, or `"custom"`.
    var themeID: String = ThemeCatalog.systemID
    var customAccentHex: String? = nil
    var customBackgroundHex: String? = nil
    var recentCustomColors: [CustomColorPair] = []
    var pickerColors: [String] = []
    var fontFamily: String? = nil
    var textSize: TextSize = .medium
    var rowDensity: RowDensity = .comfortable
    var paneHighlight: PaneHighlight = .accent
    var showHiddenFiles = false
    var showAllExtensions = true
    var foldersFirst = true
    var showSidebar = true
    var showFolderTree = true
    var favoritesExpanded = true
    var showPreview = false
    var showPreviewDetails = true
    var showStatusBar = true
    var showCommandBar = true
    var showVerticalSeparators = false
    var highlightSortedColumn = false
    var pinToolbar = true
    var confirmCloseGroup = true
    var keepRunningInMenuBar = false
    var autoInstallUpdates = false
    var showServerDotfiles = false
    var deletedFavorites: [String] = []
    var sidebarWidth: Double = 220
    var previewWidth: Double = 320
    var defaultView = FolderViewSettings.default
    var globalHotKey: GlobalHotKeyChoice = .controlOptionCommandF
    var restoreSessionOnLaunch = true
    /// Read GitHub release information at launch, hourly and when the app returns after a while.
    var checkForUpdates = true
    var searchIndexEnabled = true
    /// Extra folders whose contents are not indexed (absolute paths).
    var searchExcludedFolders: [String] = []
    var hasShownWelcome = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var s = AppSettings()
        func read<T: Decodable>(_ key: CodingKeys, _ apply: (T) -> Void) {
            if let value = try? c.decode(T.self, forKey: key) { apply(value) }
        }
        read(.language) { s.language = $0 }
        read(.appearance) { s.appearance = $0 }
        read(.customAccentHex) { (v: String?) in s.customAccentHex = RGBColor.normalizeHex(v) }
        read(.customBackgroundHex) { (v: String?) in s.customBackgroundHex = RGBColor.normalizeHex(v) }
        read(.recentCustomColors) { (v: [CustomColorPair]) in s.recentCustomColors = CustomColorPair.normalize(v) }
        if s.recentCustomColors.isEmpty, let bg = s.customBackgroundHex, let ac = s.customAccentHex {
            s.recentCustomColors = [CustomColorPair(background: bg, accent: ac)]
        }
        read(.pickerColors) { (v: [String]) in
            s.pickerColors = Array(v.compactMap(RGBColor.normalizeHex(_:)).prefix(16))
        }
        let hasCustom = s.customAccentHex != nil && s.customBackgroundHex != nil
        read(.themeID) { (v: String) in s.themeID = ThemeCatalog.normalizeThemeID(v, hasCustomColors: hasCustom) }
        read(.fontFamily) { (v: String?) in
            let trimmed = v?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            s.fontFamily = trimmed.isEmpty || trimmed.count > 64 ? nil : trimmed
        }
        read(.textSize) { s.textSize = $0 }
        read(.rowDensity) { s.rowDensity = $0 }
        read(.paneHighlight) { s.paneHighlight = $0 }
        read(.showHiddenFiles) { s.showHiddenFiles = $0 }
        read(.showAllExtensions) { s.showAllExtensions = $0 }
        read(.foldersFirst) { s.foldersFirst = $0 }
        read(.showSidebar) { s.showSidebar = $0 }
        read(.showFolderTree) { s.showFolderTree = $0 }
        read(.favoritesExpanded) { s.favoritesExpanded = $0 }
        read(.showPreview) { s.showPreview = $0 }
        read(.showPreviewDetails) { s.showPreviewDetails = $0 }
        read(.showStatusBar) { s.showStatusBar = $0 }
        read(.showCommandBar) { s.showCommandBar = $0 }
        read(.showVerticalSeparators) { s.showVerticalSeparators = $0 }
        read(.highlightSortedColumn) { s.highlightSortedColumn = $0 }
        read(.pinToolbar) { s.pinToolbar = $0 }
        read(.confirmCloseGroup) { s.confirmCloseGroup = $0 }
        read(.keepRunningInMenuBar) { s.keepRunningInMenuBar = $0 }
        read(.autoInstallUpdates) { s.autoInstallUpdates = $0 }
        read(.showServerDotfiles) { s.showServerDotfiles = $0 }
        read(.deletedFavorites) { (v: [String]) in s.deletedFavorites = Array(v.prefix(100)) }
        read(.sidebarWidth) { (v: Double) in if v.isFinite { s.sidebarWidth = min(max(v, 140), 480) } }
        read(.previewWidth) { (v: Double) in if v.isFinite { s.previewWidth = min(max(v, 200), 1600) } }
        read(.defaultView) { s.defaultView = $0 }
        read(.globalHotKey) { s.globalHotKey = $0 }
        read(.restoreSessionOnLaunch) { s.restoreSessionOnLaunch = $0 }
        read(.checkForUpdates) { s.checkForUpdates = $0 }
        read(.searchIndexEnabled) { s.searchIndexEnabled = $0 }
        read(.searchExcludedFolders) { s.searchExcludedFolders = $0 }
        read(.hasShownWelcome) { s.hasShownWelcome = $0 }
        self = s
    }
}

extension Notification.Name {
    /// Posted by `SettingsStore` on the main thread. `userInfo["old"]` holds the previous `AppSettings`.
    static let settingsDidChange = Notification.Name("FolderSplitter.settingsDidChange")
}

/// The single live copy of `AppSettings`. Views read `SettingsStore.shared.settings` and observe
/// `.settingsDidChange`; only settings UI and menu toggles mutate it.
@MainActor
final class SettingsStore {
    static let shared = SettingsStore()

    private(set) var settings = AppSettings()
    /// Persistence hook, installed by the session coordinator.
    var onChange: ((AppSettings) -> Void)?

    /// Replaces the settings without notifying (used once while restoring the session).
    func load(_ settings: AppSettings) {
        self.settings = settings
        Loc.language = settings.language
    }

    func update(_ mutate: (inout AppSettings) -> Void) {
        var next = settings
        mutate(&next)
        guard next != settings else { return }
        let old = settings
        settings = next
        Loc.language = next.language
        onChange?(next)
        NotificationCenter.default.post(name: .settingsDidChange, object: self, userInfo: ["old": old])
    }
}
