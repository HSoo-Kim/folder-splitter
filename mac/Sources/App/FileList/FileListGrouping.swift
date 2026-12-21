import AppKit

/// Collapsible group container row displayed in `NSOutlineView` when `viewSettings.groupBy != .none`.
final class FileGroupNode: NSObject {
    let id: String
    let title: String
    var children: [FileNode]

    init(id: String, title: String, children: [FileNode]) {
        self.id = id
        self.title = title
        self.children = children
    }
}

/// Groups file nodes by Kind or Windows' 7 Modified-date buckets.
enum FileListGrouper {
    enum DateBucket: Int, CaseIterable {
        case today = 0
        case yesterday
        case earlierThisWeek
        case lastWeek
        case earlierThisMonth
        case earlierThisYear
        case aLongTimeAgo

        var id: String { "date.\(rawValue)" }

        var title: String {
            switch self {
            case .today: return tr("Today", "오늘", "今天", "今日")
            case .yesterday: return tr("Yesterday", "어제", "昨天", "昨日")
            case .earlierThisWeek: return tr("Earlier this week", "이번 주 초", "本周早些时候", "今週初め")
            case .lastWeek: return tr("Last week", "지난주", "上周", "先週")
            case .earlierThisMonth: return tr("Earlier this month", "이번 달 초", "本月早些时候", "今月初め")
            case .earlierThisYear: return tr("Earlier this year", "올해 초", "今年早些时候", "今年初め")
            case .aLongTimeAgo: return tr("A long time ago", "오래전", "很久以前", "ずっと前")
            }
        }
    }

    static func dateBucket(for date: Date?, now: Date = Date(), calendar: Calendar = .current) -> DateBucket {
        guard let date else { return .aLongTimeAgo }
        let startOfToday = calendar.startOfDay(for: now)
        if date >= startOfToday { return .today }

        if let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday),
           date >= startOfYesterday {
            return .yesterday
        }

        let startOfWeek = calendar.dateInterval(of: .weekOfYear, for: startOfToday)?.start ?? startOfToday
        if date >= startOfWeek {
            return .earlierThisWeek
        }

        if let startOfLastWeek = calendar.date(byAdding: .day, value: -7, to: startOfWeek),
           date >= startOfLastWeek {
            return .lastWeek
        }

        let startOfMonth = calendar.dateInterval(of: .month, for: startOfToday)?.start ?? startOfToday
        if date >= startOfMonth {
            return .earlierThisMonth
        }

        let startOfYear = calendar.dateInterval(of: .year, for: startOfToday)?.start ?? startOfToday
        if date >= startOfYear {
            return .earlierThisYear
        }

        return .aLongTimeAgo
    }

    static func group(
        _ nodes: [FileNode],
        by mode: GroupBy,
        foldersFirst: Bool,
        ascending: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [FileGroupNode] {
        switch mode {
        case .none:
            return []
        case .modified:
            var buckets: [DateBucket: [FileNode]] = [:]
            for node in nodes {
                let bucket = dateBucket(for: node.item.modified, now: now, calendar: calendar)
                buckets[bucket, default: []].append(node)
            }
            let orderedBuckets = ascending ? DateBucket.allCases.reversed() : Array(DateBucket.allCases)
            return orderedBuckets.compactMap { bucket in
                guard let children = buckets[bucket], !children.isEmpty else { return nil }
                return FileGroupNode(id: bucket.id, title: bucket.title, children: children)
            }
        case .kind:
            var groups: [String: (isFolder: Bool, nodes: [FileNode])] = [:]
            for node in nodes {
                let label = node.item.kind.isEmpty
                    ? (node.item.isDirectory ? uiText("Folder") : tr("File", "파일", "文件", "ファイル"))
                    : node.item.kind
                var entry = groups[label] ?? (isFolder: node.item.isDirectory, nodes: [])
                if node.item.isDirectory { entry.isFolder = true }
                entry.nodes.append(node)
                groups[label] = entry
            }
            let sortedKeys = groups.keys.sorted { lhs, rhs in
                if foldersFirst {
                    let lf = groups[lhs]?.isFolder ?? false
                    let rf = groups[rhs]?.isFolder ?? false
                    if lf != rf { return lf }
                }
                let cmp = lhs.localizedStandardCompare(rhs)
                return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
            }
            return sortedKeys.compactMap { key in
                guard let children = groups[key]?.nodes, !children.isEmpty else { return nil }
                return FileGroupNode(id: "kind.\(key.lowercased())", title: key, children: children)
            }
        }
    }
}

/// Themed collapsible group header row matching Windows `ShellViewHost.Groups.cs`:
/// label + count, horizontal hairline rule, and collapsible chevron on the right.
@MainActor
final class FileGroupHeaderView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("FileGroupHeader")

    private let titleLabel = NSTextField(labelWithString: "")
    private let ruleView = NSView()
    private let chevronButton = NSButton()
    var onToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        ruleView.wantsLayer = true
        ruleView.translatesAutoresizingMaskIntoConstraints = false
        ruleView.heightAnchor.constraint(equalToConstant: 1).isActive = true

        chevronButton.isBordered = false
        chevronButton.title = ""
        chevronButton.imageScaling = .scaleProportionallyDown
        chevronButton.target = self
        chevronButton.action = #selector(togglePressed(_:))
        chevronButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            chevronButton.widthAnchor.constraint(equalToConstant: 18),
            chevronButton.heightAnchor.constraint(equalToConstant: 18)
        ])

        let stack = NSStackView(views: [titleLabel, ruleView, chevronButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Metrics.s
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.s),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.s),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        textField = titleLabel
    }

    required init?(coder: NSCoder) { fatalError("init(frame:) required") }

    func configure(title: String, count: Int, collapsed: Bool, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        let textSize = SettingsStore.shared.settings.textSize
        let baseFont = FileListTypography.list(textSize)
        titleLabel.font = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
        titleLabel.stringValue = "\(title) (\(count))"
        titleLabel.textColor = Palette.text
        layer?.backgroundColor = Palette.listBackground.cgColor
        ruleView.layer?.backgroundColor = Palette.border.cgColor

        let symbol = collapsed ? "chevron.right" : "chevron.down"
        chevronButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: collapsed ? uiText("Expand group") : uiText("Collapse group"))
        chevronButton.contentTintColor = Palette.muted
        setAccessibilityLabel("\(title), \(count)")
    }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }

    @objc private func togglePressed(_ sender: Any?) {
        onToggle?()
    }
}

/// Resolves the active file list font honoring `AppSettings.fontFamily` via `NSFontManager`
/// so family names (e.g. "Apple SD Gothic Neo", "Helvetica Neue", "Pretendard") always apply.
@MainActor
enum FileListTypography {
    private static func pointSize(for size: TextSize) -> CGFloat {
        switch size {
        case .small: return 12
        case .medium: return 13
        case .large: return 15
        }
    }

    static func list(_ size: TextSize) -> NSFont {
        let pt = pointSize(for: size)
        if let family = SettingsStore.shared.settings.fontFamily, !family.isEmpty {
            if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: pt) {
                return font
            }
            if let font = NSFont(name: family, size: pt) {
                return font
            }
        }
        return Typography.list(size)
    }

    static func listSecondary(_ size: TextSize) -> NSFont {
        let pt = pointSize(for: size)
        if let family = SettingsStore.shared.settings.fontFamily, !family.isEmpty {
            let base = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: pt)
                ?? NSFont(name: family, size: pt)
            if let base {
                let descriptor = base.fontDescriptor.addingAttributes([
                    .featureSettings: [[
                        NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                        NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
                    ]]
                ])
                return NSFont(descriptor: descriptor, size: pt) ?? base
            }
        }
        return Typography.listSecondary(size)
    }
}
