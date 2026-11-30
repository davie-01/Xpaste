import AppKit
import UniformTypeIdentifiers

/// 文件条目的列表预览：多个文件，或单个文件已经找不到、没有权限读时用（用户决定，2026-11-30）。
/// 单个能读的文件仍交给系统的快速查看。
///
/// 每行是图标、文件名和右侧的大小；第二行在所有文件同一目录时写文件种类（目录只在列表顶部写一次），
/// 不在同一目录时写各自的上级目录。文件有问题时整行变淡，右侧换成橙色的状态，第二行写原因。
/// 悬停高亮，双击在 Finder 中选中这个文件。按键仍归面板，列表不拿焦点。
enum FileListPreview {
    /// 单个文件的状态。`missing` 用 `fileExists` 当场判断，`denied`、`unreadable` 要真正打开一次，在后台查完再更新。
    enum Status: Equatable {
        case ok, missing, denied, unreadable
        var isProblem: Bool { self != .ok }
    }

    struct Row {
        let url: URL
        var status: Status
        let isDirectory: Bool
        let bytes: Int64?
    }

    /// 最多列出这么多行，再多的只在末尾说还有几个。上千个文件也不一次建上千行视图。
    static let maxRows = 200
    static let rowHeight: CGFloat = 44
    static let headerHeight: CGFloat = 30
    static let listPadding: CGFloat = 4
    static var nameFont: NSFont { NSFont.systemFont(ofSize: 13, weight: .medium) }
    static var detailFont: NSFont { NSFont.systemFont(ofSize: 11) }
    static var trailingFont: NSFont { NSFont.systemFont(ofSize: 12) }

    static func rows(for urls: [URL]) -> [Row] {
        urls.map { url in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                return Row(url: url, status: .missing, isDirectory: url.hasDirectoryPath, bytes: nil)
            }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            let bytes = values?.isRegularFile == true ? values?.fileSize.map(Int64.init) : nil
            return Row(url: url, status: .ok, isDirectory: isDirectory.boolValue, bytes: bytes)
        }
    }

    /// 所有文件都在同一个目录里时返回这个目录。
    static func commonDirectory(_ urls: [URL]) -> URL? {
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        guard parents.count == 1, let path = parents.first else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// 显示用的路径：家目录缩写成 ~。
    static func displayPath(_ url: URL) -> String {
        (url.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath
    }

    /// 单个文件能不能交给快速查看：只有一个文件且还在。没有权限要后台查过才知道，查到后再换成列表。
    static func usesQuickLook(_ urls: [URL]) -> Bool {
        urls.count == 1 && FileManager.default.fileExists(atPath: urls[0].path)
    }

    /// 列表预览的浮层尺寸（用户决定，2026-11-30）：宽度只按最长的文件名量，路径不参与，超出的部分在行里省略中间；
    /// 高度按行数。最小是预览的最小内容区，宽高最大各为屏幕的一半。列表只能竖着滚，不会横向滚动。
    static func popoverSize(for urls: [URL], screenSize: NSSize) -> NSSize {
        let limit = NSSize(width: (screenSize.width / 2).rounded(.down), height: (screenSize.height / 2).rounded(.down))
        let listed = urls.prefix(maxRows)
        // 名称一行：左边图标占 52，右边大小或状态约 96，再留右边距和竖向滚动条的位置。
        let name = listed.map { ($0.lastPathComponent as NSString).size(withAttributes: [.font: nameFont]).width }.max() ?? 0
        let width = name + 52 + 96 + 16 + NSScroller.scrollerWidth(for: .regular, scrollerStyle: NSScroller.preferredScrollerStyle)
        let rowCount = CGFloat(listed.count + (urls.count > maxRows ? 1 : 0))
        let height = (commonDirectory(urls) == nil ? 0 : headerHeight) + rowCount * rowHeight + listPadding * 2
        let minimum = PanelMetrics.previewMinContentSize
        let content = NSSize(width: min(max(ceil(width), minimum.width), limit.width),
                             height: min(max(height, minimum.height), limit.height))
        // 底栏右边有“在 Finder 中显示”，比默认底栏高。
        return NSSize(width: content.width + PanelMetrics.previewContentInset * 2,
                      height: content.height + PanelMetrics.previewHeaderHeight + PanelMetrics.previewButtonFooterHeight)
    }

    /// 底栏：文件个数、有问题的个数、总大小。文件都不在了时显示复制时记下的大小（原版如此，L13）。
    static func footer(_ rows: [Row], recordedBytes: Int64?) -> NSAttributedString {
        var segments: [(String?, String)] = [(nil, rows.count == 1 ? String(localized: "1 个文件") : String(localized: "\(rows.count) 个文件"))]
        let missing = rows.filter { $0.status == .missing }.count
        let denied = rows.filter { $0.status == .denied }.count
        let unreadable = rows.filter { $0.status == .unreadable }.count
        if missing > 0 { segments.append((nil, String(localized: "\(missing) 个找不到"))) }
        if denied > 0 { segments.append((nil, String(localized: "\(denied) 个无权访问"))) }
        if unreadable > 0 { segments.append((nil, String(localized: "\(unreadable) 个无法读取"))) }
        let bytes = rows.compactMap(\.bytes)
        let total = bytes.isEmpty ? (missing == rows.count ? recordedBytes : nil) : bytes.reduce(0, +)
        if let total { segments.append((nil, ByteCountFormatter.string(fromByteCount: total, countStyle: .file))) }
        return PreviewText.footer(segments)
    }
}

/// 文件列表。放在预览浮层的内容区里。
@MainActor
final class FileListView: NSScrollView {
    /// 双击某一行：在 Finder 中选中它。找不到的文件不响应。
    var onReveal: ((URL) -> Void)?
    private(set) var rows: [FileListPreview.Row] = []
    private let document = FlippedView()
    private let header = NSTextField(labelWithString: "")
    private let separator = NSBox()
    private var rowViews: [FileRowView] = []
    private let moreLabel = NSTextField(labelWithString: "")
    private var commonDirectory: URL?
    private var hiddenCount = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        documentView = document
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = PanelMetrics.contentBackgroundColor
        wantsLayer = true
        layer?.cornerRadius = PanelMetrics.previewContentCornerRadius
        layer?.masksToBounds = true
        header.lineBreakMode = .byTruncatingMiddle
        separator.boxType = .separator
        moreLabel.font = FileListPreview.detailFont
        moreLabel.textColor = .tertiaryLabelColor
        moreLabel.alignment = .center
        for sub in [header, separator, moreLabel] { document.addSubview(sub) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ rows: [FileListPreview.Row]) {
        self.rows = rows
        commonDirectory = FileListPreview.commonDirectory(rows.map(\.url))
        rowViews.forEach { $0.removeFromSuperview() }
        let listed = rows.prefix(FileListPreview.maxRows)
        rowViews = listed.map { _ in
            let view = FileRowView()
            view.onDoubleClick = { [weak self] url in self?.onReveal?(url) }
            document.addSubview(view)
            return view
        }
        hiddenCount = rows.count - listed.count
        moreLabel.isHidden = hiddenCount == 0
        moreLabel.stringValue = String(localized: "还有 \(hiddenCount) 个文件未列出")
        header.isHidden = commonDirectory == nil
        separator.isHidden = commonDirectory == nil
        if let commonDirectory {
            let line = NSMutableAttributedString(string: String(localized: "位于") + "  ",
                                                 attributes: [.font: FileListPreview.trailingFont, .foregroundColor: NSColor.tertiaryLabelColor])
            line.append(NSAttributedString(string: FileListPreview.displayPath(commonDirectory),
                                           attributes: [.font: FileListPreview.trailingFont, .foregroundColor: NSColor.secondaryLabelColor]))
            // 带格式的文字按自己的段落样式排，标签上的 lineBreakMode 不起作用，省略方式要写进文字里（用户真机，2026-11-30）。
            // 省略整行的中间：开头的“位于”和路径结尾都留着。
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingMiddle
            line.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: line.length))
            header.attributedStringValue = line
            header.toolTip = commonDirectory.path
        }
        refreshRows()
        contentView.scroll(to: .zero)
        needsLayout = true
    }

    /// 后台查到没有权限或读取出错的文件后更新那几行。
    func update(statuses: [URL: FileListPreview.Status]) {
        for index in rows.indices {
            if let status = statuses[rows[index].url] { rows[index].status = status }
        }
        refreshRows()
    }

    private func refreshRows() {
        for (view, row) in zip(rowViews, rows) { view.configure(row, showsPath: commonDirectory == nil) }
    }

    override func layout() {
        super.layout()
        let width = contentSize.width
        var y = FileListPreview.listPadding
        if commonDirectory != nil {
            header.frame = NSRect(x: 12, y: y + 6, width: width - 24, height: 17)
            separator.frame = NSRect(x: 10, y: y + FileListPreview.headerHeight - 1, width: width - 20, height: 1)
            y += FileListPreview.headerHeight
        }
        for view in rowViews {
            view.frame = NSRect(x: 0, y: y, width: width, height: FileListPreview.rowHeight)
            y += FileListPreview.rowHeight
        }
        if hiddenCount > 0 {
            moreLabel.frame = NSRect(x: 0, y: y + 14, width: width, height: 15)
            y += FileListPreview.rowHeight
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y + FileListPreview.listPadding, contentSize.height))
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 列表里的一行。
@MainActor
private final class FileRowView: NSView {
    var onDoubleClick: ((URL) -> Void)?
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let trailing = NSTextField(labelWithString: "")
    private var row: FileListPreview.Row?
    private var showsPath = false
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.font = FileListPreview.nameFont
        name.lineBreakMode = .byTruncatingMiddle
        detail.font = FileListPreview.detailFont
        detail.lineBreakMode = .byTruncatingMiddle
        detail.textColor = .secondaryLabelColor
        trailing.font = FileListPreview.trailingFont
        trailing.alignment = .right
        for sub in [icon, name, detail, trailing] { addSubview(sub) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ row: FileListPreview.Row, showsPath: Bool) {
        self.row = row
        self.showsPath = showsPath
        detail.lineBreakMode = showsPath ? .byTruncatingMiddle : .byTruncatingTail
        let url = row.url
        name.stringValue = url.lastPathComponent
        // 名称和路径省略时，鼠标移上去显示完整的文字（用户决定，2026-11-30）。
        name.toolTip = url.lastPathComponent
        if row.status == .missing {
            icon.image = NSWorkspace.shared.icon(for: row.isDirectory ? .folder : UTType(filenameExtension: url.pathExtension) ?? .data)
        } else {
            icon.image = NSWorkspace.shared.icon(forFile: url.path)
        }
        let problem = row.status.isProblem
        icon.alphaValue = problem ? 0.45 : 1
        name.textColor = problem ? .tertiaryLabelColor : .labelColor
        trailing.textColor = problem ? .systemOrange : .secondaryLabelColor
        switch row.status {
        case .ok:
            trailing.stringValue = row.isDirectory ? String(localized: "文件夹")
                : row.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        case .missing: trailing.stringValue = String(localized: "找不到")
        case .denied: trailing.stringValue = String(localized: "无权访问")
        case .unreadable: trailing.stringValue = String(localized: "无法读取")
        }
        // 第二行：不同目录时写上级目录（问题看右侧的状态）；同一目录时写种类，有问题时写原因。
        if showsPath {
            detail.stringValue = FileListPreview.displayPath(url.deletingLastPathComponent())
            detail.toolTip = url.deletingLastPathComponent().path
        } else {
            switch row.status {
            case .ok: detail.stringValue = Self.kind(of: url, isDirectory: row.isDirectory)
            case .missing: detail.stringValue = String(localized: "可能已移动、重命名或删除")
            case .denied:
                let folder = FileManager.default.displayName(atPath: FileAccess.protectedFolder(containing: url).path)
                detail.stringValue = String(localized: "XPaste 没有访问“\(folder)”的权限")
            case .unreadable: detail.stringValue = String(localized: "读取文件时出错")
            }
            detail.toolTip = detail.stringValue
        }
        updateTrackingAreas()
        needsLayout = true
        needsDisplay = true
    }

    private static func kind(of url: URL, isDirectory: Bool) -> String {
        if let kind = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription { return kind }
        if isDirectory { return String(localized: "文件夹") }
        return UTType(filenameExtension: url.pathExtension)?.localizedDescription ?? ""
    }

    private var acceptsActions: Bool { row.map { $0.status != .missing } ?? false }

    override func layout() {
        super.layout()
        let width = bounds.width
        icon.frame = NSRect(x: 12, y: 6, width: 32, height: 32)
        trailing.sizeToFit()
        let trailingWidth = min(trailing.frame.width, 120)
        // 第二行是路径时它伸到右边，右侧的大小或状态就和名称同一行；否则在两行之间居中。
        trailing.frame = NSRect(x: width - 12 - trailingWidth, y: showsPath ? 5 : 13, width: trailingWidth, height: 17)
        name.frame = NSRect(x: 52, y: 5, width: max(0, trailing.frame.minX - 10 - 52), height: 17)
        detail.frame = NSRect(x: 52, y: 23, width: max(0, (showsPath ? width - 12 : trailing.frame.minX - 10) - 52), height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering, acceptsActions else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // 浮层所在的应用通常不在前台，要 activeAlways 才收得到进出事件。
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2, acceptsActions, let row else { return }
        onDoubleClick?(row.url)
    }
}
