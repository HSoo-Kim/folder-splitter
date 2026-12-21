import AppKit
import Combine
import SwiftUI

@MainActor
enum SettingsHooks {
    static var rebuildSearchIndex: (() -> Void)?
    static var searchDeniedPaths: (() -> [String])?
    static var searchDefaultExclusions: [String] = []
}

/// Bridges the existing notification-based settings contract into SwiftUI. This is not
/// another settings store: every edit still goes through SettingsStore.update.
@MainActor
final class SettingsModel: ObservableObject {
    @Published private(set) var settings = SettingsStore.shared.settings
    @Published var selectedTab: SettingsTab = .general
    @Published private(set) var indexState: SearchIndexState = .loading
    @Published private(set) var deniedPaths: [String] = []
    @Published private(set) var defaultExclusions: [String] = []
    @Published private(set) var fullDiskAccess: Bool?
    @Published private(set) var loginEnabled = LoginItem.isEnabled
    @Published private(set) var loginNeedsApproval = LoginItem.needsApproval
    @Published private(set) var defaultViewer = DefaultFileViewer.isFolderSplitterDefault
    @Published var errorMessage: String?

    let initialLanguage: AppLanguage
    let recommendedFontFamilies: [String]
    let otherFontFamilies: [String]

    private var observers: Set<AnyCancellable> = []

    private static let curatedFontNames: [String] = [
        "Pretendard",
        "Apple SD Gothic Neo",
        "Noto Sans KR",
        "NanumGothic",
        "NanumBarunGothic",
        "Helvetica Neue",
        "SF Pro",
        "Avenir Next",
        "Inter",
        "Menlo",
        "SF Mono"
    ]

    init() {
        initialLanguage = SettingsStore.shared.settings.language
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        let recommended = Self.curatedFontNames.filter { installed.contains($0) }
        let recommendedSet = Set(recommended)
        self.recommendedFontFamilies = recommended
        self.otherFontFamilies = installed
            .filter { !recommendedSet.contains($0) && !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        NotificationCenter.default.publisher(for: .settingsDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.settings = SettingsStore.shared.settings }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: .searchIndexDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshSearch() }
            .store(in: &observers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshSystemState() }
            .store(in: &observers)
        refreshSearch()
        refreshSystemState()
    }

    var effectiveColorScheme: ColorScheme? {
        if settings.themeID == ThemeCatalog.systemID {
            return settings.appearance.colorScheme
        }
        return Palette.current.isDark ? .dark : .light
    }

    var standardFontDisplayName: String {
        let systemFamily = NSFont.systemFont(ofSize: 13).familyName ?? "SF Pro"
        return uiText("Standard ({0})", systemFamily)
    }

    static func resolvedListFont(for size: TextSize) -> NSFont {
        let pt: CGFloat = size == .small ? 12 : (size == .large ? 15 : 13)
        if let family = SettingsStore.shared.settings.fontFamily, !family.isEmpty,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: pt) {
            return font
        }
        return Typography.list(size)
    }

    func binding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: keyPath] }, set: { value in
            SettingsStore.shared.update { $0[keyPath: keyPath] = value }
        })
    }

    func fontFamilyBinding() -> Binding<String> {
        Binding(
            get: { self.settings.fontFamily ?? "" },
            set: { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                SettingsStore.shared.update { $0.fontFamily = trimmed.isEmpty ? nil : trimmed }
            }
        )
    }

    func showServerDotfilesBinding() -> Binding<Bool> {
        Binding(
            get: { self.settings.showServerDotfiles },
            set: { enabled in
                SettingsStore.shared.update { $0.showServerDotfiles = enabled }
                AppServices.shared?.sftp?.showDotfiles = enabled
            }
        )
    }

    func selectTheme(_ themeID: String) {
        SettingsStore.shared.update { next in
            next.themeID = themeID
            if themeID == ThemeCatalog.systemID {
                next.appearance = .system
            } else if let palette = ThemeCatalog.builtInPalettes[themeID] {
                next.appearance = palette.isDark ? .dark : .light
            }
        }
    }

    func applyCustomColorPair(_ pair: CustomColorPair) {
        guard let bg = RGBColor(hex: pair.background), let ac = RGBColor(hex: pair.accent) else { return }
        let generated = PaletteGenerator.generate(accent: ac, background: bg)
        SettingsStore.shared.update { next in
            next.themeID = ThemeCatalog.customID
            next.customBackgroundHex = bg.hexString
            next.customAccentHex = ac.hexString
            next.recentCustomColors = CustomColorPair.remember(next.recentCustomColors, background: bg, accent: ac)
            next.appearance = generated.isDark ? .dark : .light
        }
    }

    func openCustomColors() {
        guard let window = SettingsWindowController.shared.window ?? NSApp.keyWindow ?? NSApp.windows.first else { return }
        if let hook = UIHooks.presentCustomColors {
            hook(window)
        } else {
            CustomColorsSheetController.present(in: window)
        }
    }

    func refreshSearch() {
        if let services = AppServices.shared { indexState = services.search.state }
        deniedPaths = SettingsHooks.searchDeniedPaths?() ?? []
        defaultExclusions = SettingsHooks.searchDefaultExclusions
    }

    func refreshSystemState() {
        loginEnabled = LoginItem.isEnabled
        loginNeedsApproval = LoginItem.needsApproval
        defaultViewer = DefaultFileViewer.isFolderSplitterDefault
        Task { [weak self] in
            let granted = await Task.detached(priority: .utility) { FullDiskAccess.isGranted }.value
            self?.fullDiskAccess = granted
        }
    }

    func setLoginEnabled(_ enabled: Bool) {
        do { try LoginItem.setEnabled(enabled) }
        catch {
            errorMessage = tr(
                "Couldn’t change Open at Login. ",
                "로그인 시 열기를 변경할 수 없습니다. ",
                "无法更改登录时打开设置。",
                "ログイン時に開く設定を変更できませんでした。"
            ) + error.localizedDescription
        }
        refreshSystemState()
    }

    func setDefaultViewer(_ enabled: Bool) {
        DefaultFileViewer.setEnabled(enabled)
        defaultViewer = DefaultFileViewer.isFolderSplitterDefault
        errorMessage = DefaultFileViewer.lastError
    }

    func addExcludedFolder() {
        let panel = NSOpenPanel()
        panel.title = tr("Exclude Folders from Search", "검색에서 폴더 제외", "从搜索中排除文件夹", "検索から除外するフォルダー")
        panel.prompt = tr("Exclude", "제외", "排除", "除外")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            let paths = panel.urls.map { $0.standardizedFileURL.path.precomposedStringWithCanonicalMapping }
            SettingsStore.shared.update { settings in
                for path in paths where !settings.searchExcludedFolders.contains(path) {
                    settings.searchExcludedFolders.append(path)
                }
            }
        }
        if let window = SettingsWindowController.shared.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else { panel.begin(completionHandler: finish) }
    }

    func removeExcludedFolder(_ path: String) {
        SettingsStore.shared.update { $0.searchExcludedFolders.removeAll { $0 == path } }
    }
}

enum SettingsTab: String, CaseIterable {
    case general, appearance, search
    var title: String {
        switch self {
        case .general: return uiText("General")
        case .appearance: return uiText("Appearance")
        case .search: return uiText("Search")
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .search: return "magnifyingglass"
        }
    }
}
