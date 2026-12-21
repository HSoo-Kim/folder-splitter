import AppKit

/// Section 2 of the Windows-parity Sidebar (`MainForm.Servers.cs`):
/// - Header: `Servers   ···` (all-servers popup menu) + `+  Add server...` (or `+  Connect to server...` when 0 profiles)
/// - Up to 2 inline server profile rows with colored server badge icon, alias, and live connection state
/// - Left-click connects/opens in active pane (`⌘`/middle-click new tab), right-click opens single-profile submenu
/// - Dropping local files onto a connected server row triggers upload via `UIHooks.presentSftpTransfer` / `FileDrop`
@MainActor final class SidebarServersSectionView: NSView {
    var onOpenServer: ((SftpProfile, OpenDisposition) -> Void)?
    var onShowServersMenu: ((SftpProfile?, NSView) -> Void)?
    var onProfileMenu: ((SftpProfile) -> NSMenu?)?
    var onSearchServer: ((String) -> Void)?
    var onTransferToServer: ((SftpProfile, [URL]) -> Void)?

    private let stack = NSStackView()
    private var rowViews: [SidebarServerProfileRowView] = []
    private var heightConstraint: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityIdentifier(AccessibilityID.sidebarServers)
        setAccessibilityLabel(uiText("SFTP servers"))

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        heightConstraint = heightAnchor.constraint(equalToConstant: 28)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            heightConstraint
        ])

        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func reload() {
        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        rowViews.removeAll()

        layer?.backgroundColor = Palette.sidebar.cgColor
        let sftp = AppServices.shared?.sftp
        let profiles = sftp?.profiles ?? []
        let rowHeight: CGFloat = 28

        if profiles.isEmpty {
            let connectButton = SidebarQuietButton(
                title: uiText("+  Connect to server..."),
                color: Palette.accent,
                font: Typography.list(SettingsStore.shared.settings.textSize),
                alignment: .left
            )
            connectButton.toolTip = "\(uiText("SFTP servers")) (⌘K)"
            connectButton.setAccessibilityLabel(uiText("SFTP servers"))
            connectButton.onClick = { [weak self] _ in
                self?.handleConnectOrAllServers(anchor: connectButton)
            }
            connectButton.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
            stack.addArrangedSubview(connectButton)
            connectButton.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            heightConstraint.constant = rowHeight + 4
            return
        }

        // Header row: `Servers   ···` on left + `+  Add server...` on right
        let headerRow = NSView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true

        let serversMenuButton = SidebarQuietButton(
            title: uiText("Servers   ···"),
            color: Palette.muted,
            font: Typography.sectionHeader,
            alignment: .left
        )
        serversMenuButton.toolTip = "\(uiText("SFTP servers")) (⌘K)"
        serversMenuButton.setAccessibilityLabel(uiText("SFTP servers"))
        serversMenuButton.onClick = { [weak self] _ in
            self?.presentServersMenu(single: nil, anchor: serversMenuButton)
        }
        serversMenuButton.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addSubview(serversMenuButton)

        if sftp?.profileError == nil {
            let addButton = SidebarQuietButton(
                title: "+ " + uiText("Add server..."),
                color: Palette.accent,
                font: NSFont.systemFont(ofSize: 11, weight: .medium),
                alignment: .right
            )
            addButton.toolTip = uiText("Add server...")
            addButton.setAccessibilityLabel(uiText("Add server..."))
            addButton.onClick = { [weak self] _ in self?.presentProfileEditor(nil) }
            addButton.translatesAutoresizingMaskIntoConstraints = false
            headerRow.addSubview(addButton)

            NSLayoutConstraint.activate([
                serversMenuButton.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: 6),
                serversMenuButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
                serversMenuButton.heightAnchor.constraint(equalToConstant: rowHeight),

                addButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: -6),
                addButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
                addButton.heightAnchor.constraint(equalToConstant: rowHeight),
                serversMenuButton.trailingAnchor.constraint(lessThanOrEqualTo: addButton.leadingAnchor, constant: -4)
            ])
        } else {
            NSLayoutConstraint.activate([
                serversMenuButton.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: 6),
                serversMenuButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: -6),
                serversMenuButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
                serversMenuButton.heightAnchor.constraint(equalToConstant: rowHeight)
            ])
        }

        stack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Up to 2 profiles inline (exact Windows MainForm.Servers.cs parity)
        let visibleProfiles = Array(profiles.prefix(2))
        for profile in visibleProfiles {
            let state = sftp?.connectionState(for: profile.alias) ?? .disconnected
            let rowView = SidebarServerProfileRowView(profile: profile, state: state)
            rowView.onOpen = { [weak self] newTab, activate in
                self?.openServer(profile, disposition: newTab ? .newTab(activate: activate) : .current)
            }
            rowView.onContextMenu = { [weak self] in
                guard let self else { return nil }
                if let custom = self.onProfileMenu?(profile) { return custom }
                return self.buildServersMenu(single: profile)
            }
            rowView.onUploadLocalFiles = { [weak self] urls in
                self?.handleUpload(urls, to: profile)
            }
            rowView.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
            stack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            rowViews.append(rowView)
        }

        heightConstraint.constant = CGFloat(1 + visibleProfiles.count) * (rowHeight + 1) + 4
    }

    private func handleConnectOrAllServers(anchor: NSView) {
        if let problem = AppServices.shared?.sftp?.profileError {
            showProfileError(problem)
            return
        }
        if let onShowServersMenu {
            onShowServersMenu(nil, anchor)
            return
        }
        presentProfileEditor(nil)
    }

    private func presentServersMenu(single: SftpProfile?, anchor: NSView) {
        if let problem = AppServices.shared?.sftp?.profileError {
            showProfileError(problem)
            return
        }
        if let onShowServersMenu {
            onShowServersMenu(single, anchor)
            return
        }
        guard let profiles = AppServices.shared?.sftp?.profiles, !profiles.isEmpty else {
            presentProfileEditor(nil)
            return
        }
        let menu = buildServersMenu(single: single)
        let origin = NSPoint(x: anchor.bounds.minX, y: anchor.bounds.minY)
        menu.popUp(positioning: nil, at: origin, in: anchor)
    }

    func buildServersMenu(single: SftpProfile?) -> NSMenu {
        let menu = NSMenu()
        let sftp = AppServices.shared?.sftp
        let profiles = sftp?.profiles ?? []

        if let single {
            // Single-profile right-click menu: actions directly accessible for fast macOS UX
            let state = sftp?.connectionState(for: single.alias) ?? .disconnected
            let header = NSMenuItem(title: "\(single.alias)  ·  \(Self.connectionLabel(for: state))", action: nil, keyEquivalent: "")
            header.image = SidebarBadgeIcon.image(for: single.alias)
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())
            populateProfileActions(for: single, state: state, into: menu)
            return menu
        }

        for profile in profiles {
            let state = sftp?.connectionState(for: profile.alias) ?? .disconnected
            let item = NSMenuItem(
                title: "\(profile.alias)   ·   \(Self.connectionLabel(for: state))",
                action: nil,
                keyEquivalent: ""
            )
            item.image = SidebarBadgeIcon.image(for: profile.alias)
            item.toolTip = "\(profile.user)@\(profile.host):\(profile.port)"
            item.isEnabled = state != .connecting
            let sub = NSMenu()
            populateProfileActions(for: profile, state: state, into: sub)
            item.submenu = sub
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let addItem = NSMenuItem(title: uiText("Add server..."), action: #selector(menuAddServer), keyEquivalent: "")
        addItem.target = self
        menu.addItem(addItem)
        return menu
    }

    private func populateProfileActions(for profile: SftpProfile, state: SftpConnectionState, into menu: NSMenu) {
        let connectTitle = uiText(state.isConnected ? "Open in new tab" : "Connect in new tab")
        let connectItem = NSMenuItem(title: connectTitle, action: #selector(menuOpenServerNewTab(_:)), keyEquivalent: "")
        connectItem.target = self
        connectItem.representedObject = profile
        connectItem.isEnabled = state != .connecting
        menu.addItem(connectItem)

        if state.isConnected {
            if profile.indexEnabled {
                let searchItem = NSMenuItem(
                    title: uiText("Search on {0}", profile.alias),
                    action: #selector(menuSearchServer(_:)),
                    keyEquivalent: ""
                )
                searchItem.target = self
                searchItem.representedObject = profile
                menu.addItem(searchItem)

                let refreshItem = NSMenuItem(
                    title: uiText("Refresh search index"),
                    action: #selector(menuRefreshIndex(_:)),
                    keyEquivalent: ""
                )
                refreshItem.target = self
                refreshItem.representedObject = profile
                menu.addItem(refreshItem)
            }
            let disconnectItem = NSMenuItem(
                title: uiText("Disconnect server"),
                action: #selector(menuDisconnectServer(_:)),
                keyEquivalent: ""
            )
            disconnectItem.target = self
            disconnectItem.representedObject = profile
            menu.addItem(disconnectItem)
        }

        menu.addItem(.separator())
        let editItem = NSMenuItem(title: uiText("Edit server..."), action: #selector(menuEditServer(_:)), keyEquivalent: "")
        editItem.target = self
        editItem.representedObject = profile
        menu.addItem(editItem)

        let removeItem = NSMenuItem(title: uiText("Remove server..."), action: #selector(menuRemoveServer(_:)), keyEquivalent: "")
        removeItem.target = self
        removeItem.representedObject = profile
        menu.addItem(removeItem)
    }

    @objc private func menuOpenServerNewTab(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SftpProfile else { return }
        openServer(profile, disposition: .newTab(activate: true))
    }

    @objc private func menuSearchServer(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SftpProfile else { return }
        onSearchServer?(profile.alias)
    }

    @objc private func menuRefreshIndex(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SftpProfile else { return }
        AppServices.shared?.sftp?.refreshCatalog(alias: profile.alias)
    }

    @objc private func menuDisconnectServer(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SftpProfile else { return }
        AppServices.shared?.sftp?.disconnect(alias: profile.alias, forgetIndex: false)
    }

    @objc private func menuEditServer(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SftpProfile else { return }
        presentProfileEditor(profile)
    }

    @objc private func menuRemoveServer(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? SftpProfile, let sftp = AppServices.shared?.sftp else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = uiText("Remove server...")
        alert.informativeText = uiText("Remove {0} and its local search index? Server files will not change.", profile.alias)
        alert.addButton(withTitle: uiText("Delete"))
        alert.addButton(withTitle: uiText("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try sftp.remove(alias: profile.alias)
            sftp.disconnect(alias: profile.alias, forgetIndex: true)
            reload()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func menuAddServer() {
        presentAddServer()
    }

    func presentAddServer() {
        presentProfileEditor(nil)
    }

    private func presentProfileEditor(_ profile: SftpProfile?) {
        guard let window else { return }
        if let present = UIHooks.presentSftpProfileEditor {
            present(profile, window) { [weak self] saved in
                guard let self else { return }
                self.reload()
                if profile == nil {
                    self.openServer(saved, disposition: .current)
                }
            }
        }
    }

    private func openServer(_ profile: SftpProfile, disposition: OpenDisposition) {
        onOpenServer?(profile, disposition)
    }

    private func handleUpload(_ localURLs: [URL], to profile: SftpProfile) {
        let localOnly = localURLs.filter(LocationURL.isLocal(_:))
        guard !localOnly.isEmpty else { return }
        if let onTransferToServer {
            onTransferToServer(profile, localOnly)
            return
        }
        let sftp = AppServices.shared?.sftp
        let destDir = sftp?.rootPath(for: profile.alias)
            ?? (profile.startPath.hasPrefix("/") ? profile.startPath : "/")
        if let presentTransfer = UIHooks.presentSftpTransfer, let window {
            let request = SftpTransferRequest(
                sourceAlias: nil,
                sourcePaths: localOnly.map(\.path),
                destinationAlias: profile.alias,
                destinationDirectory: destDir,
                direction: .upload
            )
            presentTransfer(request, window, nil)
        } else if let destURL = LocationURL.sftpURL(alias: profile.alias, posixPath: destDir) {
            FileDrop.perform(localOnly, into: destURL, operation: .copy)
        }
    }

    private func showProfileError(_ problem: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = uiText("SFTP servers")
        alert.informativeText = problem
        if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
    }

    static func connectionLabel(for state: SftpConnectionState) -> String {
        switch state {
        case .connecting: return uiText("Connecting...")
        case .connected: return uiText("Connected")
        case .expired, .error: return uiText("Connection expired")
        case .disconnected: return uiText("Not connected")
        }
    }
}

// MARK: - Inline Server Profile Row (with hover, right-click menu & drag-drop upload)

@MainActor private final class SidebarServerProfileRowView: NSView {
    let profile: SftpProfile
    let state: SftpConnectionState
    var onOpen: ((Bool, Bool) -> Void)?
    var onContextMenu: (() -> NSMenu?)?
    var onUploadLocalFiles: (([URL]) -> Void)?

    private let badge = NSImageView()
    private let aliasLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private var hovered = false
    private var dropHighlighted = false

    init(profile: SftpProfile, state: SftpConnectionState) {
        self.profile = profile
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Metrics.smallRadius

        let stateLabel = SidebarServersSectionView.connectionLabel(for: state)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(tr("Server", "서버", "服务器", "サーバー")) \(profile.alias) \(stateLabel)")
        toolTip = "\(profile.alias)  ·  \(profile.user)@\(profile.host):\(profile.port)\n\(stateLabel)"

        badge.image = SidebarBadgeIcon.image(for: profile.alias)
        badge.imageScaling = .scaleProportionallyDown

        let font = Typography.list(SettingsStore.shared.settings.textSize)
        aliasLabel.stringValue = profile.alias
        aliasLabel.font = font
        aliasLabel.lineBreakMode = .byTruncatingTail
        aliasLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusLabel.stringValue = stateLabel
        statusLabel.font = NSFont(descriptor: font.fontDescriptor, size: max(10, font.pointSize - 2)) ?? .systemFont(ofSize: 10)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let textColor: NSColor
        switch state {
        case .expired, .error: textColor = Palette.errorText
        case .connected: textColor = Palette.text
        case .disconnected, .connecting: textColor = Palette.muted
        }
        aliasLabel.textColor = textColor
        statusLabel.textColor = state == .connected ? Palette.muted : textColor
        alphaValue = state == .connecting ? 0.65 : 1.0

        for child in [badge, aliasLabel, statusLabel] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 16),
            badge.heightAnchor.constraint(equalToConstant: 16),

            aliasLabel.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 7),
            aliasLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: aliasLabel.trailingAnchor, constant: 6),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateHighlight() {
        if dropHighlighted {
            layer?.backgroundColor = Palette.dropHighlight.cgColor
            layer?.borderColor = Palette.dropOutline.cgColor
            layer?.borderWidth = 1.5
        } else if hovered && state != .connecting {
            layer?.backgroundColor = Palette.hover.cgColor
            layer?.borderWidth = 0
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
        }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateHighlight() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateHighlight() }

    override func mouseUp(with event: NSEvent) {
        guard state != .connecting, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        let cmd = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        onOpen?(cmd, shift)
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2, state != .connecting {
            onOpen?(true, event.modifierFlags.contains(.shift))
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?()
    }

    // MARK: - Local File Drag-and-Drop Upload to Connected Server

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard state.isConnected else { return [] }
        let urls = FileDrop.readURLs(from: sender.draggingPasteboard).filter(LocationURL.isLocal(_:))
        guard !urls.isEmpty else { return [] }
        dropHighlighted = true
        updateHighlight()
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHighlighted = false
        updateHighlight()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dropHighlighted = false
        updateHighlight()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHighlighted = false
        updateHighlight()
        guard state.isConnected else { return false }
        let urls = FileDrop.readURLs(from: sender.draggingPasteboard).filter(LocationURL.isLocal(_:))
        guard !urls.isEmpty else { return false }
        onUploadLocalFiles?(urls)
        return true
    }
}

// MARK: - Quiet Hover Button (shared by Servers / Favorites / Saved Groups / Folder Tree headers)

@MainActor final class SidebarQuietButton: NSView {
    var onClick: ((NSEvent) -> Void)?
    var onContextMenu: (() -> NSMenu?)?

    private let label = NSTextField(labelWithString: "")
    private var hovered = false
    private var pressed = false
    private var textColor: NSColor

    init(title: String, color: NSColor, font: NSFont, alignment: NSTextAlignment = .left) {
        self.textColor = color
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Metrics.smallRadius

        label.stringValue = title
        label.font = font
        label.textColor = color
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(title: String? = nil, color: NSColor? = nil, font: NSFont? = nil) {
        if let title { label.stringValue = title }
        if let color { textColor = color; label.textColor = color }
        if let font { label.font = font }
    }

    private func refreshFill() {
        if pressed { layer?.backgroundColor = Palette.pressed.cgColor }
        else if hovered { layer?.backgroundColor = Palette.hover.cgColor }
        else { layer?.backgroundColor = NSColor.clear.cgColor }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; refreshFill() }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false; refreshFill() }
    override func mouseDown(with event: NSEvent) { pressed = true; refreshFill() }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        refreshFill()
        if inside { onClick?(event) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { onContextMenu?() }
}
