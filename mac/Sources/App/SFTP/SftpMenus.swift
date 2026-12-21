import AppKit

// All-servers popup menu (`⌘K` / `Ctrl+K`) and single-profile sidebar submenu
// matching Windows `MainForm.Servers.cs` (`ShowServers`) 1:1.

@MainActor
struct SftpMenuContext {
    weak var window: NSWindow?
    weak var workspace: (any SftpWorkspaceProviding)?
    /// Currently active remote browser in the active pane, if any (for "Include current folder in search").
    var activeBrowserLocation: SftpPath?
    var activeBrowserCanTransfer: Bool = false
    var activeBrowserInTrash: Bool = false
    /// Opens a newly connected/selected server in a new tab at its root path.
    var onOpenInNewTab: ((SftpProfile, String) -> Void)?
    /// Focuses the address bar with `alias:` for scoped server search.
    var onSearchServer: ((String) -> Void)?

    init(
        window: NSWindow?,
        workspace: (any SftpWorkspaceProviding)? = nil,
        activeBrowserLocation: SftpPath? = nil,
        activeBrowserCanTransfer: Bool = false,
        activeBrowserInTrash: Bool = false,
        onOpenInNewTab: ((SftpProfile, String) -> Void)? = nil,
        onSearchServer: ((String) -> Void)? = nil
    ) {
        self.window = window
        self.workspace = workspace ?? AppServices.shared?.sftp
        self.activeBrowserLocation = activeBrowserLocation
        self.activeBrowserCanTransfer = activeBrowserCanTransfer
        self.activeBrowserInTrash = activeBrowserInTrash
        self.onOpenInNewTab = onOpenInNewTab
        self.onSearchServer = onSearchServer
    }
}

@MainActor
enum SftpMenus {
    /// Localized status label matching Windows `ConnectionLabel`.
    static func connectionLabel(for state: SftpConnectionState) -> String {
        switch state {
        case .connecting: return uiText("Connecting...")
        case .connected: return uiText("Connected")
        case .expired: return uiText("Connection expired")
        case .disconnected, .error: return uiText("Not connected")
        }
    }

    /// Presents the `⌘K` all-servers menu anchored at `point` in `view`, matching Windows `ShowServers`:
    /// - Shows an error alert if `workspace.profileError` is set.
    /// - Opens the Add Server sheet directly if no profiles exist.
    /// - Otherwise pops up the sorted A–Z menu with per-profile submenus and bottom `Add server...`.
    static func showAllServersMenu(context: SftpMenuContext, relativeTo view: NSView, at point: NSPoint? = nil) {
        guard let workspace = context.workspace else { return }
        if let problem = workspace.profileError {
            SftpSheetTheme.showAlert(
                title: uiText("SFTP servers"),
                message: problem,
                style: .critical,
                in: context.window
            )
            return
        }
        if workspace.profiles.isEmpty {
            openAddServer(context: context)
            return
        }
        let menu = buildAllServersMenu(context: context)
        let anchor = point ?? NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY : 0)
        menu.popUp(positioning: nil, at: anchor, in: view)
    }

    /// Builds the sorted A–Z all-servers popup menu (`⌘K` / sidebar `Servers ···`).
    static func buildAllServersMenu(context: SftpMenuContext) -> NSMenu {
        let menu = NSMenu(title: uiText("SFTP servers"))
        menu.autoenablesItems = false
        guard let workspace = context.workspace else { return menu }

        let sorted = workspace.profiles.sorted {
            $0.alias.localizedCaseInsensitiveCompare($1.alias) == .orderedAscending
        }

        for profile in sorted {
            let state = workspace.connectionState(for: profile.alias)
            let stateText = connectionLabel(for: state)
            let title = "\(profile.alias)   ·   \(stateText)"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.image = SftpIconArt.serverBadgeImage(for: profile.alias, size: 16)
            item.toolTip = "\(profile.user)@\(profile.host):\(profile.port)"
            item.isEnabled = state != .connecting
            item.submenu = buildProfileSubmenu(for: profile, context: context)
            menu.addItem(item)
        }

        if !sorted.isEmpty {
            menu.addItem(.separator())
        }

        menu.addItem(makeActionItem(title: uiText("Add server...")) {
            openAddServer(context: context)
        })
        return menu
    }

    /// Builds the single-profile submenu (used inside the all-servers menu and for right-clicking
    /// a single server row in the sidebar).
    static func buildProfileSubmenu(for profile: SftpProfile, context: SftpMenuContext) -> NSMenu {
        let menu = NSMenu(title: profile.alias)
        menu.autoenablesItems = false
        guard let workspace = context.workspace else { return menu }

        let state = workspace.connectionState(for: profile.alias)
        let isConnected = state.isConnected

        let openTitle = uiText(isConnected ? "Open in new tab" : "Connect in new tab")
        menu.addItem(makeActionItem(title: openTitle, enabled: state != .connecting) {
            Task { @MainActor in
                await connectAndOpenNewTab(profile: profile, context: context)
            }
        })

        if isConnected {
            if profile.indexEnabled {
                menu.addItem(makeActionItem(title: uiText("Search on {0}", profile.alias)) {
                    context.onSearchServer?(profile.alias)
                })
                menu.addItem(makeActionItem(title: uiText("Refresh search index")) {
                    workspace.refreshCatalog(alias: profile.alias)
                })
            }

            if context.activeBrowserCanTransfer,
               !context.activeBrowserInTrash,
               let activeLoc = context.activeBrowserLocation,
               activeLoc.alias.caseInsensitiveCompare(profile.alias) == .orderedSame,
               !workspace.isPathInSearchScope(alias: profile.alias, path: activeLoc.path) {
                let includeTitle = uiText(
                    activeLoc.path == "/" ? "Include entire server in search" : "Include current folder in search"
                )
                let includeItem = makeActionItem(title: includeTitle) {
                    do {
                        try workspace.includeFolderInSearch(alias: profile.alias, path: activeLoc.path)
                    } catch {
                        SftpSheetTheme.showAlert(
                            title: uiText("SFTP servers"),
                            message: uiText("Check search folders in server settings (Ctrl+K)."),
                            style: .warning,
                            in: context.window
                        )
                    }
                }
                includeItem.toolTip = uiText("Index names and paths on this PC: {0}", activeLoc.path)
                menu.addItem(includeItem)
            }

            menu.addItem(makeActionItem(title: uiText("Disconnect server")) {
                workspace.disconnect(alias: profile.alias, forgetIndex: false)
            })
        }

        menu.addItem(.separator())

        menu.addItem(makeActionItem(title: uiText("Edit server...")) {
            guard let window = context.window else { return }
            SftpProfileSheetController.presentAndSave(
                editing: profile,
                workspace: workspace,
                in: window,
                onOpenNewTab: { saved in
                    let root = workspace.rootPath(for: saved.alias) ?? (saved.startPath == "." ? "/" : saved.startPath)
                    context.onOpenInNewTab?(saved, root)
                }
            )
        })

        menu.addItem(makeActionItem(title: uiText("Remove server...")) {
            confirmRemoveServer(profile: profile, context: context)
        })

        return menu
    }

    /// Presents the single-profile menu directly on right-click in the sidebar.
    static func showSingleServerMenu(for profile: SftpProfile, context: SftpMenuContext, relativeTo view: NSView, at point: NSPoint) {
        let menu = buildProfileSubmenu(for: profile, context: context)
        menu.popUp(positioning: nil, at: point, in: view)
    }

    // MARK: - Internal Helpers

    private static func openAddServer(context: SftpMenuContext) {
        guard let window = context.window, let workspace = context.workspace else { return }
        SftpProfileSheetController.presentAndSave(
            editing: nil,
            workspace: workspace,
            in: window,
            onOpenNewTab: { saved in
                let root = workspace.rootPath(for: saved.alias) ?? (saved.startPath == "." ? "/" : saved.startPath)
                context.onOpenInNewTab?(saved, root)
            }
        )
    }

    private static func connectAndOpenNewTab(profile: SftpProfile, context: SftpMenuContext) async {
        guard let workspace = context.workspace else { return }
        if !workspace.connectionState(for: profile.alias).isConnected {
            let ok = await SftpUIConnectionFlow.connect(alias: profile.alias, workspace: workspace, in: context.window)
            guard ok else { return }
        }
        let root = workspace.rootPath(for: profile.alias) ?? (profile.startPath == "." ? "/" : profile.startPath)
        context.onOpenInNewTab?(profile, root)
    }

    private static func confirmRemoveServer(profile: SftpProfile, context: SftpMenuContext) {
        guard let workspace = context.workspace else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = uiText("Remove server...")
        alert.informativeText = uiText("Remove {0} and its local search index? Server files will not change.", profile.alias)
        let cancelBtn = alert.addButton(withTitle: uiText("Cancel"))
        let removeBtn = alert.addButton(withTitle: uiText("Delete"))
        cancelBtn.keyEquivalent = "\r"
        removeBtn.keyEquivalent = ""

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertSecondButtonReturn else { return }
            do {
                try workspace.remove(alias: profile.alias)
                workspace.disconnect(alias: profile.alias, forgetIndex: true)
            } catch {
                SftpSheetTheme.showAlert(
                    title: uiText("SFTP servers"),
                    message: error.localizedDescription,
                    style: .critical,
                    in: context.window
                )
            }
        }

        if let window = context.window {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    private static func makeActionItem(title: String, enabled: Bool = true, action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let target = SftpMenuActionTarget(action)
        let item = NSMenuItem(title: title, action: #selector(SftpMenuActionTarget.invoke(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target // Keeps target alive for the lifetime of the menu item.
        item.isEnabled = enabled
        return item
    }
}

@MainActor
private final class SftpMenuActionTarget: NSObject {
    private let handler: @MainActor () -> Void
    init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
    @objc func invoke(_ sender: Any?) { handler() }
}
