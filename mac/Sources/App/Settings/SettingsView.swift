import AppKit
import SwiftUI

@MainActor
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var confirmForgetHistory = false

    private let themeColumns = [GridItem(.adaptive(minimum: 132, maximum: 180), spacing: 8)]

    var body: some View {
        Form {
            switch model.selectedTab {
            case .general: general
            case .appearance: appearance
            case .search: search
            }
        }
        .formStyle(.grouped)
        .font(Font(SettingsModel.resolvedListFont(for: model.settings.textSize)))
        .frame(minWidth: 620, minHeight: 580)
        .preferredColorScheme(model.effectiveColorScheme)
        .alert(
            tr("The setting couldn’t be changed.", "설정을 변경할 수 없습니다.", "无法更改此设置。", "設定を変更できませんでした。"),
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button(uiText("OK"), role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .confirmationDialog(
            uiText("Forget frequently opened folders"),
            isPresented: $confirmForgetHistory,
            titleVisibility: .visible
        ) {
            Button(uiText("Forget frequently opened folders"), role: .destructive) {
                AppServices.shared?.history.forgetAll()
            }
            Button(uiText("Cancel"), role: .cancel) {}
        } message: {
            Text(tr(
                "Recent folders and search ranking history will be cleared. Your files and favorites won’t change.",
                "최근 사용한 폴더와 검색 순위 기록을 지웁니다. 파일 및 즐겨찾기는 변경되지 않습니다.",
                "将清除最近使用的文件夹和搜索排序历史记录。您的文件和收藏夹不会更改。",
                "最近使ったフォルダーと検索順位の履歴を消去します。ファイルやお気に入りは変更されません。"
            ))
        }
    }

    // MARK: - General

    private var general: some View {
        Group {
            Section {
                Picker(uiText("Language"), selection: model.binding(\.language)) {
                    Text(AppLanguage.system.nativeName).tag(AppLanguage.system)
                    Text(AppLanguage.korean.nativeName).tag(AppLanguage.korean)
                    Text(AppLanguage.english.nativeName).tag(AppLanguage.english)
                    Text(AppLanguage.chineseSimplified.nativeName).tag(AppLanguage.chineseSimplified)
                    Text(AppLanguage.japanese.nativeName).tag(AppLanguage.japanese)
                }
                if model.settings.language != model.initialLanguage {
                    HStack {
                        Text(tr(
                            "Restart to apply the language everywhere.",
                            "앱 전체에 언어를 적용하려면 재시동하십시오.",
                            "重新启动以在所有界面应用所选语言。",
                            "アプリ全体に言語を適用するには再起動してください。"
                        ))
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button(tr("Restart", "재시동", "重新启动", "再起動")) { AppRelauncher.relaunch() }
                    }
                }
                Toggle(
                    tr("Open at login", "로그인 시 열기", "登录时打开", "ログイン時に開く"),
                    isOn: Binding(get: { model.loginEnabled }, set: { model.setLoginEnabled($0) })
                )
                if model.loginNeedsApproval {
                    HStack(alignment: .top) {
                        Text(tr(
                            "Allow Folder Splitter in System Settings → General → Login Items & Extensions.",
                            "시스템 설정 → 일반 → 로그인 항목 및 확장 프로그램에서 Folder Splitter를 허용하십시오.",
                            "请在“系统设置 → 通用 → 登录项与扩展”中允许 Folder Splitter。",
                            "「システム設定 → 一般 → ログイン項目と機能拡張」で Folder Splitter を許可してください。"
                        ))
                        .font(.callout).foregroundStyle(.secondary)
                        Button(tr("Open Settings", "설정 열기", "打开设置", "設定を開く")) { SMLoginSettings.open() }
                    }
                }
                Toggle(
                    tr("Restore windows on launch", "실행 시 윈도우 복원", "启动时恢复窗口", "起動時にウィンドウを復元"),
                    isOn: model.binding(\.restoreSessionOnLaunch)
                )
                Toggle(
                    uiText("Confirm before closing a group"),
                    isOn: model.binding(\.confirmCloseGroup)
                )
                Toggle(
                    tr(
                        "Keep running in menu bar when closed",
                        "닫아도 메뉴 막대에서 계속 실행",
                        "关闭后在菜单栏中继续运行",
                        "閉じてもメニューバーで実行を続ける"
                    ),
                    isOn: model.binding(\.keepRunningInMenuBar)
                )
            }
            Section {
                Toggle(
                    tr("Check for updates automatically", "자동으로 업데이트 확인", "自动检查更新", "アップデートを自動的に確認"),
                    isOn: model.binding(\.checkForUpdates)
                )
                Toggle(
                    uiText("Install automatically when Update is clicked"),
                    isOn: model.binding(\.autoInstallUpdates)
                )
                HStack {
                    Text(tr(
                        "Version \(UpdateController.shared.current)",
                        "버전 \(UpdateController.shared.current)",
                        "版本 \(UpdateController.shared.current)",
                        "バージョン \(UpdateController.shared.current)"
                    ))
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(uiText("Check for new versions")) {
                        Task { await UpdateController.shared.check(userInitiated: true) }
                    }
                }
            } footer: {
                Text(tr(
                    "Folder Splitter reads only the latest release information from GitHub at launch, every hour and when you come back to it. Nothing about you or your files is sent.",
                    "Folder Splitter는 실행할 때, 1시간마다, 그리고 다시 앱으로 돌아올 때 GitHub에서 최신 릴리스 정보만 읽습니다. 사용자나 파일에 관한 정보는 보내지 않습니다.",
                    "Folder Splitter 仅在启动时、每小时以及返回应用时从 GitHub 读取最新版本信息，不会发送任何关于您或文件的数据。",
                    "Folder Splitter は起動時・1時間ごと・復帰時に GitHub の最新リリース情報のみを読み取ります。ユーザーやファイルに関する情報は送信しません。"
                ))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle(
                    tr("Use as default file viewer", "기본 파일 뷰어로 사용", "设为默认文件查看器", "既定のファイルビューアーとして使用"),
                    isOn: Binding(get: { model.defaultViewer }, set: { model.setDefaultViewer($0) })
                )
            } footer: {
                Text(tr(
                    "“Show in Finder” from other apps opens Folder Splitter. The Desktop and folders in the Dock still belong to Finder. Turn this off to restore Finder as the default viewer.",
                    "다른 앱에서 ‘Finder에서 보기’를 선택하면 Folder Splitter가 열립니다. 데스크탑과 Dock의 폴더는 계속 Finder에서 관리합니다. 이 설정을 끄면 Finder가 기본 뷰어로 복원됩니다.",
                    "其他应用中的“在访达中显示”将打开 Folder Splitter。桌面和程序坞中的文件夹仍由访达管理。关闭此项可恢复访达为默认查看器。",
                    "他アプリの「Finder で表示」で Folder Splitter が開きます。デスクトップや Dock のフォルダーは引き続き Finder が管理します。オフにすると Finder に戻ります。"
                ))
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Picker(
                    tr("Global shortcut", "전역 단축키", "全局快捷键", "グローバルショートカット"),
                    selection: model.binding(\.globalHotKey)
                ) {
                    ForEach(GlobalHotKeyChoice.allCases, id: \.self) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                if GlobalHotKey.shared.lastRegistrationStatus != noErr {
                    Text(tr(
                        "Couldn’t register this shortcut. It may be used by another app. Choose a different shortcut.",
                        "이 단축키를 등록할 수 없습니다. 다른 앱에서 사용 중일 수 있습니다. 다른 단축키를 선택하십시오.",
                        "无法注册此快捷键，可能已被其他应用占用。请选择其他快捷键。",
                        "このショートカットを登録できませんでした。別のアプリで使用中の可能性があります。"
                    ))
                    .foregroundStyle(.red).font(.callout)
                }
            } footer: {
                Text(tr(
                    "Bring Folder Splitter to the front from any app. Press again to hide it. No Accessibility permission is needed.",
                    "어떤 앱에서든 Folder Splitter를 앞으로 가져옵니다. 다시 누르면 가립니다. 손쉬운 사용 권한은 필요하지 않습니다.",
                    "可从任何应用将 Folder Splitter 调到前台，再按一次隐藏。无需辅助功能权限。",
                    "どのアプリからでも Folder Splitter を前面に表示します。もう一度押すと隠します。アクセシビリティ権限は不要です。"
                ))
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                FullDiskAccessRow(granted: model.fullDiskAccess)
            } footer: {
                Text(tr(
                    "Full Disk Access lets whole-disk search include protected folders without separate folder-access prompts. After granting access, restart Folder Splitter and rebuild the index.",
                    "전체 디스크 접근 권한을 허용하면 폴더별 접근 요청 없이 보호된 폴더까지 검색할 수 있습니다. 권한을 허용한 후 Folder Splitter를 재시동하고 색인을 재구성하십시오.",
                    "完全磁盘访问权限允许全盘搜索包含受保护文件夹而无需逐个弹窗授权。授权后请重启 Folder Splitter 并重建索引。",
                    "フルディスクアクセスを許可すると、保護されたフォルダーも含めてディスク全体を検索できます。許可後は Folder Splitter を再起動してインデックスを再構築してください。"
                ))
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Appearance

    private var appearance: some View {
        Group {
            Section(uiText("Choose a color theme")) {
                VStack(alignment: .leading, spacing: Metrics.m) {
                    // System + all 15 built-in Windows themes grouped clearly
                    LazyVGrid(columns: themeColumns, alignment: .leading, spacing: 8) {
                        themeButton(id: ThemeCatalog.systemID)
                        ForEach(ThemeCatalog.builtInIDs, id: \.self) { id in
                            themeButton(id: id)
                        }
                    }

                    Divider()

                    HStack(spacing: Metrics.s) {
                        Button(uiText("Custom colors…")) {
                            model.openCustomColors()
                        }
                        .buttonStyle(.bordered)

                        if !model.settings.recentCustomColors.isEmpty {
                            Text(uiText("Recent combinations"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                ForEach(model.settings.recentCustomColors, id: \.self) { pair in
                                    recentCustomSwatch(pair)
                                }
                            }
                        }
                        Spacer()
                    }
                }
                .padding(.vertical, 4)

                if model.settings.themeID == ThemeCatalog.systemID {
                    Picker(uiText("Appearance"), selection: model.binding(\.appearance)) {
                        Text(uiText("System")).tag(AppearanceMode.system)
                        Text(uiText("Light")).tag(AppearanceMode.light)
                        Text(uiText("Dark")).tag(AppearanceMode.dark)
                    }
                }
            }

            Section(uiText("Font and text size")) {
                Picker(
                    tr("Font family", "글꼴", "字体", "フォント"),
                    selection: model.fontFamilyBinding()
                ) {
                    Text(model.standardFontDisplayName).tag("")
                    if !model.recommendedFontFamilies.isEmpty {
                        Divider()
                        ForEach(model.recommendedFontFamilies, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                    if !model.otherFontFamilies.isEmpty {
                        Divider()
                        ForEach(model.otherFontFamilies, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                }

                Picker(
                    tr("Text size", "텍스트 크기", "文字大小", "テキストサイズ"),
                    selection: model.binding(\.textSize)
                ) {
                    Text(uiText("Small")).tag(TextSize.small)
                    Text(uiText("Medium")).tag(TextSize.medium)
                    Text(uiText("Large")).tag(TextSize.large)
                }

                Picker(uiText("Row spacing"), selection: model.binding(\.rowDensity)) {
                    Text(uiText("Compact")).tag(RowDensity.compact)
                    Text(uiText("Comfortable")).tag(RowDensity.comfortable)
                }

                VStack(alignment: .leading, spacing: Metrics.s) {
                    Text(uiText("Active pane color"))
                    HStack(spacing: Metrics.s) {
                        ForEach(PaneHighlight.allCases, id: \.self) { choice in
                            Button {
                                SettingsStore.shared.update { $0.paneHighlight = choice }
                            } label: {
                                HStack(spacing: Metrics.xs) {
                                    Circle()
                                        .fill(Color(nsColor: Palette.paneHighlight(choice)))
                                        .frame(width: 12, height: 12)
                                    Text(choice.title)
                                    if model.settings.paneHighlight == choice {
                                        Image(systemName: "checkmark").font(.caption.weight(.semibold))
                                    }
                                }
                                .padding(.horizontal, Metrics.xs)
                                .frame(minHeight: 22)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel(choice.title)
                            .accessibilityAddTraits(model.settings.paneHighlight == choice ? .isSelected : [])
                        }
                    }
                }
            }

            Section(tr("List and Panes", "목록 및 영역", "列表与窗格", "リストとペイン")) {
                Toggle(uiText("Show command bar"), isOn: model.binding(\.showCommandBar))
                Toggle(uiText("Details pane"), isOn: model.binding(\.showPreviewDetails))
                Toggle(uiText("Vertical separators"), isOn: model.binding(\.showVerticalSeparators))
                Toggle(uiText("Highlight sorted column"), isOn: model.binding(\.highlightSortedColumn))
                Toggle(uiText("Folder tree"), isOn: model.binding(\.showFolderTree))
                Toggle(
                    tr("Show status bar", "상태 막대 보기", "显示状态栏", "ステータスバーを表示"),
                    isOn: model.binding(\.showStatusBar)
                )
            }

            Section(tr("Files and Folders", "파일 및 폴더", "文件和文件夹", "ファイルとフォルダー")) {
                Toggle(uiText("Show hidden items"), isOn: model.binding(\.showHiddenFiles))
                Toggle(uiText("Show hidden server items"), isOn: model.showServerDotfilesBinding())
                Toggle(uiText("Show file name extensions"), isOn: model.binding(\.showAllExtensions))
                Toggle(
                    tr("Keep folders on top", "폴더를 상단에 유지", "文件夹置顶", "フォルダーを常に先頭に表示"),
                    isOn: model.binding(\.foldersFirst)
                )
            }
        }
    }

    private func themeButton(id: String) -> some View {
        let selected = model.settings.themeID == id
        let previewPalette: ThemePalette
        if id == ThemeCatalog.systemID {
            previewPalette = ThemeCatalog.light
        } else {
            previewPalette = ThemeCatalog.builtInPalettes[id] ?? ThemeCatalog.light
        }
        return Button {
            model.selectTheme(id)
        } label: {
            HStack(spacing: 6) {
                ZStack {
                    if id == ThemeCatalog.systemID {
                        SplitCircleSwatch(left: Color(rgb: ThemeCatalog.light.canvas), right: Color(rgb: ThemeCatalog.dark.canvas))
                            .frame(width: 14, height: 14)
                    } else {
                        SplitCircleSwatch(left: Color(rgb: previewPalette.canvas), right: Color(rgb: previewPalette.accent))
                            .frame(width: 14, height: 14)
                    }
                }
                Text(ThemeCatalog.displayName(for: id))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .tint(selected ? Color(nsColor: Palette.accent) : nil)
        .accessibilityLabel(ThemeCatalog.displayName(for: id))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func recentCustomSwatch(_ pair: CustomColorPair) -> some View {
        let isSelected = model.settings.themeID == ThemeCatalog.customID
            && model.settings.customBackgroundHex?.uppercased() == pair.background.uppercased()
            && model.settings.customAccentHex?.uppercased() == pair.accent.uppercased()
        let bg = RGBColor(hex: pair.background) ?? .white
        let ac = RGBColor(hex: pair.accent) ?? RGBColor(0, 120, 212)
        return Button {
            model.applyCustomColorPair(pair)
        } label: {
            SplitCircleSwatch(left: Color(rgb: bg), right: Color(rgb: ac))
                .frame(width: 22, height: 22)
                .padding(2)
                .overlay(
                    Circle()
                        .stroke(isSelected ? Color(nsColor: Palette.accent) : Color.clear, lineWidth: 2)
                )
        }
        .buttonStyle(.plain)
        .help("\(pair.background) / \(pair.accent)")
        .accessibilityLabel("\(uiText("Recent combinations")) \(pair.background) \(pair.accent)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Search

    private var search: some View {
        Group {
            Section {
                Toggle(
                    tr("Enable search index", "검색 색인 활성화", "启用搜索索引", "検索インデックスを有効にする"),
                    isOn: model.binding(\.searchIndexEnabled)
                )
                HStack {
                    VStack(alignment: .leading, spacing: Metrics.xs) {
                        Text(tr("Search Index", "검색 색인", "搜索索引", "検索インデックス"))
                        Text(indexDescription).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    if isIndexBusy { ProgressView().controlSize(.small) }
                    Button(tr("Rebuild Index", "색인 재구성", "重建索引", "インデックスを再構築")) {
                        SettingsHooks.rebuildSearchIndex?()
                    }
                    .disabled(!model.settings.searchIndexEnabled || SettingsHooks.rebuildSearchIndex == nil)
                }
            } footer: {
                Text(tr(
                    "Search uses file and folder names, never file contents.",
                    "파일 내용이 아닌 파일 및 폴더 이름만 검색합니다.",
                    "搜索仅使用文件和文件夹名称，从不读取文件内容。",
                    "検索にはファイル名とフォルダー名のみを使用し、ファイル内容は読み取りません。"
                ))
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section(tr("Excluded Folders", "제외된 폴더", "排除的文件夹", "除外フォルダー")) {
                ForEach(model.settings.searchExcludedFolders, id: \.self) { path in
                    HStack {
                        Label(path, systemImage: "folder").textSelection(.enabled).lineLimit(2)
                        Spacer()
                        Button { model.removeExcludedFolder(path) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(tr("Remove exclusion: \(path)", "제외 항목 제거: \(path)", "移除排除项：\(path)", "除外を解除: \(path)"))
                    }
                }
                Button(tr("Add Folder…", "폴더 추가…", "添加文件夹…", "フォルダーを追加…")) { model.addExcludedFolder() }
                if !model.defaultExclusions.isEmpty {
                    DisclosureGroup(tr("Always Excluded", "항상 제외됨", "始终排除", "常に除外")) {
                        ForEach(model.defaultExclusions, id: \.self) { path in
                            Text(path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
            if !model.deniedPaths.isEmpty {
                Section(tr("Folders macOS Denied", "macOS에서 접근을 거부한 폴더", "macOS 拒绝访问的文件夹", "macOS によりアクセスが拒否されたフォルダー")) {
                    ForEach(model.deniedPaths, id: \.self) { path in
                        Label(path, systemImage: "lock").textSelection(.enabled).lineLimit(2)
                    }
                    Text(tr(
                        "Grant Full Disk Access, or allow these folders in Files and Folders, then rebuild the index.",
                        "전체 디스크 접근 권한을 부여하거나 파일 및 폴더에서 이 폴더에 대한 접근을 허용한 다음 색인을 재구성하십시오.",
                        "授予完全磁盘访问权限，或在“文件和文件夹”中允许这些文件夹，然后重建索引。",
                        "フルディスクアクセスを許可するか、「ファイルとフォルダー」でこれらのフォルダーを許可してからインデックスを再構築してください。"
                    ))
                    .font(.callout).foregroundStyle(.secondary)
                    Button(tr("Open Files and Folders Settings", "파일 및 폴더 설정 열기", "打开文件和文件夹设置", "ファイルとフォルダー設定を開く")) {
                        PrivacyFolders.openFilesAndFoldersSettings()
                    }
                }
            }
            Section {
                Button(uiText("Forget frequently opened folders")) { confirmForgetHistory = true }
            } footer: {
                Text(tr(
                    "Folder history helps rank search results. Forgetting it does not delete any files.",
                    "폴더 기록은 검색 결과의 순위를 정하는 데 사용됩니다. 기록을 지워도 파일은 삭제되지 않습니다.",
                    "文件夹历史记录有助于对搜索结果排序。清除记录不会删除任何文件。",
                    "フォルダーの履歴は検索結果の順位付けに使用されます。履歴を消去してもファイルは削除されません。"
                ))
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var isIndexBusy: Bool {
        switch model.indexState {
        case .loading, .building: return true
        default: return false
        }
    }

    private var indexDescription: String {
        switch model.indexState {
        case .disabled:
            return tr("Indexing is off", "색인 꺼짐", "索引已关闭", "インデックスはオフです")
        case .loading:
            return tr("Loading index…", "색인 불러오는 중…", "正在加载索引…", "インデックスを読み込み中…")
        case .building(let scanned):
            return uiText("Indexing · {0:N0} items", "\(scanned)")
        case .ready(let entries):
            return tr(
                "\(entries.formatted()) items indexed",
                "항목 \(entries.formatted())개 색인됨",
                "已索引 \(entries.formatted()) 个项目",
                "\(entries.formatted()) 項目をインデックス済み"
            )
        case .failed(let message):
            return tr(
                "Index unavailable: \(message)",
                "색인을 사용할 수 없음: \(message)",
                "索引不可用：\(message)",
                "インデックスを利用できません: \(message)"
            )
        }
    }
}

private struct SplitCircleSwatch: View {
    let left: Color
    let right: Color

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radius = min(rect.width, rect.height) / 2

            var leftPath = Path()
            leftPath.move(to: center)
            leftPath.addArc(center: center, radius: radius, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
            leftPath.closeSubpath()
            context.fill(leftPath, with: .color(left))

            var rightPath = Path()
            rightPath.move(to: center)
            rightPath.addArc(center: center, radius: radius, startAngle: .degrees(270), endAngle: .degrees(90), clockwise: false)
            rightPath.closeSubpath()
            context.fill(rightPath, with: .color(right))

            context.stroke(Path(ellipseIn: rect), with: .color(.secondary.opacity(0.6)), lineWidth: 1)
        }
    }
}

@MainActor
struct FullDiskAccessRow: View {
    let granted: Bool?
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                Text(tr("Full Disk Access", "전체 디스크 접근 권한", "完全磁盘访问权限", "フルディスクアクセス"))
                Label(status, systemImage: granted == true ? "checkmark.circle.fill" : "lock.shield")
                    .foregroundStyle(granted == true ? Color(nsColor: .systemGreen) : .secondary)
                    .font(.callout)
            }
            Spacer()
            Button(tr(
                "Open Privacy & Security Settings",
                "개인정보 보호 및 보안 설정 열기",
                "打开隐私与安全性设置",
                "プライバシーとセキュリティ設定を開く"
            )) {
                FullDiskAccess.openPrivacySettings()
            }
        }
    }
    private var status: String {
        guard let granted else {
            return tr("Checking access…", "접근 권한 확인 중…", "正在检查权限…", "権限を確認中…")
        }
        return granted
            ? tr("Allowed", "허용됨", "已允许", "許可済み")
            : tr("Not granted", "허용되지 않음", "未授予", "未許可")
    }
}

extension AppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private extension PaneHighlight {
    var title: String {
        switch self {
        case .accent: return uiText("Theme default")
        case .blue: return uiText("Blue")
        case .green: return uiText("Green")
        case .amber: return uiText("Amber")
        }
    }
}

private enum SMLoginSettings {
    @MainActor static func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
