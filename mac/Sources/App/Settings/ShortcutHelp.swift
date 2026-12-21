import AppKit
import Combine
import SwiftUI

enum ShortcutSectionID: String, CaseIterable, Identifiable {
    case layout
    case tabs
    case navigation
    case files

    var id: String { rawValue }

    var title: String {
        switch self {
        case .layout: return tr("LAYOUT", "배치", "布局", "レイアウト")
        case .tabs: return tr("TABS", "탭", "标签页", "タブ")
        case .navigation: return tr("NAVIGATION", "탐색", "导航", "ナビゲーション")
        case .files: return tr("FILES", "파일", "文件", "ファイル")
        }
    }
}

struct ShortcutRowItem: Identifiable {
    let id: Int
    let section: ShortcutSectionID
    let keys: String?
    let title: String
}

struct ShortcutEntry: Identifiable {
    let id: Int
    let category: String
    let keys: String
    let title: String
}

@MainActor
final class ShortcutHelpModel: ObservableObject {
    @Published private(set) var rows: [ShortcutRowItem] = []
    @Published private(set) var entries: [ShortcutEntry] = []
    @Published private(set) var settings = SettingsStore.shared.settings
    @Published var selectedSection: ShortcutSectionID = .layout
    private var observer: AnyCancellable?

    init() {
        observer = NotificationCenter.default.publisher(for: .settingsDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.settings = SettingsStore.shared.settings
                self?.reload()
            }
        reload()
    }

    var effectiveColorScheme: ColorScheme? {
        if settings.themeID == ThemeCatalog.systemID {
            return settings.appearance.colorScheme
        }
        return Palette.current.isDark ? .dark : .light
    }

    var footerLines: [String] {
        [
            tr(
                "Tabs, favorites, layout, themes and language are saved locally.",
                "탭, 즐겨찾기, 배치, 테마 및 언어는 로컬에 저장됩니다.",
                "标签页、收藏夹、布局、主题和语言均保存在本地。",
                "タブ、お気に入り、配置、テーマ、言語はローカルに保存されます。"
            ),
            tr(
                "Pane options include view modes, grouping and Show in Finder.",
                "영역 옵션에서 보기 방식, 그룹화 및 Finder에서 보기를 사용할 수 있습니다.",
                "窗格选项包含视图模式、分组以及在访达中显示。",
                "ペインオプションには表示モード、グループ化、Finder で表示があります。"
            )
        ]
    }

    func reload() {
        var built: [ShortcutRowItem] = []
        func add(_ section: ShortcutSectionID, _ keys: String?, _ title: String) {
            built.append(ShortcutRowItem(id: built.count, section: section, keys: keys, title: title))
        }

        // LAYOUT
        add(.layout, "⌥⌘1 / ⌥⌘2 / ⌥⌘3 / ⌥⌘4", tr("Pane count", "영역 수", "窗格数量", "ペイン数"))
        add(.layout, "⇧⌥⌘3", tr("One left, two right", "왼쪽 하나, 오른쪽 둘", "左侧一个，右侧两个", "左に 1 つ、右に 2 つ"))
        add(.layout, "F6 / ⌥⌘]", tr("Next pane", "다음 영역", "下一个窗格", "次のペイン"))
        add(.layout, "⇧F6 / ⌥⌘[", tr("Previous pane", "이전 영역", "上一个窗格", "前のペイン"))
        add(.layout, "⌃1 / ⌃2 / ⌃3 / ⌃4", tr("Go to that pane", "해당 번호의 영역으로 이동", "切换到对应编号的窗格", "その番号のペインへ移動"))
        add(.layout, "⌃⇧F11", tr("Hide / show and pin the global toolbar", "상단 도구 모음 숨기기 / 표시·고정", "隐藏 / 显示并固定全局工具栏", "共通ツールバーを隠す / 表示して固定"))
        add(.layout, "⌃⌘S", tr("Show / hide quick access sidebar", "빠른 접근 사이드바 표시 / 숨기기", "显示 / 隐藏快速访问侧边栏", "クイックアクセス サイドバーの表示 / 非表示"))
        add(.layout, "⇧⌘E", tr("Show / hide folder tree", "폴더 트리 표시 / 숨기기", "显示 / 隐藏文件夹树", "フォルダーツリーの表示 / 非表示"))
        add(.layout, "⌘/", tr("Show / hide status bar", "상태 막대 표시 / 숨기기", "显示 / 隐藏状态栏", "ステータスバーの表示 / 非表示"))
        add(.layout, "F1 / ⌘?", tr("Show shortcuts and help", "단축키와 사용법 보기", "查看快捷键和帮助", "ショートカットとヘルプを表示"))
        add(.layout, nil, tr(
            "Drag dividers to resize; Equal size resets them.",
            "구분선을 끌어 크기 조절; 균등 분할로 초기화합니다.",
            "拖动分隔线调整大小；等分大小可重置。",
            "区切り線をドラッグしてサイズを調整し、均等サイズで元に戻します。"
        ))

        // TABS
        add(.tabs, nil, tr(
            "Drag a tab to a file-list edge to split; center to move. Esc cancels.",
            "탭을 파일 목록 가장자리로 끌면 분할, 가운데로 끌면 이동합니다. Esc로 취소합니다.",
            "将标签页拖到文件列表边缘以拆分，拖到中央以移动。按 Esc 取消。",
            "タブをファイル一覧の端にドラッグすると分割、中央にドラッグすると移動します。Esc でキャンセルします。"
        ))
        add(.tabs, "⌘T", tr("New tab", "새 탭", "新建标签页", "新しいタブ"))
        add(.tabs, tr("Middle-click / ⌘-double-click / ⌘↩ / ⌃↩ / ⌃⌘O", "가운데 클릭 / ⌘-더블 클릭 / ⌘↩ / ⌃↩ / ⌃⌘O", "中键点击 / ⌘-双击 / ⌘↩ / ⌃↩ / ⌃⌘O", "中クリック / ⌘-ダブルクリック / ⌘↩ / ⌃↩ / ⌃⌘O"),
            tr("Open folder in a background or new tab", "폴더를 백그라운드 또는 새 탭에서 열기", "在后台或新标签页中打开文件夹", "フォルダーを背景タブまたは新しいタブで開く"))
        add(.tabs, "⌘W / " + tr("Middle-click", "가운데 클릭", "中键点击", "中クリック"),
            tr("Close tab (press again in an empty pane to close that split)", "탭 닫기 (빈 영역에서 다시 누르면 해당 분할 닫기)", "关闭标签页（在空窗格中再按一次关闭该窗格）", "タブを閉じる（空のペインでもう一度押すとペインを閉じる）"))
        add(.tabs, "⇧⌘T", tr("Reopen the last closed tab, group, or split", "마지막으로 닫은 탭, 그룹 또는 분할 복원", "重新打开最后关闭的标签页、组或窗格", "最後に閉じたタブ・グループ・ペインを復元"))
        add(.tabs, "⌃⇥ / ⌃⇧⇥", tr("Switch tabs", "탭 전환", "切换标签页", "タブの切り替え"))
        add(.tabs, "⇧⌘[ / ⇧⌘]", tr("Previous / next tab", "이전 / 다음 탭", "上一个 / 下一个标签页", "前 / 次のタブ"))
        add(.tabs, "⌃⇧PgUp / ⌃⇧PgDn", tr("Reorder active tab (crosses group boundary)", "현재 탭 순서 이동 (그룹 경계 이동 포함)", "调整当前标签页顺序（跨组边界）", "現在のタブを並べ替え（グループ境界も移動）"))
        add(.tabs, "⌃⇧F6", tr("Focus tab strip (←/→ select, ↩/Space open, Esc leave)", "탭 표시줄로 포커스 이동 (←/→ 선택, ↩/스페이스 열기, Esc 해제)", "聚焦标签栏（←/→ 选择，↩/空格 打开，Esc 退出）", "タブバーにフォーカス移動（←/→ 選択、↩/スペース 開く、Esc 解除）"))
        add(.tabs, "⌥⇧C", tr("Add a new tab to the active group", "현재 그룹에 새 탭 추가", "在当前组中新建标签页", "現在のグループに新しいタブを追加"))
        add(.tabs, "⌥⇧W", tr("Close the active group", "현재 그룹 닫기", "关闭当前组", "現在のグループを閉じる"))

        // NAVIGATION
        add(.navigation, "⌘L / ⇧⌘G", tr("Address bar and instant disk/server search", "주소창 및 디스크·서버 즉시 검색", "地址栏与磁盘/服务器即时搜索", "アドレスバーとディスク・サーバー検索"))
        add(.navigation, "PgUp / PgDn", tr("Move a page at a time in address bar results", "주소창 검색 결과를 한 화면씩 이동", "在地址栏搜索结果中向上或向下翻页", "アドレスバーの検索結果を 1 ページずつ移動"))
        add(.navigation, "⌘F", tr("Filter this folder", "폴더 내에서 찾기", "筛选此文件夹", "このフォルダーを絞り込む"))
        add(.navigation, "⌘[ / ⌘] / ⌘↑", tr("Back, forward, enclosing folder", "뒤로, 앞으로, 상위 폴더", "后退、前进、上级文件夹", "戻る、進む、上のフォルダー"))
        add(.navigation, tr("Mouse back / forward", "마우스 뒤로 / 앞으로 버튼", "鼠标后退 / 前进键", "マウスの戻る / 進むボタン"),
            tr("Back, forward in the pane under the pointer", "포인터가 있는 영역에서 뒤로, 앞으로", "在指针所在窗格后退、前进", "ポインターがあるペインで戻る、進む"))
        add(.navigation, "F5", tr("Refresh", "새로고침", "刷新", "最新の情報に更新"))
        add(.navigation, "⌃⌘T", tr("Pin current folder to favorites", "현재 폴더를 즐겨찾기에 고정", "将当前文件夹固定到收藏夹", "現在のフォルダーをお気に入りにピン留め"))
        add(.navigation, settings.globalHotKey == .off ? "⌃⌥⌘F" : settings.globalHotKey.displayName,
            tr("Bring Folder Splitter to the front from anywhere (again to hide)", "어디서나 Folder Splitter 불러오기 (다시 누르면 숨기기)", "随时调出 Folder Splitter（再按一次隐藏）", "どこからでも Folder Splitter を前面に表示（もう一度で隠す）"))

        // FILES
        add(.files, nil, tr(
            "⌘-click files and folders across panes to drag them together.",
            "각 영역의 파일 목록에서 ⌘-클릭으로 고른 파일·폴더를 함께 끌 수 있습니다.",
            "在多个窗格中按 ⌘-单击选择文件和文件夹，可将它们一起拖动。",
            "各ペインで ⌘-クリックして選んだファイルやフォルダーをまとめてドラッグできます。"
        ))
        add(.files, "⌘C / ⌘X / ⌘V / ⌥⌘V", tr("Copy, cut, paste, move items here", "복사, 오려두기, 붙여넣기, 여기로 이동", "复制、剪切、粘贴、移动到此处", "コピー、カット、ペースト、ここに移動"))
        add(.files, "F2 / ↩", tr("Rename (bulk rename when multiple items selected)", "이름 바꾸기 (여러 항목 선택 시 일괄 이름 변경)", "重命名（选中多项时批量重命名）", "名前の変更（複数選択時は一括リネーム）"))
        add(.files, "⌘⌫", tr("Move to Trash / server trash", "휴지통 / 서버 휴지통으로 이동", "移至废纸篓 / 服务器回收站", "ゴミ箱 / サーバーのごみ箱へ移動"))
        add(.files, "⇧⌘⌫ / ⌥⌘⌫", tr("Delete permanently from the server (cannot be undone)", "서버에서 영구 삭제 (복원 불가)", "从服务器永久删除（不可还原）", "サーバーから完全に削除（元に戻せません）"))
        add(.files, "⇧⌘N", tr("New folder", "새 폴더 만들기", "新建文件夹", "新しいフォルダー"))
        add(.files, "⌘K / ⌃K", tr("Connect to an SFTP server or manage servers", "서버 연결 및 관리 (SFTP)", "连接和管理 SFTP 服务器", "SFTP サーバーに接続・管理"))
        add(.files, "↩ / F4", tr("Open server file locally with Auto Save · F4 for built-in text editor", "로컬 앱으로 열기 · 자동 저장 · F4로 내장 편집기", "在本地应用中打开并自动保存 · F4 使用内置编辑器", "ローカルアプリで開いて自動保存 · F4 で内蔵エディター"))
        add(.files, "⌃⇧. / ⇧⌘.", tr("Toggle hidden server items / hidden local files", "서버 숨김 항목 / 로컬 숨김 파일 표시 전환", "切换服务器隐藏项目 / 本地隐藏文件显示", "サーバーの隠し項目 / ローカルの隠しファイルの表示を切り替え"))
        add(.files, "⌘Z", tr("Undo / restore the last deletion in this server folder", "실행 취소 / 현재 서버 폴더에서 방금 삭제한 항목 복원", "撤销 / 还原此服务器文件夹中刚删除的项目", "元に戻す / 現在のサーバーフォルダーの削除を復元"))
        add(.files, tr("Space", "스페이스", "空格", "スペース") + " / ⌘Y", tr("Quick Look", "훑어보기", "快速查看", "クイックルック"))
        add(.files, "⇧⌘P / ⌥P", tr("Show / hide the preview pane", "미리보기 칸 표시 / 숨기기", "显示 / 隐藏预览窗格", "プレビューペインの表示 / 非表示"))
        add(.files, "⌥⌘C", tr("Copy the selected items’ paths", "선택 항목 경로 복사", "复制所选项目的路径", "選択した項目のパスをコピー"))
        add(.files, "⌃⌥C / ⌃⌥X", tr("Copy / move selection to the other pane", "선택 항목을 다른 영역으로 복사 / 이동", "将所选项目复制 / 移动到另一个窗格", "選択した項目を別のペインへコピー / 移動"))
        add(.files, "⌃⌥O", tr("Open the current folder in the other pane", "현재 폴더를 다른 영역에서 열기", "在另一个窗格中打开当前文件夹", "現在のフォルダーを別のペインで開く"))
        add(.files, "⌘I", tr("Get Info", "정보 가져오기", "显示简介", "情報を見る"))
        add(.files, "⌘D", tr("Duplicate selection", "선택 항목 복제", "复制所选项", "選択項目を複製"))

        rows = built
        entries = built.compactMap { row in
            guard let keys = row.keys else { return nil }
            return ShortcutEntry(id: row.id, category: row.section.title, keys: keys, title: row.title)
        }
    }

    static func keyLabel(_ item: NSMenuItem) -> String {
        let flags = item.keyEquivalentModifierMask
        var result = ""
        for (flag, glyph): (NSEvent.ModifierFlags, String) in [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")] {
            if flags.contains(flag) { result += glyph }
        }
        let key = item.keyEquivalent
        let names: [String: String] = [
            " ": tr("Space", "스페이스", "空格", "スペース"), "\r": "↩", "\n": "↩", "\t": "⇥", "\u{19}": "⇤",
            "\u{1b}": "⎋", "\u{8}": "⌫", "\u{7f}": "⌫",
            String(UnicodeScalar(NSUpArrowFunctionKey)!): "↑",
            String(UnicodeScalar(NSDownArrowFunctionKey)!): "↓",
            String(UnicodeScalar(NSLeftArrowFunctionKey)!): "←",
            String(UnicodeScalar(NSRightArrowFunctionKey)!): "→",
            String(UnicodeScalar(NSHomeFunctionKey)!): "↖",
            String(UnicodeScalar(NSEndFunctionKey)!): "↘",
            String(UnicodeScalar(NSPageUpFunctionKey)!): "⇞",
            String(UnicodeScalar(NSPageDownFunctionKey)!): "⇟",
            String(UnicodeScalar(NSDeleteFunctionKey)!): "⌦"
        ]
        if let name = names[key] { return result + name }
        if let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1,
           scalar.value >= UInt32(NSF1FunctionKey), scalar.value <= UInt32(NSF35FunctionKey) {
            return result + "F\(scalar.value - UInt32(NSF1FunctionKey) + 1)"
        }
        return result + key.uppercased(with: Loc.locale)
    }
}

extension Notification.Name {
    fileprivate static let shortcutHelpScrollCommand = Notification.Name("FolderSplitter.shortcutHelpScrollCommand")
}

private enum ShortcutHelpScrollAction: String {
    case pageUp, pageDown, top, bottom
}

@MainActor
struct ShortcutHelpView: View {
    @ObservedObject var model: ShortcutHelpModel
    let onClose: () -> Void
    @State private var query = ""

    private var filteredRows: [ShortcutRowItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return model.rows }
        return model.rows.filter { row in
            row.title.localizedStandardContains(trimmed)
                || (row.keys?.localizedStandardContains(trimmed) ?? false)
                || row.section.title.localizedStandardContains(trimmed)
        }
    }

    private var activeSections: [ShortcutSectionID] {
        ShortcutSectionID.allCases.filter { section in
            filteredRows.contains { $0.section == section }
        }
    }

    var body: some View {
        let palette = Palette.current
        let canvasColor = Color(rgb: palette.canvas)
        let surfaceColor = Color(rgb: palette.surface)
        let borderColor = Color(rgb: palette.border)
        let textColor = Color(rgb: palette.text)
        let mutedColor = Color(rgb: palette.muted)
        let accentColor = Color(rgb: palette.accent)
        let selectedColor = Color(rgb: palette.selected)

        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                // Header + search box
                HStack(alignment: .center, spacing: 12) {
                    Text(uiText("Folder Splitter shortcuts"))
                        .font(Font(Typography.title(18)))
                        .foregroundStyle(textColor)
                    Spacer()
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(mutedColor)
                        TextField(
                            tr("Search shortcuts", "단축키 검색", "搜索快捷键", "ショートカットを検索"),
                            text: $query
                        )
                        .textFieldStyle(.plain)
                        .foregroundStyle(textColor)
                        .frame(width: 210)
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(mutedColor)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(surfaceColor, in: RoundedRectangle(cornerRadius: Metrics.mediumRadius))
                    .overlay(RoundedRectangle(cornerRadius: Metrics.mediumRadius).stroke(borderColor, lineWidth: 1))
                }

                // Windows-style jump-to-section pill navigation
                HStack(spacing: 6) {
                    ForEach(ShortcutSectionID.allCases) { section in
                        let isSelected = model.selectedSection == section
                        let pillShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                        Text(section.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? accentColor : textColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? selectedColor : surfaceColor,
                                in: pillShape
                            )
                            .overlay(
                                pillShape.strokeBorder(isSelected ? accentColor.opacity(0.45) : borderColor, lineWidth: 1)
                            )
                            .contentShape(pillShape)
                            .onTapGesture {
                                model.selectedSection = section
                                query = ""
                                withAnimation(.easeOut(duration: 0.18)) {
                                    proxy.scrollTo(section, anchor: .top)
                                }
                            }
                            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                    }
                    Spacer()
                }

                // Surface sheet holding all shortcut sections
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if activeSections.isEmpty {
                            Label(
                                tr("No shortcuts found", "단축키를 찾을 수 없음", "未找到快捷键", "ショートカットが見つかりません"),
                                systemImage: "magnifyingglass"
                            )
                            .foregroundStyle(mutedColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                        } else {
                            ForEach(activeSections) { section in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(section.title)
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(textColor)
                                        .padding(.bottom, 2)
                                        .id(section)

                                    ForEach(filteredRows.filter { $0.section == section }) { row in
                                        if let keys = row.keys {
                                            HStack(alignment: .center, spacing: 14) {
                                                Text(keys)
                                                    .font(.system(size: Typography.list(model.settings.textSize).pointSize - 1, weight: .medium))
                                                    .foregroundStyle(textColor)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(canvasColor, in: RoundedRectangle(cornerRadius: Metrics.smallRadius))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: Metrics.smallRadius)
                                                            .stroke(borderColor, lineWidth: 1)
                                                    )
                                                    .frame(minWidth: 188, alignment: .leading)
                                                Text(row.title)
                                                    .foregroundStyle(textColor)
                                                    .fixedSize(horizontal: false, vertical: true)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                            .accessibilityElement(children: .combine)
                                        } else {
                                            Text(row.title)
                                                .font(.callout)
                                                .foregroundStyle(mutedColor)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .padding(.vertical, 2)
                                        }
                                    }
                                }
                            }

                            Divider().overlay(borderColor)

                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(model.footerLines, id: \.self) { line in
                                    Text(line)
                                        .font(.callout)
                                        .foregroundStyle(mutedColor)
                                }
                            }
                            .id("footer")
                        }
                    }
                    .padding(18)
                }
                .background(surfaceColor, in: RoundedRectangle(cornerRadius: Metrics.mediumRadius))
                .overlay(RoundedRectangle(cornerRadius: Metrics.mediumRadius).stroke(borderColor, lineWidth: 1))

                // Bottom action bar
                HStack {
                    Spacer()
                    Button(uiText("Close"), action: onClose)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .font(Font(SettingsModel.resolvedListFont(for: model.settings.textSize)))
            .background(canvasColor)
            .preferredColorScheme(model.effectiveColorScheme)
            .frame(minWidth: 480, minHeight: 360)
            .onReceive(NotificationCenter.default.publisher(for: .shortcutHelpScrollCommand)) { note in
                guard let raw = note.object as? String, let action = ShortcutHelpScrollAction(rawValue: raw) else { return }
                let sections = activeSections
                guard !sections.isEmpty else { return }
                switch action {
                case .top:
                    if let first = sections.first {
                        model.selectedSection = first
                        withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(first, anchor: .top) }
                    }
                case .bottom:
                    if let last = sections.last {
                        model.selectedSection = last
                        withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo("footer", anchor: .bottom) }
                    }
                case .pageDown:
                    let currentIdx = sections.firstIndex(of: model.selectedSection) ?? 0
                    let nextIdx = min(sections.count - 1, currentIdx + 1)
                    model.selectedSection = sections[nextIdx]
                    withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(sections[nextIdx], anchor: .top) }
                case .pageUp:
                    let currentIdx = sections.firstIndex(of: model.selectedSection) ?? 0
                    let prevIdx = max(0, currentIdx - 1)
                    model.selectedSection = sections[prevIdx]
                    withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(sections[prevIdx], anchor: .top) }
                }
            }
        }
    }
}

private final class ShortcutHelpWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            close()
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 116: // Page Up
            NotificationCenter.default.post(name: .shortcutHelpScrollCommand, object: ShortcutHelpScrollAction.pageUp.rawValue)
            return
        case 121: // Page Down
            NotificationCenter.default.post(name: .shortcutHelpScrollCommand, object: ShortcutHelpScrollAction.pageDown.rawValue)
            return
        case 115 where flags.contains(.command) || flags.contains(.control): // Home
            NotificationCenter.default.post(name: .shortcutHelpScrollCommand, object: ShortcutHelpScrollAction.top.rawValue)
            return
        case 119 where flags.contains(.command) || flags.contains(.control): // End
            NotificationCenter.default.post(name: .shortcutHelpScrollCommand, object: ShortcutHelpScrollAction.bottom.rawValue)
            return
        default:
            super.keyDown(with: event)
        }
    }
}

@MainActor
final class ShortcutHelpWindowController: NSWindowController {
    static let shared = ShortcutHelpWindowController()
    private let model = ShortcutHelpModel()

    private init() {
        let window = ShortcutHelpWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        window.title = uiText("Folder Splitter shortcuts")
        window.contentViewController = NSHostingController(rootView: ShortcutHelpView(model: model, onClose: { [weak self] in
            self?.close()
        }))
        window.minSize = NSSize(width: 480, height: 360)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("ShortcutHelpWindow")
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func show() {
        model.reload()
        window?.title = uiText("Folder Splitter shortcuts")
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.bringForward()
    }
}
