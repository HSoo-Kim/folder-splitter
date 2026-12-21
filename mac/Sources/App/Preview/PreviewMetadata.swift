import AppKit
import AVFoundation
import CoreMedia
import CoreServices
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct PreviewMetadata: @unchecked Sendable {
    var url: URL
    var name: String
    var icon: NSImage
    var isFolder: Bool
    var size: Int64
    var count: Int?
    var kind: String
    var created: Date?
    var modified: Date?
    var lastOpened: Date?
    var tags: [String]
    var dimensions: CGSize?
    var duration: Double?
    var videoSpecs: String? = nil
    var audioSpecs: String? = nil
    var pages: Int?
    var poster: NSImage? = nil
    var typeIdentifier: String?
    var hiddenExtension: Bool
    var locked: Bool
    var owner: String
    var group: String
    var readable: Bool
    var writable: Bool
    var posixPermissions: UInt32? = nil
    var isRemote: Bool = false
    var serverAlias: String? = nil
    var remotePath: String? = nil
    var isLink: Bool = false
    var applications: [URL]
    var defaultApplication: URL?
    var error: String?

    /// Builds remote metadata safely without touching the local filesystem or `NSWorkspace.icon(forFile:)`.
    static func fromRemote(
        url: URL,
        alias: String,
        posixPath: String,
        entry: SftpEntry?,
        error: String? = nil
    ) -> PreviewMetadata {
        let leaf = entry?.name ?? LocationURL.displayName(of: url)
        let isFolder = entry?.isDirectory ?? (posixPath == "/")
        let isLink = entry?.isLink ?? false
        let ext = (leaf as NSString).pathExtension.lowercased()
        let utType = !isFolder && !ext.isEmpty ? UTType(filenameExtension: ext) : nil

        let kind: String
        if isFolder {
            kind = uiText("Folder")
        } else if isLink {
            kind = tr("Symbolic link", "심볼릭 링크", "符号链接", "シンボリックリンク")
        } else if let localized = utType?.localizedDescription, !localized.isEmpty {
            kind = localized
        } else {
            kind = uiText("Server file")
        }

        let symbolName: String
        if isFolder { symbolName = "folder.fill" }
        else if isLink { symbolName = "link" }
        else if utType?.conforms(to: .pdf) == true { symbolName = "doc.richtext" }
        else if utType?.conforms(to: .image) == true { symbolName = "photo" }
        else if utType?.conforms(to: .text) == true || utType?.conforms(to: .sourceCode) == true { symbolName = "doc.text" }
        else { symbolName = "doc" }

        let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) ?? NSImage()

        return PreviewMetadata(
            url: url,
            name: leaf,
            icon: icon,
            isFolder: isFolder,
            size: entry?.size ?? 0,
            count: nil,
            kind: kind,
            created: nil,
            modified: entry?.modifiedUTC,
            lastOpened: nil,
            tags: [],
            dimensions: nil,
            duration: nil,
            videoSpecs: nil,
            audioSpecs: nil,
            pages: nil,
            poster: nil,
            typeIdentifier: utType?.identifier,
            hiddenExtension: false,
            locked: false,
            owner: "—",
            group: "—",
            readable: true,
            writable: true,
            posixPermissions: entry?.permissions,
            isRemote: true,
            serverAlias: alias,
            remotePath: posixPath,
            isLink: isLink,
            applications: [],
            defaultApplication: nil,
            error: error
        )
    }

    static func read(
        _ url: URL,
        includeApplications: Bool = false,
        richDetails: Bool = true,
        includePoster: Bool = false
    ) async -> PreviewMetadata {
        if let remote = LocationURL.sftpPath(from: url) {
            return await readRemote(url: url, remote: remote)
        }

        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [
            .localizedNameKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
            .fileSizeKey, .localizedTypeDescriptionKey, .creationDateKey,
            .contentModificationDateKey, .tagNamesKey, .typeIdentifierKey,
            .hasHiddenExtensionKey, .isUserImmutableKey
        ]
        let result: Result<URLResourceValues, Error> = Result { try url.resourceValues(forKeys: keys) }
        let values = try? result.get()
        let attributes = (try? fm.attributesOfItem(atPath: url.path)) ?? [:]
        let lastOpened = MDItemCreate(kCFAllocatorDefault, url.path as CFString).flatMap {
            MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date
        }
        let posixPermissions = (attributes[.posixPermissions] as? NSNumber)?.uint32Value
        var metadata = PreviewMetadata(
            url: url,
            name: FileName.display(values?.localizedName ?? url.lastPathComponent),
            icon: NSWorkspace.shared.icon(forFile: url.path),
            isFolder: values?.isDirectory == true && values?.isPackage != true,
            size: Int64(values?.fileSize ?? 0),
            kind: values?.localizedTypeDescription ?? tr("Item", "항목", "项目", "項目"),
            created: values?.creationDate,
            modified: values?.contentModificationDate,
            lastOpened: lastOpened,
            tags: values?.tagNames ?? [],
            typeIdentifier: values?.typeIdentifier,
            hiddenExtension: values?.hasHiddenExtension == true,
            locked: values?.isUserImmutable == true,
            owner: attributes[.ownerAccountName] as? String ?? "—",
            group: attributes[.groupOwnerAccountName] as? String ?? "—",
            readable: fm.isReadableFile(atPath: url.path),
            writable: fm.isWritableFile(atPath: url.path),
            posixPermissions: posixPermissions,
            isRemote: false,
            serverAlias: nil,
            remotePath: nil,
            isLink: values?.isSymbolicLink == true,
            applications: [],
            error: nil
        )
        if case .failure(let error) = result {
            metadata.error = error.localizedDescription
            return metadata
        }
        guard richDetails else { return metadata }
        if metadata.isFolder {
            do { metadata.count = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).count }
            catch { metadata.error = error.localizedDescription }
        }
        guard !Task.isCancelled else { return metadata }
        if let type = metadata.typeIdentifier.flatMap(UTType.init) {
            if type.conforms(to: .image), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
               let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
                metadata.dimensions = CGSize(width: width.doubleValue, height: height.doubleValue)
                if includePoster, let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1600
                ] as CFDictionary) {
                    metadata.poster = NSImage(cgImage: thumbnail, size: .zero)
                }
            }
            if type.conforms(to: .pdf), let document = CGPDFDocument(url as CFURL) {
                metadata.pages = document.numberOfPages
                if includePoster, let page = document.page(at: 1) {
                    let bounds = page.getBoxRect(.mediaBox)
                    let scale = min(1, 1024 / max(bounds.width, bounds.height))
                    let width = max(1, Int(bounds.width * scale))
                    let height = max(1, Int(bounds.height * scale))
                    if let context = CGContext(
                        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ) {
                        let rect = CGRect(x: 0, y: 0, width: width, height: height)
                        context.setFillColor(NSColor.white.cgColor)
                        context.fill(rect)
                        context.concatenate(page.getDrawingTransform(.mediaBox, rect: rect, rotate: 0, preserveAspectRatio: true))
                        context.drawPDFPage(page)
                        if let image = context.makeImage() { metadata.poster = NSImage(cgImage: image, size: .zero) }
                    }
                }
            }
            if type.conforms(to: .audio) || type.conforms(to: .movie) {
                await readMediaSpecs(url: url, into: &metadata)
            }
        }
        if includeApplications && !Task.isCancelled {
            metadata.applications = NSWorkspace.shared.urlsForApplications(toOpen: url)
            metadata.defaultApplication = NSWorkspace.shared.urlForApplication(toOpen: url)
        }
        return metadata
    }

    private static func readRemote(url: URL, remote: SftpPath) async -> PreviewMetadata {
        let sftp = await MainActor.run { AppServices.shared?.sftp }
        guard let sftp else {
            return fromRemote(
                url: url,
                alias: remote.alias,
                posixPath: remote.path,
                entry: nil,
                error: uiText("Connect to {0} first.", remote.alias)
            )
        }
        let state = await MainActor.run { sftp.connectionState(for: remote.alias) }
        guard state.isConnected else {
            return fromRemote(
                url: url,
                alias: remote.alias,
                posixPath: remote.path,
                entry: nil,
                error: uiText("Connect to {0} first.", remote.alias)
            )
        }
        do {
            let entry = try await sftp.stat(alias: remote.alias, path: remote.path)
            return fromRemote(url: url, alias: remote.alias, posixPath: remote.path, entry: entry)
        } catch {
            return fromRemote(
                url: url,
                alias: remote.alias,
                posixPath: remote.path,
                entry: nil,
                error: error.localizedDescription
            )
        }
    }

    private static func readMediaSpecs(url: URL, into metadata: inout PreviewMetadata) async {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            if duration.seconds.isFinite && duration.seconds >= 0 {
                metadata.duration = duration.seconds
            }
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            if let track = videoTracks.first {
                let naturalSize = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let transformed = naturalSize.applying(transform)
                let w = abs(transformed.width)
                let h = abs(transformed.height)
                if w > 0 && h > 0 && metadata.dimensions == nil {
                    metadata.dimensions = CGSize(width: w, height: h)
                }
                let fps = try await track.load(.nominalFrameRate)
                var parts: [String] = []
                if w > 0 && h > 0 { parts.append("\(Int(w.rounded())) × \(Int(h.rounded()))") }
                if fps > 0 {
                    let rounded = (Double(fps) * 10).rounded() / 10
                    let fpsText = rounded.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(rounded))" : String(format: "%.1f", rounded)
                    parts.append("\(fpsText) fps")
                }
                if !parts.isEmpty { metadata.videoSpecs = parts.joined(separator: " · ") }
            }
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            if let track = audioTracks.first {
                var parts: [String] = []
                let formats = try await track.load(.formatDescriptions)
                if let desc = formats.first,
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    if asbd.mSampleRate > 0 {
                        let khz = asbd.mSampleRate / 1000.0
                        let khzText = khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))" : String(format: "%.1f", khz)
                        parts.append("\(khzText) kHz")
                    }
                    if asbd.mChannelsPerFrame > 0 {
                        parts.append("\(asbd.mChannelsPerFrame) ch")
                    }
                }
                let bitrate = try await track.load(.estimatedDataRate)
                if bitrate > 0 {
                    parts.append("\(Int((bitrate / 1000.0).rounded())) kbps")
                }
                if !parts.isEmpty { metadata.audioSpecs = parts.joined(separator: " · ") }
            }
        } catch {
            if !Task.isCancelled && metadata.duration == nil {
                metadata.error = error.localizedDescription
            }
        }
    }

    /// Formats a POSIX permission bitmask (e.g. `0o644` -> `"rw-r--r-- (0644)"`).
    static func formatPosixPermissions(_ mode: UInt32) -> String {
        let perms = mode & 0o7777
        let flags: [(UInt32, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x")
        ]
        var chars = flags.map { (perms & $0.0) != 0 ? $0.1 : "-" }
        if (perms & 0o4000) != 0 { chars[2] = chars[2] == "x" ? "s" : "S" }
        if (perms & 0o2000) != 0 { chars[5] = chars[5] == "x" ? "s" : "S" }
        if (perms & 0o1000) != 0 { chars[8] = chars[8] == "x" ? "t" : "T" }
        let octal = String(format: "%04o", perms)
        return "\(String(chars)) (\(octal))"
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    var detailRows: [(String, String)] {
        var rows: [(String, String)] = [
            (uiText("Name"), name),
            (uiText("Kind"), kind)
        ]
        if isRemote, let alias = serverAlias {
            let serverLabel = uiText("Server · {0}", alias)
            let pathText = remotePath ?? "/"
            rows.append((tr("Server", "서버", "服务器", "サーバー"), serverLabel))
            rows.append((tr("Path", "경로", "路径", "パス"), pathText))
        } else {
            rows.append((tr("Path", "경로", "路径", "パス"), PathText.abbreviated(url.deletingLastPathComponent())))
        }
        if !isFolder { rows.append((uiText("Size"), Format.bytes(size))) }
        if let count { rows.append((tr("Contains", "포함 항목", "包含", "内容"), Format.items(count))) }
        if let modified { rows.append((uiText("Date Modified"), Format.date(modified))) }
        if let created { rows.append((uiText("Date Created"), Format.date(created))) }
        if let lastOpened {
            rows.append((tr("Last Opened", "마지막으로 열어 본 날짜", "上次打开", "最後に開いた日"), Format.date(lastOpened)))
        }
        if let dimensions {
            rows.append((tr("Dimensions", "치수", "尺寸", "大きさ"), "\(Int(dimensions.width)) × \(Int(dimensions.height))"))
        }
        if let duration {
            rows.append((tr("Duration", "재생 시간", "时长", "再生時間"), Self.formatDuration(duration)))
        }
        if let videoSpecs {
            rows.append((tr("Video", "비디오", "视频", "ビデオ"), videoSpecs))
        }
        if let audioSpecs {
            rows.append((tr("Audio", "오디오", "音频", "オーディオ"), audioSpecs))
        }
        if let pages {
            rows.append((tr("Pages", "페이지 수", "页数", "ページ数"), pages.formatted()))
        }
        if let posixPermissions {
            rows.append((tr("Permissions", "권한", "权限", "アクセス権"), Self.formatPosixPermissions(posixPermissions)))
        }
        if !tags.isEmpty {
            rows.append((tr("Tags", "태그", "标签", "タグ"), tags.joined(separator: ", ")))
        }
        if let error {
            rows.append((tr("Unavailable", "사용할 수 없음", "不可用", "利用不可"), error))
        }
        return rows
    }

    struct FolderSize: Sendable {
        var bytes: Int64 = 0
        var count = 0
        var error: String?
    }

    static func recursiveSize(_ url: URL) -> FolderSize {
        guard LocationURL.isLocal(url) else {
            return FolderSize(bytes: 0, count: 0, error: nil)
        }
        var result = FolderSize()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, error in result.error = error.localizedDescription; return !Task.isCancelled }
        ) else {
            result.error = tr("This folder could not be read.", "이 폴더를 읽을 수 없습니다.", "无法读取此文件夹。", "このフォルダーを読み取れません。")
            return result
        }
        while !Task.isCancelled, let item = enumerator.nextObject() as? URL {
            result.count += 1
            do {
                let values = try item.resourceValues(forKeys: Set(keys))
                if values.isRegularFile == true { result.bytes += Int64(values.fileSize ?? 0) }
            } catch { result.error = error.localizedDescription }
        }
        return result
    }
}

/// 2-column key/value metadata table matching Windows File Explorer's Details sub-pane
/// (40% muted key column, 60% selectable value column, theme-aware background and custom font).
@MainActor final class PreviewDetailsTableView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let keyColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("key"))
    private let valueColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
    private var rows: [(String, String)] = []

    var detailRows: [(String, String)] { rows }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel(uiText("Details pane"))

        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = NSSize(width: 8, height: 4)
        table.usesAutomaticRowHeights = true
        table.selectionHighlightStyle = .none
        table.backgroundColor = .clear
        table.addTableColumn(keyColumn)
        table.addTableColumn(valueColumn)
        table.dataSource = self
        table.delegate = self

        scroll.drawsBackground = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setRows(_ rows: [(String, String)]) {
        self.rows = rows
        table.reloadData()
        fitColumns()
    }

    func applyTheme() {
        let bg = Palette.listBackground
        layer?.backgroundColor = bg.cgColor
        scroll.backgroundColor = bg
        table.backgroundColor = bg
        table.reloadData()
    }

    override func layout() {
        super.layout()
        fitColumns()
    }

    private func fitColumns() {
        let width = max(120, scroll.contentSize.width - 16)
        let left = max(84, floor(width * 0.40))
        let right = max(60, width - left - 12)
        if abs(keyColumn.width - left) > 1 { keyColumn.width = left }
        if abs(valueColumn.width - right) > 1 { valueColumn.width = right }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let tableColumn else { return nil }
        let isKey = tableColumn === keyColumn
        let id = NSUserInterfaceItemIdentifier(isKey ? "DetailsKeyCell" : "DetailsValueCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let field = NSTextField(wrappingLabelWithString: "")
            field.isSelectable = !isKey
            field.lineBreakMode = isKey ? .byTruncatingTail : .byCharWrapping
            field.maximumNumberOfLines = isKey ? 1 : 0
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: isKey ? 10 : 0),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: isKey ? 0 : -10),
                field.topAnchor.constraint(equalTo: cell.topAnchor, constant: 3),
                field.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -3)
            ])
        }
        let baseFont = Typography.list(SettingsStore.shared.settings.textSize)
        let smallSize = max(11, baseFont.pointSize - 1)
        let font = NSFont(descriptor: baseFont.fontDescriptor, size: smallSize) ?? baseFont
        cell.textField?.font = font
        if isKey {
            cell.textField?.stringValue = rows[row].0
            cell.textField?.textColor = Palette.muted
        } else {
            cell.textField?.stringValue = rows[row].1
            cell.textField?.textColor = Palette.text
        }
        return cell
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }
}

@MainActor final class PreviewDetailGrid: NSStackView {
    private var currentRows: [(String, String)] = []

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        setAccessibilityRole(.group)
        setAccessibilityLabel(uiText("Details"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setRows(_ rows: [(String, String)]) {
        currentRows = rows
        rebuild()
    }

    func applyTheme() {
        rebuild()
    }

    private func rebuild() {
        for child in arrangedSubviews { removeArrangedSubview(child); child.removeFromSuperview() }
        let baseFont = Typography.list(SettingsStore.shared.settings.textSize)
        let labelFont = NSFont(descriptor: baseFont.fontDescriptor, size: max(11, baseFont.pointSize - 1)) ?? .systemFont(ofSize: 11)
        let valueFont = NSFont(descriptor: baseFont.fontDescriptor, size: max(12, baseFont.pointSize)) ?? .systemFont(ofSize: 12)
        for (name, value) in currentRows {
            let label = NSTextField(labelWithString: name)
            label.font = labelFont
            label.textColor = Palette.muted
            let content = NSTextField(wrappingLabelWithString: value)
            content.font = valueFont
            content.textColor = Palette.text
            content.isSelectable = true
            let row = NSStackView(views: [label, content])
            row.alignment = .firstBaseline
            row.spacing = 10
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalToConstant: 88).isActive = true
            content.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }
}

/// Parent notifications are only a hint that an atomic save may have replaced the item.
/// Probe the item's identity/metadata before notifying; sibling writes are not item changes.
@MainActor final class PreviewFileWatcher {
    private final class Monitor: @unchecked Sendable {
        private struct Signature: Equatable {
            let device: dev_t
            let inode: ino_t
            let size: off_t
            let modifiedSeconds: Int
            let modifiedNanos: Int
            let changedSeconds: Int
            let changedNanos: Int
            init?(_ url: URL) {
                guard url.isFileURL else { return nil }
                var value = stat()
                guard lstat(url.path, &value) == 0 else { return nil }
                device = value.st_dev; inode = value.st_ino; size = value.st_size
                modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanos = value.st_mtimespec.tv_nsec
                changedSeconds = value.st_ctimespec.tv_sec; changedNanos = value.st_ctimespec.tv_nsec
            }
        }
        private let queue = DispatchQueue(label: "FolderSplitter.preview-events", qos: .utility)
        private let url: URL
        private let changed: @Sendable () -> Void
        private var itemSource: DispatchSourceFileSystemObject?
        private var parentSource: DispatchSourceFileSystemObject?
        private var signature: Signature?
        private var pending: DispatchWorkItem?
        private var itemChanged = false
        private var stopped = false

        init(_ url: URL, changed: @escaping @Sendable () -> Void) {
            self.url = url; self.changed = changed
            guard url.isFileURL else { return }
            queue.async { [self] in
                signature = Signature(url)
                itemSource = watch(url, item: true)
                parentSource = watch(url.deletingLastPathComponent(), item: false)
            }
        }
        private func watch(_ url: URL, item: Bool) -> DispatchSourceFileSystemObject? {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .attrib, .extend, .revoke], queue: queue)
            source.setEventHandler { [weak self] in self?.schedule(item: item) }
            source.setCancelHandler { close(fd) }; source.resume()
            return source
        }
        private func schedule(item: Bool) {
            guard !stopped else { return }
            itemChanged = itemChanged || item
            guard pending == nil else { return }
            // Fixed coalescing window, not a trailing debounce that can starve during a sync.
            let work = DispatchWorkItem { [weak self] in self?.probe() }
            pending = work
            queue.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
        private func probe() {
            pending = nil
            guard !stopped else { return }
            let next = Signature(url)
            let didChange = itemChanged || next != signature
            itemChanged = false
            if next?.device != signature?.device || next?.inode != signature?.inode {
                itemSource?.cancel(); itemSource = watch(url, item: true)
            }
            signature = next
            if didChange { changed() }
        }
        func stop() {
            queue.async { [self] in
                stopped = true; pending?.cancel(); pending = nil
                itemSource?.cancel(); itemSource = nil
                parentSource?.cancel(); parentSource = nil
            }
        }
    }
    private let monitor: Monitor
    init(_ url: URL, changed: @escaping @MainActor () -> Void) {
        monitor = Monitor(url) { Task { @MainActor in changed() } }
    }
    deinit { monitor.stop() }
}
