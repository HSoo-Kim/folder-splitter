import AppKit

/// The menu bar. Shortcuts follow Finder wherever Finder has the command; pane, tab-group,
/// theme, and SFTP commands use clean combinations matching Windows Folder Splitter v0.10.1.
@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(goMenu()))
        main.addItem(submenu(panesMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = helpMenu()
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0,
                             symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        item.tag = tag
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    private static let appName = "Folder Splitter"

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: appName)
        menu.addItem(item(tr("About \(appName)", "\(appName)에 관하여", "关于 \(appName)", "\(appName) について"),
                          #selector(AppCommands.showAbout(_:))))
        menu.addItem(item(tr("Check for Updates…", "업데이트 확인…", "检查更新…", "アップデートを確認…"),
                          #selector(AppCommands.checkForUpdates(_:))))
        menu.addItem(.separator())
        menu.addItem(item(tr("Settings…", "설정…", "设置…", "設定…"),
                          #selector(AppCommands.showSettings(_:)), ","))
        menu.addItem(.separator())
        let services = NSMenu(title: tr("Services", "서비스", "服务", "サービス"))
        let servicesItem = NSMenuItem(title: services.title, action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        menu.addItem(servicesItem)
        menu.addItem(.separator())
        menu.addItem(item(tr("Hide \(appName)", "\(appName) 가리기", "隐藏 \(appName)", "\(appName) を隠す"),
                          #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item(tr("Hide Others", "기타 가리기", "隐藏其他", "ほかを隠す"),
                          #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item(tr("Show All", "모두 보기", "全部显示", "すべてを表示"),
                          #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item(tr("Quit \(appName)", "\(appName) 종료", "退出 \(appName)", "\(appName) を終了"),
                          #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: tr("File", "파일", "文件", "ファイル"))
        menu.addItem(item(tr("New Window", "새로운 윈도우", "新建窗口", "新規ウィンドウ"),
                          #selector(AppCommands.newWindow(_:)), "n"))
        menu.addItem(item(tr("New Tab", "새로운 탭", "新建标签页", "新規タブ"),
                          #selector(PaneCommands.newTab(_:)), "t"))
        menu.addItem(item(uiText("New tab in group"),
                          #selector(PaneCommands.newTabInGroup(_:)), "c", [.option, .shift]))
        menu.addItem(item(tr("New Folder", "새로운 폴더", "新建文件夹", "新規フォルダー"),
                          #selector(FileCommands.newFolder(_:)), "n", [.command, .shift]))
        menu.addItem(item(tr("New Folder with Selection", "선택 항목을 포함한 새로운 폴더", "用所选项目新建文件夹", "選択項目から新規フォルダー"),
                          #selector(FileCommands.newFolderWithSelection(_:)), "n", [.command, .control]))
        menu.addItem(.separator())
        menu.addItem(item(tr("Open", "열기", "打开", "開く"),
                          #selector(FileCommands.openSelection(_:)), "o"))
        menu.addItem(item(tr("Open in New Tab", "새로운 탭에서 열기", "在新标签页中打开", "新規タブで開く"),
                          #selector(FileCommands.openSelectionInNewTab(_:)), "o", [.command, .control]))
        menu.addItem(item(tr("Open in Other Pane", "다른 영역에서 열기", "在其他窗格中打开", "他のペインで開く"),
                          #selector(FileCommands.openSelectionInOtherPane(_:))))
        menu.addItem(item(uiText("Edit as text"),
                          #selector(FileCommands.editServerTextFile(_:))))
        menu.addItem(.separator())
        menu.addItem(item(tr("Close Tab", "탭 닫기", "关闭标签页", "タブを閉じる"),
                          #selector(PaneCommands.closeTab(_:)), "w"))
        menu.addItem(item(uiText("Close group"),
                          #selector(PaneCommands.closeActiveGroup(_:)), "w", [.option, .shift]))
        menu.addItem(item(tr("Close Window", "윈도우 닫기", "关闭窗口", "ウィンドウを閉じる"),
                          #selector(NSWindow.performClose(_:)), "w", [.command, .shift]))
        menu.addItem(item(tr("Reopen Closed Tab", "닫은 탭 다시 열기", "重新打开关闭的标签页", "閉じたタブを開き直す"),
                          #selector(WindowCommands.reopenClosedTab(_:)), "t", [.command, .shift]))
        menu.addItem(item(tr("Redo Closed Tab", "닫기 다시 실행", "重做关闭", "閉じた操作をやり直す"),
                          #selector(WindowCommands.redoClosedTab(_:)), "t", [.command, .option, .shift]))
        menu.addItem(.separator())
        menu.addItem(item(tr("Get Info", "정보 가져오기", "显示简介", "情報を見る"),
                          #selector(FileCommands.getInfo(_:)), "i"))
        menu.addItem(item(tr("Rename", "이름 변경", "重命名", "名称変更"),
                          #selector(FileCommands.renameSelection(_:))))
        menu.addItem(item(tr("Rename Items…", "항목 이름 변경…", "批量重命名…", "項目の名前を変更…"),
                          #selector(FileCommands.bulkRename(_:))))
        menu.addItem(item(tr("Compress", "압축", "压缩", "圧縮"),
                          #selector(FileCommands.compressSelection(_:))))
        menu.addItem(item(uiText("Extract all") + "…",
                          #selector(FileCommands.extractArchive(_:))))
        menu.addItem(item(tr("Duplicate", "복제", "复制", "複製"),
                          #selector(FileCommands.duplicateSelection(_:)), "d"))
        menu.addItem(item(tr("Make Alias", "가상본 만들기", "制作替身", "エイリアスを作成"),
                          #selector(FileCommands.makeAlias(_:)), "a", [.command, .control]))
        menu.addItem(item(tr("Show Original", "원본 보기", "显示原身", "オリジナルを表示"),
                          #selector(FileCommands.showOriginal(_:)), "r"))
        menu.addItem(item(tr("Quick Look", "훑어보기", "快速查看", "クイックルック"),
                          #selector(FileCommands.toggleQuickLook(_:)), "y"))
        menu.addItem(.separator())
        menu.addItem(item(tr("Copy as Pathname", "경로 이름 복사", "拷贝路径名称", "パス名をコピー"),
                          #selector(FileCommands.copyPath(_:)), "c", [.command, .option]))
        menu.addItem(item(tr("Show in Finder", "Finder에서 보기", "在访达中显示", "Finder で表示"),
                          #selector(FileCommands.showInFinder(_:))))
        menu.addItem(item(tr("Open in Terminal", "터미널에서 열기", "在终端中打开", "ターミナルで開く"),
                          #selector(FileCommands.openTerminalHere(_:))))
        menu.addItem(.separator())
        menu.addItem(item(tr("Move to Trash", "휴지통으로 이동", "移到废纸篓", "ゴミ箱に入れる"),
                          #selector(FileCommands.moveToTrash(_:)), "\u{8}"))
        menu.addItem(item(tr("Delete Permanently…", "영구 삭제…", "永久删除…", "完全に削除…"),
                          #selector(FileCommands.deletePermanently(_:)), "\u{8}", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item(tr("Add to Sidebar", "사이드바에 추가", "添加到侧边栏", "サイドバーに追加"),
                          #selector(PaneCommands.addToSidebar(_:)), "t", [.command, .control]))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: tr("Edit", "편집", "编辑", "編集"))
        menu.addItem(item(tr("Undo", "실행 취소", "撤销", "取り消す"), Selector(("undo:")), "z"))
        menu.addItem(item(tr("Redo", "실행 복귀", "重做", "やり直す"), Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item(tr("Cut", "오려두기", "剪切", "カット"), #selector(NSText.cut(_:)), "x"))
        menu.addItem(item(tr("Copy", "복사하기", "拷贝", "コピー"), #selector(NSText.copy(_:)), "c"))
        menu.addItem(item(tr("Paste", "붙여넣기", "粘贴", "ペースト"), #selector(NSText.paste(_:)), "v"))
        menu.addItem(item(tr("Move Item Here", "항목을 여기로 이동", "将项目移到这里", "項目をここに移動"),
                          #selector(FileCommands.pasteAsMove(_:)), "v", [.command, .option]))
        menu.addItem(item(tr("Select All", "전체 선택", "全选", "すべてを選択"), #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(item(tr("Deselect All", "전체 선택 해제", "取消全选", "すべての選択を解除"),
                          #selector(NSTableView.deselectAll(_:)), "a", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item(tr("Filter This Folder", "이 폴더 필터", "筛选此文件夹", "このフォルダーを絞り込む"),
                          #selector(PaneCommands.focusFilter(_:)), "f"))
        menu.addItem(item(tr("Search Files by Name", "이름으로 파일 검색", "按名称搜索文件", "名前でファイルを検索"),
                          #selector(PaneCommands.focusAddressBar(_:)), "l"))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: tr("View", "보기", "显示", "表示"))
        menu.addItem(item(tr("as Icons", "아이콘으로 보기", "作为图标", "アイコン表示"),
                          #selector(FileCommands.setViewModeIcons(_:)), "1"))
        menu.addItem(item(tr("as List", "목록으로 보기", "作为列表", "リスト表示"),
                          #selector(FileCommands.setViewModeList(_:)), "2"))

        // All 8 Windows view presets
        let modesMenu = NSMenu(title: uiText("View"))
        let presets: [(ViewMode, String)] = [
            (.extraLargeIcons, "Extra large icons"),
            (.largeIcons, "Large icons"),
            (.mediumIcons, "Medium icons"),
            (.smallIcons, "Small icons"),
            (.compactList, "Compact list"),
            (.list, "Details"),
            (.tiles, "Tiles"),
            (.content, "Content")
        ]
        for (mode, key) in presets {
            let entry = item(uiText(key), #selector(FileCommands.setViewModePreset(_:)))
            entry.representedObject = mode
            modesMenu.addItem(entry)
        }
        menu.addItem(submenu(modesMenu))
        menu.addItem(.separator())

        // Sort By
        let sort = NSMenu(title: tr("Sort By", "정렬 기준", "排序方式", "並び替え"))
        for (index, key) in SortKey.allCases.enumerated() {
            sort.addItem(item(key.title, #selector(FileCommands.sortBy(_:)), "\(index + 1)",
                              [.command, .option, .control], tag: index))
        }
        sort.addItem(.separator())
        sort.addItem(item(tr("Reverse Order", "역순", "倒序", "逆順"), #selector(FileCommands.toggleSortDirection(_:))))
        menu.addItem(submenu(sort))

        // Group By
        let group = NSMenu(title: uiText("Group by"))
        for (mode, key) in [(GroupBy.none, "No grouping"), (.kind, "Type"), (.modified, "Date modified")] {
            let entry = item(uiText(key), #selector(FileCommands.setGroupBy(_:)))
            entry.representedObject = mode
            group.addItem(entry)
        }
        menu.addItem(submenu(group))
        menu.addItem(.separator())

        menu.addItem(item(tr("Show Hidden Files", "숨김 파일 보기", "显示隐藏文件", "隠しファイルを表示"),
                          #selector(WindowCommands.toggleHiddenFiles(_:)), ".", [.command, .shift]))
        menu.addItem(item(uiText("Show hidden items") + " (SFTP)",
                          #selector(PaneCommands.toggleServerDotfiles(_:)), ".", [.control, .shift]))
        menu.addItem(item(tr("Show All Filename Extensions", "모든 파일 확장자 보기", "显示所有文件扩展名", "すべてのファイル名拡張子を表示"),
                          #selector(WindowCommands.toggleFilenameExtensions(_:))))
        menu.addItem(item(tr("Keep Folders on Top", "폴더를 상단에 유지", "文件夹始终置顶", "フォルダーを先頭に表示"),
                          #selector(WindowCommands.toggleFoldersFirst(_:))))
        menu.addItem(.separator())

        menu.addItem(item(uiText("Show command bar"), #selector(WindowCommands.toggleCommandBar(_:))))
        menu.addItem(item(uiText("Details pane"), #selector(WindowCommands.toggleDetailsPane(_:))))
        menu.addItem(item(uiText("Vertical separators"), #selector(WindowCommands.toggleVerticalSeparators(_:))))
        menu.addItem(item(uiText("Highlight sorted column"), #selector(WindowCommands.toggleHighlightSortedColumn(_:))))
        menu.addItem(.separator())

        menu.addItem(item(tr("Hide Sidebar", "사이드바 가리기", "隐藏侧边栏", "サイドバーを隠す"),
                          #selector(WindowCommands.toggleSidebar(_:)), "s", [.command, .control]))
        menu.addItem(item(tr("Show Folder Tree", "폴더 트리 보기", "显示文件夹树", "フォルダーツリーを表示"),
                          #selector(WindowCommands.toggleFolderTree(_:)), "e", [.command, .shift]))
        menu.addItem(item(tr("Show Preview", "미리보기 보기", "显示预览", "プレビューを表示"),
                          #selector(WindowCommands.togglePreview(_:)), "p", [.command, .shift]))
        menu.addItem(item(tr("Hide Status Bar", "상태 막대 가리기", "隐藏状态栏", "ステータスバーを隠す"),
                          #selector(WindowCommands.toggleStatusBar(_:)), "/"))
        menu.addItem(item(uiText("Pin global toolbar"), #selector(WindowCommands.togglePinToolbar(_:))))
        menu.addItem(.separator())

        // Theme submenu
        let themes = NSMenu(title: tr("Theme", "테마", "主题", "テーマ"))
        let systemTheme = item(tr("System", "시스템", "跟随系统", "システム"), #selector(WindowCommands.selectTheme(_:)))
        systemTheme.representedObject = ThemeCatalog.systemID
        themes.addItem(systemTheme)
        themes.addItem(.separator())
        for (sectionIndex, section) in ThemeCatalog.menuSections.enumerated() {
            if sectionIndex > 0 { themes.addItem(.separator()) }
            for themeID in section {
                let entry = item(ThemeCatalog.displayName(for: themeID), #selector(WindowCommands.selectTheme(_:)))
                entry.representedObject = themeID
                entry.image = ServerIconRenderer.themeDot(for: themeID, size: 12)
                themes.addItem(entry)
            }
        }
        themes.addItem(.separator())
        themes.addItem(item(uiText("Custom colors..."), #selector(WindowCommands.openCustomColors(_:))))
        menu.addItem(submenu(themes))

        // Language submenu
        let languages = NSMenu(title: uiText("Language"))
        let currentLang = SettingsStore.shared.settings.language
        for lang in AppLanguage.allCases {
            let entry = ClosureMenuItem(title: lang.nativeName) {
                SettingsStore.shared.update { $0.language = lang }
            }
            entry.state = lang == currentLang ? .on : .off
            languages.addItem(entry)
        }
        menu.addItem(submenu(languages))
        menu.addItem(.separator())

        menu.addItem(item(tr("Make Text Bigger", "텍스트 크게", "放大文字", "文字を大きく"),
                          #selector(WindowCommands.increaseTextSize(_:)), "+"))
        menu.addItem(item(tr("Make Text Smaller", "텍스트 작게", "缩小文字", "文字を小さく"),
                          #selector(WindowCommands.decreaseTextSize(_:)), "-"))
        menu.addItem(.separator())
        menu.addItem(item(tr("Refresh", "새로 고침", "刷新", "更新"),
                          #selector(FileCommands.refresh(_:)), "r", [.command, .option]))
        menu.addItem(item(tr("Enter Full Screen", "전체 화면 시작", "进入全屏幕", "フルスクリーンにする"),
                          #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    private static func goMenu() -> NSMenu {
        let menu = NSMenu(title: tr("Go", "이동", "前往", "移動"))
        menu.addItem(item(tr("Back", "뒤로", "后退", "戻る"), #selector(PaneCommands.goBack(_:)), "["))
        menu.addItem(item(tr("Forward", "앞으로", "前进", "進む"), #selector(PaneCommands.goForward(_:)), "]"))
        menu.addItem(item(tr("Enclosing Folder", "상위 폴더", "上层文件夹", "内包しているフォルダー"),
                          #selector(PaneCommands.goToEnclosingFolder(_:)),
                          String(UnicodeScalar(NSUpArrowFunctionKey)!)))
        menu.addItem(.separator())

        let shortcuts: [StandardFolder: (String, NSEvent.ModifierFlags)] = [
            .home: ("h", [.command, .shift]), .desktop: ("d", [.command, .shift]), .documents: ("o", [.command, .shift]),
            .downloads: ("l", [.command, .option]), .applications: ("a", [.command, .shift]), .utilities: ("u", [.command, .shift]),
            .iCloudDrive: ("i", [.command, .shift]), .computer: ("c", [.command, .shift]),
        ]
        for place in StandardFolder.allCases {
            let (key, modifiers) = shortcuts[place] ?? ("", [])
            menu.addItem(item(place.title, #selector(PaneCommands.goToStandardFolder(_:)), key, modifiers,
                              tag: place.rawValue, symbol: place.symbolName))
        }
        menu.addItem(.separator())

        // SFTP Servers
        menu.addItem(item(uiText("SFTP servers") + "…", #selector(PaneCommands.openSftpServers(_:)), "k", symbol: "server.rack"))
        menu.addItem(item(uiText("Add server..."), #selector(PaneCommands.addSftpServer(_:))))
        menu.addItem(item(uiText("Open folder trash"), #selector(PaneCommands.openFolderTrash(_:))))
        menu.addItem(item(uiText("Include current folder in search"), #selector(PaneCommands.includeFolderInServerSearch(_:))))
        menu.addItem(.separator())

        // Favorites management
        let favMenu = NSMenu(title: uiText("Favorites"))
        favMenu.addItem(item(tr("Add to Sidebar", "사이드바에 추가", "添加到侧边栏", "サイドバーに追加"),
                             #selector(PaneCommands.addToSidebar(_:))))
        favMenu.addItem(item(uiText("Restore..."), #selector(WindowCommands.restoreFavorites(_:))))
        favMenu.addItem(.separator())
        favMenu.addItem(item(uiText("Import..."), #selector(WindowCommands.importFavorites(_:))))
        favMenu.addItem(item(uiText("Export..."), #selector(WindowCommands.exportFavorites(_:))))
        favMenu.addItem(.separator())
        favMenu.addItem(item(uiText("Remove all"), #selector(WindowCommands.removeAllFavorites(_:))))
        menu.addItem(submenu(favMenu))

        let recent = NSMenu(title: tr("Recent Folders", "최근 사용한 폴더", "最近使用的文件夹", "最近使ったフォルダー"))
        recent.delegate = RecentFoldersMenu.shared
        menu.addItem(submenu(recent))
        menu.addItem(.separator())
        menu.addItem(item(tr("Go to Folder…", "폴더로 이동…", "前往文件夹…", "フォルダーへ移動…"),
                          #selector(PaneCommands.focusAddressBar(_:)), "g", [.command, .shift]))
        return menu
    }

    private static func panesMenu() -> NSMenu {
        let menu = NSMenu(title: tr("Panes", "영역", "窗格", "ペイン"))
        for (index, preset) in [PaneLayoutPreset.one, .two, .threeTwoLeft, .four].enumerated() {
            let entry = item(preset.title, #selector(WindowCommands.setPaneLayout(_:)), "\(index + 1)",
                             [.command, .option], tag: preset.rawValue)
            entry.image = LayoutGlyph.image(for: preset)
            menu.addItem(entry)
        }
        let more = NSMenu(title: tr("Other Layouts", "다른 레이아웃", "其他布局", "その他のレイアウト"))
        for preset in [PaneLayoutPreset.twoStacked, .threeSideBySide, .threeTwoTop, .threeStacked, .threeColumns] {
            let entry: NSMenuItem
            if preset == .threeSideBySide {
                entry = item(preset.title, #selector(WindowCommands.setPaneLayout(_:)), "3",
                             [.command, .option, .shift], tag: preset.rawValue)
            } else {
                entry = item(preset.title, #selector(WindowCommands.setPaneLayout(_:)), tag: preset.rawValue)
            }
            entry.image = LayoutGlyph.image(for: preset)
            more.addItem(entry)
        }
        menu.addItem(submenu(more))
        menu.addItem(item(tr("Make Panes Equal Size", "영역 크기 같게", "均分窗格大小", "ペインのサイズを均等にする"),
                          #selector(WindowCommands.equalizePanes(_:))))
        menu.addItem(.separator())
        menu.addItem(item(tr("Next Pane", "다음 영역", "下一个窗格", "次のペイン"),
                          #selector(WindowCommands.focusNextPane(_:)), "]", [.command, .option]))
        menu.addItem(item(tr("Previous Pane", "이전 영역", "上一个窗格", "前のペイン"),
                          #selector(WindowCommands.focusPreviousPane(_:)), "[", [.command, .option]))
        for number in 1...4 {
            menu.addItem(item(tr("Go to Pane \(number)", "영역 \(number)\(number == 3 ? "으로" : "로") 이동",
                                 "前往窗格 \(number)", "ペイン \(number) に移動"),
                              #selector(WindowCommands.focusPane(_:)), "\(number)", .control, tag: number))
        }
        menu.addItem(.separator())
        menu.addItem(item(tr("Show Next Tab", "다음 탭 보기", "显示下一个标签页", "次のタブを表示"),
                          #selector(PaneCommands.selectNextTab(_:)), "\t", .control))
        menu.addItem(item(tr("Show Previous Tab", "이전 탭 보기", "显示上一个标签页", "前のタブを表示"),
                          #selector(PaneCommands.selectPreviousTab(_:)), "\t", [.control, .shift]))
        menu.addItem(.separator())
        menu.addItem(item(tr("Open Folder in Other Pane", "다른 영역에서 폴더 열기", "在其他窗格中打开文件夹", "他のペインでフォルダーを開く"),
                          #selector(PaneCommands.openFolderInOtherPane(_:)), "o", [.control, .option]))
        menu.addItem(item(tr("Copy to Other Pane", "다른 영역으로 복사", "复制到其他窗格", "他のペインにコピー"),
                          #selector(FileCommands.copyToOtherPane(_:)), "c", [.control, .option]))
        menu.addItem(item(tr("Move to Other Pane", "다른 영역으로 이동", "移动到其他窗格", "他のペインに移動"),
                          #selector(FileCommands.moveToOtherPane(_:)), "x", [.control, .option]))
        menu.addItem(item(uiText("Compare with the other pane") + "…",
                          #selector(PaneCommands.comparePanes(_:))))
        menu.addItem(.separator())
        menu.addItem(item(tr("Close Pane", "영역 닫기", "关闭窗格", "ペインを閉じる"),
                          #selector(WindowCommands.closePane(_:))))
        menu.addItem(.separator())
        menu.addItem(submenu(WorkspaceMenu.make()))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: tr("Window", "윈도우", "窗口", "ウィンドウ"))
        menu.addItem(item(tr("Minimize", "최소화", "最小化", "しまう"), #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item(tr("Zoom", "확대/축소", "缩放", "拡大/縮小"), #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item(tr("Bring All to Front", "모두 앞으로 가져오기", "前置全部窗口", "すべてを手前に移動"),
                          #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: tr("Help", "도움말", "帮助", "ヘルプ"))
        menu.addItem(shortcutHelpItem())
        menu.delegate = HelpMenuGuard.shared
        return menu
    }

    static func shortcutHelpItem() -> NSMenuItem {
        item(tr("Keyboard Shortcuts", "키보드 단축키", "键盘快捷键", "キーボードショートカット"),
             #selector(AppCommands.showShortcutHelp(_:)), "?")
    }
}

/// Keeps ⌘? working: the Help menu was occasionally seen without its item right after a
/// SwiftUI window closed. The delegate answers ⌘? itself and puts the item back on open.
@MainActor
final class HelpMenuGuard: NSObject, NSMenuDelegate {
    static let shared = HelpMenuGuard()
    private let action = #selector(AppCommands.showShortcutHelp(_:))

    func menuNeedsUpdate(_ menu: NSMenu) {
        if !menu.items.contains(where: { $0.action == action }) { menu.addItem(MainMenu.shortcutHelpItem()) }
    }

    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.charactersIgnoringModifiers == "?", flags == [.command, .shift] || flags == .command else { return false }
        target.pointee = NSApp.delegate
        action.pointee = self.action
        return true
    }
}

/// Go ▸ Recent Folders, rebuilt each time it opens (safe for both local and `sftp://` URLs).
@MainActor
final class RecentFoldersMenu: NSObject, NSMenuDelegate {
    static let shared = RecentFoldersMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let folders = AppServices.shared?.history.recentFolders ?? []
        if folders.isEmpty {
            let empty = NSMenuItem(title: tr("No Recent Folders", "최근 사용한 폴더 없음", "没有最近使用的文件夹", "最近使ったフォルダーはありません"),
                                   action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        for url in folders {
            let entry = ClosureMenuItem(title: TabState.quickName(of: url)) {
                (NSApp.delegate as? AppDelegate)?.frontController?.open(url, disposition: .current)
            }
            entry.toolTip = LocationURL.abbreviated(url)
            if let remote = LocationURL.sftpPath(from: url) {
                entry.image = ServerIconRenderer.icon(for: remote.alias, size: 16)
            } else {
                let icon = NSWorkspace.shared.icon(for: .folder)
                icon.size = NSSize(width: 16, height: 16)
                entry.image = icon
            }
            menu.addItem(entry)
        }
    }
}

/// Workspaces menu (toolbar and Panes menu): save, open by name, manage.
@MainActor
final class WorkspaceMenu: NSObject, NSMenuDelegate {
    private static let shared = WorkspaceMenu()

    static func make() -> NSMenu {
        let menu = NSMenu(title: uiText("Workspaces"))
        menu.delegate = shared
        shared.menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(NSMenuItem(title: tr("Save Workspace…", "작업 구성 저장…", "保存工作区…", "ワークスペースを保存…"),
                                action: #selector(WindowCommands.saveWorkspace(_:)), keyEquivalent: ""))
        let saved = SessionCoordinator.shared?.workspaces.workspaces ?? []
        if !saved.isEmpty {
            menu.addItem(.separator())
            for workspace in saved {
                let entry = NSMenuItem(title: workspace.name, action: #selector(WindowCommands.openWorkspace(_:)), keyEquivalent: "")
                entry.representedObject = workspace.name
                menu.addItem(entry)
            }
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: tr("Manage Workspaces…", "작업 구성 관리…", "管理工作区…", "ワークスペースを管理…"),
                                action: #selector(WindowCommands.manageWorkspaces(_:)), keyEquivalent: ""))
    }
}
