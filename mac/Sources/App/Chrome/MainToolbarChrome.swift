import AppKit

/// Snapshot driving `MainToolbarView` (matching Windows `MainForm.cs` `BuildToolbar`).
struct MainToolbarState: Equatable {
    var isPinned: Bool = true
    var showSidebar: Bool = true
    var showFolderTree: Bool = true
    var showPreview: Bool = false
    var activeLayout: PaneLayoutPreset = .one
    var visiblePaneCount: Int = 1
    var canUndoClose: Bool = false
    var canRedoClose: Bool = false
    var canCloseTab: Bool = true
}

@MainActor
protocol MainToolbarViewDelegate: AnyObject {
    func mainToolbar(_ toolbar: MainToolbarView, didTogglePin pinned: Bool)
    func mainToolbarDidToggleSidebar(_ toolbar: MainToolbarView)
    func mainToolbarDidToggleFolderTree(_ toolbar: MainToolbarView)
    func mainToolbarDidTogglePreview(_ toolbar: MainToolbarView)
    func mainToolbar(_ toolbar: MainToolbarView, didSelectLayout preset: PaneLayoutPreset)
    func mainToolbarDidRequestEqualizePanes(_ toolbar: MainToolbarView)
    func mainToolbarWorkspacesMenu(_ toolbar: MainToolbarView) -> NSMenu?
    func mainToolbarDidRequestUndoClose(_ toolbar: MainToolbarView)
    func mainToolbarDidRequestRedoClose(_ toolbar: MainToolbarView)
    func mainToolbar(_ toolbar: MainToolbarView, didSelectTheme themeID: String)
    func mainToolbar(_ toolbar: MainToolbarView, didSelectCustomColors pair: CustomColorPair)
    func mainToolbarDidRequestCustomColors(_ toolbar: MainToolbarView)
    func mainToolbar(_ toolbar: MainToolbarView, didSelectLanguage language: AppLanguage)
    func mainToolbarDidRequestCloseTab(_ toolbar: MainToolbarView)
    func mainToolbarDidRequestShortcutHelp(_ toolbar: MainToolbarView)
    func mainToolbarDidRequestForgetVisits(_ toolbar: MainToolbarView)
    func mainToolbarDidRequestNewWindow(_ toolbar: MainToolbarView)
    func mainToolbarDidRequestOpenSettings(_ toolbar: MainToolbarView)
    func mainToolbarDidRequestQuit(_ toolbar: MainToolbarView)
    func mainToolbar(_ toolbar: MainToolbarView, didChangeOverlayVisibility visible: Bool)
}

extension MainToolbarViewDelegate {
    func mainToolbar(_ toolbar: MainToolbarView, didTogglePin pinned: Bool) {
        SettingsStore.shared.update { $0.pinToolbar = pinned }
    }
    func mainToolbarDidToggleSidebar(_ toolbar: MainToolbarView) {
        SettingsStore.shared.update { $0.showSidebar.toggle() }
    }
    func mainToolbarDidToggleFolderTree(_ toolbar: MainToolbarView) {
        SettingsStore.shared.update { $0.showFolderTree.toggle() }
    }
    func mainToolbarDidTogglePreview(_ toolbar: MainToolbarView) {
        SettingsStore.shared.update { $0.showPreview.toggle() }
    }
    func mainToolbar(_ toolbar: MainToolbarView, didSelectLayout preset: PaneLayoutPreset) {}
    func mainToolbarDidRequestEqualizePanes(_ toolbar: MainToolbarView) {
        NSApp.sendAction(#selector(WindowCommands.equalizePanes(_:)), to: nil, from: toolbar)
    }
    func mainToolbarWorkspacesMenu(_ toolbar: MainToolbarView) -> NSMenu? { nil }
    func mainToolbarDidRequestUndoClose(_ toolbar: MainToolbarView) {
        NSApp.sendAction(#selector(WindowCommands.reopenClosedTab(_:)), to: nil, from: toolbar)
    }
    func mainToolbarDidRequestRedoClose(_ toolbar: MainToolbarView) {
        NSApp.sendAction(#selector(WindowCommands.redoClosedTab(_:)), to: nil, from: toolbar)
    }
    func mainToolbar(_ toolbar: MainToolbarView, didSelectTheme themeID: String) {
        SettingsStore.shared.update { $0.themeID = themeID }
    }
    func mainToolbar(_ toolbar: MainToolbarView, didSelectCustomColors pair: CustomColorPair) {
        guard let bg = RGBColor(hex: pair.background), let ac = RGBColor(hex: pair.accent) else { return }
        SettingsStore.shared.update {
            $0.customBackgroundHex = bg.hexString
            $0.customAccentHex = ac.hexString
            $0.recentCustomColors = CustomColorPair.remember($0.recentCustomColors, background: bg, accent: ac)
            $0.themeID = ThemeCatalog.customID
        }
    }
    func mainToolbarDidRequestCustomColors(_ toolbar: MainToolbarView) {
        if let window = toolbar.window { UIHooks.presentCustomColors?(window) }
    }
    func mainToolbar(_ toolbar: MainToolbarView, didSelectLanguage language: AppLanguage) {
        SettingsStore.shared.update { $0.language = language }
    }
    func mainToolbarDidRequestCloseTab(_ toolbar: MainToolbarView) {
        NSApp.sendAction(#selector(PaneCommands.closeTab(_:)), to: nil, from: toolbar)
    }
    func mainToolbarDidRequestShortcutHelp(_ toolbar: MainToolbarView) {
        NSApp.sendAction(#selector(AppCommands.showShortcutHelp(_:)), to: nil, from: toolbar)
    }
    func mainToolbarDidRequestForgetVisits(_ toolbar: MainToolbarView) {
        let services: AppServices? = AppServices.shared
        services?.history.forgetAll()
    }
    func mainToolbarDidRequestNewWindow(_ toolbar: MainToolbarView) {
        NSApp.sendAction(#selector(AppCommands.newWindow(_:)), to: nil, from: toolbar)
    }
    func mainToolbarDidRequestOpenSettings(_ toolbar: MainToolbarView) {
        NSApp.sendAction(#selector(AppCommands.showSettings(_:)), to: nil, from: toolbar)
    }
    func mainToolbarDidRequestQuit(_ toolbar: MainToolbarView) {
        NSApp.terminate(toolbar)
    }
    func mainToolbar(_ toolbar: MainToolbarView, didChangeOverlayVisibility visible: Bool) {}
}

/// Windows-parity global toolbar bar (`MainForm.cs` `BuildToolbar`) with grouped rounded pill runs
/// (`Surface` on `Canvas`, 1px `Border`, hover/pressed/selected states) and Pin/Unpin auto-hide (`pinToolbar`):
/// - Left:
///   - Run 1: `[Pin]`, `[Sidebar]`, `[Folder tree]`, `[Preview]`
///   - Run 2: `[1]`, `[2]`, `[3][▾ 4 variants: 2L/1R, 1L/2R, 2T/1B, 1T/2B]`, `[4]`
///   - Run 3: `[Equal size]`
///   - Run 4: `[Workspaces ▾]`
/// - Right:
///   - Run 5: `[Undo close]`, `[Redo close]`
///   - Run 6: `[⚙ Settings ▾]`, `[Theme ▾ (15 built-in w/ color dots + separators + recent custom swatches + Custom colors…)]`,
///            `[🌐 Language picker: 한국어 / English / 简体中文 / 日本語]`, `[Close tab]`, `[? Shortcuts (F1)]`.
@MainActor
final class MainToolbarView: NSView {
    static let barHeight: CGFloat = 38

    weak var delegate: MainToolbarViewDelegate?
    private(set) var state = MainToolbarState()

    // Left runs
    private let pinButton = ChromeStripButton(symbol: "pin.fill")
    private let sidebarButton = ChromeStripButton(symbol: "")
    private let folderTreeButton = ChromeStripButton(symbol: "")
    private let previewButton = ChromeStripButton(symbol: "")

    private let layout1Button = ChromeStripButton(symbol: "")
    private let layout2Button = ChromeStripButton(symbol: "")
    private let layout3Button = ChromeStripButton(symbol: "")
    private let layout3VariantButton = ChromeStripButton(symbol: "chevron.down")
    private let layout4Button = ChromeStripButton(symbol: "")

    private let equalizeButton = ChromeStripButton(symbol: "")
    private let workspacesButton = ChromeStripButton(symbol: "", showsDropDownArrow: true)
    private let overflowButton = ChromeStripButton(symbol: "chevron.right.2")

    // Right runs
    private let undoClose = CloseHistoryButtonView(clockwise: false)
    private let redoClose = CloseHistoryButtonView(clockwise: true)
    private let settingsButton = ChromeStripButton(symbol: "gearshape", showsDropDownArrow: true)
    private let themeButton = ChromeStripButton(symbol: "", showsDropDownArrow: true)
    private let languageButton = ChromeStripButton(symbol: "globe", showsDropDownArrow: true)
    private let closeTabButton = ChromeStripButton(symbol: "")
    private let helpButton = ChromeStripButton(symbol: "questionmark.circle")

    private var pillRunRects: [NSRect] = []
    private var overflowedItems: [() -> NSMenuItem] = []

    // Auto-hide state matching Windows `MainForm.cs` (350ms reveal hover, 120ms hide delay).
    private var pointerInsideToolbar = false
    private var pointerInsideTopEdge = false
    private var menuIsOpen = false
    private var overlayVisible = true
    private var revealTimer: Timer?
    private var hideTimer: Timer?
    private var tracking: NSTrackingArea?
    private var settingsObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let controls: [NSView] = [
            pinButton, sidebarButton, folderTreeButton, previewButton,
            layout1Button, layout2Button, layout3Button, layout3VariantButton, layout4Button,
            equalizeButton, workspacesButton, overflowButton,
            undoClose, redoClose, settingsButton, themeButton, languageButton, closeTabButton, helpButton
        ]
        for control in controls { addSubview(control) }

        pinButton.onPress = { [weak self] in
            guard let self else { return }
            let next = !self.state.isPinned
            self.state.isPinned = next
            self.updatePinVisual()
            self.delegate?.mainToolbar(self, didTogglePin: next)
            if !next {
                self.pointerInsideToolbar = true
                self.scheduleHideIfUnpinned()
            } else {
                self.cancelAutoHideTimers()
                self.setOverlayVisible(true)
            }
        }
        sidebarButton.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbarDidToggleSidebar(self) }
        folderTreeButton.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbarDidToggleFolderTree(self) }
        previewButton.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbarDidTogglePreview(self) }

        layout1Button.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: .one) }
        layout2Button.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: .two) }
        layout3Button.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: .threeTwoLeft) }
        layout3VariantButton.onPress = { [weak self] in self?.showThreePaneVariantsMenu() }
        layout4Button.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: .four) }

        equalizeButton.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbarDidRequestEqualizePanes(self) }
        workspacesButton.onPress = { [weak self] in self?.showWorkspacesMenu() }
        overflowButton.onPress = { [weak self] in self?.showOverflowMenu() }

        undoClose.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbarDidRequestUndoClose(self) }
        redoClose.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbarDidRequestRedoClose(self) }
        settingsButton.onPress = { [weak self] in self?.showSettingsMenu() }
        themeButton.onPress = { [weak self] in self?.showThemeMenu() }
        languageButton.onPress = { [weak self] in self?.showLanguageMenu() }
        closeTabButton.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbarDidRequestCloseTab(self) }
        helpButton.onPress = { [weak self] in guard let self else { return }; self.delegate?.mainToolbarDidRequestShortcutHelp(self) }

        overflowButton.isHidden = true
        setAccessibilityRole(.toolbar)
        setAccessibilityIdentifier(AccessibilityID.toolbar)
        setAccessibilityLabel(tr("Global toolbar", "전역 도구 모음", "全局工具栏", "グローバルツールバー"))

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFromSettings() }
        }
        syncFromSettings()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        revealTimer?.invalidate()
        hideTimer?.invalidate()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.barHeight) }

    // MARK: - State Updates

    func apply(_ newState: MainToolbarState) {
        state = newState
        updatePinVisual()
        sidebarButton.isChecked = newState.showSidebar
        folderTreeButton.isChecked = newState.showFolderTree
        previewButton.isChecked = newState.showPreview

        let count = newState.visiblePaneCount
        layout1Button.isChecked = count == 1
        layout2Button.isChecked = count == 2
        layout3Button.isChecked = count == 3
        layout4Button.isChecked = count == 4

        equalizeButton.isEnabled = count > 1
        undoClose.isEnabled = newState.canUndoClose
        redoClose.isEnabled = newState.canRedoClose
        closeTabButton.isEnabled = newState.canCloseTab

        refreshLocalization()
        needsLayout = true
        needsDisplay = true
    }

    private func syncFromSettings() {
        let s = SettingsStore.shared.settings
        state.isPinned = s.pinToolbar
        state.showSidebar = s.showSidebar
        state.showFolderTree = s.showFolderTree
        state.showPreview = s.showPreview
        apply(state)
    }

    private func updatePinVisual() {
        pinButton.isChecked = state.isPinned
        pinButton.symbol = state.isPinned ? "pin.fill" : "pin"
        let tip = MacShortcutText.adapt(uiText(state.isPinned
            ? "Unpin global toolbar (Ctrl+Shift+F11)"
            : "Pin global toolbar (Ctrl+Shift+F11)"))
        pinButton.toolTip = tip
        pinButton.setAccessibilityLabel(uiText(state.isPinned ? "Unpin global toolbar" : "Pin global toolbar"))
    }

    private func refreshLocalization() {
        let settings = SettingsStore.shared.settings
        updatePinVisual()

        sidebarButton.title = uiText("Sidebar")
        sidebarButton.toolTip = MacShortcutText.adapt(uiText("Show / hide quick access sidebar"))
        sidebarButton.setAccessibilityLabel(sidebarButton.title)

        folderTreeButton.title = uiText("Folder tree")
        folderTreeButton.toolTip = MacShortcutText.adapt(uiText("Show / hide folder tree (Ctrl+Shift+E)"))
        folderTreeButton.setAccessibilityLabel(folderTreeButton.title)

        previewButton.title = uiText("Preview")
        previewButton.toolTip = MacShortcutText.adapt(uiText("Show / hide preview pane (Alt+P)"))
        previewButton.setAccessibilityLabel(previewButton.title)

        layout1Button.title = uiText("1 pane")
        layout1Button.toolTip = MacShortcutText.adapt(uiText("Split into {0} panes (Ctrl+{0})", "1"))
        layout1Button.setAccessibilityLabel(layout1Button.title)

        layout2Button.title = uiText("{0} panes", "2")
        layout2Button.toolTip = MacShortcutText.adapt(uiText("Split into {0} panes (Ctrl+{0})", "2"))
        layout2Button.setAccessibilityLabel(layout2Button.title)

        layout3Button.title = uiText("{0} panes", "3")
        layout3Button.toolTip = MacShortcutText.adapt(uiText("Split into {0} panes (Ctrl+{0})", "3"))
        layout3Button.setAccessibilityLabel(layout3Button.title)

        layout3VariantButton.toolTip = MacShortcutText.adapt(uiText("Choose three-pane arrangement: left/right or top/bottom 2:1"))
        layout3VariantButton.setAccessibilityLabel(tr("Three pane arrangements", "영역 3개 배치", "三窗格布局", "3 ペイン配置"))

        layout4Button.title = uiText("{0} panes", "4")
        layout4Button.toolTip = MacShortcutText.adapt(uiText("Split into {0} panes (Ctrl+{0})", "4"))
        layout4Button.setAccessibilityLabel(layout4Button.title)

        equalizeButton.title = uiText("Equal size")
        equalizeButton.toolTip = MacShortcutText.adapt(uiText("Equalize pane sizes"))
        equalizeButton.setAccessibilityLabel(equalizeButton.title)

        workspacesButton.title = uiText("Workspaces")
        workspacesButton.toolTip = MacShortcutText.adapt(uiText("Save or open a named set of panes and tabs"))
        workspacesButton.setAccessibilityLabel(workspacesButton.title)

        undoClose.toolTip = MacShortcutText.adapt(uiText("Undo tab or pane close in any pane (Ctrl+Shift+T)"))
        undoClose.setAccessibilityLabel(tr("Undo close", "닫기 실행 취소", "撤销关闭", "閉じた操作を元に戻す"))

        redoClose.toolTip = MacShortcutText.adapt(uiText("Redo tab or pane close in any pane"))
        redoClose.setAccessibilityLabel(tr("Redo close", "닫기 다시 실행", "重做关闭", "閉じた操作をやり直す"))

        settingsButton.toolTip = MacShortcutText.adapt(uiText("Settings"))
        settingsButton.setAccessibilityLabel(uiText("Settings"))

        themeButton.title = ThemeCatalog.displayName(for: settings.themeID)
        themeButton.toolTip = MacShortcutText.adapt(uiText("Choose a color theme"))
        themeButton.setAccessibilityLabel(themeButton.title)

        let activeLang = Loc.resolvedLanguage
        languageButton.title = activeLang.nativeName
        languageButton.toolTip = MacShortcutText.adapt(uiText("Choose UI language"))
        languageButton.setAccessibilityLabel(uiText("Language"))

        closeTabButton.title = uiText("Close tab")
        closeTabButton.toolTip = MacShortcutText.adapt(uiText("Close current tab (Ctrl+W)"))
        closeTabButton.setAccessibilityLabel(closeTabButton.title)

        helpButton.toolTip = MacShortcutText.adapt(uiText("Show shortcuts and help (F1)"))
        helpButton.setAccessibilityLabel(uiText("Shortcuts"))

        for sub in subviews { sub.needsDisplay = true }
    }

    // MARK: - Pin / Unpin Auto-Hide State Machine (350ms Reveal / 120ms Hide)

    /// Notify from the host window's top edge / titlebar hover zone when unpinned.
    func handleTopEdgeHover(inside: Bool) {
        guard !state.isPinned else { return }
        pointerInsideTopEdge = inside
        if inside {
            hideTimer?.invalidate()
            hideTimer = nil
            if isHidden || !overlayVisible {
                revealTimer?.invalidate()
                let timer = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.state.isPinned, self.pointerInsideTopEdge else { return }
                        self.setOverlayVisible(true)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                revealTimer = timer
            }
        } else {
            revealTimer?.invalidate()
            revealTimer = nil
            scheduleHideIfUnpinned()
        }
    }

    func revealOverlay() {
        guard !state.isPinned else { return }
        cancelAutoHideTimers()
        setOverlayVisible(true)
    }

    func hideOverlayImmediately() {
        guard !state.isPinned else { return }
        cancelAutoHideTimers()
        pointerInsideToolbar = false
        pointerInsideTopEdge = false
        setOverlayVisible(false)
    }

    private func scheduleHideIfUnpinned() {
        guard !state.isPinned else { return }
        hideTimer?.invalidate()
        let timer = Timer(timeInterval: 0.12, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.state.isPinned, !self.pointerInsideToolbar,
                      !self.pointerInsideTopEdge, !self.menuIsOpen else { return }
                self.setOverlayVisible(false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }

    private func cancelAutoHideTimers() {
        revealTimer?.invalidate()
        revealTimer = nil
        hideTimer?.invalidate()
        hideTimer = nil
    }

    private func setOverlayVisible(_ visible: Bool) {
        if visible {
            if overlayVisible && !isHidden && alphaValue >= 1 { return }
            overlayVisible = true
            isHidden = false
            delegate?.mainToolbar(self, didChangeOverlayVisibility: true)
        } else {
            if !overlayVisible && isHidden { return }
            overlayVisible = false
            // Leave `isHidden` as false so the host window controller can animate `alphaValue = 0`
            // and hide the bar in its completion handler.
            if let delegate {
                delegate.mainToolbar(self, didChangeOverlayVisibility: false)
            } else {
                isHidden = true
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        pointerInsideToolbar = true
        hideTimer?.invalidate()
        hideTimer = nil
        if !state.isPinned && !overlayVisible {
            setOverlayVisible(true)
        }
    }

    override func mouseExited(with event: NSEvent) {
        pointerInsideToolbar = false
        scheduleHideIfUnpinned()
    }

    // MARK: - Menus

    private func popUp(_ menu: NSMenu, from anchor: NSView) {
        menuIsOpen = true
        hideTimer?.invalidate()
        hideTimer = nil
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 3), in: anchor)
        menuIsOpen = false
        scheduleHideIfUnpinned()
    }

    private func showThreePaneVariantsMenu() {
        let menu = NSMenu()
        let variants: [(PaneLayoutPreset, String)] = [
            (.threeTwoLeft, "Two left, one right"),
            (.threeSideBySide, "One left, two right"),
            (.threeTwoTop, "Two above, one below"),
            (.threeStacked, "One above, two below")
        ]
        for (preset, key) in variants {
            let item = ChromeMenuItem(title: uiText(key)) { [weak self] in
                guard let self else { return }
                self.delegate?.mainToolbar(self, didSelectLayout: preset)
            }
            item.state = state.activeLayout == preset ? .on : .off
            item.image = Self.layoutGlyph(for: preset)
            menu.addItem(item)
        }
        popUp(menu, from: layout3VariantButton)
    }

    private func showWorkspacesMenu() {
        if let provided = delegate?.mainToolbarWorkspacesMenu(self) {
            popUp(provided, from: workspacesButton)
            return
        }
        let menu = NSMenu()
        let save = ChromeMenuItem(title: uiText("Save current workspace...")) { [weak self] in
            NSApp.sendAction(#selector(WindowCommands.saveWorkspace(_:)), to: nil, from: self)
        }
        menu.addItem(save)
        let manage = ChromeMenuItem(title: uiText("Manage...")) { [weak self] in
            NSApp.sendAction(#selector(WindowCommands.manageWorkspaces(_:)), to: nil, from: self)
        }
        menu.addItem(manage)
        popUp(menu, from: workspacesButton)
    }

    private func showThemeMenu() {
        let settings = SettingsStore.shared.settings
        let menu = NSMenu()

        // System appearance entry
        let systemItem = ChromeMenuItem(title: ThemeCatalog.displayName(for: ThemeCatalog.systemID)) { [weak self] in
            guard let self else { return }
            self.delegate?.mainToolbar(self, didSelectTheme: ThemeCatalog.systemID)
        }
        systemItem.state = settings.themeID == ThemeCatalog.systemID ? .on : .off
        systemItem.image = ServerIconRenderer.themeDot(for: ThemeCatalog.systemID)
        menu.addItem(systemItem)
        menu.addItem(.separator())

        // All 15 built-in Windows themes grouped by ThemeCatalog.menuSections with circular color dots.
        for (sectionIndex, section) in ThemeCatalog.menuSections.enumerated() {
            if sectionIndex > 0 { menu.addItem(.separator()) }
            for themeID in section {
                let item = ChromeMenuItem(title: ThemeCatalog.displayName(for: themeID)) { [weak self] in
                    guard let self else { return }
                    self.delegate?.mainToolbar(self, didSelectTheme: themeID)
                }
                item.state = settings.themeID == themeID ? .on : .off
                item.image = ServerIconRenderer.themeDot(for: themeID)
                menu.addItem(item)
            }
        }

        // Recent custom color swatches + "Custom colors…" dialog trigger.
        menu.addItem(.separator())
        var activeCustomListed = false
        for pair in settings.recentCustomColors {
            guard let bg = RGBColor(hex: pair.background), let ac = RGBColor(hex: pair.accent) else { continue }
            let isChecked = settings.themeID == ThemeCatalog.customID
                && settings.customBackgroundHex == pair.background
                && settings.customAccentHex == pair.accent
            if isChecked { activeCustomListed = true }
            let item = ChromeMenuItem(title: "\(pair.background) · \(pair.accent)") { [weak self] in
                guard let self else { return }
                self.delegate?.mainToolbar(self, didSelectCustomColors: pair)
            }
            item.state = isChecked ? .on : .off
            item.image = ServerIconRenderer.customColorSwatch(background: bg, accent: ac)
            menu.addItem(item)
        }

        let customItem = ChromeMenuItem(title: uiText("Custom colors…")) { [weak self] in
            guard let self else { return }
            self.delegate?.mainToolbarDidRequestCustomColors(self)
        }
        customItem.state = (settings.themeID == ThemeCatalog.customID && !activeCustomListed) ? .on : .off
        menu.addItem(customItem)

        popUp(menu, from: themeButton)
    }

    private func showLanguageMenu() {
        let menu = NSMenu()
        let active = Loc.resolvedLanguage
        let languages: [AppLanguage] = [.korean, .english, .chineseSimplified, .japanese]
        for lang in languages {
            let item = ChromeMenuItem(title: lang.nativeName) { [weak self] in
                guard let self else { return }
                self.delegate?.mainToolbar(self, didSelectLanguage: lang)
            }
            item.state = active == lang ? .on : .off
            menu.addItem(item)
        }
        popUp(menu, from: languageButton)
    }

    private func showSettingsMenu() {
        let settings = SettingsStore.shared.settings
        let menu = NSMenu()

        func toggleItem(_ key: String, checked: Bool, mutate: @escaping (inout AppSettings) -> Void) {
            let item = ChromeMenuItem(title: uiText(key)) {
                SettingsStore.shared.update(mutate)
            }
            item.state = checked ? .on : .off
            menu.addItem(item)
        }

        toggleItem("Keep running in the notification area when closed", checked: settings.keepRunningInMenuBar) {
            $0.keepRunningInMenuBar.toggle()
        }
        toggleItem("Confirm before closing a group", checked: settings.confirmCloseGroup) {
            $0.confirmCloseGroup.toggle()
        }
        toggleItem("Check for new versions", checked: settings.checkForUpdates) {
            $0.checkForUpdates.toggle()
        }
        toggleItem("Install automatically when Update is clicked", checked: settings.autoInstallUpdates) {
            $0.autoInstallUpdates.toggle()
        }

        // Font and text size submenu
        let fontSubmenu = NSMenu()
        let textSizes: [(TextSize, String)] = [
            (.small, "Small text"),
            (.medium, "Normal text"),
            (.large, "Large text")
        ]
        for (size, labelKey) in textSizes {
            let item = ChromeMenuItem(title: uiText(labelKey)) {
                SettingsStore.shared.update { $0.textSize = size }
            }
            item.state = settings.textSize == size ? .on : .off
            fontSubmenu.addItem(item)
        }
        fontSubmenu.addItem(.separator())
        let systemFontItem = ChromeMenuItem(title: uiText("System")) {
            SettingsStore.shared.update { $0.fontFamily = nil }
        }
        systemFontItem.state = settings.fontFamily == nil ? .on : .off
        fontSubmenu.addItem(systemFontItem)
        let installedFamilies = Set(NSFontManager.shared.availableFontFamilies)
        let candidates = ["Apple SD Gothic Neo", "Pretendard", "Noto Sans KR", "SF Pro Text", "Helvetica Neue", "Menlo"]
        for family in candidates where installedFamilies.contains(family) {
            let item = ChromeMenuItem(title: family) {
                SettingsStore.shared.update { $0.fontFamily = family }
            }
            item.state = settings.fontFamily == family ? .on : .off
            fontSubmenu.addItem(item)
        }
        let fontMenuItem = NSMenuItem(title: uiText("Font and text size"), action: nil, keyEquivalent: "")
        fontMenuItem.submenu = fontSubmenu
        menu.addItem(fontMenuItem)

        menu.addItem(ChromeMenuItem(title: uiText("Forget frequently opened folders")) { [weak self] in
            guard let self else { return }
            self.delegate?.mainToolbarDidRequestForgetVisits(self)
        })

        menu.addItem(.separator())
        menu.addItem(ChromeMenuItem(title: uiText("Settings…"), keyEquivalent: ",") { [weak self] in
            guard let self else { return }
            self.delegate?.mainToolbarDidRequestOpenSettings(self)
        })
        menu.addItem(ChromeMenuItem(title: uiText("New window"), keyEquivalent: "n") { [weak self] in
            guard let self else { return }
            self.delegate?.mainToolbarDidRequestNewWindow(self)
        })
        menu.addItem(ChromeMenuItem(title: uiText("Exit"), keyEquivalent: "q") { [weak self] in
            guard let self else { return }
            self.delegate?.mainToolbarDidRequestQuit(self)
        })

        popUp(menu, from: settingsButton)
    }

    private func showOverflowMenu() {
        let menu = NSMenu()
        for builder in overflowedItems { menu.addItem(builder()) }
        popUp(menu, from: overflowButton)
    }

    // MARK: - Layout (Grouped Rounded Pill Runs)

    override func layout() {
        super.layout()
        let h: CGFloat = 26
        let y: CGFloat = floor((bounds.height - h) / 2)
        let padX: CGFloat = 10
        let groupGap: CGFloat = 8

        pillRunRects = []
        overflowedItems = []

        // 1. Lay out RIGHT-ALIGNED runs from right to left so they stay pinned cleanly.
        var rightX = bounds.width - padX

        // Right Run 6: [⚙ Settings ▾] [Theme ▾] [🌐 Language ▾] [Close tab] [?]
        let helpW: CGFloat = 28
        let closeW = closeTabButton.preferredWidth(minWidth: 56)
        let langW = languageButton.preferredWidth(minWidth: 88)
        let themeW = themeButton.preferredWidth(minWidth: 74)
        let settingsW: CGFloat = 34

        helpButton.frame = NSRect(x: rightX - helpW, y: y, width: helpW, height: h)
        rightX -= helpW
        closeTabButton.frame = NSRect(x: rightX - closeW, y: y, width: closeW, height: h)
        rightX -= closeW
        languageButton.frame = NSRect(x: rightX - langW, y: y, width: langW, height: h)
        rightX -= langW
        themeButton.frame = NSRect(x: rightX - themeW, y: y, width: themeW, height: h)
        rightX -= themeW
        settingsButton.frame = NSRect(x: rightX - settingsW, y: y, width: settingsW, height: h)
        rightX -= settingsW
        let run6Rect = NSRect(x: settingsButton.frame.minX, y: y, width: helpButton.frame.maxX - settingsButton.frame.minX, height: h)
        pillRunRects.append(run6Rect)

        rightX -= groupGap

        // Right Run 5: [Undo close] [Redo close]
        let histW: CGFloat = 26
        redoClose.frame = NSRect(x: rightX - histW, y: y, width: histW, height: h)
        rightX -= histW
        undoClose.frame = NSRect(x: rightX - histW, y: y, width: histW, height: h)
        rightX -= histW
        let run5Rect = NSRect(x: undoClose.frame.minX, y: y, width: redoClose.frame.maxX - undoClose.frame.minX, height: h)
        pillRunRects.append(run5Rect)

        let leftLimit = max(padX, rightX - groupGap)

        // 2. Lay out LEFT-ALIGNED pill runs left to right; overflow gracefully if window narrows.
        var x = padX

        struct RunSpec {
            let buttons: [(ChromeStripButton, CGFloat, () -> NSMenuItem)]
        }

        let runs: [RunSpec] = [
            RunSpec(buttons: [
                (pinButton, 28, { [weak self] in
                    let item = ChromeMenuItem(title: uiText(self?.state.isPinned == true ? "Unpin global toolbar" : "Pin global toolbar")) {
                        guard let self else { return }
                        self.delegate?.mainToolbar(self, didTogglePin: !self.state.isPinned)
                    }
                    return item
                }),
                (sidebarButton, sidebarButton.preferredWidth(minWidth: 52), { [weak self] in
                    let item = ChromeMenuItem(title: uiText("Sidebar")) { guard let self else { return }; self.delegate?.mainToolbarDidToggleSidebar(self) }
                    item.state = self?.state.showSidebar == true ? .on : .off
                    return item
                }),
                (folderTreeButton, folderTreeButton.preferredWidth(minWidth: 64), { [weak self] in
                    let item = ChromeMenuItem(title: uiText("Folder tree")) { guard let self else { return }; self.delegate?.mainToolbarDidToggleFolderTree(self) }
                    item.state = self?.state.showFolderTree == true ? .on : .off
                    return item
                }),
                (previewButton, previewButton.preferredWidth(minWidth: 54), { [weak self] in
                    let item = ChromeMenuItem(title: uiText("Preview")) { guard let self else { return }; self.delegate?.mainToolbarDidTogglePreview(self) }
                    item.state = self?.state.showPreview == true ? .on : .off
                    return item
                })
            ]),
            RunSpec(buttons: [
                (layout1Button, layout1Button.preferredWidth(minWidth: 44), { [weak self] in
                    let item = ChromeMenuItem(title: uiText("1 pane")) { guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: .one) }
                    item.state = self?.state.visiblePaneCount == 1 ? .on : .off
                    return item
                }),
                (layout2Button, layout2Button.preferredWidth(minWidth: 46), { [weak self] in
                    let item = ChromeMenuItem(title: uiText("{0} panes", "2")) { guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: .two) }
                    item.state = self?.state.visiblePaneCount == 2 ? .on : .off
                    return item
                }),
                (layout3Button, layout3Button.preferredWidth(minWidth: 46), { [weak self] in
                    let item = ChromeMenuItem(title: uiText("{0} panes", "3")) { guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: .threeTwoLeft) }
                    item.state = self?.state.visiblePaneCount == 3 ? .on : .off
                    return item
                }),
                (layout3VariantButton, 20, { [weak self] in
                    let sub = NSMenu()
                    for (preset, key) in [(PaneLayoutPreset.threeTwoLeft, "Two left, one right"), (.threeSideBySide, "One left, two right"), (.threeTwoTop, "Two above, one below"), (.threeStacked, "One above, two below")] {
                        let i = ChromeMenuItem(title: uiText(key)) { guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: preset) }
                        i.state = self?.state.activeLayout == preset ? .on : .off
                        sub.addItem(i)
                    }
                    let parent = NSMenuItem(title: uiText("{0} panes", "3"), action: nil, keyEquivalent: "")
                    parent.submenu = sub
                    return parent
                }),
                (layout4Button, layout4Button.preferredWidth(minWidth: 46), { [weak self] in
                    let item = ChromeMenuItem(title: uiText("{0} panes", "4")) { guard let self else { return }; self.delegate?.mainToolbar(self, didSelectLayout: .four) }
                    item.state = self?.state.visiblePaneCount == 4 ? .on : .off
                    return item
                })
            ]),
            RunSpec(buttons: [
                (equalizeButton, equalizeButton.preferredWidth(minWidth: 64), { [weak self] in
                    let item = ChromeMenuItem(title: uiText("Equal size")) { guard let self else { return }; self.delegate?.mainToolbarDidRequestEqualizePanes(self) }
                    item.isEnabled = (self?.state.visiblePaneCount ?? 1) > 1
                    return item
                })
            ]),
            RunSpec(buttons: [
                (workspacesButton, workspacesButton.preferredWidth(minWidth: 78), { [weak self] in
                    let item = NSMenuItem(title: uiText("Workspaces"), action: nil, keyEquivalent: "")
                    if let self {
                        item.submenu = self.delegate?.mainToolbarWorkspacesMenu(self)
                    }
                    return item
                })
            ])
        ]

        let overflowReserve: CGFloat = 26
        var hasOverflowed = false

        for run in runs {
            let runStartX = x
            var runEndX = x
            var visibleInRun = 0
            for (button, width, overflowBuilder) in run.buttons {
                if !hasOverflowed && x + width <= leftLimit - (run.buttons.last?.0 === button && runs.last?.buttons.last?.0 === button ? 0 : overflowReserve) {
                    button.isHidden = false
                    button.frame = NSRect(x: x, y: y, width: width, height: h)
                    x += width
                    runEndX = x
                    visibleInRun += 1
                } else {
                    hasOverflowed = true
                    button.isHidden = true
                    overflowedItems.append(overflowBuilder)
                }
            }
            if visibleInRun > 0 {
                pillRunRects.append(NSRect(x: runStartX, y: y, width: runEndX - runStartX, height: h))
                x += groupGap
            }
        }

        if !overflowedItems.isEmpty && leftLimit >= padX + 24 {
            overflowButton.isHidden = false
            let ow: CGFloat = 24
            let ox = min(x, max(padX, leftLimit - ow))
            overflowButton.frame = NSRect(x: ox, y: y, width: ow, height: h)
            pillRunRects.append(overflowButton.frame)
        } else {
            overflowButton.isHidden = true
        }
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Palette.canvas.setFill()
        bounds.intersection(dirtyRect).fill()

        for rect in pillRunRects where rect.width > 4 {
            ChromeStyle.drawPillRun(in: rect)
        }

        // Bottom hairline separating global toolbar from workspace.
        Palette.border.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }

    /// Standalone miniature layout icon matching `LayoutGlyph` so `App/Chrome` compiles without `App/Main`.
    private static func layoutGlyph(for preset: PaneLayoutPreset) -> NSImage {
        let size = NSSize(width: 18, height: 14)
        let image = NSImage(size: size, flipped: true) { rect in
            let frame = rect.insetBy(dx: 1.5, dy: 1.5)
            NSColor.black.setStroke()
            let outline = NSBezierPath(roundedRect: frame, xRadius: 2, yRadius: 2)
            outline.lineWidth = 1.2
            outline.stroke()
            let path = NSBezierPath()
            path.lineWidth = 1.2
            func v(_ x: CGFloat, _ y0: CGFloat = frame.minY, _ y1: CGFloat = frame.maxY) {
                path.move(to: NSPoint(x: x, y: y0)); path.line(to: NSPoint(x: x, y: y1))
            }
            func h(_ y: CGFloat, _ x0: CGFloat = frame.minX, _ x1: CGFloat = frame.maxX) {
                path.move(to: NSPoint(x: x0, y: y)); path.line(to: NSPoint(x: x1, y: y))
            }
            switch preset {
            case .one: break
            case .two: v(frame.midX)
            case .twoStacked: h(frame.midY)
            case .threeSideBySide: v(frame.midX); h(frame.midY, frame.midX)
            case .threeTwoLeft: v(frame.midX); h(frame.midY, frame.minX, frame.midX)
            case .threeStacked: h(frame.midY); v(frame.midX, frame.midY)
            case .threeTwoTop: h(frame.midY); v(frame.midX, frame.minY, frame.midY)
            case .threeColumns: v(frame.minX + frame.width / 3); v(frame.minX + frame.width * 2 / 3)
            case .four: v(frame.midX); h(frame.midY)
            }
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
