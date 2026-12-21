import AppKit

@MainActor
private enum ModelSheetUI {
    static func label(_ text: String, secondary: Bool = false) -> NSTextField {
        let view = NSTextField(labelWithString: text)
        view.font = Typography.list(.medium)
        view.textColor = secondary ? Palette.muted : Palette.text
        view.lineBreakMode = .byTruncatingMiddle
        return view
    }

    static func button(_ title: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.font = Typography.list(.medium)
        button.setAccessibilityLabel(title)
        return button
    }

    static func stack(_ views: [NSView], vertical: Bool = false) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = vertical ? .vertical : .horizontal
        stack.alignment = vertical ? .leading : .centerY
        stack.spacing = Metrics.s
        return stack
    }

    static func window(title: String, size: NSSize, minSize: NSSize? = nil, styleMask: NSWindow.StyleMask = [.titled, .resizable]) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: styleMask, backing: .buffered, defer: false)
        window.title = title
        window.minSize = minSize ?? size
        window.isReleasedWhenClosed = false
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = Palette.canvas.cgColor
        return window
    }

    static func install(_ content: NSView, in window: NSWindow) {
        guard let root = window.contentView else { return }
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Metrics.xl),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Metrics.xl),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: Metrics.xl),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Metrics.l)
        ])
    }

    static func table(_ columns: [(String, String, CGFloat)], label: String) -> (NSTableView, NSScrollView) {
        let table = NSTableView()
        table.rowHeight = 26
        table.backgroundColor = Palette.listBackground
        table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel(label)
        for (identifier, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            column.minWidth = 80
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = Palette.listBackground
        scroll.documentView = table
        return (table, scroll)
    }

    static func close(_ window: NSWindow?, response: NSApplication.ModalResponse = .cancel) {
        guard let window else { return }
        if let parent = window.sheetParent { parent.endSheet(window, returnCode: response) }
        else { window.close() }
    }

    static func error(_ error: Error, in window: NSWindow) {
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: window)
    }
}

// MARK: - Default Local + Remote Directory Listing Provider

private struct DefaultDirectoryListingProvider: DirectoryListingProviding {
    func listItems(in folder: URL, showHidden: Bool) async throws -> [FileItem] {
        if let remote = LocationURL.sftpPath(from: folder) {
            guard let sftp = await MainActor.run(body: { AppServices.shared?.sftp }) else {
                throw NSError(
                    domain: "FolderSplitter.Compare",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: uiText("Not connected to {0}", remote.alias)]
                )
            }
            let includeHidden = await MainActor.run { showHidden || sftp.showDotfiles }
            let entries = try await MainActor.run {
                // Bridge async call via main actor protocol
                sftp
            }.listDirectory(alias: remote.alias, path: remote.path)
            return entries.compactMap { entry -> FileItem? in
                if !includeHidden && entry.name.hasPrefix(".") { return nil }
                if entry.name == SftpPath.trashFolderName { return nil }
                guard let itemURL = LocationURL.appendingComponent(entry.name, to: folder, isDirectory: entry.isDirectory) else {
                    return nil
                }
                return FileItem(
                    url: itemURL,
                    name: PathText.nfc(entry.name),
                    isDirectory: entry.isDirectory,
                    isHidden: entry.name.hasPrefix("."),
                    isSymbolicLink: entry.isLink,
                    size: entry.isDirectory ? nil : entry.size,
                    modified: entry.modifiedUTC,
                    kind: entry.isDirectory ? uiText("Folder") : tr("File", "파일", "文件", "ファイル"),
                    permissions: entry.permissions,
                    isRemote: true,
                    isHiddenItem: entry.name.hasPrefix(".")
                )
            }
        }

        return try await Task.detached(priority: .userInitiated) {
            let keys: Set<URLResourceKey> = [
                .nameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey,
                .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey
            ]
            let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            let urls = try FileManager.default.contentsOfDirectory(
                at: folder.standardizedFileURL,
                includingPropertiesForKeys: Array(keys),
                options: options
            )
            var result: [FileItem] = []
            result.reserveCapacity(urls.count)
            for url in urls {
                try Task.checkCancellation()
                guard let values = try? url.resourceValues(forKeys: keys) else { continue }
                let name = FileName.display(PathText.nfc(values.name ?? url.lastPathComponent))
                let hidden = values.isHidden == true || name.hasPrefix(".")
                if !showHidden && hidden { continue }
                let isPackage = values.isPackage == true
                let isDir = values.isDirectory == true && !isPackage
                result.append(FileItem(
                    url: url.standardizedFileURL,
                    name: name,
                    isDirectory: isDir,
                    isPackage: isPackage,
                    isHidden: hidden,
                    size: isDir ? nil : values.fileSize.map(Int64.init),
                    modified: values.contentModificationDate,
                    kind: PathText.nfc(values.localizedTypeDescription ?? (isDir ? uiText("Folder") : tr("File", "파일", "文件", "ファイル")))
                ))
            }
            return result
        }.value
    }
}

// MARK: - Bulk Rename Preview & Sheet

/// Preview generation, including directory enumeration and file metadata, never runs on the UI actor.
private func modelRenamePreview(
    items: [URL],
    fileItems: [FileItem]?,
    options: BulkRenameOptions,
    existingByParent: [String: Set<String>]
) throws -> [BulkRenamePreview] {
    func key(_ name: String, isRemote: Bool) -> String {
        isRemote ? PathText.nfc(name) : PathText.nfc(PathText.nfc(name).lowercased())
    }
    func parentKey(for url: URL) -> String {
        guard let parent = LocationURL.parent(of: url) else { return "" }
        return LocationURL.isSFTP(parent)
            ? (LocationURL.sftpPath(from: parent)?.canonicalKey ?? LocationURL.serialize(parent))
            : PathText.nfc(parent.standardizedFileURL.path).lowercased()
    }

    if existingByParent.count <= 1 {
        let existing = existingByParent.values.first ?? []
        if let fileItems, fileItems.count == items.count {
            return BulkRenamePlanner.preview(items: fileItems, options: options, existingNames: existing)
        }
        return BulkRenamePlanner.preview(items, options: options, existingNames: existing)
    }

    // Preserve global numbering across multiple parents, then verify per-parent name collisions.
    var previews: [BulkRenamePreview]
    if let fileItems, fileItems.count == items.count {
        previews = BulkRenamePlanner.preview(items: fileItems, options: options, existingNames: [])
    } else {
        previews = BulkRenamePlanner.preview(items, options: options, existingNames: [])
    }

    var blocked = true
    while blocked {
        blocked = false
        var vacated: [String: Set<String>] = [:]
        for preview in previews where preview.problem == nil && preview.changes {
            let pKey = parentKey(for: preview.item)
            vacated[pKey, default: []].insert(key(preview.oldName, isRemote: LocationURL.isSFTP(preview.item)))
        }
        for index in previews.indices {
            let preview = previews[index]
            guard preview.problem == nil, preview.changes else { continue }
            let isRemote = LocationURL.isSFTP(preview.item)
            let pKey = parentKey(for: preview.item)
            let newNameKey = key(preview.newName, isRemote: isRemote)
            let oldNameKey = key(preview.oldName, isRemote: isRemote)
            guard existingByParent[pKey]?.contains(newNameKey) == true,
                  vacated[pKey]?.contains(newNameKey) != true,
                  newNameKey != oldNameKey else { continue }
            previews[index] = BulkRenamePreview(
                item: preview.item,
                oldName: preview.oldName,
                newName: preview.newName,
                problem: .exists
            )
            blocked = true
        }
    }
    return previews
}

@MainActor
final class BulkRenameSheetController: NSWindowController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let items: [URL]
    private let fileItems: [FileItem]?
    private let isRemoteBatch: Bool

    let findField = NSTextField(string: "")
    let replaceField = NSTextField(string: "")
    let patternField = NSTextField(string: "{name}")
    let startField = NSTextField(string: "1")
    let digitsField = NSTextField(string: "1")
    let startStepper = NSStepper()
    let digitsStepper = NSStepper()
    let regexCheckbox = NSButton(checkboxWithTitle: uiText("Regular expression"), target: nil, action: nil)
    let matchCaseCheckbox = NSButton(checkboxWithTitle: uiText("Match case"), target: nil, action: nil)

    private(set) var previews: [BulkRenamePreview] = []
    private(set) var previewTable: NSTableView!
    private(set) var renameButton: NSButton!
    private let summary = ModelSheetUI.label("", secondary: true)
    private let spinner = NSProgressIndicator()
    private var previewTask: Task<Void, Never>?
    private var generation = 0
    private var cachedExistingByParent: [String: Set<String>]?

    static func present(for items: [URL], fileItems: [FileItem]? = nil, in window: NSWindow) {
        let controller = BulkRenameSheetController(items: items, fileItems: fileItems)
        guard let sheet = controller.window else { return }
        window.beginSheet(sheet) { [controller] _ in controller.cancelPreview() }
    }

    init(items: [URL], fileItems: [FileItem]? = nil, startLoading: Bool = true) {
        self.items = items
        self.fileItems = fileItems
        self.isRemoteBatch = items.contains(where: LocationURL.isSFTP(_:))
        super.init(window: ModelSheetUI.window(
            title: uiText("Rename {0} items", "\(items.count)"),
            size: NSSize(width: 760, height: 560),
            minSize: NSSize(width: 560, height: 420)
        ))
        buildContent()
        if startLoading { refreshPreview() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildContent() {
        guard let window else { return }
        let title = ModelSheetUI.label(uiText("Rename {0} items", "\(items.count)"))
        title.font = Typography.title()

        for (field, label) in [
            (findField, uiText("Find")),
            (replaceField, uiText("Replace with")),
            (patternField, uiText("New name")),
            (startField, uiText("Start at")),
            (digitsField, uiText("Digits"))
        ] {
            field.font = Typography.list(.medium)
            field.delegate = self
            field.setAccessibilityLabel(label)
        }
        findField.placeholderString = uiText("Find")
        replaceField.placeholderString = uiText("Replace with")
        patternField.placeholderString = "{name}"

        let intFormatter = NumberFormatter()
        intFormatter.numberStyle = .none
        intFormatter.minimum = 0
        intFormatter.maximum = 999_999
        startField.formatter = intFormatter
        startField.integerValue = 1
        startField.widthAnchor.constraint(equalToConstant: 72).isActive = true

        startStepper.minValue = 0
        startStepper.maxValue = 999_999
        startStepper.increment = 1
        startStepper.integerValue = 1
        startStepper.valueWraps = false
        startStepper.target = self
        startStepper.action = #selector(startStepperChanged(_:))

        let digitsFormatter = NumberFormatter()
        digitsFormatter.numberStyle = .none
        digitsFormatter.minimum = 1
        digitsFormatter.maximum = 9
        digitsField.formatter = digitsFormatter
        digitsField.integerValue = 1
        digitsField.widthAnchor.constraint(equalToConstant: 44).isActive = true

        digitsStepper.minValue = 1
        digitsStepper.maxValue = 9
        digitsStepper.increment = 1
        digitsStepper.integerValue = 1
        digitsStepper.valueWraps = false
        digitsStepper.target = self
        digitsStepper.action = #selector(digitsStepperChanged(_:))

        for checkbox in [regexCheckbox, matchCaseCheckbox] {
            checkbox.font = Typography.list(.medium)
            checkbox.target = self
            checkbox.action = #selector(optionsChanged(_:))
            checkbox.setAccessibilityLabel(checkbox.title)
        }

        // Row 1: Find | [findField] | Replace with | [replaceField]
        let row1 = NSStackView(views: [
            ModelSheetUI.label(uiText("Find")),
            findField,
            ModelSheetUI.label(uiText("Replace with")),
            replaceField
        ])
        row1.orientation = .horizontal
        row1.alignment = .centerY
        row1.spacing = Metrics.s
        findField.widthAnchor.constraint(equalTo: replaceField.widthAnchor).isActive = true

        // Row 2: [x] Regular expression   [x] Match case
        let row2 = ModelSheetUI.stack([regexCheckbox, matchCaseCheckbox])
        row2.spacing = Metrics.l

        // Row 3: New name | [patternField] | Start at [1][+-] | Digits [1][+-]
        let startGroup = ModelSheetUI.stack([ModelSheetUI.label(uiText("Start at")), startField, startStepper])
        startGroup.spacing = 4
        let digitsGroup = ModelSheetUI.stack([ModelSheetUI.label(uiText("Digits")), digitsField, digitsStepper])
        digitsGroup.spacing = 4
        let row3 = NSStackView(views: [
            ModelSheetUI.label(uiText("New name")),
            patternField,
            startGroup,
            digitsGroup
        ])
        row3.orientation = .horizontal
        row3.alignment = .centerY
        row3.spacing = Metrics.m

        let hint = ModelSheetUI.label(
            uiText("{0}: the name after find and replace   {1}: a running number   The extension is kept.", "{name}", "{n}"),
            secondary: true
        )
        hint.font = Typography.list(.small)

        // Exact Windows 2-column live preview: Current name | New name
        let (table, scroll) = ModelSheetUI.table([
            ("old", uiText("Current name"), 330),
            ("new", uiText("New name"), 330)
        ], label: uiText("Rename preview"))
        previewTable = table
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        renameButton = ModelSheetUI.button(uiText("Rename"), target: self, action: #selector(applyRename(_:)))
        renameButton.keyEquivalent = "\r"
        renameButton.isEnabled = false

        let cancel = ModelSheetUI.button(uiText("Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = ModelSheetUI.stack([spinner, summary, spacer, cancel, renameButton])

        let content = ModelSheetUI.stack([title, row1, row2, row3, hint, scroll, footer], vertical: true)
        content.spacing = Metrics.m
        ModelSheetUI.install(content, in: window)
        for view in [row1, row2, row3, hint, scroll, footer] {
            view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        summary.setAccessibilityLabel(tr("Rename status", "이름 변경 상태", "重命名状态", "名前変更の状態"))
        window.initialFirstResponder = findField
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSTextField {
            if field === startField, let value = Int(field.stringValue) {
                startStepper.integerValue = min(999_999, max(0, value))
            } else if field === digitsField, let value = Int(field.stringValue) {
                digitsStepper.integerValue = min(9, max(1, value))
            }
        }
        refreshPreview()
    }

    @objc private func optionsChanged(_ sender: Any?) { refreshPreview() }

    @objc private func startStepperChanged(_ sender: NSStepper) {
        startField.integerValue = sender.integerValue
        refreshPreview()
    }

    @objc private func digitsStepperChanged(_ sender: NSStepper) {
        digitsField.integerValue = sender.integerValue
        refreshPreview()
    }

    func refreshPreview() {
        cancelPreview()
        generation += 1
        let currentGeneration = generation
        renameButton.isEnabled = false

        let startText = startField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = Int(startText), (0...999_999).contains(start) else {
            previews = []
            previewTable.reloadData()
            summary.stringValue = tr(
                "Type a valid start number between 0 and 999999.",
                "0에서 999999 사이의 시작 번호를 입력하세요.",
                "请输入 0 到 999999 之间的有效起始编号。",
                "0〜999999 の有効な開始番号を入力してください。"
            )
            summary.textColor = Palette.errorText
            return
        }

        let digitsText = digitsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let digits = Int(digitsText), (1...9).contains(digits) else {
            previews = []
            previewTable.reloadData()
            summary.stringValue = tr(
                "Digits must be between 1 and 9.",
                "자릿수는 1에서 9 사이여야 합니다.",
                "位数必须在 1 到 9 之间。",
                "桁数は 1〜9 の間で指定してください。"
            )
            summary.textColor = Palette.errorText
            return
        }

        var options = BulkRenameOptions()
        options.find = isRemoteBatch ? findField.stringValue : FileName.disk(findField.stringValue)
        options.replace = isRemoteBatch ? replaceField.stringValue : FileName.disk(replaceField.stringValue)
        options.pattern = isRemoteBatch ? patternField.stringValue : FileName.disk(patternField.stringValue)
        options.useRegex = regexCheckbox.state == .on
        options.caseSensitive = matchCaseCheckbox.state == .on
        options.startNumber = start
        options.digits = digits

        summary.stringValue = tr("Updating preview…", "미리보기 업데이트 중…", "正在更新预览…", "プレビューを更新中…")
        summary.textColor = Palette.muted
        spinner.startAnimation(nil)

        let items = self.items
        let fileItems = self.fileItems
        let cached = self.cachedExistingByParent

        previewTask = Task { [weak self] in
            do {
                let existingByParent: [String: Set<String>]
                if let cached {
                    existingByParent = cached
                } else {
                    existingByParent = try await Self.fetchExistingNamesByParent(for: items)
                    if let self, self.generation == currentGeneration {
                        self.cachedExistingByParent = existingByParent
                    }
                }
                let result = try await Task.detached(priority: .userInitiated) {
                    try modelRenamePreview(items: items, fileItems: fileItems, options: options, existingByParent: existingByParent)
                }.value
                guard let self, !Task.isCancelled, self.generation == currentGeneration else { return }
                self.setPreviews(result)
            } catch {
                guard let self, !Task.isCancelled, self.generation == currentGeneration else { return }
                self.spinner.stopAnimation(nil)
                self.previews = []
                self.previewTable.reloadData()
                self.summary.stringValue = error.localizedDescription
                self.summary.textColor = Palette.errorText
            }
        }
    }

    private static func fetchExistingNamesByParent(for items: [URL]) async throws -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        var uniqueParents: [(key: String, url: URL)] = []
        var seen = Set<String>()
        for item in items {
            guard let parent = LocationURL.parent(of: item) else { continue }
            let key = LocationURL.isSFTP(parent)
                ? (LocationURL.sftpPath(from: parent)?.canonicalKey ?? LocationURL.serialize(parent))
                : PathText.nfc(parent.standardizedFileURL.path).lowercased()
            if seen.insert(key).inserted {
                uniqueParents.append((key, parent))
            }
        }

        let provider = DefaultDirectoryListingProvider()
        for (parentKey, parentURL) in uniqueParents {
            try Task.checkCancellation()
            if LocationURL.isSFTP(parentURL) {
                let listed = try await provider.listItems(in: parentURL, showHidden: true)
                result[parentKey] = Set(listed.map { PathText.nfc($0.name) })
            } else {
                let names = try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.contentsOfDirectory(atPath: parentURL.standardizedFileURL.path)
                        .map { PathText.nfc(PathText.nfc($0).lowercased()) }
                }.value
                result[parentKey] = Set(names)
            }
        }
        return result
    }

    func setPreviews(_ previews: [BulkRenamePreview]) {
        self.previews = previews
        spinner.stopAnimation(nil)
        previewTable.reloadData()
        let problems = previews.filter { $0.problem != nil }
        let changes = previews.filter { $0.problem == nil && $0.changes }.count
        if let problem = problems.first?.problem {
            summary.stringValue = uiText("{0} problems: {1}", "\(problems.count)", Self.reason(problem))
            summary.textColor = Palette.errorText
        } else {
            summary.stringValue = uiText("{0} of {1} names change", "\(changes)", "\(previews.count)")
            summary.textColor = Palette.muted
        }
        renameButton.isEnabled = problems.isEmpty && changes > 0
    }

    private static func reason(_ problem: BulkRenamePreview.Problem) -> String {
        switch problem {
        case .empty: return uiText("A name would be empty.")
        case .invalidCharacter: return uiText("A name contains characters that are not allowed.")
        case .duplicate: return uiText("Two items would get the same name.")
        case .exists: return uiText("An item with that name already exists.")
        case .invalidPattern: return uiText("The regular expression is not valid.")
        }
    }

    private func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
        spinner.stopAnimation(nil)
    }

    @objc private func cancel(_ sender: Any?) {
        cancelPreview()
        ModelSheetUI.close(window)
    }

    @objc private func applyRename(_ sender: Any?) {
        guard renameButton.isEnabled, let window else { return }
        let changes = previews
            .filter { $0.changes && $0.problem == nil }
            .map { FileRename(item: $0.item, newName: $0.newName) }
        guard !changes.isEmpty else { return }

        renameButton.isEnabled = false
        spinner.startAnimation(nil)
        let isRemote = isRemoteBatch

        Task { [weak self] in
            guard let self else { return }
            do {
                if isRemote, let sftp = AppServices.shared?.sftp {
                    try await Self.applyRemoteRenames(changes, using: sftp)
                } else {
                    _ = try await AppServices.shared.fileOperations.renameAsync(changes)
                }
                self.spinner.stopAnimation(nil)
                self.cancelPreview()
                ModelSheetUI.close(window, response: .OK)
            } catch {
                self.spinner.stopAnimation(nil)
                self.cachedExistingByParent = nil
                self.summary.stringValue = error.localizedDescription
                self.summary.textColor = Palette.errorText
                ModelSheetUI.error(error, in: window)
                self.refreshPreview()
            }
        }
    }

    /// Two-phase temp-name rename for SFTP items so swap cycles (`a→b`, `b→a`) succeed safely.
    private static func applyRemoteRenames(_ changes: [FileRename], using sftp: any SftpWorkspaceProviding) async throws {
        struct Pending {
            let alias: String
            let directory: String
            let entry: SftpEntry
            let tempName: String
            let finalName: String
        }
        var grouped: [String: [SftpEntry]] = [:]
        var staged: [Pending] = []

        for change in changes {
            guard let remote = LocationURL.sftpPath(from: change.item) else { continue }
            let directory = SftpPath.parent(remote.path)
            let leaf = SftpPath.leaf(remote.path)
            let key = "\(remote.alias.lowercased())|\(directory)"
            if grouped[key] == nil {
                grouped[key] = try await sftp.listDirectory(alias: remote.alias, path: directory)
            }
            let entry = grouped[key]?.first(where: { $0.name == leaf })
                ?? SftpEntry(name: leaf, isDirectory: change.item.hasDirectoryPath, size: 0, modifiedUTC: Date())
            let temp = ".fs-rename-tmp-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            staged.append(Pending(alias: remote.alias, directory: directory, entry: entry, tempName: temp, finalName: change.newName))
        }

        if staged.count == 1, let only = staged.first {
            try await sftp.rename(alias: only.alias, in: only.directory, entry: only.entry, to: only.finalName)
            return
        }

        // Phase 1: move sources to temporary unique names so swap cycles succeed safely.
        var renamedToTemp: [Pending] = []
        do {
            for item in staged {
                try await sftp.rename(alias: item.alias, in: item.directory, entry: item.entry, to: item.tempName)
                renamedToTemp.append(item)
            }
            for item in renamedToTemp {
                let tempEntry = SftpEntry(
                    name: item.tempName,
                    isDirectory: item.entry.isDirectory,
                    size: item.entry.size,
                    modifiedUTC: item.entry.modifiedUTC,
                    isLink: item.entry.isLink,
                    permissions: item.entry.permissions
                )
                try await sftp.rename(alias: item.alias, in: item.directory, entry: tempEntry, to: item.finalName)
            }
        } catch {
            // Best-effort rollback for any items still sitting at their temporary name.
            for item in renamedToTemp.reversed() {
                let tempEntry = SftpEntry(
                    name: item.tempName,
                    isDirectory: item.entry.isDirectory,
                    size: item.entry.size,
                    modifiedUTC: item.entry.modifiedUTC,
                    isLink: item.entry.isLink,
                    permissions: item.entry.permissions
                )
                try? await sftp.rename(alias: item.alias, in: item.directory, entry: tempEntry, to: item.entry.name)
            }
            throw error
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { previews.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard previews.indices.contains(row) else { return nil }
        let preview = previews[row]
        let isOld = tableColumn?.identifier.rawValue == "old"
        let displayOld = LocationURL.isSFTP(preview.item) ? preview.oldName : FileName.display(preview.oldName)
        let displayNew = LocationURL.isSFTP(preview.item) ? preview.newName : FileName.display(preview.newName)

        let label = ModelSheetUI.label(isOld ? displayOld : displayNew)
        if !isOld, let problem = preview.problem {
            let reasonText = Self.reason(problem)
            label.textColor = Palette.errorText
            label.toolTip = "\(displayNew) — \(reasonText)"
        } else if !isOld, !preview.changes {
            label.textColor = Palette.muted
            label.toolTip = displayNew
        } else {
            label.textColor = Palette.text
            label.toolTip = isOld ? displayOld : displayNew
        }
        return label
    }
}

// MARK: - Non-Modal Resizable 4-Column Compare Window (Local & Remote)

@MainActor
final class CompareSheetController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static var activeControllers: Set<CompareSheetController> = []

    private let left: URL
    private let right: URL
    private let leftPaneLabel: String
    private let rightPaneLabel: String
    private let leftPaneNumber: Int
    private let rightPaneNumber: Int
    private let listingProvider: any DirectoryListingProviding
    private let selection: ([URL], [URL]) -> Void

    private let spinner = NSProgressIndicator()
    private let status = ModelSheetUI.label(uiText("Comparing..."), secondary: true)
    private let showIdenticalCheckbox = NSButton(checkboxWithTitle: uiText("Show identical items"), target: nil, action: nil)

    private(set) var entries: [FolderComparisonEntry] = []
    private var visibleEntries: [FolderComparisonEntry] = []
    private var icons: [URL: NSImage] = [:]

    private(set) var differenceTable: NSTableView!
    private var selectLeftButton: NSButton!
    private var selectRightButton: NSButton!
    private var copyToLeftButton: NSButton!
    private var copyToRightButton: NSButton!
    private var compareTask: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?

    static func present(
        left: URL,
        right: URL,
        leftLabel: String? = nil,
        rightLabel: String? = nil,
        leftPaneNumber: Int = 1,
        rightPaneNumber: Int = 2,
        listingProvider: (any DirectoryListingProviding)? = nil,
        in window: NSWindow,
        select: @escaping ([URL], [URL]) -> Void
    ) {
        let controller = CompareSheetController(
            left: left,
            right: right,
            leftLabel: leftLabel,
            rightLabel: rightLabel,
            leftPaneNumber: leftPaneNumber,
            rightPaneNumber: rightPaneNumber,
            listingProvider: listingProvider,
            select: select
        )
        guard let compareWindow = controller.window else { return }
        activeControllers.insert(controller)
        // Position centered over the parent window as a non-modal resizable tool window.
        let parentFrame = window.frame
        let x = parentFrame.midX - compareWindow.frame.width / 2
        let y = parentFrame.midY - compareWindow.frame.height / 2
        compareWindow.setFrameOrigin(NSPoint(x: x, y: y))
        controller.showWindow(nil)
        compareWindow.makeKeyAndOrderFront(nil)
    }

    init(
        left: URL,
        right: URL,
        leftLabel: String? = nil,
        rightLabel: String? = nil,
        leftPaneNumber: Int = 1,
        rightPaneNumber: Int = 2,
        listingProvider: (any DirectoryListingProviding)? = nil,
        startLoading: Bool = true,
        select: @escaping ([URL], [URL]) -> Void
    ) {
        self.left = LocationURL.normalize(left)
        self.right = LocationURL.normalize(right)
        self.leftPaneNumber = leftPaneNumber
        self.rightPaneNumber = rightPaneNumber
        self.leftPaneLabel = leftLabel ?? uiText("Pane {0}", "\(leftPaneNumber)")
        self.rightPaneLabel = rightLabel ?? uiText("Pane {0}", "\(rightPaneNumber)")
        self.listingProvider = listingProvider ?? DefaultDirectoryListingProvider()
        self.selection = select

        let win = ModelSheetUI.window(
            title: uiText("Compare panes"),
            size: NSSize(width: 900, height: 600),
            minSize: NSSize(width: 600, height: 400),
            styleMask: [.titled, .closable, .miniaturizable, .resizable]
        )
        super.init(window: win)
        win.delegate = self
        buildContent()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .settingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyTheme() }
        }
        if startLoading { startComparison() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildContent() {
        guard let window else { return }

        let leftHeaderText = "\(leftPaneLabel): \(LocationURL.abbreviated(left))"
        let rightHeaderText = "\(rightPaneLabel): \(LocationURL.abbreviated(right))"
        let leftPathLabel = ModelSheetUI.label(leftHeaderText, secondary: true)
        let rightPathLabel = ModelSheetUI.label(rightHeaderText, secondary: true)
        leftPathLabel.toolTip = LocationURL.serialize(left)
        rightPathLabel.toolTip = LocationURL.serialize(right)

        let (table, scroll) = ModelSheetUI.table([
            ("name", uiText("Name"), 280),
            ("left", leftPaneLabel, 200),
            ("right", rightPaneLabel, 200),
            ("result", uiText("Result"), 160)
        ], label: uiText("Compare panes"))
        differenceTable = table
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self

        showIdenticalCheckbox.font = Typography.list(.medium)
        showIdenticalCheckbox.state = .off
        showIdenticalCheckbox.target = self
        showIdenticalCheckbox.action = #selector(toggleIdentical(_:))

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        selectLeftButton = ModelSheetUI.button(
            uiText("Select in pane {0}", "\(leftPaneNumber)"),
            target: self,
            action: #selector(selectLeft(_:))
        )
        selectRightButton = ModelSheetUI.button(
            uiText("Select in pane {0}", "\(rightPaneNumber)"),
            target: self,
            action: #selector(selectRight(_:))
        )
        copyToLeftButton = ModelSheetUI.button(
            tr("Copy to pane \(leftPaneNumber)", "영역 \(leftPaneNumber)(으)로 복사", "复制到窗格 \(leftPaneNumber)", "ペイン \(leftPaneNumber) にコピー"),
            target: self,
            action: #selector(copyToLeft(_:))
        )
        copyToRightButton = ModelSheetUI.button(
            tr("Copy to pane \(rightPaneNumber)", "영역 \(rightPaneNumber)(으)로 복사", "复制到窗格 \(rightPaneNumber)", "ペイン \(rightPaneNumber) にコピー"),
            target: self,
            action: #selector(copyToRight(_:))
        )
        for button in [selectLeftButton, selectRightButton, copyToLeftButton, copyToRightButton] {
            button?.isEnabled = false
        }

        let closeButton = ModelSheetUI.button(uiText("Close"), target: self, action: #selector(closeWindow(_:)))
        closeButton.keyEquivalent = "\u{1b}"

        let topRow = ModelSheetUI.stack([leftPathLabel, rightPathLabel], vertical: true)
        topRow.spacing = Metrics.xs

        let statusSpacer = NSView()
        statusSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let statusRow = ModelSheetUI.stack([spinner, status, statusSpacer, showIdenticalCheckbox])

        let buttonSpacer = NSView()
        buttonSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = ModelSheetUI.stack([
            selectLeftButton,
            selectRightButton,
            copyToRightButton,
            copyToLeftButton,
            buttonSpacer,
            closeButton
        ])

        let content = ModelSheetUI.stack([topRow, scroll, statusRow, footer], vertical: true)
        content.spacing = Metrics.m
        ModelSheetUI.install(content, in: window)
        for view in [topRow, leftPathLabel, rightPathLabel, scroll, statusRow, footer] {
            view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        applyTheme()
    }

    private func applyTheme() {
        window?.contentView?.layer?.backgroundColor = Palette.canvas.cgColor
        differenceTable?.backgroundColor = Palette.listBackground
        differenceTable?.enclosingScrollView?.backgroundColor = Palette.listBackground
        differenceTable?.reloadData()
    }

    private func startComparison() {
        cancelWork()
        spinner.startAnimation(nil)
        status.stringValue = uiText("Comparing...")
        status.textColor = Palette.muted
        updateActionButtons()

        let leftURL = left
        let rightURL = right
        let provider = listingProvider
        let showHidden = SettingsStore.shared.settings.showHiddenFiles

        compareTask = Task { [weak self] in
            do {
                let compared = try await FolderComparison.compare(
                    left: leftURL,
                    right: rightURL,
                    provider: provider,
                    showHidden: showHidden
                )
                guard let self, !Task.isCancelled else { return }
                self.setComparisonEntries(compared)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.spinner.stopAnimation(nil)
                self.status.stringValue = error.localizedDescription
                self.status.textColor = Palette.errorText
                self.updateActionButtons()
            }
        }
    }

    func setComparisonEntries(_ entries: [FolderComparisonEntry]) {
        self.entries = entries
        spinner.stopAnimation(nil)
        refillVisibleRows()
    }

    /// Backward-compatible preview setter used by offscreen previews/tests.
    func setComparison(_ result: FolderComparisonResult, icons: [URL: NSImage] = [:]) {
        self.icons = icons
        var built: [FolderComparisonEntry] = []
        for url in result.onlyLeft {
            built.append(FolderComparisonEntry(
                name: LocationURL.leafName(of: url),
                kind: .onlyLeft,
                left: FileItem(url: url, name: LocationURL.leafName(of: url), isDirectory: url.hasDirectoryPath),
                right: nil
            ))
        }
        for url in result.onlyRight {
            built.append(FolderComparisonEntry(
                name: LocationURL.leafName(of: url),
                kind: .onlyRight,
                left: nil,
                right: FileItem(url: url, name: LocationURL.leafName(of: url), isDirectory: url.hasDirectoryPath)
            ))
        }
        for url in result.leftNewer {
            built.append(FolderComparisonEntry(
                name: LocationURL.leafName(of: url),
                kind: .leftNewer,
                left: FileItem(url: url, name: LocationURL.leafName(of: url), isDirectory: false),
                right: nil
            ))
        }
        for url in result.rightNewer {
            built.append(FolderComparisonEntry(
                name: LocationURL.leafName(of: url),
                kind: .rightNewer,
                left: nil,
                right: FileItem(url: url, name: LocationURL.leafName(of: url), isDirectory: false)
            ))
        }
        for url in result.leftSizeDiffers {
            built.append(FolderComparisonEntry(
                name: LocationURL.leafName(of: url),
                kind: .sizeDiffers,
                left: FileItem(url: url, name: LocationURL.leafName(of: url), isDirectory: false),
                right: nil
            ))
        }
        setComparisonEntries(built)
    }

    private func refillVisibleRows() {
        let includeSame = showIdenticalCheckbox.state == .on
        visibleEntries = Array(
            entries.lazy.filter { includeSame || $0.kind != .same }.prefix(5000)
        )
        let differingCount = entries.filter { $0.kind != .same }.count
        status.stringValue = uiText("{0} of {1} items differ", "\(differingCount)", "\(entries.count)")
        status.textColor = Palette.muted
        differenceTable.reloadData()
        updateActionButtons()
    }

    func differingURLs(right: Bool) -> [URL] {
        entries.compactMap { entry in
            guard entry.kind != .same else { return nil }
            return right ? entry.right?.url : entry.left?.url
        }
    }

    private func copyCandidates(fromRight: Bool) -> [URL] {
        let selectedRows = differenceTable.selectedRowIndexes
        let sourceEntries: [FolderComparisonEntry]
        if !selectedRows.isEmpty {
            sourceEntries = selectedRows.compactMap { visibleEntries.indices.contains($0) ? visibleEntries[$0] : nil }
        } else {
            sourceEntries = entries.filter { $0.kind != .same }
        }
        return sourceEntries.compactMap { entry in
            guard entry.kind != .same else { return nil }
            if fromRight {
                guard entry.kind != .onlyLeft else { return nil }
                return entry.right?.url
            } else {
                guard entry.kind != .onlyRight else { return nil }
                return entry.left?.url
            }
        }
    }

    private func updateActionButtons() {
        let hasLeft = !differingURLs(right: false).isEmpty
        let hasRight = !differingURLs(right: true).isEmpty
        selectLeftButton.isEnabled = hasLeft
        selectRightButton.isEnabled = hasRight
        copyToRightButton.isEnabled = !copyCandidates(fromRight: false).isEmpty
        copyToLeftButton.isEnabled = !copyCandidates(fromRight: true).isEmpty
    }

    @objc private func toggleIdentical(_ sender: Any?) { refillVisibleRows() }
    @objc private func selectLeft(_ sender: Any?) { selection(differingURLs(right: false), []) }
    @objc private func selectRight(_ sender: Any?) { selection([], differingURLs(right: true)) }
    @objc private func copyToLeft(_ sender: Any?) { performCopy(urls: copyCandidates(fromRight: true), to: left) }
    @objc private func copyToRight(_ sender: Any?) { performCopy(urls: copyCandidates(fromRight: false), to: right) }

    private func performCopy(urls: [URL], to destination: URL) {
        guard !urls.isEmpty else { return }
        let destRemote = LocationURL.sftpPath(from: destination)
        let firstRemote = urls.first.flatMap(LocationURL.sftpPath(from:))

        if destRemote != nil || firstRemote != nil {
            let direction: SftpTransferDirection
            let sourceAlias: String?
            let sourcePaths: [String]
            let destAlias: String?
            let destDir: String

            if let srcRemote = firstRemote, let dstRemote = destRemote {
                direction = srcRemote.alias.caseInsensitiveCompare(dstRemote.alias) == .orderedSame
                    ? .sameServerCopy : .serverToServer
                sourceAlias = srcRemote.alias
                sourcePaths = urls.compactMap { LocationURL.sftpPosixPath(of: $0) }
                destAlias = dstRemote.alias
                destDir = dstRemote.path
            } else if let srcRemote = firstRemote {
                direction = .download
                sourceAlias = srcRemote.alias
                sourcePaths = urls.compactMap { LocationURL.sftpPosixPath(of: $0) }
                destAlias = nil
                destDir = destination.standardizedFileURL.path
            } else if let dstRemote = destRemote {
                direction = .upload
                sourceAlias = nil
                sourcePaths = urls.map { $0.standardizedFileURL.path }
                destAlias = dstRemote.alias
                destDir = dstRemote.path
            } else {
                return
            }

            let request = SftpTransferRequest(
                sourceAlias: sourceAlias,
                sourcePaths: sourcePaths,
                destinationAlias: destAlias,
                destinationDirectory: destDir,
                direction: direction
            )
            if let window, let hook = UIHooks.presentSftpTransfer {
                hook(request, window) { [weak self] _ in
                    self?.startComparison()
                }
            } else if let sftp = AppServices.shared?.sftp {
                spinner.startAnimation(nil)
                Task { [weak self] in
                    let summary = await sftp.transfer(
                        request,
                        progress: { _ in },
                        resolveConflict: { _ in SftpConflictResolution(choice: .keepBoth) }
                    )
                    guard let self else { return }
                    self.spinner.stopAnimation(nil)
                    if let errorMessage = summary.errorMessage {
                        self.status.stringValue = errorMessage
                        self.status.textColor = Palette.errorText
                    } else {
                        self.startComparison()
                    }
                }
            }
            return
        }

        // Local -> Local copy
        spinner.startAnimation(nil)
        Task { [weak self] in
            let outcome = await AppServices.shared.fileOperations.transfer(urls, to: destination, mode: .copy)
            guard let self else { return }
            self.spinner.stopAnimation(nil)
            if !outcome.produced.isEmpty {
                NotificationCenter.default.post(
                    name: .fileListItemsProduced,
                    object: self,
                    userInfo: ["folder": destination, "items": outcome.produced]
                )
            }
            self.startComparison()
        }
    }

    @objc private func closeWindow(_ sender: Any?) {
        cancelWork()
        ModelSheetUI.close(window, response: .OK)
    }

    func windowWillClose(_ notification: Notification) {
        cancelWork()
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        Self.activeControllers.remove(self)
    }

    private func cancelWork() {
        compareTask?.cancel()
        compareTask = nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visibleEntries.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateActionButtons()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleEntries.indices.contains(row) else { return nil }
        let entry = visibleEntries[row]
        let isSame = entry.kind == .same

        switch tableColumn?.identifier.rawValue {
        case "name":
            let iconView = NSImageView()
            iconView.imageScaling = .scaleProportionallyDown
            iconView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                iconView.widthAnchor.constraint(equalToConstant: 16),
                iconView.heightAnchor.constraint(equalToConstant: 16)
            ])
            let sample = entry.left ?? entry.right
            if let sample, let cached = icons[sample.url] {
                iconView.image = cached
            } else if let sample, sample.isLocalItem {
                iconView.image = NSWorkspace.shared.icon(forFile: sample.url.path)
            } else {
                iconView.image = NSImage(
                    systemSymbolName: sample?.isDirectory == true ? "folder" : "doc",
                    accessibilityDescription: nil
                )
            }
            let nameLabel = ModelSheetUI.label(entry.name, secondary: isSame)
            let stack = ModelSheetUI.stack([iconView, nameLabel])
            stack.toolTip = entry.name
            return stack

        case "left":
            let text = describe(entry.left)
            let label = ModelSheetUI.label(text, secondary: true)
            label.font = Typography.listSecondary(.small)
            label.toolTip = text
            return label

        case "right":
            let text = describe(entry.right)
            let label = ModelSheetUI.label(text, secondary: true)
            label.font = Typography.listSecondary(.small)
            label.toolTip = text
            return label

        default:
            let text = describeKind(entry.kind)
            let label = ModelSheetUI.label(text, secondary: isSame)
            if entry.kind == .different {
                label.textColor = Palette.errorText
            } else if !isSame {
                label.textColor = Palette.accent
            }
            label.toolTip = text
            return label
        }
    }

    private func describe(_ item: FileItem?) -> String {
        guard let item else { return "" }
        let dateText = item.modified.map(Format.date) ?? ""
        if item.isDirectory {
            return dateText.isEmpty ? uiText("Folder") : "\(uiText("Folder"))  \(dateText)"
        }
        let sizeText = item.size.map(Format.bytes) ?? ""
        if sizeText.isEmpty { return dateText }
        if dateText.isEmpty { return sizeText }
        return "\(sizeText)  \(dateText)"
    }

    private func describeKind(_ kind: FolderComparisonKind) -> String {
        switch kind {
        case .onlyLeft: return uiText("Only in pane {0}", "\(leftPaneNumber)")
        case .onlyRight: return uiText("Only in pane {0}", "\(rightPaneNumber)")
        case .leftNewer: return uiText("Newer in pane {0}", "\(leftPaneNumber)")
        case .rightNewer: return uiText("Newer in pane {0}", "\(rightPaneNumber)")
        case .sizeDiffers: return uiText("Different size")
        case .different: return uiText("Folder on one side, file on the other")
        case .same: return uiText("Same")
        }
    }
}

private extension FileItem {
    var isLocalItem: Bool { !isRemote && LocationURL.isLocal(url) }
}

// MARK: - Workspace Sheets

@MainActor
enum WorkspaceSheets {
    static func askName(in window: NSWindow, suggested: String, existing: [String], completion: @escaping (String?) -> Void) {
        let controller = WorkspaceNameSheetController(suggested: suggested, existing: existing, completion: completion)
        guard let sheet = controller.window else { return }
        window.beginSheet(sheet) { [controller] response in controller.finish(response: response) }
    }

    static func manage(in window: NSWindow, store: WorkspaceStore, open: @escaping (Workspace) -> Void) {
        let controller = WorkspaceManagerSheetController(store: store, open: open)
        guard let sheet = controller.window else { return }
        window.beginSheet(sheet) { [controller] _ in controller.stopObserving() }
    }

    fileprivate static func deleteWorkspace(_ workspace: Workspace, store: WorkspaceStore, undoManager: UndoManager?) {
        WorkspaceDeletion(workspace: workspace, store: store, undoManager: undoManager).delete()
    }
}

/// Undo handlers target this main-actor object; no AppKit object crosses an executor boundary.
@MainActor
private final class WorkspaceDeletion {
    private let workspace: Workspace
    private let store: WorkspaceStore
    private weak var undoManager: UndoManager?

    init(workspace: Workspace, store: WorkspaceStore, undoManager: UndoManager?) {
        self.workspace = workspace
        self.store = store
        self.undoManager = undoManager
    }

    func delete() {
        store.delete(named: workspace.name)
        let grouping = undoManager?.isUndoing == false && undoManager?.isRedoing == false
        if grouping { undoManager?.beginUndoGrouping() }
        undoManager?.registerUndo(withTarget: self) { action in
            MainActor.assumeIsolated { action.restore() }
        }
        undoManager?.setActionName(uiText("Delete workspace"))
        if grouping { undoManager?.endUndoGrouping() }
    }

    private func restore() {
        store.save(workspace)
        undoManager?.registerUndo(withTarget: self) { action in
            MainActor.assumeIsolated { action.delete() }
        }
        undoManager?.setActionName(uiText("Delete workspace"))
    }
}

@MainActor
final class WorkspaceNameSheetController: NSWindowController, NSTextFieldDelegate {
    let nameField: NSTextField
    private let existing: [String]
    private let completion: (String?) -> Void
    private let warning = ModelSheetUI.label("")
    private var saveButton: NSButton!
    private var completed = false
    var proposedName: String { nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(suggested: String, existing: [String], completion: @escaping (String?) -> Void) {
        self.existing = existing
        self.completion = completion
        nameField = NSTextField(string: suggested)
        super.init(window: ModelSheetUI.window(title: uiText("Workspace name"), size: NSSize(width: 470, height: 220)))
        guard let window else { return }
        let heading = ModelSheetUI.label(tr("Name this workspace", "작업 구성의 이름을 입력하십시오.", "为此工作区命名", "この作業セットの名前を入力"))
        heading.font = Typography.title()
        nameField.font = Typography.list(.medium)
        nameField.delegate = self
        nameField.setAccessibilityLabel(uiText("Workspace name"))
        warning.font = Typography.list(.small)
        warning.lineBreakMode = .byWordWrapping
        warning.maximumNumberOfLines = 2
        saveButton = ModelSheetUI.button(uiText("Save"), target: self, action: #selector(save(_:)))
        saveButton.keyEquivalent = "\r"
        let cancel = ModelSheetUI.button(uiText("Cancel"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let footer = ModelSheetUI.stack([NSView(), cancel, saveButton])
        let content = ModelSheetUI.stack([heading, nameField, warning, NSView(), footer], vertical: true)
        content.spacing = Metrics.m
        ModelSheetUI.install(content, in: window)
        for view in [nameField, warning, footer] { view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        window.initialFirstResponder = nameField
        validateName()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func controlTextDidChange(_ obj: Notification) { validateName() }

    private func validateName() {
        let name = proposedName
        saveButton.isEnabled = !name.isEmpty
        if name.isEmpty {
            warning.stringValue = tr("Type a workspace name.", "작업 구성 이름을 입력하십시오.", "请输入工作区名称。", "作業セット名を入力してください。")
            warning.textColor = Palette.errorText
            saveButton.title = uiText("Save")
        } else if existing.contains(where: { $0.precomposedStringWithCanonicalMapping.caseInsensitiveCompare(name.precomposedStringWithCanonicalMapping) == .orderedSame }) {
            warning.stringValue = tr(
                "A workspace with this name already exists and will be replaced.",
                "같은 이름의 작업 구성이 이미 있으며 대치됩니다.",
                "已存在同名工作区，将被替换。",
                "同じ名前の作業セットが既に存在し、置き換えられます。"
            )
            warning.textColor = .systemOrange
            saveButton.title = tr("Replace", "대치", "替换", "置換")
        } else {
            warning.stringValue = ""
            saveButton.title = uiText("Save")
        }
    }

    @objc private func save(_ sender: Any?) {
        guard !proposedName.isEmpty else { return }
        ModelSheetUI.close(window, response: .OK)
    }
    @objc private func cancel(_ sender: Any?) { ModelSheetUI.close(window) }

    func finish(response: NSApplication.ModalResponse) {
        guard !completed else { return }
        completed = true
        completion(response == .OK ? proposedName : nil)
    }
}

@MainActor
final class WorkspaceManagerSheetController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: WorkspaceStore
    private let openWorkspace: (Workspace) -> Void
    private var workspaces: [Workspace] = []
    private(set) var workspaceTable: NSTableView!
    private var renameButton: NSButton!
    private var deleteButton: NSButton!
    private var openButton: NSButton!
    private let emptyLabel = ModelSheetUI.label("", secondary: true)
    private var observer: NSObjectProtocol?
    private let savedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Loc.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    init(store: WorkspaceStore, open: @escaping (Workspace) -> Void) {
        self.store = store
        openWorkspace = open
        super.init(window: ModelSheetUI.window(title: tr("Manage Workspaces", "작업 구성 관리", "管理工作区", "作業セットの管理"), size: NSSize(width: 600, height: 410)))
        buildContent()
        reloadWorkspaces()
        observer = NotificationCenter.default.addObserver(forName: .workspacesDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reloadWorkspaces() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildContent() {
        guard let window else { return }
        let heading = ModelSheetUI.label(tr("Saved Workspaces", "저장된 작업 구성", "已保存的工作区", "保存された作業セット"))
        heading.font = Typography.title()
        let (table, scroll) = ModelSheetUI.table([
            ("name", uiText("Name"), 320),
            ("saved", tr("Date Saved", "저장일", "保存日期", "保存日時"), 210)
        ], label: tr("Saved workspaces", "저장된 작업 구성", "已保存的工作区", "保存された作業セット"))
        workspaceTable = table
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected(_:))
        renameButton = ModelSheetUI.button(uiText("Rename") + "…", target: self, action: #selector(renameSelected(_:)))
        deleteButton = ModelSheetUI.button(uiText("Delete"), target: self, action: #selector(deleteSelected(_:)))
        openButton = ModelSheetUI.button(tr("Open", "열기", "打开", "開く"), target: self, action: #selector(openSelected(_:)))
        openButton.keyEquivalent = "\r"
        let done = ModelSheetUI.button(uiText("Done"), target: self, action: #selector(done(_:)))
        done.keyEquivalent = "\u{1b}"
        let footer = ModelSheetUI.stack([renameButton, deleteButton, NSView(), done, openButton])
        let content = ModelSheetUI.stack([heading, scroll, emptyLabel, footer], vertical: true)
        content.spacing = Metrics.m
        ModelSheetUI.install(content, in: window)
        for view in [scroll, emptyLabel, footer] { view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 230).isActive = true
    }

    private var selectedWorkspace: Workspace? {
        let row = workspaceTable.selectedRow
        return workspaces.indices.contains(row) ? workspaces[row] : nil
    }

    private func reloadWorkspaces(selecting name: String? = nil) {
        let selectedName = name ?? selectedWorkspace?.name
        workspaces = store.workspaces
        workspaceTable.reloadData()
        if let selectedName, let index = workspaces.firstIndex(where: { $0.name == selectedName }) {
            workspaceTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        emptyLabel.stringValue = workspaces.isEmpty
            ? tr("No saved workspaces. Use Save Workspace to keep your current layout and tabs.",
                 "저장된 작업 구성이 없습니다. ‘작업 구성 저장’을 선택하여 현재 레이아웃과 탭을 저장하십시오.",
                 "没有已保存的工作区。使用“保存当前工作区”保存当前布局和标签页。",
                 "保存された作業セットはありません。「現在の作業セットを保存」で現在の配置とタブを保存できます。")
            : tr("\(workspaces.count) saved workspaces", "저장된 작업 구성 \(workspaces.count)개", "已保存 \(workspaces.count) 个工作区", "保存された作業セット \(workspaces.count) 件")
        updateButtons()
    }

    private func updateButtons() {
        let hasSelection = selectedWorkspace != nil
        renameButton.isEnabled = hasSelection
        deleteButton.isEnabled = hasSelection
        openButton.isEnabled = hasSelection
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }
    func numberOfRows(in tableView: NSTableView) -> Int { workspaces.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let workspace = workspaces[row]
        if tableColumn?.identifier.rawValue == "saved" {
            let label = ModelSheetUI.label(savedDateFormatter.string(from: workspace.savedAt), secondary: true)
            label.font = Typography.listSecondary(.medium)
            return label
        }
        return ModelSheetUI.label(workspace.name)
    }

    @objc private func renameSelected(_ sender: Any?) {
        guard let workspace = selectedWorkspace, let window else { return }
        WorkspaceSheets.askName(in: window, suggested: workspace.name,
                               existing: workspaces.filter { $0.name != workspace.name }.map(\.name)) { [weak self] name in
            guard let self, let name else { return }
            let replaced = self.store.workspaces.first {
                $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.name.caseInsensitiveCompare(workspace.name) != .orderedSame
            }
            do {
                guard self.store.workspaces.contains(where: { $0.name == workspace.name }) else {
                    throw WorkspaceStore.WorkspaceError.notFound
                }
                if let replaced { self.store.delete(named: replaced.name) }
                try self.store.rename(workspace.name, to: name)
                self.reloadWorkspaces(selecting: name)
            } catch {
                if let replaced { self.store.save(replaced) }
                ModelSheetUI.error(error, in: window)
            }
        }
    }

    @objc private func deleteSelected(_ sender: Any?) {
        guard let workspace = selectedWorkspace, let window else { return }
        WorkspaceSheets.deleteWorkspace(workspace, store: store, undoManager: window.sheetParent?.undoManager ?? window.undoManager)
        reloadWorkspaces()
    }

    @objc private func openSelected(_ sender: Any?) {
        guard let workspace = selectedWorkspace else { return }
        stopObserving()
        ModelSheetUI.close(window, response: .OK)
        openWorkspace(workspace)
    }

    @objc private func done(_ sender: Any?) {
        stopObserving()
        ModelSheetUI.close(window, response: .OK)
    }

    func stopObserving() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}
