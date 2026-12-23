import AppKit
import ClipboardKit
import PasteCore

/// 无边框、不激活应用的面板：自己能成为 key 窗口接收键盘，但原应用保持前台。
class ClipPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 后台应用没有“编辑”菜单，文本框里的标准编辑快捷键要自己转发给第一响应者。
    /// ⌘F：第一次展开搜索，搜索中再按一次打开筛选。不论焦点在哪都要生效。
    var onSettings: (() -> Void)?
    var onCommandF: (() -> Void)?
    /// ⌘G：定位原列表。搜索框和卡片区都要生效，排在文本框自己的处理（查找下一个）之前。返回 true 表示已处理。
    var onCommandG: (() -> Bool)?
    var onNavigationKey: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onNavigationKey?(event) == true { return true }
        if event.shortcutFlags == .command, event.keyCode == 5, onCommandG?() == true { return true }
        if super.performKeyEquivalent(with: event) { return true }
        let flags = event.shortcutFlags
        if flags == .command, event.keyCode == 3, let onCommandF {
            onCommandF()
            return true
        }
        if flags == .command, event.keyCode == 43, let onSettings {
            onSettings()
            return true
        }
        guard firstResponder is NSTextView else { return false }
        let action: Selector? = switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("v", .command): #selector(NSText.paste(_:))
        case ("c", .command): #selector(NSText.copy(_:))
        case ("x", .command): #selector(NSText.cut(_:))
        case ("a", .command): #selector(NSText.selectAll(_:))
        case ("z", .command): Selector(("undo:"))
        case ("z", [.command, .shift]): Selector(("redo:"))
        default: nil
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: nil, from: self)
    }
}

/// 不显示滚动条的滚动视图。集合视图换布局时会把滚动条重新打开，所以直接钉死。
final class BarelessScrollView: NSScrollView {
    override var hasHorizontalScroller: Bool { get { false } set {} }
    override var hasVerticalScroller: Bool { get { false } set {} }

    /// 为 true 时，鼠标滚轮的上下滚动当作左右滚动（设置里的“用鼠标滚轮滚动卡片”）。每次滚动时读，设置改了立即生效。
    var convertsVerticalWheel: () -> Bool = { false }

    override func scrollWheel(with event: NSEvent) {
        // 换轴后一律交给系统处理：平滑推进、惯性和到头回弹都和按住 ⇧ 滚动时同一套机制。
        // 1.0.2 曾对按像素计的事件直接移动视口，惯性事件虽然都应用了，但每个事件直接跳位、到头不回弹，
        // 用户真机觉得 Mac Mouse Fix 的平滑惯性没了（日志对照：两种情况惯性事件数量和位移相同）。
        if convertsVerticalWheel(), let horizontal = Self.horizontalWheelEvent(from: event) {
            super.scrollWheel(with: horizontal)
        } else {
            super.scrollWheel(with: event)
        }
    }

    /// 是不是鼠标滚轮发出的滚动（不是触控板、妙控鼠标）。
    /// - 没有手势阶段（phase、momentumPhase 都为空）：硬件滚轮。
    /// - 有手势阶段、但事件是别的程序发出来的（来源进程号不为 0）：Mac Mouse Fix、Mos 这类平滑滚动工具把滚轮
    ///   转成了触控板那样带手势阶段和惯性的事件（用户真机实测：经 Mac Mouse Fix 的滚轮事件全带手势阶段，来源是它的进程）。
    /// - 有手势阶段、来源进程号为 0：触控板或妙控鼠标的硬件事件，本来就能左右滑，不当作滚轮。
    ///   触控板左右滑的过程中夹着不少单个“纯纵向”事件，逐个换轴会抖，所以必须排除。
    static func isMouseWheel(_ event: NSEvent) -> Bool {
        if event.phase.isEmpty, event.momentumPhase.isEmpty { return true }
        return (event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0) != 0
    }

    /// 把鼠标滚轮的上下滚动换成左右滚动：两个轴对调后交给系统照常处理，速度和方向与按住 ⇧ 滚动一样。
    /// 只换鼠标滚轮（见 `isMouseWheel`），已经带横向分量的（倾斜滚轮、按着 ⇧）也不动。
    static func horizontalWheelEvent(from event: NSEvent) -> NSEvent? {
        guard event.type == .scrollWheel, isMouseWheel(event), !event.modifierFlags.contains(.shift),
              event.scrollingDeltaX == 0, event.scrollingDeltaY != 0, let cg = event.cgEvent?.copy() else { return nil }
        // 先把纵轴的三组值都读出来，再按 整数 → 定点数 → 像素 的顺序写。写定点数会重算像素位移，
        // 像素放在前面写会被冲掉：高精度滚轮（按像素计、没有手势阶段）换轴后横向位移变成 0。
        let lines = cg.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let fixed = cg.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let points = cg.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        cg.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: lines)
        cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixed)
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: points)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
        return NSEvent(cgEvent: cg)
    }
}

/// 面板上缘：拖动调整高度，双击恢复默认高度，右键锁定或恢复（面板高度的全部操作都在这里，“…”菜单里另有一份）。
/// 指针移上来时整条上边框柔和地发光（`PanelEdgeGlowView`），表示可以拖；锁定时不发光，光标也不变。
final class ResizeHandleView: NSView {
    /// 参数是相对按下时的纵向位移（向上为正，取自拖动事件自身的窗口坐标）；`ended` 为 true 表示松手。
    var onDrag: ((_ delta: CGFloat, _ ended: Bool) -> Void)?
    /// 按下开始拖动（不是双击）。面板借这个时机把窗口临时向上扩展，见 `PanelController.beginHeightDrag()`。
    var onDragBegan: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    /// 锁着的时候按下了（拖动或双击）。
    var onLockedPress: (() -> Void)?
    /// 指针进出上缘、开始或结束拖动；参数是柔光该不该亮（只在悬停时亮，拖动时熄灭）。
    var onHighlight: ((Bool) -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var isLocked = false {
        didSet {
            updateHighlight()
            window?.invalidateCursorRects(for: self)
            if hovering { updateCursor() }
        }
    }
    /// 现在还能往哪边拖：到了最高只能往下（向里收），到了最低只能往上（向外放）。光标的箭头跟着变。
    var directions: NSCursor.FrameResizeDirection.Set = .all {
        didSet {
            guard directions != oldValue else { return }
            window?.invalidateCursorRects(for: self)
            if hovering || dragging { updateCursor() }
        }
    }
    private var startY: CGFloat = 0
    /// 最近一个事件相对按下时的位移；面板在拖动中被收起时用它收尾。
    private var lastDelta: CGFloat = 0
    var isDragging: Bool { dragging }
    private var dragging = false { didSet { updateHighlight() } }
    private var hovering = false { didSet { updateHighlight() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(String(localized: "面板高度"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 系统原生的窗口边缘调整光标（上下两个三角形）。
    private var resizeCursor: NSCursor { NSCursor.frameResize(position: .top, directions: directions) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    // 光标直接在指针进出、移动时设：面板不是 key 窗口时（比如焦点在预览浮层上）光标区域不起作用，
    // 以前会出现柔光亮了、光标却还是箭头，要点一下才变（用户真机）。
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateCursor()
    }
    override func mouseMoved(with event: NSEvent) { updateCursor() }
    override func cursorUpdate(with event: NSEvent) { updateCursor() }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        if !dragging { NSCursor.arrow.set() }
    }

    private func updateCursor() {
        if isLocked { NSCursor.arrow.set() } else { resizeCursor.set() }
    }

    override func resetCursorRects() {
        if !isLocked { addCursorRect(bounds, cursor: resizeCursor) }
    }

    override func mouseDown(with event: NSEvent) {
        guard !isLocked else { onLockedPress?(); return }
        if event.clickCount == 2 {
            dragging = false
            onDoubleClick?()
            return
        }
        // 和原版一样用事件自身的窗口坐标：面板底边贴屏底不动，窗口坐标在拖动中是稳定的；
        // 不读处理时的 NSEvent.mouseLocation，那是“现在”的指针，和这个事件对不上。
        startY = event.locationInWindow.y
        lastDelta = 0
        dragging = true
        onDragBegan?()
        updateCursor()
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        lastDelta = event.locationInWindow.y - startY
        onDrag?(lastDelta, false)
        // 拖动中指针会离开这条窄窄的热区，光标保持调整的样子。
        updateCursor()
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        lastDelta = event.locationInWindow.y - startY
        endDrag()
    }

    /// 结束拖动：松手和面板在拖动中被收起走同一条路（收起后松手不会再送到这里）。
    func endDrag() {
        guard dragging else { return }
        dragging = false
        onDrag?(lastDelta, true)
        // 面板已把窗口和热区恢复原样，按指针此刻是否还在上缘上决定悬停状态和光标。
        if let window {
            hovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
        if hovering { updateCursor() } else { NSCursor.arrow.set() }
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    /// 只有没锁定、指针悬停在上缘上时才亮；开始拖动就熄灭（拖动中柔光窗口不跟着更新），锁定时、指针不在上缘时都不亮。
    private func updateHighlight() { onHighlight?(!isLocked && hovering && !dragging) }

    #if DEBUG
    func debugHover(_ value: Bool) { hovering = value }
    #endif
}

/// 上缘可拖时的柔光：从面板上边缘往上、向面板外面散开的一片渐变光，贴着边缘最亮，往上淡到透明，左右两端也淡出，没有硬边
/// （用户真机：原先的细线加光晕太显眼；参考图是边缘处自然透出的一片光，方向是从下往上）。
final class PanelEdgeGlowView: NSView {
    /// 左右两端只在这么宽（点）的一段里淡出：大约是玻璃上角圆角的两倍，柔光基本铺满整条上缘。
    /// 以前按宽度的 12% 淡出，宽屏上两端各有两百多点在淡出，看着像中间鼓起一块（用户真机）。
    static let sideFade: CGFloat = 56
    /// 贴着面板边缘处的最高不透明度。
    static let peakAlpha: CGFloat = 0.42

    private let glow = CAGradientLayer()
    private let fade = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(glow)
        // 下亮上透：贴着面板边缘最亮，往上按高斯曲线衰减、顶边归零，色标取密一些，看不出分段。
        glow.locations = Self.verticalStops.map { NSNumber(value: Double($0.location)) }
        glow.startPoint = CGPoint(x: 0.5, y: 0)
        glow.endPoint = CGPoint(x: 0.5, y: 1)
        // 左右淡出用横向的透明度渐变做遮罩。
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        glow.mask = fade
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.frame = bounds
        fade.frame = bounds
        // 两端淡出是固定长度，位置要按当前宽度换算。
        let stops = Self.sideStops(width: bounds.width)
        fade.locations = stops.map { NSNumber(value: Double($0.location)) }
        fade.colors = stops.map { CGColor(gray: 0, alpha: $0.alpha) }
        CATransaction.commit()
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// 纵向色标：`t` 从边缘（0）到顶（1），不透明度 = 峰值 × 高斯衰减 × (1 − t)，乘 (1 − t) 让顶边正好归零。
    static let verticalStops: [(location: CGFloat, alpha: CGFloat)] = (0...16).map { i in
        let t = CGFloat(i) / 16
        return (t, peakAlpha * exp(-t * t / (2 * 0.34 * 0.34)) * (1 - t))
    }

    /// 横向遮罩色标：两端各 `sideFade` 点内按 smoothstep 从 0 升到 1，中间全亮。
    static func sideStops(width: CGFloat) -> [(location: CGFloat, alpha: CGFloat)] {
        let span = min(sideFade / max(width, 1), 0.5)
        let ramp = (0...8).map { i -> (CGFloat, CGFloat) in
            let u = CGFloat(i) / 8
            return (u * span, u * u * (3 - 2 * u))
        }
        return ramp + ramp.reversed().map { (1 - $0.0, $0.1) }
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            glow.colors = Self.verticalStops.map { accent.withAlphaComponent($0.alpha).cgColor }
        }
    }
}

/// 放柔光的透明小窗口，贴在面板上边缘的正上方。面板窗口的上边就是玻璃的上边，窗口外面画不了，所以另开一个；不接收鼠标。
@MainActor
final class PanelEdgeGlowWindow {
    /// 光往上散开的高度。留足高度，衰减才显得柔和（18 点时过渡太急，用户真机觉得硬）。
    static let depth: CGFloat = 32
    private var window: NSPanel?
    private(set) var isLit = false

    private func makeWindow() -> NSPanel {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: Self.depth), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        // 和面板同一层（菜单栏级）。
        window.level = .mainMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.animationBehavior = .none
        window.alphaValue = 0
        window.contentView = PanelEdgeGlowView()
        WindowSharing.apply(to: window)
        return window
    }

    /// `edge` 是玻璃面板在屏幕上的范围；光放在它的上边缘之上，和它一样宽。
    func follow(_ edge: NSRect) {
        window?.setFrame(NSRect(x: edge.minX, y: edge.maxY, width: edge.width, height: Self.depth), display: true)
    }

    func setLit(_ lit: Bool, along edge: NSRect) {
        guard lit != isLit else { return }
        isLit = lit
        let window = self.window ?? makeWindow()
        self.window = window
        if lit {
            follow(edge)
            window.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = lit ? 0.18 : 0.3
            window.animator().alphaValue = lit ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.isLit == false { window.orderOut(nil) } }
        })
    }
}

/// 锁定高度时挂在面板右上圆角上的锁，斜着挂。点它解锁；锁着时去拖上缘，它会晃一下。
final class PanelLockBadge: NSButton {
    static let side: CGFloat = 20
    static let tilt: CGFloat = -18

    override init(frame: NSRect) {
        super.init(frame: frame)
        image = Self.tiltedLock()
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = .secondaryLabelColor
        toolTip = String(localized: "面板高度已锁定，点按解锁")
        setAccessibilityLabel(String(localized: "面板高度已锁定，点按解锁"))
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 2
        layer?.shadowOffset = CGSize(width: 0, height: -1)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 锁的符号转一个角度画好（视图本身不转，免得和自动布局打架）。模板图，颜色跟着 `contentTintColor`。
    static func tiltedLock() -> NSImage {
        guard let symbol = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold)) else { return NSImage() }
        let size = NSSize(width: side, height: side)
        let image = NSImage(size: size, flipped: false) { rect in
            let transform = NSAffineTransform()
            transform.translateX(by: rect.midX, yBy: rect.midY)
            transform.rotate(byDegrees: tilt)
            transform.concat()
            symbol.draw(in: NSRect(x: -symbol.size.width / 2, y: -symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// 左右晃一下。
    func shake() {
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, -3, 3, -2, 2, -1, 0]
        animation.duration = 0.4
        animation.isAdditive = true
        layer?.add(animation, forKey: "shake")
    }
}

/// 把按键先交给控制器处理的集合视图。
final class CardCollectionView: NSCollectionView {
    var keyHandler: ((NSEvent) -> Bool)?
    /// 右键点在某张卡片上时给出菜单。
    var menuHandler: ((IndexPath) -> NSMenu?)?
    /// 选中的那一条在列表里的位置。卡片区有焦点时，辅助功能的焦点落在这张卡片上。
    var focusedIndex: (() -> Int?)?
    /// 双击某张卡片。由控制器的手势处理在第二次松手时调用。
    var doubleClickHandler: ((IndexPath) -> Void)?
    /// 卡片上的鼠标手势（选中、单击、双击、起拖）交给控制器统一处理（原版 Paste 6.6.2 的做法）。
    /// 按下时返回 true 表示由控制器接管，这次按住期间的拖动和松手也交给它；返回 false 照常交给集合视图（空白处、⌃ 点按）。
    var cardMouseDown: ((NSEvent) -> Bool)?
    var cardMouseDragged: ((NSEvent) -> Bool)?
    var cardMouseUp: ((NSEvent) -> Bool)?

    override func mouseDown(with event: NSEvent) {
        if cardMouseDown?(event) == true { return }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if cardMouseDragged?(event) == true { return }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if cardMouseUp?(event) == true { return }
        super.mouseUp(with: event)
    }

    override var accessibilityFocusedUIElement: Any? {
        guard let index = focusedIndex?(), let item = item(at: IndexPath(item: index, section: 0)) else { return super.accessibilityFocusedUIElement }
        return item
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return menuHandler?(path)
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) != true { super.keyDown(with: event) }
    }

    /// 应用在前台时（例如设置窗口开着）“编辑”菜单会先截走 ⌘A、⌘Z 等组合，卡片区有焦点时先交给控制器。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), window?.firstResponder === self, keyHandler?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class PanelController: NSObject {
    /// 主面板窗口。
    var window: NSWindow { panel }
    var onSettings: (() -> Void)?

    /// 用户选定了要粘贴的条目。面板此时已隐藏。
    /// `direct` 为 false 时只写剪贴板，不向目标应用发粘贴。
    /// 多选时是好几条，按面板上的显示顺序排列。
    var onPaste: (([ClipSummary], _ plainText: Bool, _ direct: Bool, _ target: NSRunningApplication?) -> Void)?
    /// 批量删除前的确认，参数是条数。默认弹确认框；自检里换掉。
    /// 批量删除前确认。第二个参数表示删除后还能不能撤销。
    lazy var confirmBatchDelete: (Int, Bool) -> Bool = { [weak self] in self?.askBeforeDeleting(count: $0, undoable: $1) ?? false }
    /// 更多菜单里的暂停：nil 表示一直暂停到手动恢复，否则是秒数。
    var onPause: ((TimeInterval?) -> Void)?
    /// 把这些条目（按面板顺序）加进 Stack，没开时先打开。
    var onAddToStack: (([ClipSummary]) -> Void)?
    var isStackOpen: () -> Bool = { false }
    var onResume: (() -> Void)?
    /// 供更多菜单显示当前的暂停状态。
    var pauseStatus: () -> (isPaused: Bool, until: Date?) = { (false, nil) }

    private let store: HistoryStore
    private let panel: ClipPanel
    private let collectionView = CardCollectionView()
    private let scrollView = BarelessScrollView()
    /// 提示容器：面板一直持有同一个实例，放在滚动内容里、排在第一张历史卡片之前，和卡片一起横向滚动（原版如此）。
    /// 它不是集合视图的元素，不参与历史卡片的索引、选中和方向键移动。
    private let tips = NSStackView()
    private var displayedTips: [PanelTip]?
    /// 这次面板显示期间点 × 关掉的提示。下次显示面板时清空，条件仍成立的提示重新出现。
    private var tipsClosedForThisShow: Set<PanelTip> = []
    private var tipSizeConstraints: [NSLayoutConstraint] = []
    private let layout = CardsFlowLayout()
    private var scrollHeightConstraint: NSLayoutConstraint?
    private let resizeHandle = ResizeHandleView()
    private let edgeGlow = PanelEdgeGlowWindow()
    private let lockBadge = PanelLockBadge()
    /// 拖动上缘时显示的当前高度，在工具栏左端（暂停图标之后），松手隐藏。
    private let heightLabel = NSTextField(labelWithString: "")
    private let statusStack = NSStackView()
    /// 玻璃顶边距窗口顶边的距离：平时为 0；拖上缘时窗口临时向上扩展，玻璃靠它留在原位。
    private var glassTopConstraint: NSLayoutConstraint?
    private var handleLeadingConstraint: NSLayoutConstraint?
    private var handleTrailingConstraint: NSLayoutConstraint?
    private var handleHeightConstraint: NSLayoutConstraint?
    /// 正在拖上缘时窗口临时扩展到的顶边（屏幕坐标）；不在拖时为 nil。
    private var heightDragWindowTop: CGFloat?
    private var heightAnimation: Timer?

    /// 面板高度，用户拖动上缘调整后会记住。
    private var panelHeight: CGFloat = {
        let stored = AppPreferences.shared.panelHeight
        let height = stored > 0 ? stored : PanelMetrics.windowHeight
        return min(max(height, PanelMetrics.minWindowHeight), PanelMetrics.maxWindowHeight)
    }()
    private var heightAtDragStart: CGFloat?
    private var isCompact: Bool { PanelMetrics.isCompact(windowHeight: panelHeight) }
    private let searchBar = SearchBar()
    private var searchField: NSTextField { searchBar.textField }
    private lazy var toolbar = ToolbarView(searchBar: searchBar)
    private let filterPanel = FilterPanel()
    private let preview = PreviewPopover()
    private let editor = EditorController()
    /// 编辑保存或新建之后调用，参数是变化后的条目。
    var onContentEdited: ((ClipSummary) -> Void)?
    private var filter = FilterState()
    private let emptyLabel = NSTextField(labelWithString: "")
    /// 暂停采集期间显示在面板左上角（原版如此）。
    private let pauseIndicator = NSImageView()

    private var scope: ClipQuery.Scope = .history
    /// 最近的删除，供 ⌘Z 撤销。只在内存里，退出即失效。
    private var undoStack: [[RestorableClip]] = []
    private static let undoLimit = 10
    /// 撤销要把被删条目的全部内容留在内存里，恢复时逐条重新入库。一次删除超过这些就不留副本（L102）：
    /// 实测 1 万条（含 500 张 500 KB 的图）留副本 0.65 秒、内存多 263 MB，撤销要 11 秒。
    private static let undoItemLimit = 200
    private static let undoByteLimit = 32 * 1024 * 1024
    private var renameField: NSTextField?
    private var renamingID: ClipSummary.ID?
    private var pinboards: [Pinboard] = []
    /// 这次显示面板期间验证解锁过的 Pinboard（技术设计“锁定收藏板”）。只在内存里，面板收起、⇧⌘L、锁屏或睡眠时清空。
    private var unlockedPinboardIDs: Set<Pinboard.ID> = []
    /// 系统验证（Touch ID 或密码）。自检换成假的实现。
    var authenticator: PinboardAuthenticating = SystemPinboardAuthenticator()
    /// 每次发起验证、清空解锁都加一：验证回来时已不是最新的一次就作废。
    private var authRequest = 0
    /// 正在等的那次验证；它回来时才恢复失焦收起等状态。
    private var pendingAuth: Int?
    /// 最近一次弹系统验证框的请求。验证框关掉后的焦点宽限只由它结束。
    private var dialogAuth: Int?
    private let lockedView = LockedPinboardView()
    /// 锁定界面里正在等的指纹验证，以及它对应的 Pinboard。离开这块板、面板收起、改用密码时结束。
    private var embeddedAuth: EmbeddedAuthentication?
    private var embeddedBoardID: Pinboard.ID?
    /// 锁定界面上次显示的是哪块板：换了板就把密码框收回去。
    private var lockedViewBoardID: Pinboard.ID?
    /// 锁定 Pinboard 前的说明和确认。自检里换掉。
    lazy var confirmLock: (Pinboard) -> Bool = { [weak self] in self?.askBeforeLocking($0) ?? false }
    /// 锁定了一个 Pinboard 之后调用：Stack 里属于它的条目要清掉。
    var onPinboardLocked: (() -> Void)?
    /// 智能剪贴板（技术设计“智能剪贴板”）。自检换掉其中的截图、模型和预检。
    let suggestions: SuggestionsCoordinator
    /// 正在显示建议：列表是建议结果，不是历史或 Pinboard。
    private var isShowingSuggestions = false
    /// 建议模式一直保持到用户点页签、搜索或关掉建议为止：收起面板（包括粘贴后）再唤起时直接进入建议（原版如此）。只在内存里。
    /// 面板左上角的液态水滴按钮，和盖在玻璃里的光效（照原版逐帧还原）。
    private let orb = IntelligenceOrbView()
    private let glow = IntelligenceGlowView()
    /// 等建议结果时卡片区正中间的转圈光点。
    private let spinner = IntelligenceSpinnerView()
    /// 铺光时盖在列表上的卡片快照，随光从左往右淡出。
    /// 粘贴泛光期间等着收起面板的那次粘贴；期间再按回车不重复粘贴。
    private var bloomingPaste = false
    /// 按设置里选的方式生成识别实现。自检里换成假的。
    var classifierFactory: (SuggestionProvider) -> ContextClassifying = { $0.makeClassifier() }
    /// 第一次点“建议”且还没有屏幕录制权限时的说明。返回 true 表示用户要去授权。自检里换掉。
    lazy var confirmScreenAccess: () -> Bool = { [weak self] in self?.askForScreenAccess() ?? false }

    private var visibleClips: [ClipSummary] = []
    private var hasMore = false
    /// `visibleClips[0]` 在整个列表里的位次。平时为 0；定位原列表（⌘G）后从列表中间开始显示，
    /// 这时向前、向后都可以继续加载，刷新也以当前这一段为准，不跳回开头。
    private var windowStart = 0
    /// 列表每次整体重载或清空就加一。延后执行的分页加载据此判断自己是否已经过时。
    private var dataGeneration = 0
    private static let pageSize = 50
    /// 列表查询在后台执行（L45），只采用最后一次请求的结果。收起面板或发起新查询都会让旧结果作废。
    private var queryTask: Task<Void, Never>?
    /// 图片预览的原图在后台读取和解码（L09）。
    private var previewImageTask: Task<Void, Never>?
    private var queryGeneration = 0
    private var loadingMore = false
    /// 选中项按 ID 记，新内容插入时不会让选中的东西变成另一条。
    /// 多选时是最后操作的那一条：预览、编辑、重命名都针对它。直接赋值等于改成只选这一条。
    private var selectedID: ClipSummary.ID? { didSet { selectedIDs = selectedID.map { [$0] } ?? []; allSelectedIDs = nil } }
    /// ⌘A 选中的整个列表（按显示顺序），含还没加载的条目；别的选中操作都会清掉它（L33）。
    private var allSelectedIDs: [ClipSummary.ID]? { didSet { allSelectedClips = nil } }
    /// `allSelectedIDs` 对应的摘要，取一次后缓存；拖动时每张卡片都要问一次选中项。
    private var allSelectedClips: [ClipSummary]?
    /// 全部选中的条目，总是包含 `selectedID`；多于一条即多选。
    private var selectedIDs: Set<ClipSummary.ID> = []
    /// ⇧ 扩选的起点。
    private var anchorID: ClipSummary.ID?
    /// 按在卡片上、还没松手也没起拖的那一次按下。
    private var cardPress: CardPress?
    /// 上一次普通单击（没起拖）松手时的条目，第二次松手是同一条才算双击。
    private var lastClickedID: ClipSummary.ID?
    /// 正在进行的卡片拖动。每次会话一个新的来源对象，旧会话迟到的回调认得出来、不影响下一次。
    private var activeDrag: CardDragSource?
    /// 卡片手势期间被延后的后台刷新。
    private var pendingBackgroundReload = false
    private var cardGestureActive: Bool { cardPress != nil || activeDrag != nil }
    /// 唤起面板之前的前台应用，直接粘贴的目标。
    private var targetApp: NSRunningApplication?
    /// 最近一个到过前台的其他应用。设置窗口、确认框会让 XPaste 自己到前台，这时粘贴给它之前的应用。
    private var lastExternalApp: NSRunningApplication?

    /// 正在播放收起动画时也算已隐藏，再按热键会重新显示。
    var isVisible: Bool { panel.isVisible && !isHiding }
    private var isHiding = false
    /// 每次显示递增，用来丢弃上一轮动画迟到的回调。
    private var presentation = 0
    private var timeRefreshTimer: Timer?
    /// 关掉后显示和收起都立即完成。自检用；用户开启“减弱动态效果”时也走这条路径。
    var animationsEnabled = true

    private let preferences: AppPreferences

    init(store: HistoryStore, preferences: AppPreferences = .shared) {
        self.preferences = preferences
        self.store = store
        suggestions = SuggestionsCoordinator(store: store, capturer: ScreenWindowCapturer(), classifier: preferences.suggestionProvider.makeClassifier(),
                                             preflight: SuggestionPreflight(ignoredBundleIDs: preferences.ignoredBundleIDs))
        panel = ClipPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: PanelMetrics.windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        super.init()
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApp = front
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationDidActivate(_:)),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsDidChange),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        // 锁屏、睡眠、切换用户时清掉临时解锁的 Pinboard。
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(systemWillLock), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(systemWillLock), name: .init("com.apple.screenIsLocked"), object: nil)
        WindowSharing.apply(to: panel, preferences: preferences)
        configurePanel()
        buildContent()
        suggestions.onState = { [weak self] in self?.suggestionStateDidChange($0) }
    }

    // MARK: 显示与隐藏

    func toggle() {
        isVisible ? hide() : show()
    }

    @objc private func applicationDidActivate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        lastExternalApp = app
    }

    /// 系统的增强对比度等选项变了：开着的面板马上按新选项重画卡片。
    @objc private func displayOptionsDidChange() {
        guard isVisible else { return }
        refreshTips()
        collectionView.reloadData()
        applySelection(scroll: false)
    }

    /// 每次唤起都从“剪贴板”开始，不停在上次看的 Pinboard；只有在 Pinboard 里新建文本项后自动重开时指定回到那里。
    func show(scope initialScope: ClipQuery.Scope = .history) {
        let signpost = Log.signposter.beginInterval("panel.show", id: Log.signposter.makeSignpostID())
        defer { Log.signposter.endInterval("panel.show", signpost) }
        let front = NSWorkspace.shared.frontmostApplication
        targetApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? lastExternalApp : front
        // 屏幕选择先用鼠标所在屏，原版规则待实测（Docs/归档/09 M0 待答问题）。
        let screen = WindowPlacement.pointerScreen
        // 用屏幕全尺寸而不是可用区域：面板贴屏幕底边并盖住 Dock。
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: panelHeight)
        tipsClosedForThisShow.removeAll()
        refreshTips()
        applyMetrics()
        pauseStateDidChange()

        searchField.stringValue = ""
        filter = FilterState()
        filterPanel.sync(filter)
        searchBar.setTokens([])
        toolbar.isSearching = false
        // 每次唤起都是普通列表：建议只属于点下软胶球的那一次，收起面板就结束（用户 2026-12-16 定，原版会保持建议模式）。
        refreshSuggestionButton()
        scope = initialScope
        reloadPinboards()
        reload(selectFirst: true)

        presentation += 1
        isHiding = false
        idleCleanup?.invalidate()
        idleCleanup = nil
        // 上一轮收起还没结束就又打开了：那一轮的收起回调（粘贴、打开设置等）作废（审查 07）。
        hideCompletions = []
        // 与原版一样：窗口位置不动，窗口里的内容从底边以下整体滑入。
        panel.setFrame(frame, display: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(collectionView)
        slideContent(from: -frame.height, to: 0, duration: PanelMetrics.showDuration, timing: PanelMetrics.showTiming, completion: nil)
        startTimeRefresh()
        if !isShowingSuggestions, !orb.isHidden || canSuggest { showOrbIdle(delay: 0.15) }
    }

    /// 让窗口内容沿纵向滑动。开启“减弱动态效果”时直接到位。
    private func slideContent(from: CGFloat, to: CGFloat, duration: TimeInterval, timing: CAMediaTimingFunction, completion: (@MainActor @Sendable () -> Void)?) {
        guard animationsEnabled, let layer = panel.contentView?.layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.contentView?.layer?.setAffineTransform(CGAffineTransform(translationX: 0, y: to))
            completion?()
            return
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { Task { @MainActor in completion?() } }
        let animation = CABasicAnimation(keyPath: "transform.translation.y")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        layer.setAffineTransform(CGAffineTransform(translationX: 0, y: to))
        layer.add(animation, forKey: "slide")
        CATransaction.commit()
    }

    /// 面板可见期间定时刷新卡片上的相对时间；隐藏后停掉。
    private func startTimeRefresh() {
        timeRefreshTimer?.invalidate()
        let timer = Timer(timeInterval: PanelMetrics.timeRefreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.refreshVisibleTimes()
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        timeRefreshTimer = timer
    }

    /// 只更新屏幕上卡片的相对时间（审查 14）。数据有变化时另有 `historyDidChange` 重查。
    private func refreshVisibleTimes() {
        let now = Date()
        for path in collectionView.indexPathsForVisibleItems() where visibleClips.indices.contains(path.item) {
            (collectionView.item(at: path) as? ClipCardItem)?.refreshTime(for: visibleClips[path.item], now: now)
        }
    }

    /// 收起面板。`completion` 在面板真正移出屏幕、键盘焦点回到原应用之后调用。
    /// 回调绑定在这一轮收起上：收起途中又被打开时作废，不会被下一轮收起拿走（审查 07）。
    func hide(completion: (() -> Void)? = nil) {
        // 已经在收起：排在这一轮后面，等真正收起后一起调用。
        if isHiding {
            if let completion { hideCompletions.append(completion) }
            return
        }
        guard panel.isVisible else {
            completion?()
            return
        }
        filterPanel.close()
        preview.close()
        // 列表滚动动画停在当前位置，挂着的预览不再打开。
        stopCardScroll().forEach { $0(false) }
        previewAwaitsScroll = false
        // 拖上缘途中被收起（比如按了热键）：收起后松手不会再送到这里，现在就按松手收尾，恢复窗口范围。
        resizeHandle.endDrag()
        edgeGlow.setLit(false, along: glassScreenFrame)
        // 按住卡片时面板被收起，松手不会再送到这里；拖动会话继续，由它自己结束。
        cardPress = nil
        lastClickedID = nil
        timeRefreshTimer?.invalidate()
        timeRefreshTimer = nil
        isHiding = true
        // 离开面板就重新上锁（原版“离开后上锁”）。粘贴等收起后的动作用的是收起前选好的条目，不受影响。
        relockAll()
        stopEmbeddedAuth()
        // 建议随面板结束：进行中的请求作废，截图和模型会话随之释放；下次唤起是普通列表。
        leaveSuggestions()
        glow.hide(animated: false)
        spinner.hide()
        hideCompletions = completion.map { [$0] } ?? []
        let token = presentation

        slideContent(from: 0, to: -panel.frame.height, duration: PanelMetrics.hideDuration, timing: PanelMetrics.hideTiming) { [weak self] in
            self?.finishHiding(token: token)
        }
    }

    private var hideCompletions: [() -> Void] = []

    private func finishHiding(token: Int) {
        // 收起途中又被唤起时，不要把新一轮的面板关掉；这一轮的回调在 show() 里已经作废。
        guard presentation == token, isHiding else { return }
        isHiding = false
        panel.orderOut(nil)
        // 离开 Pinboard：收起后从菜单栏图标新建文本项时，不会固定到上次看的那个。
        scope = .history
        // 隐藏后不保留列表数据，下次显示时重新查询；还没回来的查询结果作废。
        visibleClips = []
        windowStart = 0
        dataGeneration += 1
        queryGeneration += 1
        queryTask = nil
        collectionView.reloadData()
        let completions = hideCompletions
        hideCompletions = []
        completions.forEach { $0() }
        scheduleIdleCleanup()
    }

    /// 面板收起后这么久没再打开，就放掉只为显示面板而留的内存。
    static let idleCleanupDelay: TimeInterval = 60
    private var idleCleanup: Timer?

    /// 收起一分钟后清掉解码好的缩略图（上限 64 MB）和数据库缓存（轻量化）。一分钟内再打开面板不受影响；
    /// 之后再打开时缩略图按屏幕上的卡片重新解码，数据库按需读回。
    private func scheduleIdleCleanup() {
        idleCleanup?.invalidate()
        let store = store
        let timer = Timer(timeInterval: Self.idleCleanupDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.idleCleanup = nil
                ThumbnailCache.shared.removeAll()
                Task.detached(priority: .utility) { store.releaseMemory() }
            }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        idleCleanup = timer
    }

    #if DEBUG
    /// 自检用：立即做收起后的清理。
    func debugRunIdleCleanup() {
        idleCleanup?.fire()
    }
    var debugIdleCleanupScheduled: Bool { idleCleanup != nil }
    #endif

    /// 暂停或恢复采集之后调用。
    func pauseStateDidChange() {
        pauseIndicator.isHidden = !pauseStatus().isPaused
    }

    /// 历史变化时刷新。面板隐藏期间不做任何界面工作。
    func historyDidChange() {
        guard isVisible else { return }
        reload(selectFirst: false, background: true)
    }

    // MARK: 搭建

    private func configurePanel() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // 无边框窗口不显示标题，这个标题只给 VoiceOver 读；不设的话只会读成“系统对话框”。
        panel.title = String(localized: "剪贴板历史")
        // 层级 24（菜单栏级，原版 Paste 实测也是 24）：高于程序坞（20），低于系统云团效果的窗口（25），
        // 拖拽取消时的云团才不会被面板挡住（L147）。右键菜单、弹出框、提示方块都仍在面板之上。
        panel.level = .mainMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        // 显式设 false：不设时窗口服务器按像素透明度命中，完全透明的地方鼠标落到下面的窗口。拖上缘时窗口向上扩展出的
        // 透明区域因此不算面板的，指针一进去，下面的应用就把光标改成它的（比如输入框的 I 形），面板再也设不回来（用户真机，小样复现）。
        // 设过就回不到按透明度命中，所以创建时就设：玻璃四周的透明留白（左右、底下各 8 点）也算面板的（用户决定，2026-11-24）。
        panel.ignoresMouseEvents = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.delegate = self
    }

    private func buildContent() {
        let m = PanelMetrics.self
        let root = NSView()
        // 出入场动画作用在根视图的图层上。
        root.wantsLayer = true
        panel.contentView = root

        let glass = NSGlassEffectView()
        glass.cornerRadius = m.panelCornerRadius
        glass.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(glass)

        let content = NSView()
        glass.contentView = content

        searchField.delegate = self
        searchBar.onClear = { [weak self] in self?.clearSearch() }
        searchBar.onFilterButton = { [weak self] in self?.toggleFilterPanel() }
        filterPanel.onChange = { [weak self] in self?.filterDidChange($0) }
        filterPanel.onPick = { [weak self] in self?.focusSearch() }
        panel.onCommandF = { [weak self] in
            guard let self else { return }
            self.toolbar.isSearching ? self.toggleFilterPanel() : self.focusSearch()
        }

        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.onSelectScope = { [weak self] in self?.select(scope: $0) }
        toolbar.onSearchButton = { [weak self] in self?.focusSearch() }
        toolbar.onCreatePinboard = { [weak self] in self?.createPinboard(named: $0) }
        toolbar.onMore = { [weak self] in self?.showMoreMenu(from: $0) }
        toolbar.onDropClips = { [weak self] ids, board in self?.pin(ids: ids, to: board) }
        toolbar.acceptsDrop = { [weak self] in self?.isOwnActiveDrag($0) ?? false }
        toolbar.onRenamePinboard = { [weak self] board, name in self?.rename(board, to: name) }
        toolbar.pinboardMenu = { [weak self] in self?.menu(for: $0) }
        toolbar.onEndEditing = { [weak self] in
            guard let self else { return }
            // 名称输入结束（确认已在 onCreatePinboard 里用掉；取消则不固定任何条目）。
            self.pendingPinIDs = nil
            self.panel.makeFirstResponder(self.collectionView)
        }
        content.addSubview(toolbar)

        layout.scrollDirection = .horizontal

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        // 点按卡片的选中（含 ⌘、⇧）由卡片手势处理自己做，见“卡片手势”。
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = false
        // 拖动由卡片手势处理用独立的拖拽来源启动，集合视图自己不起拖；它只作为 Pinboard 排序的落点。
        collectionView.registerForDraggedTypes([ClipDrag.idsType])
        collectionView.backgroundColors = [.clear]
        collectionView.register(ClipCardItem.self, forItemWithIdentifier: ClipCardItem.identifier)
        collectionView.register(DropIndicatorView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindInterItemGapIndicator,
                                withIdentifier: DropIndicatorView.identifier)
        panel.onSettings = { [weak self] in self?.onSettings?() }
        panel.onNavigationKey = { [weak self] in self?.handleNavigationKey($0) ?? false }
        panel.onCommandG = { [weak self] in self?.revealSelection() ?? false }
        collectionView.keyHandler = { [weak self] in self?.handleKey($0) ?? false }
        collectionView.menuHandler = { [weak self] in self?.contextMenu(forItemAt: $0) }
        collectionView.focusedIndex = { [weak self] in self?.selectedIndex }
        collectionView.cardMouseDown = { [weak self] in self?.cardMouseDown($0) ?? false }
        collectionView.cardMouseDragged = { [weak self] in self?.cardMouseDragged($0) ?? false }
        collectionView.cardMouseUp = { [weak self] in self?.cardMouseUp($0) ?? false }
        // 双击和回车一样：按“粘贴项目”的设置直接粘贴到应用或只放进剪贴板（原版如此）。
        collectionView.doubleClickHandler = { [weak self] path in
            guard let self, self.renameField == nil, self.visibleClips.indices.contains(path.item) else { return }
            self.closePreview()
            self.paste([self.visibleClips[path.item]], plainText: false)
        }

        preview.onKey = { [weak self] in self?.handleKey($0) ?? false }
        preview.onCloseButton = { [weak self] in self?.closePreview() }
        preview.pinMenu = { [weak self] in
            guard let self, let index = self.selectedIndex else { return nil }
            return self.pinMenu(for: [self.visibleClips[index]])
        }
        preview.onResignKey = { [weak self] in self?.hideIfFocusLeft() }
        preview.onFooterAction = { [weak self] in
            guard let self, let index = self.selectedIndex else { return }
            let clip = self.visibleClips[index]
            clip.kind == .file ? self.revealInFinder(clip) : self.open(clip)
        }
        preview.onRevealFile = { [weak self] url in
            self?.hide(completion: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        }
        preview.onShare = { [weak self] in self?.showSharePicker(from: $0) }
        preview.onEdit = { [weak self] in self?.editSelection() }

        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.convertsVerticalWheel = { [weak self] in self?.preferences.wheelScrollsCards ?? false }
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scrollView)
        tips.orientation = .horizontal
        tips.alignment = .top
        // 容器挂在集合视图（滚动内容）里，按帧摆放：位置和宽度在 updateTipMetrics 里与历史卡片的起点一起算。
        tips.translatesAutoresizingMaskIntoConstraints = true
        tips.autoresizingMask = []
        tips.isHidden = true
        collectionView.addSubview(tips)
        // 卡片滚动时预览浮层要跟着走。
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(cardsDidScroll), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)

        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.onDrag = { [weak self] in self?.resizePanel(by: $0, ended: $1) }
        resizeHandle.onDragBegan = { [weak self] in self?.beginHeightDrag() }
        resizeHandle.onDoubleClick = { [weak self] in self?.resetPanelHeight() }
        resizeHandle.onLockedPress = { [weak self] in self?.lockBadge.shake() }
        resizeHandle.onHighlight = { [weak self] lit in
            guard let self else { return }
            self.edgeGlow.setLit(lit && self.panel.isVisible, along: self.glassScreenFrame)
        }
        resizeHandle.menuProvider = { [weak self] in self?.panelHeightMenu() }
        resizeHandle.isLocked = preferences.panelHeightLocked
        updateResizeDirections()
        root.addSubview(resizeHandle)
        lockBadge.target = self
        lockBadge.action = #selector(lockBadgeClicked)
        lockBadge.isHidden = !preferences.panelHeightLocked
        lockBadge.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(lockBadge)
        let scrollHeight = scrollView.heightAnchor.constraint(equalToConstant: m.cardAreaHeight(windowHeight: panelHeight))
        scrollHeight.isActive = true
        scrollHeightConstraint = scrollHeight

        pauseIndicator.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: String(localized: "已暂停采集"))
        pauseIndicator.symbolConfiguration = .init(pointSize: 16, weight: .regular)
        pauseIndicator.contentTintColor = .labelColor
        pauseIndicator.toolTip = String(localized: "已暂停采集")
        pauseIndicator.isHidden = true
        heightLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        heightLabel.textColor = .secondaryLabelColor
        heightLabel.isHidden = true
        heightLabel.setAccessibilityLabel(String(localized: "面板高度"))
        // 工具栏左端平时只有暂停时才出现的暂停图标；高度数字排在它后面，隐藏的不占位置。
        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = 8
        // 水滴在最前面（原版在面板左上角），暂停图标和拖上缘时的高度数值排在它右边，互不重叠。
        statusStack.addArrangedSubview(orb)
        statusStack.addArrangedSubview(pauseIndicator)
        statusStack.addArrangedSubview(heightLabel)
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(statusStack)
        // 光效盖在卡片上面、工具栏和状态区下面：同级图层按 zPosition 排，光效不接收鼠标。
        glow.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(glow, positioned: .above, relativeTo: scrollView)
        glow.layer?.zPosition = 5
        // 转圈光点在光效上面，同样不接收鼠标。
        content.addSubview(spinner, positioned: .above, relativeTo: glow)
        spinner.layer?.zPosition = 6
        for view in [toolbar, statusStack] as [NSView] {
            view.wantsLayer = true
            view.layer?.zPosition = 10
        }

        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(emptyLabel)
        lockedView.isHidden = true
        lockedView.translatesAutoresizingMaskIntoConstraints = false
        lockedView.onSubmitPassword = { [weak self] in self?.unlockWithPassword($0) }
        content.addSubview(lockedView)

        // 顶边不留边距：原版的玻璃顶到窗口上缘（对原版截图量过，工具栏中心距玻璃顶 30）。拖上缘时临时改成窗口扩展出的高度。
        let glassTop = glass.topAnchor.constraint(equalTo: root.topAnchor)
        let handleLeading = resizeHandle.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: m.resizeHandleInset)
        let handleTrailing = resizeHandle.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -m.resizeHandleInset)
        let handleHeight = resizeHandle.heightAnchor.constraint(equalToConstant: m.resizeHandleHeight)
        glassTopConstraint = glassTop
        handleLeadingConstraint = handleLeading
        handleTrailingConstraint = handleTrailing
        handleHeightConstraint = handleHeight
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: m.outerMargin),
            glass.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -m.outerMargin),
            glassTop,
            glass.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -m.outerMargin),

            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: content.topAnchor),
            // 按钮中心距窗口顶（也是玻璃顶）30（13 + 34 / 2）。
            toolbar.heightAnchor.constraint(equalToConstant: (m.toolbarButtonTop + m.toolbarButtonSize / 2) * 2),

            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            handleLeading,
            handleTrailing,
            resizeHandle.topAnchor.constraint(equalTo: root.topAnchor),
            handleHeight,
            // 锁的中心落在右上圆角的弧线附近，斜挂在角上。
            lockBadge.centerXAnchor.constraint(equalTo: glass.trailingAnchor, constant: -10),
            lockBadge.centerYAnchor.constraint(equalTo: glass.topAnchor, constant: 10),
            lockBadge.widthAnchor.constraint(equalToConstant: PanelLockBadge.side),
            lockBadge.heightAnchor.constraint(equalToConstant: PanelLockBadge.side),

            statusStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusStack.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            glow.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            glow.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            glow.topAnchor.constraint(equalTo: content.topAnchor),
            glow.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            lockedView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            lockedView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            lockedView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            lockedView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
        ])
    }

    private func refreshTips() {
        // 显示建议时不放提示卡片（原版只有建议）。
        let visible = isShowingSuggestions ? [] : preferences.visibleTips(isTrusted: DirectPastePermission.isTrusted,
                                                                         loginEnabled: SettingsActions.isLoginEnabled)
            .filter { !tipsClosedForThisShow.contains($0) }
        guard displayedTips != visible else {
            // 提示没变也重画一次，系统外观或增强对比度可能在面板关着时改过。
            tips.arrangedSubviews.forEach { $0.needsDisplay = true }
            return
        }
        displayedTips = visible
        NSLayoutConstraint.deactivate(tipSizeConstraints)
        tipSizeConstraints.removeAll()
        for view in tips.arrangedSubviews { tips.removeArrangedSubview(view); view.removeFromSuperview() }
        for tip in visible {
            let view = PanelTipView(tip: tip)
            view.onDismiss = { [weak self] in
                guard let self else { return }
                self.tipsClosedForThisShow.insert(tip)
                self.refreshTips()
            }
            view.onEnable = { [weak self] in self?.enableTip(tip) }
            tips.addArrangedSubview(view)
            let side = PanelMetrics.cardSide(windowHeight: panelHeight)
            tipSizeConstraints += [view.widthAnchor.constraint(equalToConstant: side),
                                   view.heightAnchor.constraint(equalToConstant: side)]
        }
        NSLayoutConstraint.activate(tipSizeConstraints)
        tips.isHidden = visible.isEmpty
        // 容器宽度和历史卡片的起点在同一次布局更新里改。
        updateTipMetrics()
        layout.invalidateLayout()
        panel.contentView?.layoutSubtreeIfNeeded()
        tips.layoutSubtreeIfNeeded()
        collectionView.layoutSubtreeIfNeeded()
    }

    private func updateTipMetrics() {
        let side = PanelMetrics.cardSide(windowHeight: panelHeight)
        let spacing = isCompact ? PanelMetrics.compactCardSpacing : PanelMetrics.cardSpacing
        tipSizeConstraints.forEach { $0.constant = side }
        tips.spacing = spacing
        // 容器从首卡左边距处开始，宽度是提示卡片加中间的间距；没有提示时宽度为 0。
        let count = CGFloat(displayedTips?.count ?? 0)
        let width = count > 0 ? count * side + (count - 1) * spacing : 0
        tips.frame = NSRect(x: PanelMetrics.cardLeadingInset, y: PanelMetrics.cardTopInset, width: width, height: width > 0 ? side : 0)
        // 历史卡片从“容器宽度 + 一个卡片间距”之后开始；没有提示时回到正常左边距。每个单元比卡片四周各大 selectionOutset。
        var inset = layout.sectionInset
        inset.left = PanelMetrics.cardLeadingInset - PanelMetrics.selectionOutset + (width > 0 ? width + spacing : 0)
        layout.sectionInset = inset
    }

    private func enableTip(_ tip: PanelTip) {
        hide { [weak self] in
            guard let self else { return }
            if tip == .directPaste { PastePerformer.requestTrust(); return }
            do {
                if let notice = try SettingsActions.setLogin(true) { self.showTipError(notice) }
            } catch { self.showTipError(error.localizedDescription) }
        }
    }

    private func showTipError(_ message: String) {
        AppActivation.bringToFront()
        NSAlert.showMessage(String(localized: "登录时打开"), detail: message, preferences: preferences)
    }

    // MARK: 面板高度与紧凑模式

    /// 按当前面板高度更新卡片尺寸、间距和卡片区高度。
    private func applyMetrics() {
        let m = PanelMetrics.self
        let side = m.cardSide(windowHeight: panelHeight)
        let area = m.cardAreaHeight(windowHeight: panelHeight)
        let outset = m.selectionOutset
        // 每个单元比卡片四周各大 outset（留给外侧的选中描边），间距和边距相应减掉。
        let item = side + outset * 2
        let top = m.cardTopInset - outset
        layout.itemSize = NSSize(width: item, height: item)
        layout.minimumLineSpacing = (isCompact ? m.compactCardSpacing : m.cardSpacing) - outset * 2
        layout.sectionInset = NSEdgeInsets(top: top, left: m.cardLeadingInset - outset, bottom: max(0, area - item - top), right: m.cardLeadingInset - outset)
        scrollHeightConstraint?.constant = area
        updateTipMetrics()
        layout.invalidateLayout()
    }

    // MARK: 面板高度：拖动、恢复默认、锁定

    /// 按下上缘开始拖动：同一个面板窗口临时向上扩展到屏幕顶，玻璃上缘留在原位。
    /// 拖动中窗口外框不再变，只改玻璃的高度：指针一直落在本窗口扩展出的拖动区域里，整块区域都是缩放光标。
    /// 以前每个拖动事件都改窗口外框，窗口总比指针慢一帧，快拖时指针越过窗口顶边，光标在箭头和缩放之间闪（用户真机）。
    /// 透明的扩展区域能参与命中，靠的是创建面板时显式设了 `ignoresMouseEvents = false`。
    private func beginHeightDrag() {
        guard !preferences.panelHeightLocked, heightDragWindowTop == nil, let screen = panel.screen else { return }
        heightAnimation?.invalidate()
        heightAnimation = nil
        heightAtDragStart = panelHeight
        let top = screen.frame.maxY
        heightDragWindowTop = top
        var frame = panel.frame
        frame.size.height = top - frame.minY
        handleLeadingConstraint?.constant = 0
        handleTrailingConstraint?.constant = 0
        layoutGlassForHeightDrag(windowHeight: frame.height)
        panel.setFrame(frame, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.invalidateCursorRects(for: resizeHandle)
        showHeightLabel(panelHeight)
    }

    /// 拖动中玻璃顶边让出窗口扩展出的部分；热区覆盖整块扩展区，再往下盖住原来的上缘热区。
    private func layoutGlassForHeightDrag(windowHeight: CGFloat) {
        let inset = windowHeight - panelHeight
        glassTopConstraint?.constant = inset
        handleHeightConstraint?.constant = inset + PanelMetrics.resizeHandleHeight
    }

    /// 松手（或拖动中被收起）后把窗口范围、玻璃和热区恢复原样，窗口高度等于当前面板高度。
    private func endHeightDragLayout() {
        guard heightDragWindowTop != nil else { return }
        heightDragWindowTop = nil
        glassTopConstraint?.constant = 0
        handleLeadingConstraint?.constant = PanelMetrics.resizeHandleInset
        handleTrailingConstraint?.constant = -PanelMetrics.resizeHandleInset
        handleHeightConstraint?.constant = PanelMetrics.resizeHandleHeight
        var frame = panel.frame
        frame.size.height = panelHeight
        panel.setFrame(frame, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.invalidateCursorRects(for: resizeHandle)
    }

    private func showHeightLabel(_ height: CGFloat) {
        heightLabel.stringValue = "\(Int(height)) pt"
        heightLabel.isHidden = false
    }

    /// 拖动上缘：高度跟手，工具栏左端显示当前高度。锁定时不动。
    /// 照原版：用拖动事件自己的坐标算位移；超过最高、最低后按超出距离的平方根继续少量伸缩（超出 80 只多伸约 9），
    /// 松手恢复窗口范围，再缓动收回范围并保存。
    private func resizePanel(by delta: CGFloat, ended: Bool) {
        guard !preferences.panelHeightLocked else { return }
        heightAnimation?.invalidate()
        let start = heightAtDragStart ?? panelHeight
        heightAtDragStart = ended ? nil : start
        let m = PanelMetrics.self
        let raw = start + delta
        let stretched = raw > m.maxWindowHeight ? m.maxWindowHeight + sqrt(raw - m.maxWindowHeight).rounded()
            : raw < m.minWindowHeight ? m.minWindowHeight - sqrt(m.minWindowHeight - raw).rounded()
            : raw.rounded()
        let settled = min(max(stretched, m.minWindowHeight), m.maxWindowHeight)
        setPanelHeight(stretched)
        if ended {
            heightLabel.isHidden = true
            preferences.panelHeight = Double(settled)
            endHeightDragLayout()
            if stretched != settled { animatePanelHeight(to: settled) }
        } else {
            showHeightLabel(settled)
        }
    }

    /// 玻璃面板在屏幕上的范围（窗口左右各留 `outerMargin`，上边是玻璃顶边：平时和窗口齐平，拖上缘时窗口向上扩展了）。
    private var glassScreenFrame: NSRect {
        let frame = panel.frame
        return NSRect(x: frame.minX + PanelMetrics.outerMargin, y: frame.minY, width: frame.width - PanelMetrics.outerMargin * 2, height: panelHeight)
    }

    private func setPanelHeight(_ height: CGFloat) {
        let wasCompact = isCompact
        panelHeight = height
        updateResizeDirections()
        if heightDragWindowTop != nil {
            // 拖动中窗口外框固定，只改玻璃的高度。
            layoutGlassForHeightDrag(windowHeight: panel.frame.height)
        } else {
            var frame = panel.frame
            frame.size.height = panelHeight
            // 照原版不同步重绘，内容随下一次刷新画出。
            panel.setFrame(frame, display: false)
        }
        if edgeGlow.isLit { edgeGlow.follow(glassScreenFrame) }
        applyMetrics()
        // 跨过紧凑阈值时卡片的版式变了，需要重新配置可见的卡片。
        if wasCompact != isCompact {
            collectionView.reloadData()
            applySelection(scroll: false)
        }
    }

    /// 上缘光标的箭头：到了最高只剩向下，到了最低只剩向上。
    private func updateResizeDirections() {
        let m = PanelMetrics.self
        resizeHandle.directions = panelHeight >= m.maxWindowHeight ? .inward : panelHeight <= m.minWindowHeight ? .outward : .all
    }

    var canResetPanelHeight: Bool { !preferences.panelHeightLocked && panelHeight != PanelMetrics.windowHeight }

    /// 双击上缘或从菜单恢复默认高度，0.2 秒缓动过去。锁定时不动，锁晃一下。
    func resetPanelHeight() {
        guard !preferences.panelHeightLocked else { lockBadge.shake(); return }
        let target = PanelMetrics.windowHeight
        preferences.panelHeight = Double(target)
        animatePanelHeight(to: target)
    }

    /// 0.2 秒缓动到目标高度（面板没显示或开了“减弱动态效果”时直接到位）。只改面板，不改偏好。
    private func animatePanelHeight(to target: CGFloat) {
        heightAnimation?.invalidate()
        heightAnimation = nil
        guard panelHeight != target else { return }
        guard panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            setPanelHeight(target)
            return
        }
        let from = panelHeight
        let begin = Date()
        let duration = 0.2
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = min(Date().timeIntervalSince(begin) / duration, 1)
                let eased = 1 - pow(1 - t, 3)
                self.setPanelHeight((from + (target - from) * eased).rounded())
                if t >= 1 {
                    self.heightAnimation?.invalidate()
                    self.heightAnimation = nil
                    self.setPanelHeight(target)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heightAnimation = timer
    }

    func togglePanelHeightLock() {
        preferences.panelHeightLocked.toggle()
        let locked = preferences.panelHeightLocked
        resizeHandle.isLocked = locked
        lockBadge.isHidden = !locked
        // 挂上去的时候晃一下，让人看见锁在哪。
        if locked { lockBadge.shake() }
    }

    @objc private func lockBadgeClicked() { togglePanelHeightLock() }

    /// 上缘右键菜单和“…”菜单共用的两项。
    private func panelHeightItems() -> [NSMenuItem] {
        let lock = ClosureMenuItem(String(localized: "锁定面板高度")) { [weak self] in self?.togglePanelHeightLock() }
        lock.state = preferences.panelHeightLocked ? .on : .off
        let reset = ClosureMenuItem(String(localized: "恢复默认高度（\(Int(PanelMetrics.windowHeight)) pt）")) { [weak self] in self?.resetPanelHeight() }
        reset.isEnabled = canResetPanelHeight
        return [lock, reset]
    }

    private func panelHeightMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        panelHeightItems().forEach(menu.addItem)
        return menu
    }

    // MARK: 数据与选中

    /// 重新查询列表。查询在后台执行，结果回到主线程时如果已有更新的请求就丢弃。
    /// `scrollToSelection` 用于撤销删除这类需要在新数据到来后把选中项滚进视野的场合。
    /// `background` 是历史变化、定时刷新这类不是用户操作引起的刷新：卡片手势进行中（按住或拖动中）时延后到手势结束，
    /// 免得按下的卡片在起拖前被重载。
    private func reload(selectFirst: Bool, scrollToSelection: Bool = false, background: Bool = false) {
        if background, cardGestureActive {
            pendingBackgroundReload = true
            return
        }
        if isShowingSuggestions {
            // 显示建议期间，后台刷新（新复制等）不替换建议；搜索、换列表等主动操作离开建议。
            if background { return }
            leaveSuggestions()
        }
        queryGeneration += 1
        let generation = queryGeneration
        // 刷新时保持已加载的条数，避免滚动位置跳回开头。
        let count = selectFirst ? Self.pageSize : max(visibleClips.count, Self.pageSize)
        // 从列表中间开始显示时，刷新以当前这一段的第一条（不在了就依次往后找）为开头，而不是从头取。
        if selectFirst { windowStart = 0 }
        let anchors = windowStart > 0 ? visibleClips.map(\.id) : []
        let query = currentQuery()
        let store = store
        queryTask = Task { [weak self] in
            let (offset, fetched) = await Self.fetchWindow(store: store, query: query, anchors: anchors, limit: count + 1)
            guard let self, generation == self.queryGeneration else { return }
            self.queryTask = nil
            // 查询途中用户按下了卡片：结果作废，手势结束后重查。
            if background, self.cardGestureActive {
                self.pendingBackgroundReload = true
                return
            }
            self.windowStart = offset
            self.apply(fetched, count: count, selectFirst: selectFirst, scroll: selectFirst || scrollToSelection)
        }
    }

    private func apply(_ fetched: [ClipSummary], count: Int, selectFirst: Bool, scroll: Bool) {
        let applyStarted = CACurrentMediaTime()
        defer { lastApplyDuration = CACurrentMediaTime() - applyStarted }
        hasMore = fetched.count > count
        let old = visibleClips
        visibleClips = Array(fetched.prefix(count))
        dataGeneration += 1
        // 删除后的这次刷新：先按旧布局算好删除后选中的那张要滚到哪里（卡片等宽，新旧布局里同一序号的位置相同）。
        let anchor = selectFirst ? nil : pendingDeleteAnchor
        pendingDeleteAnchor = nil
        let target = anchor.flatMap { deleteScrollTarget(for: $0) }
        let current = scrollView.contentView.bounds.origin.x
        // 视口不用挪时，被删的卡片收起、后面的滑过来；要挪时不加动画，免得卡片从视口外一路扫过来。
        let animated = target.map { abs($0 - current) < 0.5 } ?? false
        if selectFirst || !updateIncrementally(from: old, to: visibleClips, animated: animated) { collectionView.reloadData() }
        if let target, abs(target - current) >= 0.5 {
            collectionView.layoutSubtreeIfNeeded()
            scrollView.contentView.scroll(to: NSPoint(x: target, y: scrollView.contentView.bounds.origin.y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        emptyLabel.isHidden = !visibleClips.isEmpty
        let isFiltering = !searchField.stringValue.isEmpty || !filter.isEmpty
        emptyLabel.stringValue = isFiltering ? String(localized: "无结果") : (scope == .history ? String(localized: "历史记录为空") : String(localized: "Pinboard 为空"))
        searchBar.refreshClearButton()
        updateLockedView()

        let keptAll = selectFirst ? nil : allSelectedIDs
        if selectFirst || !visibleClips.contains(where: { $0.id == selectedID }) {
            selectedID = visibleClips.first?.id
            anchorID = selectedID
        }
        if let keptAll {
            // 整表选中时只是刷新：保持全选，删掉的条目在取选中项时自然跳过。
            allSelectedIDs = keptAll
            selectedIDs = Set(keptAll).union(selectedID.map { [$0] } ?? [])
        } else {
            // 多选里已经不在列表中的条目去掉。
            selectedIDs.formIntersection(visibleClips.map(\.id))
            if let selectedID { selectedIDs.insert(selectedID) }
        }
        applySelection(scroll: scroll)
        // 换了列表或搜索条件就收起预览；只是刷新则让浮层跟着选中项。
        if selectFirst { preview.close() } else { updatePreview() }
    }

    /// 刷新时只动变化的卡片（轻量化）：列表没变只是有几条内容更新（链接标题、改名等），开头多了几条新复制的，
    /// 或者中间删掉了几条（末尾由后面没加载的补上），就局部插入、删除和重配；别的情况（排序变化等）返回 false，由调用方整表重载。
    private func updateIncrementally(from old: [ClipSummary], to new: [ClipSummary], animated: Bool = false) -> Bool {
        guard !old.isEmpty, collectionView.numberOfSections == 1, collectionView.numberOfItems(inSection: 0) == old.count else { return false }
        let oldIDs = old.map(\.id), newIDs = new.map(\.id)
        // 开头新增了几条：新列表去掉开头这几条后，是旧列表的开头部分。
        guard let added = (0...min(new.count, 20)).first(where: { k in
            let rest = newIDs.dropFirst(k)
            return rest.count <= oldIDs.count && rest.elementsEqual(oldIDs.prefix(rest.count))
        }) else { return updateRemovals(from: old, to: new, animated: animated) }
        let kept = new.count - added
        let removedTail = old.count - kept
        let changed = (0..<kept).filter { old[$0] != new[added + $0] }.map { IndexPath(item: added + $0, section: 0) }
        guard added > 0 || removedTail > 0 || !changed.isEmpty else { return true }
        collectionView.performBatchUpdates {
            if removedTail > 0 { collectionView.deleteItems(at: Set((kept..<old.count).map { IndexPath(item: $0, section: 0) })) }
            if added > 0 { collectionView.insertItems(at: Set((0..<added).map { IndexPath(item: $0, section: 0) })) }
        }
        // 位置变了的旧卡片由批量更新挪过去；内容有变化的再按新数据重配。
        if !changed.isEmpty { collectionView.reloadItems(at: Set(changed)) }
        return true
    }

    /// 中间删掉了几条：新列表按顺序是旧列表去掉若干条，后面可能接上几条原来没加载的。只删掉那几张卡片、在末尾补上新的。
    private func updateRemovals(from old: [ClipSummary], to new: [ClipSummary], animated: Bool) -> Bool {
        var removed: [IndexPath] = []
        var changed: [IndexPath] = []
        var next = 0
        for (index, clip) in old.enumerated() {
            if next < new.count, new[next].id == clip.id {
                if new[next] != clip { changed.append(IndexPath(item: next, section: 0)) }
                next += 1
            } else {
                removed.append(IndexPath(item: index, section: 0))
            }
        }
        // 末尾接上的必须是原来没有的条目；删掉的条目也不能换个位置又出现（那是排序变了）。
        let oldIDs = Set(old.map(\.id))
        guard !removed.isEmpty, !new[next...].contains(where: { oldIDs.contains($0.id) }) else { return false }
        let appended = Set((next..<new.count).map { IndexPath(item: $0, section: 0) })
        let updates = {
            self.collectionView.deleteItems(at: Set(removed))
            if !appended.isEmpty { self.collectionView.insertItems(at: appended) }
        }
        if animated { collectionView.animator().performBatchUpdates(updates) } else { collectionView.performBatchUpdates(updates) }
        // 集合视图手里还有不在当前视口里的旧卡片时（滚动后还没显示过一次，卡片没按新视口重铺），批量删除不会挪动它们，
        // 它们留在原来的序号上、显示删除前那一条，滚回去就露出来（自检复现：卡片 9 仍显示删除前的第 9 条）。
        // 删除后逐张核对已生成的卡片，和所在序号的数据对不上的按新数据重配。
        let stale = collectionView.visibleItems().compactMap { item -> IndexPath? in
            guard let card = item as? ClipCardItem, let path = collectionView.indexPath(for: item), new.indices.contains(path.item) else { return nil }
            return card.clipID == new[path.item].id ? nil : path
        }
        let reconfigure = Set(changed).union(stale)
        if !reconfigure.isEmpty { collectionView.reloadItems(at: reconfigure) }
        return true
    }

    /// 删除后让选中的那张（被删那一段后面紧接着的一张）回到被删卡片原来在视口里的位置，眼前还是原来那一带。
    private struct DeleteAnchor {
        let id: ClipSummary.ID
        /// 删除前屏幕上第一张被删卡片的左边相对视口左边的距离；被删的一张都不在眼前时为 nil，放到视口左端。
        let offset: CGFloat?
    }
    private var pendingDeleteAnchor: DeleteAnchor?
    /// 最近一次应用查询结果（含卡片的局部更新或整表重载）在主线程上用的时间，自检量删除是否卡顿用。
    private var lastApplyDuration: CFTimeInterval = 0

    /// 卡片单元（含选中描边的外扩）在视口左端时的左边距。
    private var leadingCellInset: CGFloat { PanelMetrics.cardLeadingInset - PanelMetrics.selectionOutset }

    /// 删除前调用：记下第一张在眼前的被删卡片的位置，限制在视口里能完整看到一张卡片的范围内。
    private func deleteAnchorOffset(for indexes: [Int]) -> CGFloat? {
        let visible = scrollView.contentView.bounds
        for index in indexes {
            guard let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { continue }
            if frame.minX >= visible.maxX { break }
            guard frame.maxX > visible.minX else { continue }
            let offset = frame.minX - visible.minX
            return min(max(offset, leadingCellInset), max(leadingCellInset, visible.width - frame.width - leadingCellInset))
        }
        return nil
    }

    /// 按当前布局算出删除后视口的横向位置。卡片等宽，序号相同的卡片在删除前后的布局里位置一样，所以删除前就能算。
    /// 选中的是第一条时回到最左边，前面的提示卡片也露出来（和 `applySelection` 一致）。
    private func deleteScrollTarget(for anchor: DeleteAnchor) -> CGFloat? {
        guard let index = visibleClips.firstIndex(where: { $0.id == anchor.id }) else { return nil }
        guard index > 0 else { return 0 }
        let count = collectionView.numberOfSections == 1 ? collectionView.numberOfItems(inSection: 0) : 0
        guard index < count, visibleClips.count <= count,
              let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame,
              let last = collectionView.layoutAttributesForItem(at: IndexPath(item: visibleClips.count - 1, section: 0))?.frame else { return nil }
        let width = scrollView.contentView.bounds.width
        let contentWidth = last.maxX + layout.sectionInset.right
        return min(max(frame.minX - (anchor.offset ?? leadingCellInset), 0), max(0, contentWidth - width))
    }

    private func currentQuery() -> ClipQuery {
        var query = ClipQuery(scope: scope, text: searchField.stringValue)
        filter.apply(to: &query)
        query.unlockedPinboardIDs = unlockedPinboardIDs
        return query
    }

    nonisolated private static func fetch(store: HistoryStore, query: ClipQuery, limit: Int, offset: Int) async -> [ClipSummary] {
        await Task.detached(priority: .userInitiated) {
            do {
                return try Log.measure("query") { try store.clips(matching: query, limit: limit, offset: offset) }
            } catch {
                Log.panel.error("查询历史失败: \(String(describing: error))")
                return []
            }
        }.value
    }

    /// 以 `anchors` 里第一条仍在列表中的记录为开头取一页；没有锚点或锚点都不在了，从头取。
    nonisolated private static func fetchWindow(store: HistoryStore, query: ClipQuery, anchors: [ClipSummary.ID],
                                                limit: Int) async -> (offset: Int, clips: [ClipSummary]) {
        guard !anchors.isEmpty else { return (0, await fetch(store: store, query: query, limit: limit, offset: 0)) }
        let page = await Task.detached(priority: .userInitiated) {
            do {
                return try Log.measure("query") { try store.page(anchoredAt: anchors, matching: query, limit: limit) }
            } catch {
                Log.panel.error("查询历史失败: \(String(describing: error))")
                return nil
            }
        }.value
        if let page { return page }
        return (0, await fetch(store: store, query: query, limit: limit, offset: 0))
    }

    /// 等列表查询回来再执行：搜索后立即按回车、⌘数字等，作用的必须是新结果而不是旧列表。
    /// 等待期间面板收起或重开了，这次按键作废（审查 07）。
    private func afterQuery(_ action: @escaping () -> Void) {
        guard queryTask != nil else { action(); return }
        let token = presentation
        Task { [weak self] in
            while let task = self?.queryTask { await task.value }
            guard let self, self.presentation == token, self.isVisible, !self.isHiding else { return }
            action()
        }
    }

    /// 滚动或选中接近末尾时加载下一页，同样在后台查询。
    private func loadMoreIfNeeded(near index: Int) {
        // 集合视图里的条目数必须和数据一致才能做增量插入，否则会抛异常。
        guard hasMore, !loadingMore, queryTask == nil, index >= visibleClips.count - 10,
              collectionView.numberOfSections == 1, collectionView.numberOfItems(inSection: 0) == visibleClips.count else { return }
        loadingMore = true
        let generation = queryGeneration
        let start = visibleClips.count
        let offset = windowStart + start
        let query = currentQuery()
        let store = store
        Task { [weak self] in
            let fetched = await Self.fetch(store: store, query: query, limit: Self.pageSize + 1, offset: offset)
            guard let self else { return }
            self.loadingMore = false
            // 等待期间列表被重载或改变过，这一页就不再适用。
            guard generation == self.queryGeneration, self.visibleClips.count == start, self.windowStart + start == offset,
                  self.collectionView.numberOfItems(inSection: 0) == start else { return }
            self.hasMore = fetched.count > Self.pageSize
            let known = Set(self.visibleClips.map(\.id))
            let page = fetched.prefix(Self.pageSize).filter { !known.contains($0.id) }
            guard !page.isEmpty else { return }
            self.visibleClips.append(contentsOf: page)
            self.collectionView.insertItems(at: Set((start..<self.visibleClips.count).map { IndexPath(item: $0, section: 0) }))
            // 整表选中时，新加载的卡片也显示为选中。
            if self.allSelectedIDs != nil { self.applySelection(scroll: false) }
        }
    }

    /// 从列表中间开始显示时（定位原列表之后），选中或滚动接近第一张卡片就在后台取前一页，插到前面。
    /// 插入后按原来第一张卡片的新位置平移视口，屏幕上的卡片不动。
    private func loadPreviousIfNeeded(near index: Int) {
        guard windowStart > 0, !loadingMore, queryTask == nil, index < 10, let first = visibleClips.first?.id,
              collectionView.numberOfSections == 1, collectionView.numberOfItems(inSection: 0) == visibleClips.count else { return }
        loadingMore = true
        let generation = queryGeneration
        let start = windowStart, count = visibleClips.count
        let limit = min(Self.pageSize, start)
        let query = currentQuery()
        let store = store
        Task { [weak self] in
            let fetched = await Self.fetch(store: store, query: query, limit: limit, offset: start - limit)
            guard let self else { return }
            self.loadingMore = false
            guard generation == self.queryGeneration, self.windowStart == start, self.visibleClips.count == count,
                  self.visibleClips.first?.id == first, self.collectionView.numberOfItems(inSection: 0) == count else { return }
            self.windowStart = start - limit
            let known = Set(self.visibleClips.map(\.id))
            let page = fetched.filter { !known.contains($0.id) }
            guard !page.isEmpty else { return }
            let anchorBefore = self.collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame.minX
            self.visibleClips.insert(contentsOf: page, at: 0)
            // 序号整体后移：还没执行的 willDisplay 回调按旧序号算，作废。
            self.dataGeneration += 1
            self.collectionView.insertItems(at: Set((0..<page.count).map { IndexPath(item: $0, section: 0) }))
            self.collectionView.layoutSubtreeIfNeeded()
            if let anchorBefore,
               let anchorAfter = self.collectionView.layoutAttributesForItem(at: IndexPath(item: page.count, section: 0))?.frame.minX {
                let shift = anchorAfter - anchorBefore
                // 正在进行的滚动动画一起平移，继续滚向同一张卡片。
                if var running = self.cardScroll {
                    running.from += shift
                    running.to += shift
                    self.cardScroll = running
                }
                self.setCardScrollX(self.scrollView.contentView.bounds.minX + shift)
            }
            if self.allSelectedIDs != nil { self.applySelection(scroll: false) }
        }
    }

    /// 删除选中的条目。多选时先确认（原版实测：单条不确认，多条确认）；一次删除的几条在撤销时一起回来。
    private func deleteSelection() {
        let clips = selectedClips
        guard !clips.isEmpty else { return }
        let undoable = clips.count <= Self.undoItemLimit && clips.reduce(0, { $0 + $1.byteCount }) <= Self.undoByteLimit
        if clips.count > 1, !confirmBatchDelete(clips.count, undoable) { return }
        let ids = clips.map(\.id)
        // 删除后选中原位置上的下一张：最后一条选中项后面的那张，没有就取第一条选中项前面的。
        let indexes = visibleClips.indices.filter { selectedIDs.contains(visibleClips[$0].id) }
        var neighbor: ClipSummary.ID?
        if let last = indexes.last, visibleClips.indices.contains(last + 1) {
            neighbor = visibleClips[last + 1].id
        } else if let first = indexes.first, first > 0 {
            neighbor = visibleClips[first - 1].id
        }
        let anchorOffset = deleteAnchorOffset(for: indexes)
        do {
            // 先留一份完整副本供撤销；删除成功后才放进撤销栈，删除失败不留下无效的撤销记录（审查 04）。
            let saved = undoable ? try store.restorable(ids: ids) : []
            // 历史里删除已固定的条目只把它移出历史；Pinboard 里删除则整条删除。
            if case .pinboard = scope {
                try store.deleteFromPinboard(ids: ids)
            } else {
                try store.removeFromHistory(ids: ids)
            }
            if !saved.isEmpty {
                undoStack.append(saved)
                if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
            }
        } catch {
            Log.storage.error("删除失败: \(String(describing: error))")
            NSSound.beep()
            return
        }
        selectedID = neighbor
        anchorID = neighbor
        pendingDeleteAnchor = neighbor.map { DeleteAnchor(id: $0, offset: anchorOffset) }
        reload(selectFirst: false)
    }

    private func askBeforeDeleting(count: Int, undoable: Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "删除所选的 \(count) 项？")
        alert.informativeText = undoable ? String(localized: "可以按 ⌘Z 撤销。") : String(localized: "所选内容较多，删除后无法撤销。")
        alert.addButton(withTitle: String(localized: "删除"))
        alert.addButton(withTitle: String(localized: "取消"))
        // 能撤销时回车直接删除（删除是回车按钮，蓝色）；太多、撤销不了时回车是“取消”，删除标红、只能点。
        if !undoable { alert.buttons[0].hasDestructiveAction = true }
        WindowSharing.apply(to: alert.window, preferences: preferences)
        // 确认框会抢走 key 窗口，期间不要因为失焦而关掉面板。
        suppressHideOnResign = true
        let response = alert.runModal(defaultButton: undoable ? 0 : 1, cancelButton: 1)
        suppressHideOnResign = false
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(collectionView)
        return response == .alertFirstButtonReturn
    }

    /// 整批恢复成功后才从撤销栈里拿掉；失败时这一批留在栈里，可以再按 ⌘Z 重试（审查 04）。
    private func undoDelete() {
        guard let saved = undoStack.last else { NSSound.beep(); return }
        do {
            let ids = try store.restore(saved)
            undoStack.removeLast()
            selectedID = ids.first
            reload(selectFirst: false, scrollToSelection: true)
        } catch {
            Log.storage.error("撤销删除失败: \(String(describing: error))")
            NSSound.beep()
        }
    }

    // MARK: 筛选

    private func toggleFilterPanel() {
        if filterPanel.isVisible {
            filterPanel.close()
        } else {
            let apps = (try? store.sourceApps()) ?? []
            filterPanel.show(above: searchBar.filterAnchor, bar: searchBar, in: panel, state: filter, apps: apps, pinboards: pinboards.filter { !$0.isLocked })
        }
    }

    private func filterDidChange(_ state: FilterState) {
        filter = state
        searchBar.setTokens(filterPanel.tokens())
        reload(selectFirst: true)
    }

    private func clearSearch() {
        searchField.stringValue = ""
        filter = FilterState()
        filterPanel.sync(filter)
        searchBar.setTokens([])
        reload(selectFirst: true)
    }

    // MARK: 右键菜单与条目操作

    private func contextMenu(forItemAt path: IndexPath) -> NSMenu? {
        guard visibleClips.indices.contains(path.item) else { return nil }
        let clip = visibleClips[path.item]
        // 右键点在多选的某一条上时保留多选，菜单对全部选中项生效；点在别处则改选那一条。
        if !selectedIDs.contains(clip.id) || selectedIDs.count == 1 {
            selectedID = clip.id
            anchorID = clip.id
            applySelection(scroll: false)
        }

        // 多选时菜单和单选一样（Docs/归档/调研/08 第 9.16 节，L19、L20）：粘贴、复制、删除、固定、分享作用于全部选中项，其余作用于点中的这一条。
        let clips = selectedIDs.count > 1 ? selectedClips : [clip]
        let menu = NSMenu()
        let targetName = targetApp?.localizedName ?? String(localized: "当前应用")
        let plainModifier = preferences.keyboardSettings.plainText.flags
        // 原版最上面一组是“在剪贴板中显示”等定位项（带 ⌘G），之后才是打开、粘贴。
        let reveal = revealMenuItems(for: clip)
        if !reveal.isEmpty {
            reveal.forEach(menu.addItem)
            menu.addItem(.separator())
        }
        // 原版把打开和在 Finder 中显示放在定位项下面一组。
        if clip.kind == .link || clip.kind == .file {
            let target = clip.kind == .file ? existingFiles(of: clip).first : URL(string: clip.previewText.trimmingCharacters(in: .whitespacesAndNewlines))
            let opener = target.flatMap { NSWorkspace.shared.defaultApplicationName(for: $0) }
            let title = opener.map { String(localized: "使用 \($0) 打开") } ?? String(localized: "打开")
            menu.addItem(ClosureMenuItem(title) { [weak self] in self?.open(clip) }.shortcut("o", .command))
            if clip.kind == .file {
                menu.addItem(ClosureMenuItem(String(localized: "在 Finder 中显示")) { [weak self] in self?.revealInFinder(clip) })
            }
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem(String(localized: "粘贴到 \(targetName)")) { [weak self] in self?.paste(clips, plainText: false) }.shortcut("\r"))
        menu.addItem(ClosureMenuItem(String(localized: "以纯文本粘贴")) { [weak self] in self?.paste(clips, plainText: true) }.shortcut("\r", plainModifier))
        menu.addItem(ClosureMenuItem(String(localized: "复制")) { [weak self] in self?.paste(clips, plainText: false, direct: false) }.shortcut("c", .command))
        // 锁定 Pinboard 里的条目只能在面板里复制或粘贴：不加入 Stack、不编辑、不分享（编辑窗口在面板收起后才打开，那时已重新上锁）。
        let hasLocked = clips.contains(where: \.isLocked)
        if !hasLocked { menu.addItem(stackMenuItem(for: clips)) }
        menu.addItem(.separator())
        if [.text, .link, .color, .image].contains(clip.kind), !clip.isLocked {
            menu.addItem(ClosureMenuItem(String(localized: "编辑")) { [weak self] in self?.edit(clip) }.shortcut("e", .command))
        }
        menu.addItem(ClosureMenuItem(String(localized: "重命名")) { [weak self] in self?.beginRenaming(clip) }.shortcut("r", .command))
        menu.addItem(ClosureMenuItem(String(localized: "删除")) { [weak self] in self?.deleteSelection() }.shortcut("\u{8}"))
        menu.addItem(.separator())

        let pin = NSMenuItem(title: String(localized: "固定"), action: nil, keyEquivalent: "")
        pin.submenu = pinMenu(for: clips, includesUnpin: false)
        menu.addItem(pin)
        if clips.contains(where: { $0.listID != nil }) {
            menu.addItem(ClosureMenuItem(String(localized: "取消固定")) { [weak self] in self?.unpin(clips) })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(String(localized: "预览")) { [weak self] in self?.showPreview() }.shortcut(" "))
        // “分享”是列出各个服务的二级菜单，服务按内容类型不同（原版如此，L111）。系统的 standardShareMenuItem
        // 在 macOS 27 上点了会另弹分享选择器，不是二级菜单。选了某个服务后面板会因为失去焦点自己收起。
        let items = hasLocked ? [] : clips.flatMap { shareItems(for: $0) }
        let services = Self.sharingServices(for: items)
        if !services.isEmpty {
            let share = NSMenuItem(title: String(localized: "分享"), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for service in services {
                let item = ClosureMenuItem(service.menuItemTitle) { service.perform(withItems: items) }
                item.setVisibleImage(service.image)
                submenu.addItem(item)
            }
            share.submenu = submenu
            menu.addItem(share)
        }
        return menu
    }

    // MARK: 定位原列表

    /// 正在看搜索、筛选或建议的结果：这时眼前不是任何一个列表，条目所在的位置都可以去。
    private var isShowingResults: Bool { !searchField.stringValue.isEmpty || !filter.isEmpty || isShowingSuggestions }
    /// 定位后目标前后各显示多少条。
    static let revealContext = 24

    /// 条目可以去的位置（原版规则，帮助页“Jump to where an item lives”）：只列条目实际所在、又不是眼前这个列表的位置。
    /// 搜索或筛选结果不算任何列表，所以列出全部所在位置；不在搜索时，Pinboard 里同时在历史里的条目可去历史，
    /// 历史里已固定的条目可去它的 Pinboard。顺序就是 ⌘G 的优先顺序：在 Pinboard 里搜索且条目属于它，先回这个 Pinboard，否则先回历史。
    /// 锁定 Pinboard 里的条目不出现在历史里，不提供“在剪贴板中显示”。摘要可能已过时，实际去哪个由存储层按实时状态判断。
    private func revealTargets(for clip: ClipSummary) -> [ClipQuery.Scope] {
        var targets: [ClipQuery.Scope] = []
        if clip.timestamp != nil, !clip.isLocked, isShowingResults || scope != .history { targets.append(.history) }
        if let listID = clip.listID, isShowingResults || scope != .pinboard(listID) {
            if isShowingResults, scope == .pinboard(listID) { targets.insert(.pinboard(listID), at: 0) } else { targets.append(.pinboard(listID)) }
        }
        return targets
    }

    /// 右键菜单最上面一组：“在剪贴板中显示”“在“板名”中显示”（原版如此），只对单条记录。⌘G 会去的那一项标出快捷键。
    private func revealMenuItems(for clip: ClipSummary) -> [NSMenuItem] {
        guard selectedIDs.count == 1, allSelectedIDs == nil else { return [] }
        let targets = revealTargets(for: clip)
        return targets.compactMap { target -> NSMenuItem? in
            let item: ClosureMenuItem
            switch target {
            case .history:
                item = ClosureMenuItem(String(localized: "在剪贴板中显示")) { [weak self] in self?.reveal(clip, in: [.history]) }
            case .pinboard(let listID):
                guard let board = pinboards.first(where: { $0.id == listID }) else { return nil }
                item = ClosureMenuItem(String(localized: "在“\(board.name)”中显示")) { [weak self] in self?.reveal(clip, in: [.pinboard(listID)]) }
            }
            return target == targets.first ? item.shortcut("g", .command) : item
        }
    }

    /// ⌘G：只选中一条、它在眼前这个列表之外还有位置时，定位过去。正在用输入法组字、在改名框里时不拦截。
    private func revealSelection() -> Bool {
        if let editor = panel.firstResponder as? NSTextView {
            guard editor === searchField.currentEditor(), !editor.hasMarkedText() else { return false }
        }
        guard isVisible else { return false }
        // 搜索后马上按 ⌘G：作用于新结果。查询没在进行时当场判断，没有可去的位置就不拦截这个按键。
        guard queryTask != nil || selectedRevealTargets() != nil else { return false }
        afterQuery { [weak self] in
            guard let self, let (clip, targets) = self.selectedRevealTargets() else { return }
            self.reveal(clip, in: targets)
        }
        return true
    }

    private func selectedRevealTargets() -> (ClipSummary, [ClipQuery.Scope])? {
        guard selectedIDs.count == 1, allSelectedIDs == nil, let index = selectedIndex else { return nil }
        let clip = visibleClips[index]
        let targets = revealTargets(for: clip)
        return targets.isEmpty ? nil : (clip, targets)
    }

    /// 定位原列表：在后台找到记录所在列表里它前后的一段，然后退出搜索和筛选、切到那个列表、选中并居中这张卡片（原版 ⌘G）。
    /// 只改界面，不回放、不更新时间。查询期间又搜索、换了列表或面板收起，结果作废；记录已不在任何候选列表里时提示音。
    private func reveal(_ clip: ClipSummary, in scopes: [ClipQuery.Scope]) {
        // 还没回来的列表查询作废，免得它回来后盖掉定位结果；期间的按键排在定位之后（`afterQuery`）。
        queryGeneration += 1
        let generation = queryGeneration, token = presentation, store = store, context = Self.revealContext, unlocked = unlockedPinboardIDs
        queryTask = Task { [weak self] in
            let location = await Task.detached(priority: .userInitiated) {
                (try? Log.measure("locate") {
                    try store.locateClip(id: clip.id, uuid: clip.uuid, in: scopes, unlockedPinboardIDs: unlocked, contextCount: context)
                }) ?? nil
            }.value
            guard let self, generation == self.queryGeneration else { return }
            self.queryTask = nil
            guard token == self.presentation, self.isVisible, !self.isHiding else { return }
            guard let location else {
                Log.panel.notice("定位原列表：条目已不在候选列表中")
                NSSound.beep()
                return
            }
            self.install(location)
        }
    }

    private func install(_ location: ClipLocation) {
        // 从建议里定位过去：离开建议。
        leaveSuggestions()
        // 退出搜索：清空搜索词和筛选、收起搜索框（原版如此）。
        searchField.stringValue = ""
        filter = FilterState()
        filterPanel.close()
        filterPanel.sync(filter)
        searchBar.setTokens([])
        toolbar.isSearching = false
        scope = location.scope
        toolbar.update(pinboards: pinboards, scope: scope)

        windowStart = location.startOffset
        hasMore = location.hasMoreAfter
        visibleClips = location.clips
        dataGeneration += 1
        stopCardScroll().forEach { $0(false) }
        collectionView.reloadData()
        emptyLabel.isHidden = !visibleClips.isEmpty
        searchBar.refreshClearButton()
        updateLockedView()
        preview.close()

        selectedID = location.targetID
        anchorID = selectedID
        applySelection(scroll: false)
        panel.makeFirstResponder(collectionView)
        // 目标卡片放在视口正中，靠列表两端时贴边。
        collectionView.layoutSubtreeIfNeeded()
        if let index = selectedIndex,
           let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame {
            let width = scrollView.contentView.bounds.width
            setCardScrollX(min(max(frame.midX - width / 2, 0), max(0, collectionView.frame.width - width)))
        }
        announceSelection()
    }

    // MARK: 编辑与新建

    private func editSelection() {
        guard let index = selectedIndex else { return }
        guard !visibleClips[index].isLocked else { NSSound.beep(); return }
        edit(visibleClips[index])
    }

    /// 打开编辑窗口，面板同时收起。保存后条目留在原来的位置，时间不变（原版实测）。
    private func edit(_ clip: ClipSummary) {
        let content: EditorContent
        switch clip.kind {
        case .text where clip.byteCount > Self.inlineTextLimit:
            // 大段文字先在后台读出再打开编辑窗口。
            loadText(of: clip, rich: Self.editorRich) { [weak self] text, rich in
                guard let self, self.isVisible else { return }
                self.openEditor(rich.map { EditorContent.text($0, isRich: true) } ?? .text(NSAttributedString(string: text), isRich: false), for: clip)
            }
            return
        case .text:
            guard let snapshot = try? store.snapshot(id: clip.id) else { NSSound.beep(); return }
            if let rtf = snapshot.items.first?.data(for: ClipType.rtf), let rich = NSAttributedString(rtf: rtf, documentAttributes: nil) {
                content = .text(rich, isRich: true)
            } else {
                content = .text(NSAttributedString(string: snapshot.plainText ?? clip.previewText), isRich: false)
            }
        case .link:
            content = .link(((try? store.snapshot(id: clip.id))?.plainText ?? clip.previewText).trimmingCharacters(in: .whitespacesAndNewlines))
        case .color:
            let hex = clip.previewText.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            content = .color(hex.hasPrefix("#") ? hex : "#" + hex)
        case .image:
            guard let data = (try? store.imageData(id: clip.id)) ?? nil, let image = ImageEditing.decode(data) else { NSSound.beep(); return }
            content = .image(image)
        case .file, .unknown:
            // 文件和未知类型不能编辑。
            NSSound.beep()
            return
        }
        openEditor(content, for: clip)
    }

    private func openEditor(_ content: EditorContent, for clip: ClipSummary) {
        let screen = panel.screen
        hide { [weak self] in
            self?.editor.open(content, on: screen) { result in
                guard let self, let result else { return }
                try self.save(result, to: clip)
            }
        }
    }

    /// 写库失败时抛给编辑窗口，窗口留着让用户重试（审查 15）。条目已被删掉时不算失败，直接关窗口。
    private func save(_ result: EditorResult, to clip: ClipSummary) throws {
        let snapshot = Self.snapshot(from: result, sourceBundleID: clip.sourceBundleID, sourceName: clip.sourceName)
        do {
            guard let updated = try store.replaceContent(of: clip.id, with: snapshot) else { return }
            ThumbnailCache.shared.remove(id: updated.id)
            onContentEdited?(updated)
        } catch {
            Log.storage.error("保存编辑失败: \(String(describing: error))")
            throw error
        }
    }

    /// 新文本项：创建到当前所在的列表。在 Pinboard 里新建的同时固定到它。
    func newTextItem() {
        // 锁定、还没解锁的 Pinboard 里新建，内容会进一块看不见的板，不允许。
        guard currentLockedBoard == nil else { NSSound.beep(); return }
        // 面板开着就用面板那块屏；从菜单栏图标新建时面板收着，用鼠标所在屏（`panel.screen` 这时是空的，会落到主屏）。
        let screen = isVisible ? panel.screen : WindowPlacement.pointerScreen
        let scope = scope
        hide { [weak self] in
            self?.editor.open(.newText, on: screen) { result in
                guard let self, let result else { return }
                let snapshot = Self.snapshot(from: result, sourceBundleID: Bundle.main.bundleIdentifier, sourceName: "XPaste")
                // 进历史；在 Pinboard 里新建的同时固定到它。失败时编辑窗口留着（审查 15）。
                let created: ClipSummary
                do {
                    created = try self.store.record(snapshot)
                    if case .pinboard(let id) = scope { try self.store.pin(ids: [created.id], to: id) }
                } catch {
                    Log.storage.error("新建文本项失败: \(String(describing: error))")
                    throw error
                }
                self.onContentEdited?(created)
                // 原版创建后重新显示面板，新条目排在最前并被选中（M5 第 7 步实测）。在 Pinboard 里新建的回到那个 Pinboard。
                self.show(scope: scope)
            }
        }
    }

    /// 编辑结果只留纯文本和（带格式时的）RTF，图片只留 PNG；原来的其他表示已经和内容对不上，不保留。
    private static func snapshot(from result: EditorResult, sourceBundleID: String?, sourceName: String?) -> ClipSnapshot {
        var representations: [ClipRepresentation]
        switch result {
        case .text(let plain, let rtf):
            representations = [ClipRepresentation(type: ClipType.plainText, data: Data(plain.utf8))]
            if let rtf { representations.append(ClipRepresentation(type: ClipType.rtf, data: rtf)) }
        case .link(let text), .color(let text):
            representations = [ClipRepresentation(type: ClipType.plainText, data: Data(text.utf8))]
        case .image(let png):
            representations = [ClipRepresentation(type: ClipType.png, data: png)]
        }
        return ClipSnapshot(items: [ClipItemSnapshot(representations: representations)], sourceBundleID: sourceBundleID, sourceName: sourceName)
    }

    // MARK: 打开与分享

    /// 链接用默认浏览器打开，文件用各自的默认应用打开。
    private func open(_ clip: ClipSummary) {
        if clip.kind == .file {
            withAccessibleFiles(of: clip) { urls in urls.forEach { NSWorkspace.shared.open($0) } }
            return
        }
        guard let url = URL(string: clip.previewText.trimmingCharacters(in: .whitespacesAndNewlines)) else { NSSound.beep(); return }
        hide { NSWorkspace.shared.open(url) }
    }

    private func revealInFinder(_ clip: ClipSummary) {
        withAccessibleFiles(of: clip) { NSWorkspace.shared.activateFileViewerSelecting($0) }
    }

    /// 收起面板后检查文件，能访问的交给 `action`；一个都用不了时说明是已不存在还是没有权限（L14），不只响一声。
    /// 检查会真正打开文件，受保护文件夹里的文件这时会触发系统的授权询问。
    private func withAccessibleFiles(of clip: ClipSummary, _ action: @escaping ([URL]) -> Void) {
        let urls = clip.filePaths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { NSSound.beep(); return }
        hide {
            Task { @MainActor in
                let access = await FileAccess.check(urls)
                let usable = urls.filter { !access.unusable.contains($0) }
                if usable.isEmpty { FileAccess.presentFailure(access, opening: true) } else { action(usable) }
            }
        }
    }

    private func existingFiles(of clip: ClipSummary) -> [URL] {
        clip.filePaths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 交给系统分享的内容：链接是地址，文件是文件本身，图片是图像，其余是纯文本。
    private func shareItems(for clip: ClipSummary) -> [Any] {
        switch clip.kind {
        case .file:
            return existingFiles(of: clip)
        case .image:
            return ((try? store.imageData(id: clip.id)) ?? nil).flatMap { NSImage(data: $0) }.map { [$0] } ?? []
        case .link:
            let text = clip.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
            return [URL(string: text) as Any? ?? text]
        case .text, .color, .unknown:
            return ((try? store.snapshot(id: clip.id))?.plainText).map { [$0] } ?? []
        }
    }

    /// 能分享这些内容的服务。这个接口已标为弃用、建议改用 standardShareMenuItem，但后者给不出二级菜单（见上），只能用它。
    private static func sharingServices(for items: [Any]) -> [NSSharingService] {
        items.isEmpty ? [] : NSSharingService.sharingServices(forItems: items)
    }

    /// 预览顶栏的分享按钮。分享菜单会抢走键盘焦点，期间面板不收起。
    private func showSharePicker(from anchor: NSView) {
        guard let index = selectedIndex else { return }
        let items = shareItems(for: visibleClips[index])
        guard !items.isEmpty else { NSSound.beep(); return }
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = self
        sharePicker = picker
        suppressHideOnResign = true
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    private var sharePicker: NSSharingServicePicker?
    /// 从卡片菜单点“创建 Pinboard...”时要放进新 Pinboard 的条目；输入名称结束（确认或取消）就清空。
    private var pendingPinIDs: [Int64]?

    /// 各 Pinboard 加“创建 Pinboard...”。右键菜单的“固定”子菜单和预览顶栏的固定按钮共用。
    private func pinMenu(for clips: [ClipSummary], includesUnpin: Bool = true) -> NSMenu {
        let menu = NSMenu()
        // 只选了一条时不列它已经在的那个 Pinboard。
        let current = clips.count == 1 ? clips[0].listID : nil
        for board in pinboards where board.id != current {
            let item = ClosureMenuItem(board.name) { [weak self] in self?.pin(clips, to: board) }
            item.setVisibleImage(Self.dotImage(NSColor(hex: board.colorHex) ?? .systemYellow))
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        // 从卡片菜单（或预览的固定按钮）新建：建好后把这几条放进去，留在当前视图（用户决定，2026-12-14）。
        // 条目在这里记下，输入名称期间选中变了也不影响。
        let ids = clips.map(\.id)
        menu.addItem(ClosureMenuItem(String(localized: "创建 Pinboard...")) { [weak self] in
            guard let self else { return }
            self.preview.close()
            if self.toolbar.startCreatingPinboard() { self.pendingPinIDs = ids }
        })
        if includesUnpin, clips.contains(where: { $0.listID != nil }) {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(String(localized: "取消固定")) { [weak self] in self?.unpin(clips) })
        }
        return menu
    }

    // MARK: 预览

    private func togglePreview() {
        preview.isShown ? closePreview() : showPreview()
    }

    /// `animated`：选中切换（方向键）时列表带动画滚过去（原版如此）。
    /// 卡片和视口已有交集时，启动滚动后马上切预览，浮层随滚动跟着卡片走；完全在视口外时，等动画成功完成
    /// 再重新找卡片、锚定过去，动画被新的滚动请求顶替时不再打开这一条（用户核对原版主程序，2026-11-27）。
    private func showPreview(animated: Bool = false) {
        guard renameField == nil, let index = selectedIndex else { return }
        let visible = animated && cardIntersectsViewport(index)
        if animated, !visible {
            let generation = previewGeneration
            previewAwaitsScroll = true
            scrollCardIntoView(index, animated: true) { [weak self] finished in
                // 被新请求顶替（失败）时不打开这一条，由新请求接手。
                guard let self, finished, self.previewGeneration == generation else { return }
                self.previewAwaitsScroll = false
                guard self.isVisible, self.preview.isShown else { return }
                self.presentPreview()
            }
            return
        }
        previewAwaitsScroll = false
        isSwitchingPreview = true
        // 卡片要完整露在屏幕里，浮层才有地方锚定。
        scrollCardIntoView(index, animated: animated)
        isSwitchingPreview = false
        presentPreview()
    }

    /// 按当前选中配好预览内容，锚定到选中的卡片（卡片已在视口里）。
    private func presentPreview() {
        guard renameField == nil, let index = selectedIndex else { return }
        isSwitchingPreview = true
        defer { isSwitchingPreview = false }
        guard let rect = previewAnchor(forItemAt: index) else { return }
        let clip = visibleClips[index]
        // 大段文字先在后台读出、解析好富文本再弹出（轻量化：不在主线程上读几 MB 的内容）；小的照旧立即显示。
        if clip.kind == .text, clip.byteCount > Self.inlineTextLimit {
            loadText(of: clip, rich: Self.previewRich) { [weak self] text, rich in
                guard let self, self.isVisible, self.selectedID == clip.id, let index = self.selectedIndex,
                      let rect = self.previewAnchor(forItemAt: index) else { return }
                self.preview.show(clip: clip, content: .text(text, rich: rich), relativeTo: rect, of: self.collectionView)
                if !self.panel.isKeyWindow { self.panel.makeKey() }
            }
            return
        }
        preview.show(clip: clip, content: self.previewContent(for: clip), relativeTo: rect, of: collectionView)
        if preview.awaitsImage { loadPreviewImage(for: clip) }
        // 键盘留在卡片区：方向键继续切换条目，浮层只在被点击时才拿走焦点。
        if !panel.isKeyWindow { panel.makeKey() }
    }

    private func closePreview() {
        // 等着列表滚过去的预览作废。
        previewGeneration += 1
        previewAwaitsScroll = false
        guard preview.isShown else { return }
        preview.close()
        // 弹出框显示期间面板的第一响应者会被换掉，关掉后放回卡片区。
        panel.makeFirstResponder(collectionView)
        // 浮层拿过键盘焦点的话，它关掉后焦点不会自己回来；而且要等它的窗口真正撤掉之后再取才有效。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, !self.panel.isKeyWindow else { return }
            self.panel.makeKeyAndOrderFront(nil)
        }
    }

    /// 选中项变了或列表刷新后，让已打开的预览跟过去。
    private func updatePreview() {
        guard preview.isShown else { return }
        guard selectedIndex != nil else { closePreview(); return }
        previewGeneration += 1
        // 连按方向键：队列里还有按键没处理时先不切，排到这些按键之后；期间选中又变了就作废，只做最后选中的那一条
        // （用户分析，2026-11-27：切换时同步读库、解码、排版，连按会一条条做完才跟上）。
        if NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: false) != nil {
            let generation = previewGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.previewGeneration == generation, self.preview.isShown, self.selectedIndex != nil else { return }
                self.showPreview(animated: true)
            }
            return
        }
        showPreview(animated: true)
    }

    private var previewGeneration = 0
    /// 选中的卡片在视口外、预览等列表滚过去：期间浮层不跟着列表挪，也不因为卡片在屏幕外而关掉。
    private var previewAwaitsScroll = false
    /// 正在切换预览：期间列表滚动不去挪浮层，内容配好后由 `preview.show` 一次设好尺寸和锚点。
    private var isSwitchingPreview = false

    /// 浮层箭头指向的矩形（集合视图坐标）：卡片本身，不含外侧的选中描边。按原版的浮层位置对出来的。
    private func previewAnchor(forItemAt index: Int) -> NSRect? {
        let outset = PanelMetrics.selectionOutset
        return collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame.insetBy(dx: outset, dy: outset)
    }

    private func previewContent(for clip: ClipSummary) -> PreviewContent {
        switch clip.kind {
        case .text:
            let snapshot = try? store.snapshot(id: clip.id)
            // 完整的富文本，按 flat-rtfd → rtfd → rtf 取（原版如此），网页正文里的图片在 RTFD 里。
            let rich = snapshot?.items.first.flatMap(Self.previewRich)
            return .text(snapshot?.plainText ?? clip.previewText, rich: rich)
        case .color:
            let hex = clip.previewText.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let display = hex.hasPrefix("#") ? hex : "#" + hex
            guard let color = NSColor(hex: display) else { return .unavailable }
            return .color(color, hex: display)
        case .image:
            // 尺寸用像素数，不用 NSImage.size：带 DPI 信息的截图两者不一样。
            // 知道像素数就先按它把浮层摆好，原图到后台去读，几十 MB 的图也不卡主线程（L09）。
            if let width = clip.pixelWidth, let height = clip.pixelHeight {
                let pixels = NSSize(width: width, height: height)
                return .image(nil, pixelSize: pixels, contentSize: PanelMetrics.previewImageContentSize(pixelSize: pixels, screenSize: previewScreenSize))
            }
            guard let data = (try? store.imageData(id: clip.id)) ?? nil, let image = NSImage(data: data) else { return .unavailable }
            let pixels = image.size
            return .image(image, pixelSize: pixels, contentSize: PanelMetrics.previewImageContentSize(pixelSize: pixels, screenSize: previewScreenSize))
        case .link:
            let text = clip.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: text), url.scheme != nil else { return .unavailable }
            let open = NSWorkspace.shared.defaultApplicationName(for: url).map { String(localized: "在 \($0) 中打开") } ?? String(localized: "打开")
            // 开关关着，或者是本机、内网地址，就不加载网页。
            let notice: String? = if !preferences.generateLinkPreviews {
                String(localized: "链接预览已关闭")
            } else if LinkPolicy.fetchableURL(text) == nil {
                String(localized: "不预览本机和内网地址")
            } else {
                nil
            }
            return .link(url, notice: notice, openTitle: open, size: PanelMetrics.previewLargeSize(screenSize: previewScreenSize))
        case .file:
            let urls = clip.filePaths.map { URL(fileURLWithPath: $0) }
            guard !urls.isEmpty else { return .unavailable }
            // 单个能找到的文件交给快速查看，用大浮层；其余显示文件列表，浮层按行数定高。
            let size = FileListPreview.usesQuickLook(urls) ? PanelMetrics.previewLargeSize(screenSize: previewScreenSize)
                : FileListPreview.popoverSize(for: urls, screenSize: previewScreenSize)
            return .files(urls, recordedBytes: clip.fileBytes, size: size)
        case .unknown:
            return .unavailable
        }
    }

    /// 超过这么大的文字在后台读（预览、编辑）。
    static let inlineTextLimit = 256 * 1024
    private var textLoadTask: Task<Void, Never>?

    /// 空格预览的富文本模型：按 flat-rtfd → rtfd → rtf 解码完整内容，再清掉表格布局（原版 6.6.9 如此）。
    /// 量尺寸和显示都用它；原始数据不变，粘贴仍用原始 RTFD。
    /// 没有 RTF、RTFD 时转 HTML（XPaste 的增强，WPS 等只给 HTML 的来源也能看到样式；在主线程调用）。
    private static func previewRich(_ item: ClipItemSnapshot) -> NSAttributedString? {
        RichText.decodeIncludingHTML(item).map(RichTextDisplay.clearingTextBlocks)
    }

    /// 编辑器只认 `public.rtf`（多条合并、MCP 也是），不读 RTFD。
    private static func editorRich(_ item: ClipItemSnapshot) -> NSAttributedString? {
        item.data(for: ClipType.rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
    }

    /// 后台读出完整文字和第一个 item，回到主线程用 `rich` 解析富文本后交给 `done`。又发起了新的读取时旧的作废。
    /// 预览传 `RichText.decode`（flat-rtfd → rtfd → rtf），编辑器传 `editorRich`。
    private func loadText(of clip: ClipSummary, rich: @escaping (ClipItemSnapshot) -> NSAttributedString?,
                          _ done: @escaping (String, NSAttributedString?) -> Void) {
        textLoadTask?.cancel()
        let store = store, id = clip.id, fallback = clip.previewText
        textLoadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> (String, ClipItemSnapshot?) in
                let snapshot = try? store.snapshot(id: id)
                return (snapshot?.plainText ?? fallback, snapshot?.items.first)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.textLoadTask = nil
            // 富文本在主线程上解析：NSAttributedString 的 RTF 导入用到 AppKit 的字体和颜色。
            done(loaded.0, loaded.1.flatMap(rich))
        }
    }

    private func loadPreviewImage(for clip: ClipSummary) {
        previewImageTask?.cancel()
        let store = store
        let id = clip.id
        let size = NSSize(width: clip.pixelWidth ?? 0, height: clip.pixelHeight ?? 0)
        previewImageTask = Task { [weak self] in
            let decoded = await Task.detached(priority: .userInitiated) { Self.decodedImage(store: store, id: id) }.value
            guard !Task.isCancelled, let self else { return }
            self.previewImageTask = nil
            self.preview.setImage(decoded.map { NSImage(cgImage: $0, size: size) }, for: id)
        }
    }

    nonisolated private static let previewMaxPixel = 4_096

    /// 读出原图并立即解码，免得第一次绘制时再在主线程上解码。
    nonisolated private static func decodedImage(store: HistoryStore, id: Int64) -> CGImage? {
        guard let data = (try? store.imageData(id: id)) ?? nil, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        // 缩略图接口按 EXIF 方向转正，和 NSImage 的显示一致。最长边限制在 4096：图片视图在主线程上按显示像素重新采样，
        // 4800 万像素的原图出图时要卡 106 ms，限制后约 30 ms，内存也从约 190 MB 降到 50 MB；代价是超大图放大到 2 倍以上会变虚（M5 第 3 步实测）。
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), Self.previewMaxPixel), kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private var previewScreenSize: NSSize {
        (panel.screen ?? NSScreen.main)?.frame.size ?? NSSize(width: 1800, height: 1169)
    }

    @objc private func cardsDidScroll() {
        // 预览在等列表滚到视口外的卡片：动画期间浮层留在原处（不挪、不因卡片在屏幕外而关掉），滚完再锚定。
        guard preview.isShown, !isSwitchingPreview, !(previewAwaitsScroll && cardScroll != nil), let index = selectedIndex, let rect = previewAnchor(forItemAt: index) else { return }
        // 卡片滚出屏幕就没有可指的东西了。
        if collectionView.visibleRect.intersects(rect) {
            preview.move(to: rect)
        } else {
            closePreview()
        }
    }

    /// 面板或预览浮层失去键盘焦点后调用：焦点只是在两者之间移动时不收起。
    private func hideIfFocusLeft() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, !self.suppressHideOnResign else { return }
            let key = NSApp.keyWindow
            if key === self.panel || (key != nil && (key === self.preview.window || key === self.filterPanel.popoverWindow)) { return }
            self.hide()
        }
    }

    private static func dotImage(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }

    private func pin(_ clips: [ClipSummary], to board: Pinboard) {
        pin(ids: clips.map(\.id), to: board)
    }

    private func pin(ids: [Int64], to board: Pinboard) {
        do {
            try store.pin(ids: ids, to: board.id)
            reload(selectFirst: false)
        } catch {
            Log.storage.error("固定失败: \(String(describing: error))")
        }
    }

    private func unpin(_ clips: [ClipSummary]) {
        do {
            try store.unpin(ids: clips.map(\.id))
            reload(selectFirst: false)
        } catch {
            Log.storage.error("取消固定失败: \(String(describing: error))")
        }
    }

    /// 在卡片标题位置就地编辑名称。清空名称即恢复显示类型名。
    private func beginRenaming(_ clip: ClipSummary) {
        preview.close()
        guard renameField == nil, let index = visibleClips.firstIndex(where: { $0.id == clip.id }),
              let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        // 照原版：输入框就在标题的位置，字体颜色一样，原名称全选，直接输入即替换；删空后类型名以浅色占位。
        let typeTitle = ClipCardItem.typeTitle(for: clip)
        let field = NSTextField(string: clip.title ?? typeTitle)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        let card = collectionView.item(at: IndexPath(item: index, section: 0)) as? ClipCardItem
        if let title = card?.beginTitleEditing(in: collectionView) {
            field.font = title.font
            field.textColor = title.color
            field.frame = title.frame.insetBy(dx: -2, dy: 0)
        } else {
            let outset = PanelMetrics.selectionOutset
            field.font = .systemFont(ofSize: 13, weight: .semibold)
            field.frame = NSRect(x: frame.minX + outset + 8, y: frame.minY + outset + 6, width: min(136, frame.width - outset * 2 - 16), height: 22)
        }
        field.placeholderAttributedString = NSAttributedString(string: typeTitle, attributes: [
            .font: field.font ?? .systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: (field.textColor ?? .labelColor).withAlphaComponent(0.45),
        ])
        collectionView.addSubview(field)
        renameField = field
        renamingID = clip.id
        renamingTypeTitle = typeTitle
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        // 光标和文字同色（深色标题栏上是白色），系统默认的蓝色在彩色标题栏上看不清（原版也是同色）。
        (field.currentEditor() as? NSTextView)?.insertionPointColor = field.textColor ?? .labelColor
    }

    private var renamingTypeTitle = ""

    private func endRenaming(commit: Bool) {
        guard let field = renameField, let id = renamingID else { return }
        renameField = nil
        renamingID = nil
        // 和类型名相同就当作没有改名。
        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == renamingTypeTitle ? "" : field.stringValue
        field.removeFromSuperview()
        if let index = visibleClips.firstIndex(where: { $0.id == id }) {
            (collectionView.item(at: IndexPath(item: index, section: 0)) as? ClipCardItem)?.endTitleEditing()
        }
        if commit {
            do {
                try store.setTitle(title, for: id)
            } catch {
                Log.storage.error("重命名失败: \(String(describing: error))")
            }
            reload(selectFirst: false)
        }
        panel.makeFirstResponder(collectionView)
    }

    // MARK: Pinboard 管理

    private func menu(for board: Pinboard) -> NSMenu {
        let menu = NSMenu()
        // 和原版一样：重命名、删除…，分隔线下面一行色块（原版还有“共享 Pinboard”，同步不做所以没有）。
        menu.addItem(ClosureMenuItem(String(localized: "重命名")) { [weak self] in self?.toolbar.beginRenaming(board) })
        menu.addItem(ClosureMenuItem(String(localized: "删除…")) { [weak self] in self?.confirmDelete(board) })
        if board.isLocked {
            if unlockedPinboardIDs.contains(board.id) {
                menu.addItem(ClosureMenuItem(String(localized: "立即锁定")) { [weak self] in self?.relockAll() }.shortcut("l", [.command, .shift]))
            }
            menu.addItem(ClosureMenuItem(String(localized: "取消锁定…")) { [weak self] in self?.removeLock(from: board) })
        } else {
            menu.addItem(ClosureMenuItem(String(localized: "锁定 Pinboard…")) { [weak self] in self?.lock(board) })
        }
        menu.addItem(.separator())
        let swatches = NSMenuItem()
        swatches.view = ColorSwatchRow(colors: Self.pinboardColors, selected: board.colorHex) { [weak self, weak menu] hex in
            menu?.cancelTracking()
            var changed = board
            changed.colorHex = hex
            self?.update(changed)
        }
        menu.addItem(swatches)
        return menu
    }

    private func rename(_ board: Pinboard, to name: String) {
        var changed = board
        changed.name = name
        update(changed)
    }

    private func update(_ board: Pinboard) {
        do {
            try store.updatePinboard(board)
        } catch {
            Log.storage.error("更新 Pinboard 失败: \(String(describing: error))")
        }
        let oldColor = pinboards.first { $0.id == board.id }?.colorHex
        reloadPinboards()
        if pinboards.first(where: { $0.id == board.id })?.colorHex != oldColor { refreshCards(in: board.id) }
    }

    /// 卡片顶部的 Pinboard 颜色是配置卡片时取的，条目本身没变，增量刷新不会重配。改了颜色后把已生成、属于这个 Pinboard 的卡片按新颜色重配；
    /// 还没生成的卡片显示时自然取新颜色。重配会重建卡片，之后按当前选中重新标一遍。
    private func refreshCards(in boardID: Pinboard.ID) {
        let paths = collectionView.visibleItems().compactMap { item -> IndexPath? in
            guard let path = collectionView.indexPath(for: item), visibleClips.indices.contains(path.item),
                  visibleClips[path.item].listID == boardID else { return nil }
            return path
        }
        guard !paths.isEmpty else { return }
        collectionView.reloadItems(at: Set(paths))
        applySelection(scroll: false)
    }

    private func confirmDelete(_ board: Pinboard) {
        // 锁定的 Pinboard 先验证再确认。
        guard !board.isLocked else {
            authenticate(String(localized: "删除“\(board.name)”")) { [weak self] in self?.confirmDeleteAfterCheck(board) }
            return
        }
        confirmDeleteAfterCheck(board)
    }

    private func confirmDeleteAfterCheck(_ board: Pinboard) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "删除“\(board.name)”？")
        alert.informativeText = board.isLocked
            ? String(localized: "只存在于这个 Pinboard 的条目会一并删除。它已锁定，其中仍在历史中的条目会保留，并重新出现在历史和搜索里。此操作无法撤销。")
            : String(localized: "只存在于这个 Pinboard 的条目会一并删除，仍在历史中的条目会保留。此操作无法撤销。")
        alert.addButton(withTitle: String(localized: "删除"))
        alert.addButton(withTitle: String(localized: "取消"))
        // 撤销不了：回车是“取消”，删除标红、只能点。
        alert.buttons[0].hasDestructiveAction = true
        WindowSharing.apply(to: alert.window, preferences: preferences)
        // 确认框会抢走 key 窗口，期间不要因为失焦而关掉面板。
        suppressHideOnResign = true
        let response = alert.runModal(defaultButton: 1, cancelButton: 1)
        suppressHideOnResign = false
        panel.makeKeyAndOrderFront(nil)
        guard response == .alertFirstButtonReturn else { return }
        do {
            try store.deletePinboard(id: board.id)
            // 被删内容的撤销记录已经没有意义。
            undoStack.removeAll()
        } catch {
            Log.storage.error("删除 Pinboard 失败: \(String(describing: error))")
        }
        reloadPinboards()
        reload(selectFirst: true)
    }

    private var suppressHideOnResign = false

    // MARK: 智能剪贴板

    /// 能不能用建议：偏好开着、所选方式不是“设备不支持”。
    private var canSuggest: Bool {
        preferences.suggestionsEnabled && suggestions.classifier.status() != .unavailable(.notSupported)
    }

    /// 换成设置里选的识别方式，决定水滴显示不显示。选了本机模型而设备不支持 Apple Intelligence 时不显示；
    /// 选了订阅 CLI 时总是显示，没装或没登录在点击后说明。返回能不能用建议。
    @discardableResult
    private func refreshSuggestionButton() -> Bool {
        suggestions.classifier = classifierFactory(preferences.suggestionProvider)
        orb.onClick = { [weak self] in self?.toggleSuggestions() }
        orb.menuProvider = { [weak self] in self?.suggestionMenu() }
        guard canSuggest else {
            orb.hide()
            glow.hide(animated: false)
            spinner.hide()
            // 用不了建议时释放软胶球的帧图集和光效管线；再打开时第一次显示才重新加载。
            IntelligenceOrbView.releaseResources()
            IntelligenceGlowView.releaseResources()
            IntelligenceSpinnerView.releaseResources()
            return false
        }
        return true
    }

    /// 平时的样子：水滴弹出来，面板左侧一片暖光缓慢起伏。
    private func showOrbIdle(delay: CFTimeInterval = 0) {
        guard canSuggest else { return }
        orb.popIn(delay: delay)
        panel.contentView?.layoutSubtreeIfNeeded()
        glow.orbCenter = glow.convert(NSPoint(x: orb.bounds.midX, y: orb.bounds.midY), from: orb)
        glow.showIdle()
    }

    /// 点水滴：求一次建议。正在显示建议时（水滴藏着，只能由辅助功能或自检触发）回到原来的列表。
    private func toggleSuggestions() {
        if isShowingSuggestions {
            leaveSuggestions()
            reload(selectFirst: true)
            return
        }
        // 第一次用：模型可用但还没有屏幕录制权限，先说明再申请；授权后要重新打开 XPaste。
        if suggestions.classifier.status() == .ready, !suggestions.capturer.hasPermission {
            if confirmScreenAccess() { suggestions.capturer.requestPermission() }
            return
        }
        enterSuggestions(sweeping: !visibleClips.isEmpty)
    }

    /// 进入建议。`sweeping`：面板上有卡片时放白光波浪，卡片在波浪过去后淡掉；没有卡片时不放波浪，光圈从细到粗。
    private func enterSuggestions(sweeping: Bool) {
        let animate = animationsEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // 点下时眼前卡片的快照：白光波浪在它上面折射、勾出边缘，波浪过去后淡掉（列表本身马上清空）。
        let cover = sweeping && animate ? cardsSnapshot() : nil
        // 退出搜索和筛选；列表先清空，等结果期间的快捷键不会作用到上一屏的卡片。
        searchField.stringValue = ""
        filter = FilterState()
        filterPanel.close()
        filterPanel.sync(filter)
        searchBar.setTokens([])
        toolbar.isSearching = false
        isShowingSuggestions = true
        toolbar.highlightsScope = false
        refreshTips()
        queryGeneration += 1
        queryTask = nil
        windowStart = 0
        hasMore = false
        preview.close()
        installSuggestions([], message: nil)
        panel.makeFirstResponder(collectionView)
        if orb.isHidden || !animate { orb.hide() } else { orb.dissolve() }
        glow.beginLoading(sweeping: sweeping && animate, cover: cover)
        // 有白光波浪时等它先从中间散开一点，转圈光点再出现。
        spinner.start(delay: sweeping && animate ? Self.spinnerDelay : 0, animated: animate)
        suggestions.preflight.ignoredBundleIDs = preferences.ignoredBundleIDs
        suggestions.start(target: targetApp)
    }

    /// 离开建议：作废进行中的请求。收起面板（包括粘贴后）、点页签、搜索、关掉建议时调用；列表由调用方重新加载。
    private func leaveSuggestions() {
        guard isShowingSuggestions else { return }
        isShowingSuggestions = false
        toolbar.highlightsScope = true
        refreshTips()
        suggestions.cancel()
        // 离开建议（Esc、点页签、搜索）：转圈光点先缩回去，普通列表等它缩下去再淡入，不叠在一起（用户 2026-12-17 定）。
        // 收起面板时由收起流程直接收掉光点。
        if isVisible, !isHiding {
            revealCardsAfterSpinner(spinner.finish(animated: animationsEnabled))
        }
        if isVisible, !isHiding {
            showOrbIdle()
        }
    }

    private func suggestionStateDidChange(_ state: SuggestionsCoordinator.State) {
        guard isShowingSuggestions, isVisible, !isHiding else { return }
        switch state {
        case .ready(let ids):
            // 按 ID 取最新的摘要（锁定条目在候选阶段已排除）；已被删的跳过。
            let clips = ((try? store.summaries(ids: ids)) ?? []).filter { !$0.isLocked }
            glow.showResults()
            // 光点先缩回去，建议卡片等它缩下去再依次淡入
            let wait = spinner.finish(animated: animationsEnabled)
            installSuggestions(clips, message: SuggestionProblem.nothingRelevant.message, staggered: true, after: wait)
        case .problem(let problem):
            glow.showResults()
            let wait = spinner.finish(animated: animationsEnabled)
            installSuggestions([], message: problem.message)
            revealCardsAfterSpinner(wait)
        case .idle, .preflight, .loading:
            break
        }
    }

    /// 换上建议结果。`message` 为 nil 时不显示空列表提示（加载中，原版只有光圈）。
    /// `staggered`：卡片照原版从左到右依次淡入，每张约 0.2 秒、间隔约 0.07 秒，不位移不缩放。
    /// `after`：转圈光点缩回动画还要多久；卡片（或空列表提示）等它缩下去再出来。
    private func installSuggestions(_ clips: [ClipSummary], message: String?, staggered: Bool = false, after: CFTimeInterval = 0) {
        visibleClips = clips
        dataGeneration += 1
        stopCardScroll().forEach { $0(false) }
        collectionView.reloadData()
        setCardScrollX(0)
        lockedView.isHidden = true
        emptyLabel.stringValue = message ?? ""
        emptyLabel.isHidden = !clips.isEmpty || message == nil
        selectedID = clips.first?.id
        anchorID = selectedID
        applySelection(scroll: false)
        if !clips.isEmpty { announceSelection() }
        guard staggered, !clips.isEmpty, animationsEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            if staggered { revealCardsAfterSpinner(after) }
            return
        }
        collectionView.layoutSubtreeIfNeeded()
        let now = CACurrentMediaTime() + after * Self.spinnerOverlap
        for index in clips.indices {
            guard let view = collectionView.item(at: IndexPath(item: index, section: 0))?.view else { continue }
            view.wantsLayer = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.beginTime = now + Double(index) * Self.suggestionStagger
            fade.duration = 0.2
            fade.fillMode = .backwards
            view.layer?.add(fade, forKey: "suggestionIn")
        }
    }

    /// 点下后转圈光点晚这么久出现（白光波浪先从中间那张卡片散开）。
    static let spinnerDelay: CFTimeInterval = 0.3

    /// 卡片在转圈光点缩回动画走到这个比例时开始出来：此时光点已缩得很小、几乎淡没，两者不重叠，衔接也不拖。
    static let spinnerOverlap: CFTimeInterval = 0.8

    /// 转圈光点缩下去之后再让卡片区出来：卡片区和空列表提示先透明，到时候 0.2 秒淡入。`wait` 为 0 时什么也不做。
    private func revealCardsAfterSpinner(_ wait: CFTimeInterval) {
        guard wait > 0 else { return }
        let begin = CACurrentMediaTime() + wait * Self.spinnerOverlap
        for view in [scrollView, emptyLabel] as [NSView] {
            view.wantsLayer = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.beginTime = begin
            fade.duration = 0.2
            fade.fillMode = .backwards
            view.layer?.add(fade, forKey: "afterSpinner")
        }
    }

    /// 建议卡片依次淡入的间隔（原版约 4 帧）。
    static let suggestionStagger: CFTimeInterval = 0.07

    /// 眼前卡片区的快照、它在光效视图里的位置，以及白光的起点：横向最靠近面板中间的那张卡片（光效视图坐标）。
    private func cardsSnapshot() -> (image: CGImage, frame: CGRect, origin: CGRect)? {
        guard !visibleClips.isEmpty, let rep = scrollView.bitmapImageRepForCachingDisplay(in: scrollView.bounds) else { return nil }
        scrollView.cacheDisplay(in: scrollView.bounds, to: rep)
        guard let image = rep.cgImage else { return nil }
        let frame = glow.convert(scrollView.bounds, from: scrollView)
        let cards = collectionView.visibleItems().compactMap { item -> CGRect? in
            guard let view = item.view.superview == nil ? nil : item.view else { return nil }
            return glow.convert(view.bounds, from: view).intersection(frame)
        }.filter { !$0.isEmpty }
        let middle = glow.bounds.midX
        let origin = cards.min { abs($0.midX - middle) < abs($1.midX - middle) }
            ?? CGRect(x: frame.midX - 1, y: frame.midY - 1, width: 2, height: 2)
        return (image, frame, origin)
    }

    private func suggestionMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(String(localized: "关闭建议…")) { [weak self] in self?.turnOffSuggestions() })
        return menu
    }

    private func turnOffSuggestions() {
        let alert = NSAlert()
        alert.messageText = String(localized: "关闭建议？")
        alert.informativeText = String(localized: "工具栏上不再显示“建议”按钮。可以在“设置 › 智能”里重新打开。")
        alert.addButton(withTitle: String(localized: "关闭建议"))
        alert.addButton(withTitle: String(localized: "取消"))
        WindowSharing.apply(to: alert.window, preferences: preferences)
        suppressHideOnResign = true
        let response = alert.runModal()
        suppressHideOnResign = false
        panel.makeKeyAndOrderFront(nil)
        guard response == .alertFirstButtonReturn else { return }
        preferences.suggestionsEnabled = false
        let wasShowing = isShowingSuggestions
        leaveSuggestions()
        refreshSuggestionButton()
        if wasShowing { reload(selectFirst: true) }
    }

    private func askForScreenAccess() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "允许 XPaste 看到要粘贴到的窗口")
        let provider = preferences.suggestionProvider
        alert.informativeText = provider.isCloud
            ? String(localized: "建议需要屏幕录制权限：只在你点“建议”时截取要粘贴到的那个窗口，交给 \(provider.serviceName) 判断该给哪几条，截图不保存在这台 Mac 上。忽略的应用和密码输入框不会被截取。授权后需要重新打开 XPaste。")
            : String(localized: "建议需要屏幕录制权限：只在你点“建议”时看一眼要粘贴到的那个窗口，在这台 Mac 上判断该给哪几条，截图不保存、不上传。忽略的应用和密码输入框不会被看。授权后需要重新打开 XPaste。")
        alert.addButton(withTitle: String(localized: "允许屏幕访问…"))
        alert.addButton(withTitle: String(localized: "取消"))
        WindowSharing.apply(to: alert.window, preferences: preferences)
        suppressHideOnResign = true
        let response = alert.runModal()
        suppressHideOnResign = false
        panel.makeKeyAndOrderFront(nil)
        return response == .alertFirstButtonReturn
    }

    // MARK: 锁定 Pinboard

    /// 正在看的、已锁定且这次还没解锁的 Pinboard。
    private var currentLockedBoard: Pinboard? {
        guard case .pinboard(let id) = scope, let board = pinboards.first(where: { $0.id == id }), board.isLocked,
              !unlockedPinboardIDs.contains(id) else { return nil }
        return board
    }

    private func updateLockedView() {
        guard let board = currentLockedBoard, isVisible, !isHiding else {
            lockedView.isHidden = true
            lockedViewBoardID = nil
            stopEmbeddedAuth()
            return
        }
        if lockedViewBoardID != board.id { lockedView.resetPasswordEntry() }
        lockedViewBoardID = board.id
        lockedView.show(boardName: board.name, color: NSColor(hex: board.colorHex) ?? .systemPink)
        lockedView.isHidden = false
        emptyLabel.isHidden = true
        if embeddedBoardID != board.id, pendingAuth == nil { startEmbeddedAuth(for: board) }
    }

    /// 在锁定界面中间开始等指纹（原版如此）：按一下 Touch ID 就解锁，不弹验证框，面板也不失去焦点。
    /// 指纹没对上就换一个新的继续等；用不了时只留“使用密码…”。
    private func startEmbeddedAuth(for board: Pinboard) {
        stopEmbeddedAuth()
        embeddedBoardID = board.id
        guard let auth = authenticator.makeEmbeddedAuthentication(reason: String(localized: "查看“\(board.name)”")) else {
            lockedView.setFingerprint(nil)
            return
        }
        embeddedAuth = auth
        lockedView.setFingerprint(auth.view)
        let token = presentation
        auth.begin { [weak self, weak auth] result in
            guard let self, let auth, self.embeddedAuth === auth else { return }
            self.embeddedAuth = nil
            switch result {
            case .success:
                guard token == self.presentation, self.isVisible, !self.isHiding, self.scope == .pinboard(board.id) else { return }
                self.embeddedBoardID = nil
                self.unlockedPinboardIDs.insert(board.id)
                self.reload(selectFirst: true)
                self.panel.makeFirstResponder(self.collectionView)
            case .retry:
                self.embeddedBoardID = nil
                self.updateLockedView()
            case .unavailable:
                self.lockedView.setFingerprint(nil)
            case .cancelled:
                break
            }
        }
    }

    private func stopEmbeddedAuth() {
        let auth = embeddedAuth
        embeddedAuth = nil
        embeddedBoardID = nil
        auth?.cancel()
        if auth != nil { lockedView.setFingerprint(nil) }
    }

    private func askBeforeLocking(_ board: Pinboard) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "锁定“\(board.name)”？")
        alert.informativeText = String(localized: "锁定后，其中的条目不再出现在历史、搜索和 MCP 中，只能在这个 Pinboard 里用 Touch ID 或密码验证后查看。收起面板、锁屏或按 ⇧⌘L 会重新锁定。锁定的条目只能在面板里复制或粘贴，不能拖到其他应用、分享、编辑或加入 Stack。这是 XPaste 内的访问控制，不会加密磁盘上的数据。")
        alert.addButton(withTitle: String(localized: "锁定"))
        alert.addButton(withTitle: String(localized: "取消"))
        WindowSharing.apply(to: alert.window, preferences: preferences)
        suppressHideOnResign = true
        let response = alert.runModal()
        suppressHideOnResign = false
        panel.makeKeyAndOrderFront(nil)
        return response == .alertFirstButtonReturn
    }

    private func lock(_ board: Pinboard) {
        guard pendingAuth == nil, confirmLock(board) else { return }
        authenticate(String(localized: "锁定“\(board.name)”")) { [weak self] in
            guard let self else { return }
            do {
                try self.store.setPinboardLocked(true, id: board.id)
            } catch {
                Log.storage.error("锁定 Pinboard 失败: \(String(describing: error))")
                return
            }
            self.unlockedPinboardIDs.remove(board.id)
            // 撤销记录、预览和 Stack 里可能有这块板的条目。
            self.undoStack.removeAll()
            self.closePreview()
            self.onPinboardLocked?()
            self.reloadPinboards()
            self.reload(selectFirst: true)
        }
    }

    private func removeLock(from board: Pinboard) {
        guard pendingAuth == nil else { return }
        authenticate(String(localized: "取消锁定“\(board.name)”")) { [weak self] in
            guard let self else { return }
            do {
                try self.store.setPinboardLocked(false, id: board.id)
            } catch {
                Log.storage.error("取消锁定 Pinboard 失败: \(String(describing: error))")
                return
            }
            self.unlockedPinboardIDs.remove(board.id)
            self.reloadPinboards()
            self.reload(selectFirst: true)
        }
    }

    /// 锁定界面里输入登录密码后回车：校验通过只开放这一块板，直到离开面板。不弹任何系统框，面板不失去焦点；
    /// 等指纹的验证照常进行，哪个先通过都行。校验期间换了板、上了锁、面板收起或重开，结果作废。
    private func unlockWithPassword(_ password: String) {
        guard pendingAuth == nil, let board = currentLockedBoard else { lockedView.isVerifying = false; return }
        authRequest += 1
        let request = authRequest, token = presentation
        pendingAuth = request
        Task { [weak self] in
            guard let self else { return }
            let passed = await self.authenticator.verifyPassword(password)
            if self.pendingAuth == request { self.pendingAuth = nil }
            guard request == self.authRequest, token == self.presentation, self.isVisible, !self.isHiding,
                  self.scope == .pinboard(board.id), self.currentLockedBoard?.id == board.id else { return }
            guard passed else { self.lockedView.passwordRejected(); return }
            self.unlockedPinboardIDs.insert(board.id)
            self.reload(selectFirst: true)
            self.panel.makeFirstResponder(self.collectionView)
        }
    }

    /// 发起一次系统验证，通过后调用 `then`。验证框会抢走键盘焦点，期间面板不因失焦收起。
    /// 回来时已有更新的验证、上过锁（`relockAll`）、面板收起或重开过，结果作废。
    private func authenticate(_ reason: String, then: @escaping () -> Void) {
        // 同一时间只有一个验证：等指纹的先停掉，验证框关掉后再按需重新开始。
        stopEmbeddedAuth()
        authRequest += 1
        let request = authRequest, token = presentation
        pendingAuth = request
        dialogAuth = request
        suppressHideOnResign = true
        Task { [weak self] in
            guard let self else { return }
            let passed = await self.authenticator.authenticate(reason: reason)
            if self.pendingAuth == request {
                self.pendingAuth = nil
                if self.isVisible { self.panel.makeKeyAndOrderFront(nil) }
                // 验证框关掉后，系统把焦点还给原来的应用、面板失焦的通知会晚一点才到（用户真机：验证通过后面板被收起、又上了锁）。
                // 等一会儿再恢复“失焦就收起”，期间面板没拿回焦点就再拿一次。
                // 只看之后有没有新的验证框：期间在锁定界面输密码校验不碰这个开关，不能因此跳过恢复。
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.authFocusGrace) { [weak self] in
                    guard let self, self.dialogAuth == request else { return }
                    self.suppressHideOnResign = false
                    if self.isVisible, !self.isHiding, !self.panel.isKeyWindow { self.panel.makeKeyAndOrderFront(nil) }
                }
            }
            guard passed, request == self.authRequest, token == self.presentation, self.isVisible, !self.isHiding else {
                if self.pendingAuth == nil { self.updateLockedView() }
                return
            }
            then()
        }
    }

    /// 验证框关掉后，多久之后才恢复“失焦就收起”。
    static let authFocusGrace: TimeInterval = 1.0

    /// 清掉所有临时解锁，进行中的验证作废。面板开着且正在看锁定的 Pinboard 时换回锁定界面。
    private func relockAll() {
        authRequest += 1
        guard !unlockedPinboardIDs.isEmpty else { return }
        unlockedPinboardIDs.removeAll()
        // 撤销记录里存着被删条目的完整内容，可能有锁定的条目。
        undoStack.removeAll()
        closePreview()
        if isVisible, currentLockedBoard != nil { reload(selectFirst: true) }
    }

    @objc private func systemWillLock(_ notification: Notification) {
        relockAll()
    }

    // MARK: 列表与 Pinboard

    private func reloadPinboards() {
        pinboards = (try? store.pinboards()) ?? []
        // 当前所在的 Pinboard 被删掉时回到历史。
        if case .pinboard(let id) = scope, !pinboards.contains(where: { $0.id == id }) { scope = .history }
        toolbar.update(pinboards: pinboards, scope: scope)
    }

    private func select(scope newScope: ClipQuery.Scope) {
        // 显示建议时点当前页签也回到这个列表。
        guard newScope != scope || isShowingSuggestions else { return }
        scope = newScope
        toolbar.update(pinboards: pinboards, scope: scope)
        reload(selectFirst: true)
        if !toolbar.isSearching { panel.makeFirstResponder(collectionView) }
    }

    /// 按工具栏上的顺序在“剪贴板”和各 Pinboard 之间循环切换。
    private func cycleScope(by delta: Int) {
        let scopes: [ClipQuery.Scope] = [.history] + pinboards.map { .pinboard($0.id) }
        guard let index = scopes.firstIndex(of: scope) else { return }
        select(scope: scopes[(index + delta + scopes.count) % scopes.count])
    }

    /// Pinboard 的八种颜色，按原版菜单里色块的顺序（红、橙、黄、绿、蓝、紫、粉、灰），色值从原版取的（M5 第 6 步）。
    static let pinboardColors = ["#FF534C", "#FF9935", "#FAB700", "#29D060", "#009BFF", "#E053F3", "#FF4B66", "#9E9EA3"]
    /// 新建时的颜色：照原版，在八种颜色里随机取一个（0–7 的随机索引），不按已有个数依次轮换（用户核对原版，2026-12-14）。
    private static func randomPinboardColor() -> String { pinboardColors[Int.random(in: pinboardColors.indices)] }

    /// 工具栏“+”、⇧⌘N 新建的是空 Pinboard，建好后切过去；从卡片菜单新建的（`pendingPinIDs`）在同一个事务里放进那几条，
    /// 留在当前视图，卡片标题栏换成新 Pinboard 的颜色。
    private func createPinboard(named name: String) {
        let pinning = pendingPinIDs
        pendingPinIDs = nil
        do {
            let color = Self.randomPinboardColor()
            let board = try store.createPinboard(name: name, colorHex: color, pinning: pinning ?? [])
            reloadPinboards()
            if pinning == nil { select(scope: .pinboard(board.id)) } else { reload(selectFirst: false) }
        } catch {
            Log.storage.error("创建 Pinboard 失败: \(String(describing: error))")
        }
    }

    // MARK: 更多菜单

    private func showMoreMenu(from anchor: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addMoreMenuItems(to: menu)
        // 面板高度的两项放在“设置…”前面一组；菜单栏图标的菜单里没有（那时面板不在眼前）。
        if let settings = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
            var index = settings
            for item in panelHeightItems() + [.separator()] {
                menu.insertItem(item, at: index)
                index += 1
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    /// 更多菜单的内容，菜单栏图标的菜单也用这一份。
    /// ⌘T：没暂停就一直暂停到手动恢复（先收起面板），暂停中就恢复（面板留着），和菜单里一样。
    private func togglePause() {
        if pauseStatus().isPaused { onResume?() } else { hide { [weak self] in self?.onPause?(nil) } }
    }

    /// 两处都不放“关于”“帮助”“检查更新”：关于和检查更新在设置的“关于”页，帮助在设置窗口右上角的“?”（用户要求，2026-11-25）。
    func addMoreMenuItems(to menu: NSMenu) {
        menu.addItem(ClosureMenuItem(String(localized: "新文本项")) { [weak self] in self?.newTextItem() })
        let settings = ClosureMenuItem(String(localized: "设置…")) { [weak self] in self?.onSettings?() }
        settings.keyEquivalent = ","
        settings.keyEquivalentModifierMask = .command
        menu.addItem(settings)
        menu.addItem(.separator())

        let status = pauseStatus()
        if status.isPaused {
            let title = status.until.map { String(localized: "已暂停，直到 \($0.formatted(date: .omitted, time: .shortened))") } ?? String(localized: "已暂停")
            let info = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            // 恢复和定时暂停不收面板，提示叠在面板上方；只有一直暂停会收起面板（原版如此）。
            menu.addItem(ClosureMenuItem(String(localized: "恢复")) { [weak self] in self?.onResume?() }.shortcut("t", .command))
        } else {
            let pause = NSMenuItem(title: String(localized: "暂停 XPaste"), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            // ⌘T 和原版一样；面板开着时直接按也能暂停 / 恢复（见 `togglePause`）。
            submenu.addItem(ClosureMenuItem(String(localized: "暂停")) { [weak self] in self?.hide { self?.onPause?(nil) } }.shortcut("t", .command))
            submenu.addItem(.separator())
            for (title, seconds) in [(String(localized: "15 分钟"), 900.0), (String(localized: "30 分钟"), 1_800), (String(localized: "1 小时"), 3_600), (String(localized: "3 小时"), 10_800), (String(localized: "8 小时"), 28_800)] {
                submenu.addItem(ClosureMenuItem(String(localized: "暂停 \(title)")) { [weak self] in self?.onPause?(seconds) })
            }
            pause.submenu = submenu
            menu.addItem(pause)
        }
        menu.addItem(ClosureMenuItem(String(localized: "退出 XPaste")) { NSApp.terminate(nil) })
    }

    private var selectedIndex: Int? {
        visibleClips.firstIndex { $0.id == selectedID }
    }

    /// 选中的条目，按面板上的显示顺序。
    private var selectedClips: [ClipSummary] {
        if let all = allSelectedIDs, all.count > visibleClips.count {
            if let cached = allSelectedClips { return cached }
            let clips = (try? store.summaries(ids: all)) ?? visibleClips.filter { selectedIDs.contains($0.id) }
            allSelectedClips = clips
            return clips
        }
        return visibleClips.filter { selectedIDs.contains($0.id) }
    }

    /// `animated`：滚动带动画（方向键切换选中，原版如此）；其余情况直接到位。
    private func applySelection(scroll: Bool, animated: Bool = false) {
        guard let index = selectedIndex else {
            collectionView.selectionIndexPaths = []
            return
        }
        let path = IndexPath(item: index, section: 0)
        let all = Set(visibleClips.indices.filter { selectedIDs.contains(visibleClips[$0].id) }.map { IndexPath(item: $0, section: 0) })
        // 直接整体替换。先 deselectAll 再选的话，不允许空选中时集合视图会留住原来的一条（描边留在旧卡片上），
        // 而且 deselectAll 会回调代理，把刚算好的选中又改掉。
        collectionView.selectionIndexPaths = all.union([path])
        if scroll { scrollCardIntoView(index, animated: animated) }
    }

    // MARK: 列表滚动

    /// 进行中的列表滚动动画。照原版：同一时间只有一段，新的请求顶替旧的，从当时的实际位置滚向新目标。
    private struct CardScroll {
        var from: CGFloat
        var to: CGFloat
        var start: CFTimeInterval
        var duration: CFTimeInterval
        /// 动画走完时以 true 调用，被新请求顶替或中途取消时以 false 调用。
        var completions: [(Bool) -> Void]
    }
    private var cardScroll: CardScroll?
    private var cardScrollLink: CADisplayLink?
    /// 上一次滚动请求的时间：动画时长取距它的间隔，上限 250 ms，快速连按时动画随之变短（原版如此）。
    private var lastCardScrollRequest: CFTimeInterval = 0
    static let cardScrollMaxDuration: CFTimeInterval = 0.25

    /// 第 `index` 张卡片和当前视口有没有交集（露出一部分也算）。
    private func cardIntersectsViewport(_ index: Int) -> Bool {
        guard let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return false }
        return scrollView.contentView.bounds.intersects(frame)
    }

    /// 把第 `index` 张卡片整张滚进可见区域：右边露不全就往右滚到贴右边，左边露不全就往左滚到贴左边，已经整张可见就不动。
    /// 第一条前面还有提示卡片，回到第一条时滚回最左边，提示也露出来。
    /// `animated` 时按显示器刷新逐帧推进视口；不用动画或不用滚时直接到位，`completion(true)` 立即调用。
    /// 不用 `NSCollectionView.scrollToItems`：实测它在这里不起作用（四种 scrollPosition、同步和 `animator()` 都不滚）。
    private func scrollCardIntoView(_ index: Int, animated: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else {
            completion?(true)
            return
        }
        let clip = scrollView.contentView
        let visible = clip.bounds
        var x = visible.minX
        if index == 0 { x = 0 } else if frame.minX < visible.minX { x = frame.minX } else if frame.maxX > visible.maxX { x = frame.maxX - visible.width }
        x = min(max(x, 0), max(0, collectionView.frame.width - visible.width))
        let now = CACurrentMediaTime()
        defer { lastCardScrollRequest = now }
        // 正在滚向同一个目标（同一次按键里选中和预览各请求一次）：不重新起步，回调挂到这段动画上。
        if var running = cardScroll, abs(running.to - x) < 0.5 {
            if let completion { running.completions.append(completion) }
            cardScroll = running
            return
        }
        // 其余情况都顶替旧动画，旧的回调收到失败。
        let replaced = stopCardScroll()
        replaced.forEach { $0(false) }
        guard abs(x - visible.minX) >= 0.5 else { completion?(true); return }
        let duration = min(Self.cardScrollMaxDuration, now - lastCardScrollRequest)
        guard animated, panel.isVisible, duration > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            setCardScrollX(x)
            completion?(true)
            return
        }
        cardScroll = CardScroll(from: visible.minX, to: x, start: now, duration: duration, completions: completion.map { [$0] } ?? [])
        let link = scrollView.displayLink(target: self, selector: #selector(cardScrollFrame(_:)))
        link.add(to: .main, forMode: .common)
        cardScrollLink = link
    }

    /// 每帧：进度 = (当前时间 − 开始时间) / 时长，限制在 0…1，经 cubic-bezier(0.25, 0.1, 0.25, 1) 缓动后插值，写进视口。
    @objc private func cardScrollFrame(_ link: CADisplayLink) {
        guard let scroll = cardScroll else { stopCardScroll().forEach { $0(false) }; return }
        let progress = min(max((CACurrentMediaTime() - scroll.start) / scroll.duration, 0), 1)
        let eased = Self.cubicBezier(progress, 0.25, 0.1, 0.25, 1)
        setCardScrollX(scroll.from + (scroll.to - scroll.from) * eased)
        if progress >= 1 { stopCardScroll().forEach { $0(true) } }
    }

    /// 停掉进行中的动画，交回它挂着的回调（由调用方决定按成功还是失败调用）。
    @discardableResult
    private func stopCardScroll() -> [(Bool) -> Void] {
        cardScrollLink?.invalidate()
        cardScrollLink = nil
        let completions = cardScroll?.completions ?? []
        cardScroll = nil
        return completions
    }

    private func setCardScrollX(_ x: CGFloat) {
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }

    /// CSS 的 cubic-bezier(x1, y1, x2, y2)：起点 (0,0)、终点 (1,1)，先按 x 解出曲线参数，再取 y。
    static func cubicBezier(_ x: Double, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        func bezier(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
        }
        // x(t) 在 [0, 1] 上单调递增（x1、x2 都在 0…1 内），二分求 t。
        var low = 0.0, high = 1.0, t = x
        for _ in 0..<40 {
            t = (low + high) / 2
            if bezier(t, x1, x2) < x { low = t } else { high = t }
        }
        return bezier(t, y1, y2)
    }

    /// ←/→ 移动选中；`extending`（按着 ⇧）时从扩选起点到当前位置之间的全部选中。
    private func moveSelection(by delta: Int, extending: Bool = false) {
        guard !visibleClips.isEmpty else { return }
        let current = selectedIndex ?? 0
        let next = min(max(current + delta, 0), visibleClips.count - 1)
        if extending {
            let anchor = anchorID ?? selectedID
            let anchorIndex = visibleClips.firstIndex { $0.id == anchor } ?? current
            let range = min(anchorIndex, next)...max(anchorIndex, next)
            selectedID = visibleClips[next].id
            selectedIDs = Set(visibleClips[range].map(\.id))
            anchorID = anchor
        } else {
            selectedID = visibleClips[next].id
            anchorID = selectedID
        }
        applySelection(scroll: true, animated: true)
        announceSelection()
        loadMoreIfNeeded(near: next)
        loadPreviousIfNeeded(near: next)
        updatePreview()
    }

    /// ⌘A：选中当前列表（含搜索和筛选）的全部条目，包括还没加载的（L33）。只取 ID，几万条也很快。
    private func selectAll() {
        guard !visibleClips.isEmpty else { return }
        let lead = selectedID ?? visibleClips[0].id
        selectedID = lead
        // 从列表中间开始显示时，前面还有没加载的。
        guard hasMore || windowStart > 0 else {
            let all = visibleClips.map(\.id)
            allSelectedIDs = all
            selectedIDs = Set(all).union([lead])
            applySelection(scroll: false)
            return
        }
        // 还有没加载的：全部 ID 和摘要在后台查（几千上万条时不卡主线程），查回来时列表和选中都没变才生效。
        // 和搜索后马上回车一样，期间的粘贴、删除等按键排在查询后面（`afterQuery`）。
        let store = store, query = currentQuery(), generation = queryGeneration
        queryTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> ([ClipSummary.ID], [ClipSummary])? in
                guard let ids = try? store.clipIDs(matching: query), let clips = try? store.summaries(ids: ids) else { return nil }
                return (ids, clips)
            }.value
            // 列表重查过时 queryTask 已是新的那个，不动它；否则先清掉自己，等着的按键才能继续。
            guard let self, generation == self.queryGeneration else { return }
            self.queryTask = nil
            guard self.selectedID == lead, let (ids, clips) = loaded else { return }
            self.allSelectedIDs = ids
            self.allSelectedClips = clips
            self.selectedIDs = Set(ids).union([lead])
            self.applySelection(scroll: false)
        }
    }

    /// 右键菜单的“创建 Stack”/“添加到 Stack”，右侧标出 Stack 快捷键（Docs/归档/验收记录/Stack改版.md S4）。
    private func stackMenuItem(for clips: [ClipSummary]) -> NSMenuItem {
        let title = isStackOpen() ? String(localized: "添加到 Stack") : String(localized: "创建 Stack")
        let item = ClosureMenuItem(title) { [weak self] in self?.addToStack(clips) }
        if let shortcut = preferences.keyboardSettings.stack {
            let key = RecordedShortcut.keyName(shortcut.keyCode)
            if key.count == 1 { _ = item.shortcut(key.lowercased(), shortcut.flags) }
        }
        return item
    }

    /// Stack 快捷键在面板开着时按下：用选中项创建或追加 Stack，面板收起。没有选中项时返回 false。
    func addSelectionToStack() -> Bool {
        let clips = selectedClips
        guard !clips.isEmpty else { return false }
        guard !clips.contains(where: \.isLocked) else { NSSound.beep(); return true }
        addToStack(clips)
        return true
    }

    private func addToStack(_ clips: [ClipSummary]) {
        hide { [weak self] in self?.onAddToStack?(clips) }
    }

    private func pasteSelection(plainText: Bool, direct: Bool = true) {
        paste(selectedClips, plainText: plainText, direct: direct)
    }

    private func paste(_ clips: [ClipSummary], plainText: Bool, direct: Bool = true) {
        guard !clips.isEmpty, !bloomingPaste else { return }
        let target = targetApp
        // 从建议里粘贴：照原版先在这张卡片上从点击处泛起一层黄光，约 0.35 秒后再收起面板。
        if isShowingSuggestions, clips.count == 1, animationsEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           let index = visibleClips.firstIndex(where: { $0.id == clips[0].id }),
           let card = collectionView.item(at: IndexPath(item: index, section: 0))?.view {
            var point = card.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
            if !card.bounds.contains(point) { point = CGPoint(x: card.bounds.midX, y: card.bounds.midY) }
            IntelligenceGlowView.bloom(on: card, from: point)
            bloomingPaste = true
            let token = presentation
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.bloomHold) { [weak self, weak card] in
                guard let self else { return }
                self.bloomingPaste = false
                guard token == self.presentation, self.isVisible, !self.isHiding else {
                    if let card { IntelligenceGlowView.removeBloom(from: card) }
                    return
                }
                self.hideThenPaste(clips, plainText: plainText, direct: direct, target: target) {
                    if let card { IntelligenceGlowView.removeBloom(from: card) }
                }
            }
            return
        }
        hideThenPaste(clips, plainText: plainText, direct: direct, target: target)
    }

    /// 粘贴泛光停留多久再收起面板（原版点击后约 0.4 秒开始收起）。
    static let bloomHold: TimeInterval = 0.35

    private func hideThenPaste(_ clips: [ClipSummary], plainText: Bool, direct: Bool, target: NSRunningApplication?,
                               after cleanup: (() -> Void)? = nil) {
        // 面板移出屏幕后键盘焦点才回到目标应用，所以等收起动画结束再回放。
        hide { [weak self] in
            cleanup?()
            guard let self else { return }
            self.onPaste?(clips, plainText || self.preferences.alwaysPastePlainText, direct && self.preferences.pasteToApplication, target)
        }
    }

    func privacyDidChange() {
        // 关掉预览开关时立即释放已打开的网页，保留既有卡片元数据。
        if !preferences.generateLinkPreviews { closePreview() }
    }

    func historyWasErased() {
        closePreview()
        undoStack.removeAll()
        historyDidChange()
    }

    // MARK: 键盘

    private func handleNavigationKey(_ event: NSEvent) -> Bool {
        // 文本框里 ⌘←／⌘→ 是移动光标；只有空的搜索框里也能切换 Pinboard。
        if let editor = panel.firstResponder as? NSTextView {
            guard editor === searchField.currentEditor(), !editor.hasMarkedText(), editor.string.isEmpty else { return false }
        }
        let settings = preferences.keyboardSettings
        if settings.nextPinboard?.matches(event) == true { cycleScope(by: 1); return true }
        if settings.previousPinboard?.matches(event) == true { cycleScope(by: -1); return true }
        return false
    }

    /// 卡片区获得焦点时的按键。返回 true 表示已处理。
    private func handleKey(_ event: NSEvent) -> Bool {
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        // 查询还没回来时，除了 Esc 和直接打字，其余按键都作用于列表，等新结果到了再处理同一个按键。
        if queryTask != nil, event.keyCode != 53, !Self.isTyping(event) {
            afterQuery { [weak self] in _ = self?.handleKey(event) }
            return true
        }
        if handleNavigationKey(event) { return true }
        let keyboard = preferences.keyboardSettings
        let plainModifier = keyboard.plainText.flags
        // 方向键自带 numericPad 和 function 标志，比较修饰键前先去掉。
        let flags = event.shortcutFlags.subtracting([.numericPad, .function])
        if let digit = event.charactersIgnoringModifiers.flatMap({ Int($0) }) ?? Self.digit(forKeyCode: event.keyCode),
           (1...9).contains(digit), flags == keyboard.quickPaste.flags || flags == keyboard.quickPaste.flags.union(plainModifier) {
            if digit <= visibleClips.count { paste([visibleClips[digit - 1]], plainText: flags.contains(plainModifier)) }
            return true
        }
        switch Int(event.keyCode) {
        case 45 where flags == [.command, .shift]: toolbar.beginCreatingPinboard(); return true // ⇧⌘N
        case 37 where flags == [.command, .shift]: relockAll(); return true // ⇧⌘L 立即锁定
        case 8 where flags == .command: // ⌘C 复制到剪贴板，不粘贴
            pasteSelection(plainText: false, direct: false)
            return true
        case 0 where flags == .command: selectAll(); return true // ⌘A
        case 17 where flags == .command: togglePause(); return true // ⌘T 暂停 / 恢复
        case 6 where flags == .command: undoDelete(); return true // ⌘Z
        case 14 where flags == .command: editSelection(); return true // ⌘E
        case 45 where flags == .command: newTextItem(); return true // ⌘N
        case 15 where flags == .command: // ⌘R 重命名
            if let index = selectedIndex { beginRenaming(visibleClips[index]) }
            return true
        case 123 where flags.isEmpty || flags == .shift: moveSelection(by: -1, extending: flags == .shift); return true // ←，按着 ⇧ 扩选
        case 124 where flags.isEmpty || flags == .shift: moveSelection(by: 1, extending: flags == .shift); return true // →
        case 36, 76:
            guard flags.isEmpty || flags == plainModifier else { return false }
            pasteSelection(plainText: flags.contains(plainModifier)); return true // Return / Enter
        case 49 where flags.isEmpty: togglePreview(); return true // Space
        case 53: // Esc 逐级回退：先关预览，再退出建议回到列表，最后关面板
            if preview.isShown {
                closePreview()
            } else if isShowingSuggestions {
                leaveSuggestions()
                reload(selectFirst: true)
            } else {
                hide()
            }
            return true
        case 51, 117: // Delete / Forward Delete
            closePreview()
            deleteSelection()
            return true
        default: break
        }

        // 直接打字即开始搜索：把焦点交给搜索框后重新派发这次按键，输入法也能正常接到。
        if flags.isDisjoint(with: [.command, .control]), let chars = event.characters, !chars.isEmpty,
           chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) {
            focusSearch()
            panel.sendEvent(event)
            return true
        }
        return false
    }

    // MARK: 辅助功能

    /// VoiceOver 对一张卡片的操作走和键盘、右键菜单相同的路径。按 ID 找条目，卡片被复用后也不会作用到别的条目上。
    private func configureAccessibility(_ card: ClipCardItem, for id: ClipSummary.ID) {
        card.onAccessibilityPress = { [weak self] in
            guard let self, let clip = self.visibleClips.first(where: { $0.id == id }) else { return }
            self.paste([clip], plainText: false)
        }
        card.accessibilityMenu = { [weak self] in
            guard let self, let index = self.visibleClips.firstIndex(where: { $0.id == id }) else { return nil }
            return self.contextMenu(forItemAt: IndexPath(item: index, section: 0))
        }
        card.accessibilityActions = { [weak self] in
            guard let self, let clip = self.visibleClips.first(where: { $0.id == id }) else { return [] }
            func action(_ name: String, _ perform: @escaping (PanelController, ClipSummary) -> Void) -> NSAccessibilityCustomAction {
                NSAccessibilityCustomAction(name: name) { [weak self] in
                    guard let self, let clip = self.visibleClips.first(where: { $0.id == id }) else { return false }
                    perform(self, clip)
                    return true
                }
            }
            var actions = [
                action(String(localized: "以纯文本粘贴")) { $0.paste([$1], plainText: true) },
                action(String(localized: "复制")) { $0.paste([$1], plainText: false, direct: false) },
                action(String(localized: "预览")) { $0.selectOnly($1.id); $0.showPreview() },
            ]
            if [.text, .link, .color, .image].contains(clip.kind), !clip.isLocked { actions.append(action(String(localized: "编辑")) { $0.edit($1) }) }
            actions.append(action(String(localized: "删除")) { $0.selectOnly($1.id); $0.closePreview(); $0.deleteSelection() })
            return actions
        }
    }

    private func selectOnly(_ id: ClipSummary.ID) {
        selectedID = id
        anchorID = id
        applySelection(scroll: true)
    }

    /// 选中变了以后告诉辅助功能：卡片区的焦点元素是当前选中的那张卡片，VoiceOver 会移过去读出来。
    private func announceSelection() {
        guard panel.firstResponder === collectionView else { return }
        NSAccessibility.post(element: collectionView, notification: .focusedUIElementChanged)
    }

    /// 不带 ⌘、⌃ 的可见字符：会转去搜索框，不依赖列表。
    private static func isTyping(_ event: NSEvent) -> Bool {
        let flags = event.shortcutFlags
        guard flags.isDisjoint(with: [.command, .control]), let chars = event.characters, !chars.isEmpty else { return false }
        return chars.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) && $0 != " " }
    }

    private static func digit(forKeyCode keyCode: UInt16) -> Int? {
        [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9][keyCode]
    }

    private func focusSearch() {
        closePreview()
        toolbar.isSearching = true
        panel.makeFirstResponder(searchField)
        // 成为第一响应者时默认会全选，改为把光标放到末尾。
        searchField.currentEditor()?.selectedRange = NSRange(location: searchField.stringValue.utf16.count, length: 0)
    }
}

extension PanelController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        // 只有拖动排序时的落点竖线；提示卡片不走分区头，见 `tips`。
        collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: DropIndicatorView.identifier, for: indexPath)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        visibleClips.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ClipCardItem.identifier, for: indexPath)
        if let card = item as? ClipCardItem {
            let clip = visibleClips[indexPath.item]
            let pinboardColor = clip.listID.flatMap { id in pinboards.first { $0.id == id } }.flatMap { NSColor(hex: $0.colorHex) }
            var inPinboard = false
            if case .pinboard = scope { inPinboard = true }
            card.configure(with: clip, now: Date(), compact: isCompact, pinboardColor: pinboardColor, inPinboard: inPinboard)
            configureAccessibility(card, for: clip.id)
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        // 插入操作不能在布局回调里同步进行。延后期间列表可能已被重载或清空，版本变了就放弃。
        let generation = dataGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.dataGeneration == generation else { return }
            self.loadMoreIfNeeded(near: indexPath.item)
            self.loadPreviousIfNeeded(near: indexPath.item)
        }
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let index = indexPaths.first?.item, visibleClips.indices.contains(index) else { return }
        syncSelection(lead: visibleClips[index].id)
        panel.makeFirstResponder(collectionView)
        updatePreview()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        // ⌘ 点掉多选里的一条。
        syncSelection(lead: nil)
        updatePreview()
    }

    /// 鼠标点选之后把集合视图里的选中状态同步过来。`lead` 是刚点的那一条。
    private func syncSelection(lead: ClipSummary.ID?) {
        let chosen = collectionView.selectionIndexPaths.map(\.item).filter(visibleClips.indices.contains).sorted().map { visibleClips[$0].id }
        guard let leadID = lead ?? (selectedID.flatMap { chosen.contains($0) ? $0 : nil }) ?? chosen.first else { return }
        selectedID = leadID
        selectedIDs = Set(chosen).union([leadID])
        if chosen.count <= 1 { anchorID = leadID }
    }
}

// MARK: 卡片手势

/// 按在卡片上的一次按下。用条目 ID 记，按住期间列表变了也认得是哪一条。
struct CardPress {
    let clipID: ClipSummary.ID
    let downEvent: NSEvent
    /// 按在已选中的多选组里（没按修饰键）：先保留整组以便拖整组，确认只是单击后再收拢成这一条。
    let collapsesOnClick: Bool
}

extension PanelController {
    /// 光标离开按下位置超过这个距离（点）就起拖，否则算点击（原版 Paste 6.6.2 是 3 点）。
    static let dragThreshold: CGFloat = 3

    fileprivate func cardMouseDown(_ event: NSEvent) -> Bool {
        let flags = event.shortcutFlags
        // ⌃ 点按是右键菜单，交给集合视图。
        guard !flags.contains(.control) else { return false }
        // 先拿焦点：正在重命名的话这一下会提交，列表可能随之变化，所以之后再找按到的卡片。
        panel.makeFirstResponder(collectionView)
        guard let path = collectionView.indexPathForItem(at: collectionView.convert(event.locationInWindow, from: nil)),
              visibleClips.indices.contains(path.item) else {
            cardPress = nil
            return false
        }
        let id = visibleClips[path.item].id
        if event.clickCount < 2 || lastClickedID != id { lastClickedID = nil }
        var collapses = false
        if flags.contains(.command) {
            toggleSelection(id)
        } else if flags.contains(.shift) {
            extendSelection(to: path.item)
        } else if selectedIDs.contains(id), selectedIDs.count > 1 {
            collapses = true
        } else if selectedID != id || selectedIDs.count > 1 {
            // 按到未选中的卡片立即选中；同一次按住超过阈值就直接起拖。
            changeSelection(lead: id, ids: [id])
        }
        cardPress = CardPress(clipID: id, downEvent: event, collapsesOnClick: collapses)
        return true
    }

    fileprivate func cardMouseDragged(_ event: NSEvent) -> Bool {
        guard let press = cardPress else { return false }
        let start = press.downEvent.locationInWindow, now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) > Self.dragThreshold else { return true }
        // 起拖之后集合视图收不到这次的松手，按下的记录在这里就结束。
        cardPress = nil
        lastClickedID = nil
        beginCardDrag(press, with: event)
        if activeDrag == nil { cardGestureDidEnd() }
        return true
    }

    fileprivate func cardMouseUp(_ event: NSEvent) -> Bool {
        guard let press = cardPress else { return false }
        cardPress = nil
        defer { cardGestureDidEnd() }
        if press.collapsesOnClick { changeSelection(lead: press.clipID, ids: [press.clipID]) }
        let flags = event.shortcutFlags
        let releasedID = collectionView.indexPathForItem(at: collectionView.convert(event.locationInWindow, from: nil))
            .flatMap { visibleClips.indices.contains($0.item) ? visibleClips[$0.item].id : nil }
        guard releasedID == press.clipID, flags.isDisjoint(with: [.command, .shift]) else {
            lastClickedID = nil
            return true
        }
        // 第二次松手时仍是同一条、中间没有起拖，才算双击（间隔用系统的双击间隔，由 clickCount 体现）。
        if event.clickCount >= 2, lastClickedID == press.clipID, let index = visibleClips.firstIndex(where: { $0.id == press.clipID }) {
            lastClickedID = nil
            collectionView.doubleClickHandler?(IndexPath(item: index, section: 0))
        } else {
            lastClickedID = press.clipID
        }
        return true
    }

    /// 按住或拖动结束：补做期间被延后的后台刷新。
    fileprivate func cardGestureDidEnd() {
        guard !cardGestureActive, pendingBackgroundReload else { return }
        pendingBackgroundReload = false
        reload(selectFirst: false, background: true)
    }

    /// ⌘ 点按：加入或移出多选。至少留一条。
    private func toggleSelection(_ id: ClipSummary.ID) {
        let current = visibleClips.map(\.id).filter(selectedIDs.contains)
        if selectedIDs.contains(id) {
            let rest = current.filter { $0 != id }
            guard let lead = selectedID != id ? selectedID : rest.first, !rest.isEmpty else { return }
            changeSelection(lead: lead, ids: Set(rest), anchor: anchorID == id ? lead : anchorID)
        } else {
            changeSelection(lead: id, ids: Set(current).union([id]))
        }
    }

    /// ⇧ 点按：从扩选起点到按下的卡片之间全部选中。
    private func extendSelection(to index: Int) {
        let anchor = anchorID ?? selectedID
        let anchorIndex = visibleClips.firstIndex { $0.id == anchor } ?? index
        let range = min(anchorIndex, index)...max(anchorIndex, index)
        changeSelection(lead: visibleClips[index].id, ids: Set(visibleClips[range].map(\.id)), anchor: anchor)
    }

    /// 鼠标改选中：和原来集合视图点选后同步过来的结果一致（⌘A 的整表选中随之清掉）。
    /// `anchor` 不给时，只选一条就把扩选起点设成它。
    private func changeSelection(lead: ClipSummary.ID, ids: Set<ClipSummary.ID>, anchor: ClipSummary.ID?? = nil) {
        selectedID = lead
        selectedIDs = ids.union([lead])
        if let anchor { anchorID = anchor } else if selectedIDs.count == 1 { anchorID = lead }
        applySelection(scroll: false)
        updatePreview()
    }
}

/// 拖动中按了 Esc 之后马上结束拖动会话。
/// 系统不一定把 Esc 交给拖动会话（面板在前台时就不会，L110），于是发一个松开鼠标的事件让会话立刻结束。
/// 调用前允许的操作和拖动带的内容都已清空，松手处谁也接不住，结果就是取消，在那里冒云团（和 Stack 一样，用户真机要求）。
/// 发事件要辅助功能授权；没有授权时只能等用户自己松手。
@MainActor
enum DragCancellation {
    static func endDragNow() {
        guard PastePerformer.isTrusted, let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let location = CGEvent(source: nil)?.location ?? .zero
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: location, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
}

/// 卡片拖动的拖拽来源。每次会话一个实例，会话的状态（定时器、拖动图是否缩小、是否已按 Esc）都放在这里，会话结束就丢掉。
@MainActor
final class CardDragSource: NSObject, NSDraggingSource {
    var session: NSDraggingSession?
    /// false 是拖动中按了 Esc：什么操作都不允许，目标不会接收。
    var allowsOperations = true
    private(set) var imageShrunk = false
    var onBegin: ((NSDraggingSession) -> Void)?
    var onEnd: ((NSDraggingSession, NSPoint, NSDragOperation) -> Void)?
    private var timer: Timer?

    /// 拖到别的应用是复制；面板内部（Pinboard 里排序、放到页签上）可以移动。
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        guard allowsOperations else { return [] }
        return context == .withinApplication ? [.move, .copy] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        self.session = session
        onBegin?(session)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onEnd?(session, screenPoint, operation)
        onBegin = nil
        onEnd = nil
        self.session = nil
    }

    /// 拖动期间每 0.05 秒检查一次，跑到会话结束。
    func startWatching(_ tick: @escaping @MainActor () -> Void) {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    /// 以鼠标为中心缩放拖动图。拖放会话里的位置是屏幕坐标。
    func resizeImage(shrink: Bool) {
        guard let session else { return }
        imageShrunk = shrink
        let factor = shrink ? PanelMetrics.dragImageScale : 1 / PanelMetrics.dragImageScale
        let cursor = NSEvent.mouseLocation
        session.enumerateDraggingItems(options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            let frame = item.draggingFrame
            let scaled = NSRect(x: cursor.x + (frame.minX - cursor.x) * factor, y: cursor.y + (frame.minY - cursor.y) * factor,
                                width: frame.width * factor, height: frame.height * factor)
            item.setDraggingFrame(scaled, contents: item.imageComponents?.first?.contents)
        }
    }
}

// MARK: 拖拽

extension PanelController {
    /// 集合视图自己不起拖：拖动一律由卡片手势处理启动（见 `beginCardDrag`）。
    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { false }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard visibleClips.indices.contains(indexPath.item) else { return nil }
        let clip = visibleClips[indexPath.item]
        return ClipDragProvider.pasteboardItem(store: store, content: .single(clip), idsField: String(clip.id))
    }

    /// 按下第 `pressed` 张时拖走的条目：它在多选里就是整组（含 ⌘A 选中但还没加载的），否则只有它自己。
    private func draggedClips(pressed: Int) -> [ClipSummary] {
        let clip = visibleClips[pressed]
        return selectedIDs.contains(clip.id) ? selectedClips : [clip]
    }

    /// 每个拖动项的内容。多选里有文本时，和粘贴一样只交出合并后的文本：放在第一个拖动项上，其余只带条目 ID（L35）。
    private func dragWriters(for clips: [ClipSummary]) -> [NSPasteboardItem] {
        // 锁定 Pinboard 里的条目只带条目 ID：能在面板里拖动排序、拖到别的 Pinboard，拖到别的应用里没有内容。
        if clips.contains(where: \.isLocked) {
            return clips.map { clip in
                let writer = NSPasteboardItem()
                writer.setString(String(clip.id), forType: ClipDrag.idsType)
                return writer
            }
        }
        let composesText = clips.count > 1 && clips.contains { [.text, .link, .color].contains($0.kind) }
        return clips.enumerated().map { offset, clip in
            guard composesText else {
                return ClipDragProvider.pasteboardItem(store: store, content: .single(clip), idsField: String(clip.id))
            }
            if offset == 0 {
                return ClipDragProvider.pasteboardItem(store: store, content: .composed(clips.map(\.id)), idsField: String(clip.id))
            }
            let writer = NSPasteboardItem()
            writer.setString(String(clip.id), forType: ClipDrag.idsType)
            return writer
        }
    }

    /// 用卡片快照和独立的拖拽来源启动系统拖拽会话。原卡片留在原处不动（原版如此，L36），拖动图单独跟着鼠标。
    /// 拖的是按下的那一条；它在多选里时拖整组（显示顺序）。
    ///
    /// 起拖时冻结一份有序的条目 ID（审查 08）：⌘A 选中了还没加载的条目时，拖出的内容、拖动项和内部用的 ID 都是这同一份完整范围。
    /// 内容只声明类型，接收方要时才读（`ClipDragProvider`，审查 05）。
    private func beginCardDrag(_ press: CardPress, with event: NSEvent) {
        let signpost = Log.signposter.beginInterval("drag.begin", id: Log.signposter.makeSignpostID())
        defer { Log.signposter.endInterval("drag.begin", signpost) }
        guard renameField == nil, let pressed = visibleClips.firstIndex(where: { $0.id == press.clipID }) else { return }
        let clips = draggedClips(pressed: pressed)
        guard !clips.isEmpty else { return }
        let loaded = Dictionary(visibleClips.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pressedFrame = collectionView.layoutAttributesForItem(at: IndexPath(item: pressed, section: 0))?.frame ?? .zero
        var items: [NSDraggingItem] = []
        for (clip, writer) in zip(clips, dragWriters(for: clips)) {
            let item = NSDraggingItem(pasteboardWriter: writer)
            let path = loaded[clip.id].map { IndexPath(item: $0, section: 0) }
            if let path, let card = collectionView.item(at: path) {
                // 快照现在就取好：拖动开始后卡片可能被复用或重画。
                let components = card.draggingImageComponents
                item.draggingFrame = collectionView.convert(card.view.bounds, from: card.view)
                item.imageComponentsProvider = { components }
            } else {
                // 不在屏幕上（或还没加载）的条目只带内容，不带图。
                item.draggingFrame = path.flatMap { collectionView.layoutAttributesForItem(at: $0)?.frame } ?? pressedFrame
            }
            items.append(item)
        }
        guard !items.isEmpty else { return }
        let source = CardDragSource()
        source.onBegin = { [weak self, weak source] session in
            guard let self, let source, self.activeDrag === source else { return }
            self.preview.close()
            self.watchDragLeavingPanel(source)
        }
        let cardSide = pressedFrame.width
        source.onEnd = { [weak self, weak source] session, point, operation in
            guard let self, let source else { return }
            source.stopWatching()
            // 取消或没放下（包括拖动中按 Esc）：在松手处冒一团云，代替飞回原位的动画。
            // 系统的效果自己播完，不拦着下一次拖动；连着取消几次就有几团同时在播。
            if operation.isEmpty || !source.allowsOperations {
                Self.poof(at: point, cardSide: source.imageShrunk ? cardSide * PanelMetrics.dragImageScale : cardSide)
            }
            // 放到别的应用里算用过一次，和粘贴一样回到历史最前。
            let ids = ClipDrag.ids(from: session.draggingPasteboard)
            if operation == .copy, !self.isVisible, !ids.isEmpty {
                try? self.store.touch(ids: ids)
            }
            // 旧会话迟到的结束回调不清下一次的状态。
            guard self.activeDrag === source else { return }
            self.activeDrag = nil
            self.cardGestureDidEnd()
        }
        activeDrag = source
        let session = collectionView.beginDraggingSession(with: items, event: press.downEvent, source: source)
        // 取消或没放下时不播放飞回原位的动画，拖动图直接消失，马上可以再拖下一次。
        session.animatesToStartingPositionsOnCancelOrFail = false
        session.draggingFormation = .none
        source.session = session
    }

    /// 拖拽取消时的云团（参考 Orivo 的关闭效果，用系统的 `NSAnimationEffect.poof`）。大小随拖动图，限制在 48–120 点；
    /// 开启“减弱动态效果”时不播。
    static func poof(at point: NSPoint, cardSide: CGFloat) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let side = min(max(cardSide * 0.6, 48), 120)
        NSAnimationEffect.poof.show(centeredAt: point, size: NSSize(width: side, height: side))
    }

    /// 拖出面板范围就把面板收起，让出下面的应用（原版实测）。
    private func watchDragLeavingPanel(_ drag: CardDragSource) {
        var leftPanel = false
        drag.startWatching { [weak self, weak drag] in
            guard let self, let drag else { return }
            // 拖动中按 Esc 取消（L110）：拖动循环里按键事件不一定送到面板，直接看键盘状态。
            if drag.allowsOperations, CGEventSource.keyState(.combinedSessionState, key: 53) {
                drag.allowsOperations = false
                // 别的应用只在拖动开始时问一次允许什么操作，中途改不管用；把拖动带的内容清空，它们松手时读不到东西。
                drag.session?.draggingPasteboard.clearContents()
                // 不等用户松手，马上结束拖动、冒云团。
                DragCancellation.endDragNow()
            }
            // 面板收起后拖动还在继续，定时器要跑到拖动结束，Esc 才一直有效。
            guard !leftPanel, self.isVisible, self.activeDrag === drag else { return }
            // 在卡片区里拖动图是原尺寸，到卡片区上方（工具栏一带）缩小（原版实测，L37）。
            let cardsTop = self.scrollView.window.map { self.scrollView.convert(self.scrollView.bounds, to: nil).maxY + $0.frame.minY } ?? .greatestFiniteMagnitude
            let aboveCards = NSEvent.mouseLocation.y > cardsTop
            if aboveCards != drag.imageShrunk { drag.resizeImage(shrink: aboveCards) }
            guard NSEvent.mouseLocation.y > self.panel.frame.maxY else { return }
            leftPanel = true
            self.hide()
        }
    }

    /// 是面板当前这次拖拽、没被 Esc 取消、带着条目 ID。页签投放和排序都先过这一关。
    private func isOwnActiveDrag(_ info: any NSDraggingInfo) -> Bool {
        guard let source = info.draggingSource as? CardDragSource, source === activeDrag, source.allowsOperations else { return false }
        return !ClipDrag.ids(from: info.draggingPasteboard).isEmpty
    }

    /// Pinboard 里拖动排序：只在不搜索、不筛选时可以。
    private func canReorder(_ info: any NSDraggingInfo) -> Bool {
        guard case .pinboard = scope, isOwnActiveDrag(info) else { return false }
        return searchField.stringValue.isEmpty && filter.isEmpty
    }

    // 面板内部的落点只有一种：在 Pinboard 里拖动排序。
    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: any NSDraggingInfo, proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard canReorder(draggingInfo) else { return [] }
        // 系统给的“落在某张卡片上”一律改成插在旁边：光标在卡片右半边就放到它后面。
        if proposedDropOperation.pointee == .on {
            let item = proposedDropIndexPath.pointee.item
            let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
            if let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.frame, point.x > frame.midX {
                proposedDropIndexPath.pointee = NSIndexPath(forItem: item + 1, inSection: 0)
            }
        }
        proposedDropOperation.pointee = .before
        return .move
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: any NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        // 松手时用和拖动过程中同一个判断（审查 08）。
        guard case .pinboard(let listID) = scope, canReorder(draggingInfo) else { return false }
        let ids = ClipDrag.ids(from: draggingInfo.draggingPasteboard)
        let target = visibleClips.indices.contains(indexPath.item) ? visibleClips[indexPath.item].id : nil
        do {
            try store.movePinned(ids: ids, in: listID, before: target)
        } catch {
            Log.storage.error("排序失败: \(String(describing: error))")
            return false
        }
        reload(selectFirst: false)
        return true
    }
}

extension PanelController: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as AnyObject? === searchField else { return }
        searchBar.isLastTokenSelected = false
        reload(selectFirst: true)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // 重命名时点到别处，按提交处理。
        if notification.object as AnyObject? === renameField { endRenaming(commit: true) }
    }

    // 输入法组字期间这些命令不会走到这里，选词的 Return 不会被当成粘贴。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === renameField {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): endRenaming(commit: true); return true
            case #selector(NSResponder.cancelOperation(_:)): endRenaming(commit: false); return true
            default: return false
            }
        }
        // 选中的标记只等下一次退格；别的按键都取消选中。
        let tokenWasSelected = searchBar.isLastTokenSelected
        searchBar.isLastTokenSelected = false
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            // Return 先进入结果导航，再按一次才粘贴。
            panel.makeFirstResponder(collectionView)
            applySelection(scroll: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Esc 逐级回退：收起筛选浮层 → 清空搜索词和筛选 → 收起搜索框；面板本身由卡片区的 Esc 关闭。
            if filterPanel.isVisible {
                filterPanel.close()
            } else if !searchField.stringValue.isEmpty || !filter.isEmpty {
                clearSearch()
            } else {
                toolbar.isSearching = false
                panel.makeFirstResponder(collectionView)
            }
            return true
        case #selector(NSResponder.deleteBackward(_:)) where searchField.stringValue.isEmpty && !filter.isEmpty:
            // 输入框已空时退格：第一次选中最后一个筛选标记，再按一次才删掉（原版如此）。
            if tokenWasSelected { filterPanel.removeLastToken() } else { searchBar.isLastTokenSelected = true }
            return true
        default:
            return false
        }
    }
}

extension PanelController: NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        guard !suppressHideOnResign else { return }
        // 预览或筛选浮层开着时焦点可能只是进了浮层（点了里面的文字、弹出框刚出现）。
        if preview.isShown || filterPanel.isVisible { hideIfFocusLeft() } else { hide() }
    }
}

extension PanelController: @preconcurrency NSSharingServicePickerDelegate {
    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        suppressHideOnResign = false
        // 选了服务就让位给它的窗口；取消则把键盘还给面板。
        if service != nil { hide() } else if isVisible { panel.makeKeyAndOrderFront(nil) }
    }
}

extension NSMenuItem {
    /// macOS 27 起菜单默认隐藏图标（用 27 SDK 编译的应用才受影响，原版是 26.5 SDK），要显示的图标得单独声明（L117）。
    func setVisibleImage(_ image: NSImage?) {
        self.image = image
        preferredImageVisibility = .visible
    }
}

/// 用闭包做动作的菜单项。
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func run() { handler() }

    /// 在菜单项右侧标出对应的按键，和原版一样（菜单只在打开时响应这些键，与面板自己的按键处理不冲突）。
    func shortcut(_ key: String, _ modifiers: NSEvent.ModifierFlags = []) -> Self {
        keyEquivalent = key
        keyEquivalentModifierMask = modifiers
        return self
    }
}

#if DEBUG || BENCH
/// 自检和测量用的观察口，只在调试和测量构建里存在。
extension PanelController {
    var debugPanelHeight: CGFloat { panelHeight }
    var debugPreferences: AppPreferences { preferences }
    var debugWindowHeight: CGFloat { panel.frame.height }
    func debugDragHeight(by delta: CGFloat, ended: Bool) { resizePanel(by: delta, ended: ended) }
    var debugHeightTip: (text: String, visible: Bool) { (heightLabel.stringValue, !heightLabel.isHidden) }
    func debugBeginHeightDrag() { beginHeightDrag() }
    var debugPanelIgnoresMouseEvents: Bool { panel.ignoresMouseEvents }
    /// 窗口外框，以及玻璃上缘在屏幕上的纵坐标。
    var debugHeightDragGeometry: (window: NSRect, glassTop: CGFloat, handleCoversExtension: Bool) {
        let glassTop = panel.frame.minY + panelHeight
        let handle = resizeHandle.convert(resizeHandle.bounds, to: nil)
        return (panel.frame, glassTop, handle.maxY >= panel.frame.height - 0.5 && handle.minY <= panelHeight - PanelMetrics.resizeHandleHeight + 0.5)
    }
    var debugLockBadgeVisible: Bool { !lockBadge.isHidden }
    var debugEdgeGlowLit: Bool { edgeGlow.isLit }
    #if DEBUG
    // 只有自检用；`ResizeHandleView.debugHover` 只在 Debug 里有（测量用的 Profile 构建只定义 BENCH）。
    func debugHoverEdge(_ value: Bool) { resizeHandle.debugHover(value) }
    #endif
    var debugResizeDirections: NSCursor.FrameResizeDirection.Set { resizeHandle.directions }
    func debugClickLockBadge() { lockBadge.performClick(nil) }
    var debugMoreMenuTitles: [String] {
        let menu = NSMenu()
        addMoreMenuItems(to: menu)
        return menu.items.map(\.title)
    }
    func debugDoubleClickHeightHandle() { resizeHandle.onDoubleClick?() }
    var debugHeightAnimating: Bool { heightAnimation != nil }
    /// 上缘右键菜单：标题、能不能点、有没有勾。
    var debugHeightMenu: [(title: String, enabled: Bool, on: Bool)] { panelHeightMenu().items.map { ($0.title, $0.isEnabled, $0.state == .on) } }
    var debugSelectedID: ClipSummary.ID? { selectedID }
    var debugSelectedIndex: Int? { selectedIndex }
    var debugSelectedCount: Int { selectedIDs.count }
    var debugSelectedClipCount: Int { selectedClips.count }
    /// 集合视图自己记的选中位置，用来核对和 `selectedIDs` 一致（卡片的描边和辅助功能的“已选中”都看它）。
    var debugCollectionSelection: [Int] { collectionView.selectionIndexPaths.map(\.item).sorted() }
    var debugFilterPanel: FilterPanel { filterPanel }
    var debugFilter: FilterState { filter }
    func debugToggleFilter() {
        focusSearch()
        toggleFilterPanel()
    }
    /// 搜索框里按一次退格（走输入框的命令路径）。
    func debugSearchBackspace() {
        focusSearch()
        guard let editor = searchField.currentEditor() as? NSTextView else { return }
        _ = control(searchField, textView: editor, doCommandBy: #selector(NSResponder.deleteBackward(_:)))
    }
    var debugLastTokenSelected: Bool { searchBar.isLastTokenSelected }
    var debugWindow: NSWindow { panel }
    var debugSearchBarFrame: NSRect { panel.convertToScreen(searchBar.convert(searchBar.bounds, to: nil)) }
    var debugSearchFocused: Bool { panel.firstResponder === searchField.currentEditor() }
    func debugDoubleClick(index: Int) { collectionView.doubleClickHandler?(IndexPath(item: index, section: 0)) }
    /// 在一张卡片中心（可加偏移）合成按下、拖动或松手事件，走真实的鼠标手势路径。拖动超过阈值会真的起拖，自检里不用。
    func debugMouse(_ type: NSEvent.EventType, index: Int, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = [], offset: CGFloat = 0) {
        guard let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        let point = collectionView.convert(NSPoint(x: frame.midX + offset, y: frame.midY), to: nil)
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1) else { return }
        switch type {
        case .leftMouseDown: collectionView.mouseDown(with: event)
        case .leftMouseDragged: collectionView.mouseDragged(with: event)
        default: collectionView.mouseUp(with: event)
        }
    }
    var debugCardPressed: Bool { cardPress != nil }
    var debugPendingBackgroundReload: Bool { pendingBackgroundReload }
    var debugDisplayedTips: [PanelTip] { displayedTips ?? [] }
    /// 提示卡片之间、最后一张提示和第一张历史卡片之间的间距（与卡片间距相同）。
    var debugTipSpacing: CGFloat { tips.spacing }
    /// 和点提示卡片上的 × 一样。
    func debugCloseTip(_ tip: PanelTip) {
        guard let index = displayedTips?.firstIndex(of: tip), tips.arrangedSubviews.indices.contains(index) else { return }
        (tips.arrangedSubviews[index] as? PanelTipView)?.onDismiss?()
    }
    /// 集合视图里装提示的容器个数（应始终是 1），以及第一张历史卡片中心点命中的是不是这张卡片自己（L141）。
    var debugTipContainerCount: Int { collectionView.subviews.filter { $0 is NSStackView }.count }
    var debugFirstCardHitIsCard: Bool {
        guard let item = collectionView.item(at: IndexPath(item: 0, section: 0)), let superview = collectionView.superview else { return false }
        let center = collectionView.convert(NSPoint(x: item.view.frame.midX, y: item.view.frame.midY), to: superview)
        return collectionView.hitTest(center)?.isDescendant(of: item.view) == true
    }
    /// 提示卡片和第一张卡片在窗口里的位置；横向滚动后两者应一起移动。
    var debugTipAndFirstCardFrames: (tips: [NSRect], card: NSRect?) {
        (tips.arrangedSubviews.map { $0.convert($0.bounds, to: nil) },
         collectionView.item(at: IndexPath(item: 0, section: 0)).map { $0.view.convert($0.view.bounds, to: nil) })
    }
    /// 一张卡片在辅助功能里的样子：名称、是否选中、子元素个数、自定义操作，以及卡片区的焦点是不是它。
    func debugCardAccessibility(index: Int) -> (label: String, selected: Bool, children: Int, actions: [String], focused: Bool)? {
        guard let item = collectionView.item(at: IndexPath(item: index, section: 0)) as? ClipCardItem else { return nil }
        return (item.accessibilityLabel() ?? "", item.isAccessibilitySelected(), item.accessibilityChildren()?.count ?? -1,
                item.accessibilityCustomActions()?.map(\.name) ?? [], collectionView.accessibilityFocusedUIElement as? ClipCardItem === item)
    }
    var debugSelectedPreviews: [String] { selectedClips.map(\.previewText) }
    var debugUndoDepth: Int { undoStack.count }
    var debugHasRefreshTimer: Bool { timeRefreshTimer != nil }
    var debugLoadedCount: Int { visibleClips.count }

    func debugSelect(index: Int) {
        guard visibleClips.indices.contains(index) else { return }
        selectedID = visibleClips[index].id
        applySelection(scroll: false)
    }
    /// 和 ⇧ 扩选一样：选中一段，`index` 是当前选中的那张。
    func debugSelect(indexes: ClosedRange<Int>, current index: Int) {
        guard visibleClips.indices.contains(indexes.lowerBound), visibleClips.indices.contains(indexes.upperBound) else { return }
        // 先设当前项（它会把多选重置成这一张），再设整段。
        selectedID = visibleClips[index].id
        anchorID = visibleClips[indexes.lowerBound].id
        selectedIDs = Set(indexes.map { visibleClips[$0].id })
        applySelection(scroll: false)
    }
    /// 第 index 张卡片单元的左边相对视口左边的距离。
    func debugCardOffset(index: Int) -> CGFloat? {
        guard let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return nil }
        return frame.minX - scrollView.contentView.bounds.minX
    }
    /// 把第 index 张卡片滚到视口里离左边 `offset` 的位置。
    func debugScroll(toCard index: Int, offset: CGFloat) {
        guard let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        scrollView.contentView.scroll(to: NSPoint(x: frame.minX - offset, y: scrollView.contentView.bounds.minY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
    var debugScrollX: CGFloat { scrollView.contentView.bounds.minX }
    /// 删除这一段时记下的对齐位置（第一张在眼前的被删卡片，露出一截也算）。
    func debugDeleteAnchorOffset(_ indexes: ClosedRange<Int>) -> CGFloat? { deleteAnchorOffset(for: Array(indexes)) }

    var debugPreviewClipID: ClipSummary.ID? { preview.isShown ? preview.clipID : nil }
    var debugIsSearching: Bool { toolbar.isSearching }
    var debugPreviewAwaitsImage: Bool { preview.awaitsImage }
    var debugPreviewShowsImage: Bool { preview.showsImage }
    var debugPreviewText: NSAttributedString? { preview.shownText }
    #if DEBUG
    func debugRandomPinboardColor() -> String { Self.randomPinboardColor() }
    /// 对当前选中的卡片点“固定 ▸ 创建 Pinboard...”（走菜单项本身的处理）。
    func debugCreatePinboardFromMenu() -> Bool {
        let menu = pinMenu(for: selectedClips)
        guard let index = menu.items.firstIndex(where: { $0.title == String(localized: "创建 Pinboard...") }) else { return false }
        menu.performActionForItem(at: index)
        return toolbar.debugIsEditingName
    }
    /// 走一遍菜单色块点下去的路径，把 Pinboard 改成 `hex`。
    func debugSetPinboardColor(_ id: Pinboard.ID, hex: String) {
        guard var board = pinboards.first(where: { $0.id == id }) else { return }
        board.colorHex = hex
        update(board)
    }
    /// 第 index 张卡片当前标题栏的颜色；卡片还没生成时为 nil。
    func debugCardHeaderHex(_ index: Int) -> String? {
        (collectionView.item(at: IndexPath(item: index, section: 0)) as? ClipCardItem)?.debugHeaderHex
    }
    /// Pinboard 菜单里的色块按钮：个数，以及是否都不接收焦点、不画焦点环。
    func debugSwatchFocus(_ id: Pinboard.ID) -> (count: Int, noFocus: Bool) {
        guard let board = pinboards.first(where: { $0.id == id }),
              let row = menu(for: board).items.compactMap({ $0.view as? ColorSwatchRow }).first else { return (0, false) }
        let buttons = row.subviews.compactMap { $0 as? NSButton }
        return (buttons.count, buttons.allSatisfy { $0.refusesFirstResponder && $0.focusRingType == .none && !$0.acceptsFirstResponder })
    }
    #endif

    #if DEBUG
    // 预览浮层的这几个接口只在 Debug 里有（测量用的 Profile 构建只定义 BENCH）。
    var debugPreviewTextScrollY: CGFloat? { preview.debugTextScrollY }
    var debugPreviewTextScrollerValue: Float? { preview.debugTextScrollerValue }
    func debugScrollPreviewText(toY y: CGFloat) { preview.debugScrollText(toY: y) }
    var debugPreviewImageZoom: (magnification: CGFloat, origin: NSPoint)? { preview.debugImageZoom }
    func debugZoomPreviewImage(_ magnification: CGFloat) { preview.debugZoomImage(magnification) }
    #endif
    /// 按住第 index 张卡片起拖时，拖放剪贴板上的内容：写进一个临时剪贴板再读出来，数据提供者会被真正调用。
    func debugDragPasteboard(at index: Int) -> [NSPasteboardItem] {
        let board = NSPasteboard(name: .init("com.mars.XPaste.selftest-drag-\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects(dragWriters(for: draggedClips(pressed: index)))
        return board.pasteboardItems ?? []
    }
    var debugEditor: EditorController { editor }
    /// 图库截图用：弹出删除第一个 Pinboard 的确认框（截图后中止，不会删除）。
    func debugConfirmDeleteFirstPinboard() { if let board = pinboards.first { confirmDelete(board) } }
    func debugEditSelection() { editSelection() }
    /// 走一遍“拖到第 index 张前面”的落点处理。
    func debugReorder(ids: [Int64], before index: Int) -> Bool {
        guard case .pinboard(let listID) = scope else { return false }
        let target = visibleClips.indices.contains(index) ? visibleClips[index].id : nil
        guard (try? store.movePinned(ids: ids, in: listID, before: target)) != nil else { return false }
        reload(selectFirst: false)
        return true
    }
    var debugVisiblePreviews: [String] { visibleClips.map(\.previewText) }
    var debugVisibleIDs: [ClipSummary.ID] { visibleClips.map(\.id) }
    var debugIsShowingSuggestions: Bool { isShowingSuggestions }
    var debugOrb: IntelligenceOrbView { orb }
    var debugGlow: IntelligenceGlowView { glow }
    var debugSpinner: IntelligenceSpinnerView { spinner }
    /// 卡片区在等转圈光点缩下去（自检用）。
    var debugCardsWaitForSpinner: Bool { scrollView.layer?.animation(forKey: "afterSpinner") != nil }
    var debugBloomingPaste: Bool { bloomingPaste }
    var debugShowsTips: Bool { !tips.isHidden }
    var debugStatusFrames: (orb: NSRect, height: NSRect) {
        statusStack.layoutSubtreeIfNeeded()
        return (orb.frame, heightLabel.frame)
    }
    var debugEmptyMessage: String? { emptyLabel.isHidden ? nil : emptyLabel.stringValue }
    func debugToggleSuggestions() { toggleSuggestions() }
    /// 自检里把粘贴目标固定成指定的应用（真实目标取决于唤起面板前的前台应用）。
    func debugSetTarget(_ app: NSRunningApplication?) { targetApp = app }
    var debugLockedViewVisible: Bool { !lockedView.isHidden }
    var debugUnlockedPinboards: Set<Pinboard.ID> { unlockedPinboardIDs }
    var debugAuthPending: Bool { pendingAuth != nil }
    /// 走锁定界面的“使用密码…”，输入 `password` 后回车。
    func debugSubmitPassword(_ password: String) {
        lockedView.debugTapPassword()
        lockedView.debugSubmit(password)
    }
    var debugEnteringPassword: Bool { lockedView.isEnteringPassword }
    var debugPasswordCleared: Bool { lockedView.debugPasswordIsEmpty }
    var debugShowsFingerprint: Bool { lockedView.showsFingerprint }
    var debugFingerprintBreathing: Bool { lockedView.isBreathing }
    var debugSuppressesHideOnResign: Bool { suppressHideOnResign }
    /// Pinboard 页签右键菜单的各项标题；`perform` 给出时点那一项（走菜单项本身的处理）。
    @discardableResult
    func debugBoardMenu(_ id: Pinboard.ID, perform title: String? = nil) -> [String] {
        guard let board = pinboards.first(where: { $0.id == id }) else { return [] }
        let menu = menu(for: board)
        if let title, let index = menu.items.firstIndex(where: { $0.title == title }) { menu.performActionForItem(at: index) }
        return menu.items.map(\.title)
    }
    var debugWindowStart: Int { windowStart }
    /// 第 index 张卡片右键菜单的各项标题（会像真的右键一样改选这一张）。
    func debugContextMenuTitles(index: Int) -> [String] {
        contextMenu(forItemAt: IndexPath(item: index, section: 0))?.items.map(\.title) ?? []
    }
    /// 集合视图里的卡片数和数据条数一致，屏幕上每张卡片的朗读文字都对应同位置的数据（局部更新后核对用）。
    var debugCardsMatchData: Bool {
        guard collectionView.numberOfItems(inSection: 0) == visibleClips.count else { return false }
        let now = Date()
        return collectionView.indexPathsForVisibleItems().allSatisfy { path in
            guard let card = collectionView.item(at: path) as? ClipCardItem, visibleClips.indices.contains(path.item) else { return false }
            return card.accessibilityLabel() == ClipCardItem.accessibilityLabel(for: visibleClips[path.item], now: now)
        }
    }
    /// 按 clipID 核对卡片身份：屏幕上（和视口有交集）的每张卡片，显示的条目是否就是它所在序号的数据。
    /// 返回对不上的“序号：卡片 → 应为”，空表示全部对得上。不等动画，调用那一刻是什么就核对什么。
    var debugOnScreenIdentityMismatches: [String] {
        let visible = scrollView.contentView.bounds
        return collectionView.visibleItems().compactMap { item -> String? in
            guard let card = item as? ClipCardItem, !card.view.isHidden, card.view.alphaValue > 0,
                  card.view.frame.intersects(visible) else { return nil }
            guard let path = collectionView.indexPath(for: item) else { return "无序号：\(String(describing: card.clipID))" }
            guard visibleClips.indices.contains(path.item) else { return "\(path.item)：超出数据" }
            return card.clipID == visibleClips[path.item].id ? nil
                : "\(path.item)：\(String(describing: card.clipID)) → \(visibleClips[path.item].id)"
        }
    }
    /// 视口里应该看到的序号都有卡片（滚动后布局过一次再看）。
    var debugOnScreenItemCount: Int {
        let visible = scrollView.contentView.bounds
        return collectionView.visibleItems().filter { $0.view.frame.intersects(visible) }.count
    }
    var debugLastApplyMs: Double { lastApplyDuration * 1000 }
    /// 量一次布局加显示（批量更新、重配卡片的实际排版和绘制都在这里发生）。
    func debugMeasureLayoutMs() -> Double {
        let started = CACurrentMediaTime()
        debugForceLayout()
        return (CACurrentMediaTime() - started) * 1000
    }
    /// 整表重载一次（对照用）：返回重载加布局显示的毫秒数。
    func debugMeasureReloadDataMs() -> Double {
        let started = CACurrentMediaTime()
        collectionView.reloadData()
        applySelection(scroll: false)
        debugForceLayout()
        return (CACurrentMediaTime() - started) * 1000
    }
    func debugScroll(toX x: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: x, y: scrollView.contentView.bounds.minY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
    /// 卡片和数据对不上的地方（诊断用）：集合视图条目数、数据条数，以及对不上的可见卡片“序号：卡片朗读 ≠ 数据”。
    var debugCardMismatches: String {
        let now = Date()
        let rows = collectionView.indexPathsForVisibleItems().sorted().compactMap { path -> String? in
            guard let card = collectionView.item(at: path) as? ClipCardItem else { return "\(path.item)：无卡片" }
            guard visibleClips.indices.contains(path.item) else { return "\(path.item)：超出数据" }
            let label = card.accessibilityLabel() ?? "", expected = ClipCardItem.accessibilityLabel(for: visibleClips[path.item], now: now)
            return label == expected ? nil : "\(path.item)：\(label.prefix(12)) ≠ \(expected.prefix(12))"
        }
        return "条目 \(collectionView.numberOfItems(inSection: 0)) 数据 \(visibleClips.count) " + rows.joined(separator: "；")
    }
    /// 每个落点（第 i 张之前，最后一个是末尾）的竖线位置，以及卡片的位置。
    var debugDropGaps: (gaps: [NSRect], items: [NSRect]) {
        let count = visibleClips.count
        return ((0...count).map { layout.layoutAttributesForInterItemGap(before: IndexPath(item: $0, section: 0))?.frame ?? .zero },
                (0..<count).map { layout.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame ?? .zero })
    }
    /// 和在搜索框里打字一样：改搜索词并发起查询，不等结果。
    func debugSearch(_ text: String) {
        searchField.stringValue = text
        reload(selectFirst: true)
    }
    var debugQueryPending: Bool { queryTask != nil }
    var debugScrollView: NSScrollView { scrollView }
    /// 自检用：浮层是否在选中卡片上方（卡片在屏幕上的水平中点落在浮层窗口的横向范围内）。
    var debugPreviewOverSelectedCard: Bool? {
        guard preview.isShown, let index = selectedIndex, let window = preview.window,
              let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame,
              let screen = collectionView.window?.convertToScreen(collectionView.convert(frame, to: nil)) else { return nil }
        return window.frame.minX <= screen.midX && screen.midX <= window.frame.maxX
    }
    /// 自检用：选中卡片是否整张在列表的可见区域里，以及可见区域的横向位置。
    var debugSelectedCardVisibility: (fullyVisible: Bool, visibleX: CGFloat, cardX: CGFloat)? {
        guard let index = selectedIndex, let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return nil }
        let visible = collectionView.visibleRect
        return (visible.contains(frame), visible.minX, frame.minX)
    }
    /// 等后台列表查询和分页加载都结束。自检在读取列表前调用。
    func debugSettle() async {
        while let task = queryTask { await task.value }
        while let task = previewImageTask { await task.value }
        while let task = textLoadTask { await task.value }
        while loadingMore { try? await Task.sleep(for: .milliseconds(5)) }
        while cardScroll != nil { try? await Task.sleep(for: .milliseconds(5)) }
    }
    /// 自检用：第 index 张卡片的布局位置、把视口直接放到 x。
    func debugCardFrame(_ index: Int) -> NSRect? { collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame }
    func debugSetCardScrollX(_ x: CGFloat) { setCardScrollX(x) }
    var debugCardScrollDuration: CFTimeInterval? { cardScroll?.duration }
    /// 自检用：列表滚动动画是否在进行、预览是否在等列表滚过去。
    var debugCardScrollAnimating: Bool { cardScroll != nil }
    var debugPreviewAwaitsScroll: Bool { previewAwaitsScroll }
    var debugPreviewShown: Bool { preview.isShown }
    func debugClipID(at index: Int) -> ClipSummary.ID? { visibleClips.indices.contains(index) ? visibleClips[index].id : nil }
    func debugBeginComposition(_ text: String) -> Bool {
        focusSearch()
        guard let editor = searchField.currentEditor() as? NSTextView else { return false }
        editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        return editor.hasMarkedText()
    }
    var debugScope: ClipQuery.Scope { scope }
    var debugToolbar: ToolbarView { toolbar }
    func debugSelect(scope: ClipQuery.Scope) { select(scope: scope) }
    var debugPreviewSize: NSSize? { preview.isShown ? preview.window?.contentView?.frame.size : nil }

    /// 按卡片区收到按键的路径处理一次按键。
    func debugPress(keyCode: UInt16, characters: String = "", modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: panel.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else { return }
        _ = handleKey(event)
    }

    /// 按面板窗口收到快捷键的路径处理（先于第一响应者）。
    func debugPerformKeyEquivalent(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: panel.windowNumber,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode) else { return false }
        return panel.performKeyEquivalent(with: event)
    }
    func debugFocusSearch(_ text: String) {
        searchField.stringValue = text
        focusSearch()
    }

    /// 把面板和预览浮层当前的样子离屏画成 PNG。锁屏或无人值守时用来检查版式；网页和快速查看的内容画不出来。
    func debugSnapshot(to directory: URL, name: String) {
        for (suffix, view) in [("panel", panel.contentView), ("preview", preview.window?.contentView)] {
            guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
        }
    }

    func debugForceLayout() {
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
    }
}
#endif

/// Pinboard 菜单里的一行色块。当前颜色外圈描边；每个色块是一个按钮，VoiceOver 读颜色名。
@MainActor
final class ColorSwatchRow: NSView {
    private static let names = [String(localized: "红色"), String(localized: "橙色"), String(localized: "黄色"), String(localized: "绿色"),
                                String(localized: "蓝色"), String(localized: "紫色"), String(localized: "粉色"), String(localized: "灰色")]

    init(colors: [String], selected: String, onPick: @escaping (String) -> Void) {
        let size: CGFloat = 18, gap: CGFloat = 6, inset: CGFloat = 16
        super.init(frame: NSRect(x: 0, y: 0, width: inset * 2 + CGFloat(colors.count) * size + CGFloat(colors.count - 1) * gap, height: 30))
        for (index, hex) in colors.enumerated() {
            let isSelected = hex.caseInsensitiveCompare(selected) == .orderedSame
            let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
                (NSColor(hex: hex) ?? .gray).setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
                if isSelected {
                    NSColor.labelColor.withAlphaComponent(0.6).setStroke()
                    let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
                    ring.lineWidth = 1.5
                    ring.stroke()
                }
                return true
            }
            let button = ClosureButton(image: image) { onPick(hex) }
            button.isBordered = false
            // 菜单弹出时系统会把自定义视图里第一个能接收焦点的控件设为焦点，第一个色块外面就多一圈焦点环（用户截图）。
            button.refusesFirstResponder = true
            button.focusRingType = .none
            button.frame = NSRect(x: inset + CGFloat(index) * (size + gap), y: 6, width: size, height: size)
            button.setAccessibilityLabel(index < Self.names.count ? Self.names[index] : hex)
            button.setAccessibilityValue(isSelected)
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class ClosureButton: NSButton {
    private var handler: (() -> Void)?

    convenience init(image: NSImage, handler: @escaping () -> Void) {
        self.init(image: image, target: nil, action: nil)
        self.handler = handler
        target = self
        action = #selector(run)
    }

    @objc private func run() { handler?() }
}

/// 横向一排时流式布局把每张卡片算作单独一“行”，卡片之间没有“行内空隙”，
/// 系统给的落点位置是 0×0，竖线从不出现。按相邻卡片的位置自己算。
final class CardsFlowLayout: NSCollectionViewFlowLayout {
    override func layoutAttributesForInterItemGap(before indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        let count = collectionView?.numberOfItems(inSection: indexPath.section) ?? 0
        guard count > 0 else { return nil }
        let frame: NSRect
        if indexPath.item < count, let next = layoutAttributesForItem(at: indexPath)?.frame {
            frame = NSRect(x: next.minX - minimumLineSpacing, y: next.minY, width: minimumLineSpacing, height: next.height)
        } else if let last = layoutAttributesForItem(at: IndexPath(item: count - 1, section: indexPath.section))?.frame {
            frame = NSRect(x: last.maxX, y: last.minY, width: minimumLineSpacing, height: last.height)
        } else {
            return nil
        }
        let attributes = NSCollectionViewLayoutAttributes(forInterItemGapBefore: indexPath)
        attributes.frame = frame
        attributes.zIndex = 1
        return attributes
    }
}

/// Pinboard 里拖动排序时的落点：卡片之间的一条竖线（原版如此，L36）。
final class DropIndicatorView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("DropIndicator")

    override func draw(_ dirtyRect: NSRect) {
        let width: CGFloat = 3
        let line = NSRect(x: bounds.midX - width / 2, y: bounds.minY + 4, width: width, height: max(0, bounds.height - 8))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: line, xRadius: width / 2, yRadius: width / 2).fill()
    }
}
