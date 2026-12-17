import AppKit
import Metal
import QuartzCore

/// 盖在面板玻璃里的智能剪贴板光效（技术设计“AI 状态动画”）。不接收鼠标。
///
/// - `idle`：软胶球在左上角时，面板左侧有一片暖色光晕缓慢起伏（Core Animation）；
/// - 点下球：白光从面板中间那张卡片的轮廓生出来，每次随机用一种方式不规则地扩散（左右、时钟、对角乱序、放射），
///   波源的位置、先后和前沿起伏也随机，后面跟着两圈渐弱的余波。波浪经过的地方像隔着
///   一层起伏的玻璃看，卡片的轮廓、文字这些物体边缘被照成白色；卡片（点下时拍的快照）在波浪过去后淡掉。参照 iPhone 视觉智能拍照时的效果；
/// - `loading`：边缘走马灯：贴着面板边缘一条细亮线，往里一层柔光，橙、粉、紫、蓝沿边流动，粗细和亮度缓慢呼吸；
/// - `results`：柔光收窄，继续流动；
/// - `hidden`：淡出。
/// 波浪和走马灯用 Metal 逐帧画（2026-12-16 用户按网页演示定稿，演示在 Tools/orb-content/fx-demo）。
/// 减弱动态效果时没有波浪，走马灯静止。
@MainActor
final class IntelligenceGlowView: NSView {
    enum State: Equatable { case hidden, idle, loading, results }

    private(set) var state: State = .hidden

    private let cornerGlow = CAGradientLayer()
    /// Metal 画面层：只在白光或走马灯期间存在，结束就拆掉，它的绘制缓冲（面板大小，约 16 MB）随之释放。
    private var canvas: CAMetalLayer?
    private var link: CADisplayLink?
    private var occlusionKnown = false

    /// 柔光的宽度（点）：加载时、出结果后。
    static let loadingWidth: CGFloat = 16
    static let resultsWidth: CGFloat = 10
    /// 当前柔光宽度的目标值（动画结束后的值）。
    private(set) var bandWidth: CGFloat = loadingWidth

    static let yellow = NSColor(srgbRed: 1.00, green: 0.85, blue: 0.30, alpha: 1)
    static let gold = NSColor(srgbRed: 1.00, green: 0.74, blue: 0.22, alpha: 1)
    static let orange = NSColor(srgbRed: 0.97, green: 0.58, blue: 0.18, alpha: 1)

    // 动画状态（媒体时间）
    private var waveStart: CFTimeInterval?
    private var edgeStart: CFTimeInterval?
    private var edgeOn = Tween(0)
    private var width = Tween(Float(loadingWidth))
    private var cover: MTLTexture?
    private var coverFrame: CGRect = .zero
    /// 白光的起点：中间那张卡片在本视图里的位置。
    private var origin: CGRect = .zero
    /// 这一次的随机扩散（点下时生成，坐标是着色器里的：原点左上、y 向下）。
    private var ripple = Ripple()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = PanelMetrics.panelCornerRadius
        layer?.cornerCurve = .continuous

        cornerGlow.type = .radial
        cornerGlow.colors = [Self.orange.withAlphaComponent(0.32).cgColor, Self.gold.withAlphaComponent(0.12).cgColor, NSColor.clear.cgColor]
        cornerGlow.locations = [0, 0.45, 1]
        cornerGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        cornerGlow.endPoint = CGPoint(x: 1, y: 1)
        cornerGlow.opacity = 0
        layer?.addSublayer(cornerGlow)
    }

    /// 建画面层。着色器在第一次建时才编译（面板在启动时就创建，没点过软胶球不该花这个时间）。
    private func makeCanvas() -> CAMetalLayer? {
        guard let renderer = GlowRenderer.shared else { return nil }
        let canvas = CAMetalLayer()
        canvas.device = renderer.device
        canvas.isOpaque = false
        canvas.pixelFormat = .bgra8Unorm
        canvas.framebufferOnly = true
        canvas.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        canvas.frame = bounds
        layer?.addSublayer(canvas)
        return canvas
    }

    private func removeCanvas() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas?.removeFromSuperlayer()
        CATransaction.commit()
        canvas = nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas?.frame = bounds
        CATransaction.commit()
        updateDrawableSize()
        placeCornerGlow()
        if state == .loading || state == .results { render() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        guard let canvas else { return }
        let scale = window?.backingScaleFactor ?? 2
        canvas.contentsScale = scale
        canvas.drawableSize = CGSize(width: max(bounds.width * scale, 1), height: max(bounds.height * scale, 1))
    }

    /// 左上角光晕的中心：软胶球所在的位置（面板坐标，原点左下）。
    var orbCenter: CGPoint = .zero { didSet { placeCornerGlow() } }

    private func placeCornerGlow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius: CGFloat = 220
        cornerGlow.frame = CGRect(x: orbCenter.x - radius, y: orbCenter.y - radius, width: radius * 2, height: radius * 2)
        CATransaction.commit()
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: 状态

    /// 平时：软胶球在，左侧暖光缓慢起伏（约 2.4 秒一轮）。
    func showIdle() {
        guard state != .idle else { return }
        state = .idle
        endEdge(duration: 0.25)
        fade(cornerGlow, to: 1, duration: 0.4)
        guard !reduceMotion else { return }
        let breathe = CABasicAnimation(keyPath: "transform.scale")
        breathe.fromValue = 0.85
        breathe.toValue = 1.1
        breathe.duration = 2.4
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        cornerGlow.add(breathe, forKey: "breathe")
    }

    /// 点下软胶球后进入加载。`sweeping`：面板上有卡片时放白光波浪，`cover` 是点下时卡片区的快照（图和它在本视图里的位置）
    /// 和白光的起点（中间那张卡片的位置），波浪过去后快照淡掉；`sweeping` 为 false 时（面板上没有卡片）不放波浪，柔光从细到粗长出来。
    func beginLoading(sweeping: Bool, cover snapshot: (image: CGImage, frame: CGRect, origin: CGRect)? = nil) {
        state = .loading
        cornerGlow.removeAnimation(forKey: "breathe")
        fade(cornerGlow, to: 0, duration: 0.3)
        let now = CACurrentMediaTime()
        bandWidth = Self.loadingWidth
        cover = nil
        if reduceMotion {
            waveStart = nil
            edgeStart = now
            edgeOn = Tween(1)
            width = Tween(Float(Self.loadingWidth))
        } else if sweeping {
            if let snapshot, let texture = GlowRenderer.shared?.texture(from: snapshot.image) {
                cover = texture
                coverFrame = snapshot.frame
                origin = snapshot.origin
            } else {
                origin = CGRect(x: bounds.midX - 1, y: bounds.midY - 1, width: 2, height: 2)
            }
            ripple = Ripple.random(card: CGRect(x: origin.minX, y: bounds.height - origin.maxY, width: origin.width, height: origin.height))
            waveStart = now
            edgeStart = now + Self.edgeDelay
            edgeOn = Tween(0).to(1, at: now + Self.edgeDelay, duration: Self.edgeFadeIn)
            width = Tween(Float(Self.loadingWidth))
        } else {
            waveStart = nil
            edgeStart = now
            edgeOn = Tween(0).to(1, at: now, duration: 0.2)
            width = Tween(2).to(Float(Self.loadingWidth), at: now, duration: 0.4)
        }
        // 第一帧要和面板这一刻的其它变化（列表清空、软胶球缩小）同一次上屏：异步提交的话会晚一帧，
        // 中间那一帧卡片已经没了、快照还没出来，画面层还显示着上次留下的最后一帧，看起来整个面板闪一下。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if canvas == nil { canvas = makeCanvas() }
        CATransaction.commit()
        updateDrawableSize()
        updateLink()
        render(withTransaction: true)
    }

    /// 出结果：柔光 0.35 秒收窄，颜色继续流动。
    func showResults() {
        guard state == .loading else { state = .results; return }
        state = .results
        bandWidth = Self.resultsWidth
        let now = CACurrentMediaTime()
        width = width.to(Float(Self.resultsWidth), at: now, duration: reduceMotion ? 0 : 0.35)
        render()
    }

    func hide(animated: Bool = true) {
        guard state != .hidden else { return }
        state = .hidden
        let duration = animated && !reduceMotion ? 0.25 : 0
        fade(cornerGlow, to: 0, duration: duration)
        cornerGlow.removeAnimation(forKey: "breathe")
        endEdge(duration: duration)
    }

    /// 关掉智能建议后调用：释放着色器管线（画面层已经随 hide 拆掉）。
    static func releaseResources() { GlowRenderer.release() }

    #if DEBUG
    /// 自检用：画面层还在不在、管线是否在内存里。
    var debugHasCanvas: Bool { canvas != nil }
    static var debugRendererLoaded: Bool { GlowRenderer.isLoaded }
    #endif

    /// 有动画在跑（自检用）：逐帧画装上了，或者左侧暖光在起伏。
    var isAnimating: Bool { link != nil || cornerGlow.animation(forKey: "breathe") != nil }

    /// 走马灯和波浪淡出，结束后停止逐帧画、丢掉快照。
    private func endEdge(duration: CFTimeInterval) {
        let now = CACurrentMediaTime()
        waveStart = nil
        cover = nil
        guard edgeStart != nil, duration > 0 else {
            edgeStart = nil
            edgeOn = Tween(0)
            removeCanvas()
            updateLink()
            return
        }
        edgeOn = edgeOn.to(0, at: now, duration: duration)
        updateLink()
    }

    // 白光波浪和走马灯的参数（网页演示里用户确认过的值）
    private static let edgeDelay: CFTimeInterval = 0.12
    private static let edgeFadeIn: CFTimeInterval = 0.35
    private static let waveLife: CFTimeInterval = 1.3

    // MARK: 逐帧

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updateLink()
    }

    @objc private func occlusionChanged() {
        occlusionKnown = true
        updateLink()
    }

    private var waveActive: Bool {
        guard let waveStart else { return false }
        return CACurrentMediaTime() - waveStart < Self.waveLife
    }

    /// 只在要画时逐帧画：走马灯亮着、正在淡出或者波浪没走完；减弱动态效果时只画一次静止的画面。
    private func updateLink() {
        let active = edgeStart != nil || waveActive
        let run = active && canvas != nil && window != nil && !isHidden && !reduceMotion
        if run {
            if link == nil {
                let link = displayLink(target: self, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
            let occluded = window.map { !$0.occlusionState.contains(.visible) } ?? true
            link?.isPaused = occluded && occlusionKnown
            // 波浪要顺；走马灯本身很慢，每秒 30 次够了
            link?.preferredFrameRateRange = waveActive ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                                                       : CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        } else if let link {
            link.invalidate()
            self.link = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        // 走马灯淡出结束：停下并藏起画面
        if state == .hidden || state == .idle, edgeOn.value(at: now) <= 0, !waveActive {
            edgeStart = nil
            removeCanvas()
            updateLink()
            return
        }
        if let waveStart, now - waveStart >= Self.waveLife {
            self.waveStart = nil
            cover = nil
            updateLink()
        }
        render()
    }

    /// `withTransaction`：这一帧跟着当前的 Core Animation 事务一起上屏（只给第一帧用，会在主线程等 GPU 排上队）。
    private func render(withTransaction: Bool = false) {
        guard let canvas, let renderer = GlowRenderer.shared, !bounds.isEmpty else { return }
        canvas.presentsWithTransaction = withTransaction
        defer { canvas.presentsWithTransaction = false }
        guard let drawable = canvas.nextDrawable() else { return }
        let now = CACurrentMediaTime()
        let still = reduceMotion
        let height = Float(bounds.height)
        // 着色器里 y 向下（从左上角算），这里换算
        var u = GlowUniforms()
        u.size = SIMD2(Float(bounds.width), height)
        u.cardCenter = SIMD2(Float(origin.midX), height - Float(origin.midY))
        u.cardHalf = SIMD2(Float(origin.width / 2), Float(origin.height / 2))
        u.cardRadius = Float(min(PanelMetrics.cardCornerRadius, min(origin.width, origin.height) / 2))
        u.mode = Float(ripple.mode.rawValue)
        u.clockStart = ripple.clockStart
        u.clockDirection = ripple.clockDirection
        u.clockSpeed = ripple.clockSpeed
        u.noiseOffset = ripple.noiseOffset
        u.seedCount = Float(ripple.seeds.count)
        withUnsafeMutableBytes(of: &u.seeds) { raw in
            let slots = raw.bindMemory(to: SIMD4<Float>.self)
            for (index, seed) in ripple.seeds.prefix(slots.count).enumerated() { slots[index] = seed }
        }
        u.coverOrigin = SIMD2(Float(coverFrame.minX), height - Float(coverFrame.maxY))
        u.coverSize = SIMD2(Float(max(coverFrame.width, 1)), Float(max(coverFrame.height, 1)))
        u.scale = Float(canvas.contentsScale)
        u.radius = Float(PanelMetrics.panelCornerRadius)
        u.waveT = waveStart.map { Float(now - $0) } ?? -1
        u.waveSpeed = 900
        u.waveWidth = 70
        u.waveBend = 10
        u.waveLight = 0.25
        u.waveEdge = 1.6
        u.waveIrreg = 0.6
        u.waveRings = 2
        u.waveGap = 1.7
        u.waveTail = 0.2
        u.waveLife = Float(Self.waveLife)
        u.hasCover = cover == nil ? 0 : 1
        u.edgeOn = edgeOn.value(at: now)
        u.edgeT = still ? 0 : edgeStart.map { Float(max(now - $0, 0)) } ?? 0
        u.lineWidth = 1.4
        u.lineLight = 1.2
        u.glowWidth = width.value(at: now)
        u.glowLight = 0.75
        u.breathPeriod = 2.6
        u.breathDepth = still ? 0 : 0.45
        u.flow = still ? 0 : 0.08
        u.lumps = 0.5
        renderer.draw(into: drawable, uniforms: &u, cover: cover, withTransaction: withTransaction)
    }

    // MARK: 粘贴泛光

    /// 粘贴前，在被选中的卡片上从 `point`（卡片视图坐标）泛起一层黄光，约 0.1 秒铺满（原版如此）。
    static func bloom(on card: NSView, from point: CGPoint) {
        guard let host = card.layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let bloom = CAGradientLayer()
        bloom.type = .radial
        bloom.colors = [yellow.withAlphaComponent(0.62).cgColor, yellow.withAlphaComponent(0.5).cgColor, yellow.withAlphaComponent(0.42).cgColor]
        bloom.locations = [0, 0.6, 1]
        bloom.startPoint = CGPoint(x: 0.5, y: 0.5)
        bloom.endPoint = CGPoint(x: 1, y: 1)
        let radius = hypot(max(point.x, card.bounds.width - point.x), max(point.y, card.bounds.height - point.y)) * 1.1
        bloom.frame = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        bloom.cornerRadius = radius
        bloom.compositingFilter = "multiplyBlendMode"
        let clip = CALayer()
        clip.frame = card.bounds
        clip.masksToBounds = true
        clip.cornerRadius = PanelMetrics.cardCornerRadius
        clip.addSublayer(bloom)
        clip.name = "xpaste.bloom"
        host.addSublayer(clip)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.05
        grow.toValue = 1
        grow.duration = 0.12
        grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        bloom.add(grow, forKey: "grow")
    }

    static func removeBloom(from card: NSView) {
        card.layer?.sublayers?.filter { $0.name == "xpaste.bloom" }.forEach { $0.removeFromSuperlayer() }
    }

    // MARK: 内部

    private func fade(_ layer: CALayer, to value: Float, duration: CFTimeInterval) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: "fade")
        layer.opacity = value
        guard duration > 0 else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = value
        fade.duration = duration
        layer.add(fade, forKey: "fade")
    }
}

/// 一个数值在两点之间缓入缓出地变化（按媒体时间取值）。
private struct Tween {
    var from: Float
    var target: Float
    var start: CFTimeInterval = 0
    var duration: CFTimeInterval = 0

    init(_ value: Float) { from = value; target = value }

    func value(at time: CFTimeInterval) -> Float {
        guard duration > 0 else { return time >= start ? target : from }
        let k = Float(min(max((time - start) / duration, 0), 1))
        return from + (target - from) * k * k * (3 - 2 * k)
    }

    /// 从当前值（`time` 时刻）开始变到 `value`。
    func to(_ value: Float, at time: CFTimeInterval, duration: CFTimeInterval) -> Tween {
        var next = Tween(self.value(at: time))
        next.target = value
        next.start = time
        next.duration = duration
        return next
    }
}

/// 一次白光扩散的随机参数。每次点下软胶球随机选一种方式，波源位置、先后、速度和前沿起伏也都随机
/// （2026-12-16 用户在网页演示 Tools/orb-content/fx-demo 里确认）。坐标是着色器里的：原点左上、y 向下。
private struct Ripple {
    enum Mode: Int, CaseIterable {
        case sideways = 0   // 左右：卡片左右两边中段各一个波源
        case clock = 1      // 时钟：以卡片为圆心转一圈扫过去，扫过的扇形同时向外扩张
        case diagonal = 2   // 对角乱序：沿一条对角线随机撒几个波源，先后起步
        case radial = 3     // 放射：卡片轮廓上随机几个点
    }

    var mode: Mode = .radial
    /// 波源：x、y、起步延迟（秒）、速度倍数。最多 6 个。
    var seeds: [SIMD4<Float>] = []
    var clockStart: Float = 0
    var clockDirection: Float = 1
    var clockSpeed: Float = 7
    var noiseOffset = SIMD2<Float>()

    /// 随机程度和放射的最多波源数（演示里确认的值）。
    private static let randomness: Float = 0.6
    private static let radialSources = 3

    static func random(card: CGRect) -> Ripple {
        var ripple = Ripple()
        let r = randomness
        func rnd(_ a: Float, _ b: Float) -> Float { Float.random(in: min(a, b)...max(a, b)) }
        let cx = Float(card.midX), cy = Float(card.midY), hw = Float(card.width / 2), hh = Float(card.height / 2)
        ripple.mode = Mode.allCases.randomElement() ?? .radial
        switch ripple.mode {
        case .sideways:
            for side: Float in [-1, 1] {
                ripple.seeds.append([cx + side * hw, cy + rnd(-0.5, 0.5) * hh * r, rnd(0, 0.08) * r, 1 + rnd(-0.15, 0.15) * r])
            }
        case .clock:
            ripple.clockStart = rnd(0, 2 * .pi)
            ripple.clockDirection = Bool.random() ? 1 : -1
            ripple.clockSpeed = 2 * .pi / 0.9 * (1 + rnd(-0.2, 0.2) * r)  // 约 0.9 秒转一圈
        case .diagonal:
            // 多数是左下—右上这条对角线（y 向下，所以方向是 (1, -1)），偶尔另一条
            let d: SIMD2<Float> = Float.random(in: 0...1) < 0.7 ? [1, -1] : [1, 1]
            let n = (d.x * d.x + d.y * d.y).squareRoot()
            for _ in 0..<Int.random(in: 3...5) {
                let along = rnd(-1.6, 1.6) * hw, across = rnd(-0.35, 0.35) * hw
                ripple.seeds.append([cx + (d.x * along - d.y * across) / n, cy + (d.y * along + d.x * across) / n, rnd(0, 0.3), 0.8 + rnd(0, 0.4)])
            }
        case .radial:
            for _ in 0..<max(1, Int(rnd(1, Float(radialSources)).rounded())) {
                // 卡片轮廓上随机一点，稍微往外偏一点
                let k = rnd(0, 8 * hw), side = Int(k / (2 * hw)), t = k.truncatingRemainder(dividingBy: 2 * hw) - hw
                var x = cx, y = cy
                switch side {
                case 0: x += t; y -= hh
                case 1: x += hw; y += t
                case 2: x -= t; y += hh
                default: x -= hw; y -= t
                }
                let angle = rnd(0, 2 * .pi), out = rnd(0, 24) * r
                ripple.seeds.append([x + cos(angle) * out, y + sin(angle) * out, rnd(0, 0.2) * r, 1 + rnd(-0.35, 0.35) * r])
            }
        }
        ripple.noiseOffset = [rnd(0, 100), rnd(0, 100)]
        return ripple
    }
}

/// 和着色器里的 GlowUniforms 一一对应：先放 float2（6 个，48 字节），再放 6 个 float4（按 16 字节对齐），最后放 float。
private struct GlowUniforms {
    var size = SIMD2<Float>()
    var cardCenter = SIMD2<Float>()
    var cardHalf = SIMD2<Float>()
    var coverOrigin = SIMD2<Float>()
    var coverSize = SIMD2<Float>(1, 1)
    var noiseOffset = SIMD2<Float>()
    var seeds: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero)
    var scale: Float = 2
    var radius: Float = 28
    var cardRadius: Float = 0
    var mode: Float = 3
    var clockStart: Float = 0
    var clockDirection: Float = 1
    var clockSpeed: Float = 7
    var seedCount: Float = 0
    var waveT: Float = -1
    var waveSpeed: Float = 0
    var waveWidth: Float = 1
    var waveBend: Float = 0
    var waveLight: Float = 0
    var waveEdge: Float = 0
    var waveIrreg: Float = 0
    var waveRings: Float = 0
    var waveGap: Float = 1
    var waveTail: Float = 0
    var waveLife: Float = 1
    var hasCover: Float = 0
    var edgeOn: Float = 0
    var edgeT: Float = 0
    var lineWidth: Float = 1
    var lineLight: Float = 1
    var glowWidth: Float = 1
    var glowLight: Float = 1
    var breathPeriod: Float = 1
    var breathDepth: Float = 0
    var flow: Float = 0
    var lumps: Float = 0
}

/// 光效的渲染管线，全应用共用一份；着色器运行时编译（同软胶球，构建机不需要 Metal 工具链）。
@MainActor
private final class GlowRenderer {
    private static var instance: GlowRenderer?
    private static var unavailable = false

    /// 第一次用到时编译着色器；失败（没有 Metal）记住，不再重试。
    static var shared: GlowRenderer? {
        if instance == nil, !unavailable {
            instance = GlowRenderer()
            unavailable = instance == nil
        }
        return instance
    }

    static var isLoaded: Bool { instance != nil }
    static func release() { instance = nil }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let empty: MTLTexture

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: glowShaderSource, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "glowVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "glowFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let emptyDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor),
              let empty = device.makeTexture(descriptor: emptyDescriptor) else { return nil }
        empty.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 4), bytesPerRow: 4)
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.empty = empty
    }

    /// 把快照解成预乘透明的 RGBA 纹理（第 0 行是顶边）。
    func texture(from image: CGImage) -> MTLTexture? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }

    /// `withTransaction` 为 true 时按 `presentsWithTransaction` 的要求：先提交、等 GPU 排上队，再在主线程上屏。
    func draw(into drawable: CAMetalDrawable, uniforms: inout GlowUniforms, cover: MTLTexture?, withTransaction: Bool = false) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<GlowUniforms>.stride, index: 0)
        encoder.setFragmentTexture(cover ?? empty, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if withTransaction {
            buffer.commit()
            buffer.waitUntilScheduled()
            drawable.present()
        } else {
            buffer.present(drawable)
            buffer.commit()
        }
    }
}

/// 光效着色器。坐标是点，原点在左上角、y 向下。
private let glowShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct GlowUniforms {
    float2 size; float2 cardCenter; float2 cardHalf; float2 coverOrigin; float2 coverSize; float2 noiseOffset;
    float4 seeds[6];
    float scale; float radius; float cardRadius;
    float mode; float clockStart; float clockDirection; float clockSpeed; float seedCount;
    float waveT; float waveSpeed; float waveWidth; float waveBend; float waveLight; float waveEdge;
    float waveIrreg; float waveRings; float waveGap; float waveTail; float waveLife;
    float hasCover;
    float edgeOn; float edgeT; float lineWidth; float lineLight; float glowWidth; float glowLight;
    float breathPeriod; float breathDepth; float flow; float lumps;
};

struct GlowVarying { float4 position [[position]]; };

vertex GlowVarying glowVertex(uint vid [[vertex_id]]) {
    float2 corner = float2((vid << 1) & 2, vid & 2);
    GlowVarying out;
    out.position = float4(corner * 2.0 - 1.0, 0, 1);
    return out;
}

static float hash1(float n) { return fract(sin(n) * 43758.5453); }
static float noise1(float x) { float i = floor(x), f = fract(x); f = f * f * (3.0 - 2.0 * f); return mix(hash1(i), hash1(i + 1.0), f); }
static float hash2(float2 v) { return fract(sin(dot(v, float2(127.1, 311.7))) * 43758.5453); }
static float noise2(float2 x) {
    float2 i = floor(x), f = fract(x); f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash2(i), hash2(i + float2(1, 0)), f.x), mix(hash2(i + float2(0, 1)), hash2(i + float2(1, 1)), f.x), f.y);
}
static float sdRound(float2 q, float2 b, float r) { q = abs(q) - b + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r; }

// 走马灯的颜色：橙、粉、紫、蓝、青循环
static float3 palette(float t) {
    const float3 c[5] = { float3(1.0, 0.55, 0.2), float3(1.0, 0.35, 0.6), float3(0.7, 0.35, 1.0), float3(0.3, 0.55, 1.0), float3(0.35, 0.85, 1.0) };
    float x = fract(t) * 5.0;
    int i = int(x) % 5;
    return mix(c[i], c[(i + 1) % 5], smoothstep(0.0, 1.0, fract(x)));
}

static float smin(float a, float b, float k) { float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0); return mix(b, a, h) - k * h * (1.0 - h); }

static float clockAngle(float2 q, constant GlowUniforms &u) {
    float2 v = q - u.cardCenter;
    return fmod(fmod((atan2(v.y, v.x) - u.clockStart) * u.clockDirection, 6.2831853) + 6.2831853, 6.2831853);
}

// 白光前沿：返回“离前沿多远”，负数在前沿里面（已经扫过），正数在外面。
// 时钟：一道光以卡片中心为圆心转一圈，按扫过的弧长算离指针的距离，再和向外扩张的半径取较大的一个（两样都扫过才算扫过），
//       前沿是一段跟着指针转的圆弧。
// 其余三种：中间那张卡片的轮廓慢慢外扩（起步时把卡片边缘照亮；卡片里面距离算 0，不往里收，免得四边汇合出放射图案），
//       再加上各自布置的波源各扩一圈，圈与圈平滑地融在一起。
// 最后叠上大块、细碎两层前沿起伏（按位置取噪声，偏移每次随机）。
static float front(float2 q, constant GlowUniforms &u) {
    float card = max(sdRound(q - u.cardCenter, u.cardHalf, u.cardRadius), 0.0);
    float f;
    if (u.mode > 0.5 && u.mode < 1.5) {
        float len = length(q - u.cardCenter);
        float hand = (clockAngle(q, u) - u.waveT * u.clockSpeed) * max(len, 60.0) * 0.6;
        float grow = card - u.waveT * u.waveSpeed * 1.1;
        f = -smin(-hand, -grow, u.waveWidth);
    } else {
        f = card - u.waveT * u.waveSpeed * (u.mode > 1.5 && u.mode < 2.5 ? 0.3 : 0.55);
    }
    for (int i = 0; i < 6; i++) {
        if (float(i) >= u.seedCount) { break; }
        float4 seed = u.seeds[i];
        float t = u.waveT - seed.z;
        if (t <= 0.0) { continue; }
        f = smin(f, distance(q, seed.xy) - t * u.waveSpeed * seed.w, u.waveWidth * 1.2);
    }
    float big = (noise2(q * 0.007 + u.noiseOffset) - 0.5) * 2.4;
    float small = (noise2(q * 0.02 + u.noiseOffset * 1.7 + u.waveT * 0.6) - 0.5) * 0.9;
    return f - (big + small) * u.waveIrreg * u.waveWidth;
}

// 时钟方式的两处遮挡，光和折射在这里淡到 0：起始线（扫过和没扫过的区域在这里直接相接，两侧都要渐变到 0，
// 只渐变一侧的话系数本身在线上突变，折射会裂出一条缝）；转轴（指针方向变化极快，会折射成一个旋涡）。
static float clockMask(float2 q, constant GlowUniforms &u) {
    if (!(u.mode > 0.5 && u.mode < 1.5)) { return 1.0; }
    float rel = clockAngle(q, u);
    float seam = smoothstep(0.0, 0.7, rel) * (1.0 - smoothstep(6.2831853 - 0.7, 6.2831853, rel));
    float pivot = smoothstep(u.cardHalf.x * 0.25, u.cardHalf.x * 0.9, length(q - u.cardCenter));
    return seam * pivot;
}

// 主波 + 后面几圈渐弱的余波
static float waveBand(float2 q, constant GlowUniforms &u) {
    float x = front(q, u) / u.waveWidth, b = 0.0, a = 1.0;
    for (int j = 0; j < 4; j++) {
        if (float(j) > u.waveRings) { break; }
        float y = x + float(j) * u.waveGap;
        b += a * exp(-y * y * 2.5);
        a *= 0.45;
    }
    return b * clockMask(q, u);
}

// 玻璃的“厚度”：波浪里再叠一层起伏，取它的坡度当折射方向
static float glassHeight(float2 q, constant GlowUniforms &u) {
    return waveBand(q, u) * (0.65 + 0.7 * noise2(q * 0.025 + u.waveT * 0.5));
}

static float4 coverAt(texture2d<float> t, sampler s, float2 q, constant GlowUniforms &u) {
    if (u.hasCover < 0.5) { return float4(0); }
    return t.sample(s, (q - u.coverOrigin) / u.coverSize);
}

// 物体边缘的度量：不透明度和亮度各半，卡片轮廓（卡片对透明的底）和文字（深字对白底）都算边缘
static float mark(texture2d<float> t, sampler s, float2 q, constant GlowUniforms &u) {
    float4 c = coverAt(t, s, q, u);
    return 0.5 * c.a + 0.5 * dot(c.rgb, float3(0.299, 0.587, 0.114));
}

fragment float4 glowFragment(GlowVarying in [[stage_in]],
                             constant GlowUniforms &u [[buffer(0)]],
                             texture2d<float> snap [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    float2 q = in.position.xy / u.scale;
    float2 center = u.size * 0.5;
    float sd = sdRound(q - center, u.size * 0.5, u.radius);
    float inPanel = 1.0 - smoothstep(-1.0, 1.0, sd);
    float4 col = float4(0);

    // 1 白光波浪：快照按玻璃坡度折射，物体边缘发白，波浪过去后快照淡掉
    if (u.waveT >= 0.0) {
        float life = clamp(1.0 - u.waveT / u.waveLife, 0.0, 1.0);
        float band = waveBand(q, u) * life;
        float f = front(q, u);
        float mask = clockMask(q, u);
        float behind = (1.0 - smoothstep(-u.waveWidth * 5.0, u.waveWidth * 0.5, f)) * smoothstep(0.0, u.waveWidth * 2.0, -f) * life * mask;
        float2 e = float2(2.0, 0.0);
        float2 slope = float2(glassHeight(q + e.xy, u) - glassHeight(q - e.xy, u), glassHeight(q + e.yx, u) - glassHeight(q - e.yx, u)) / 4.0;
        float2 r = q - slope * u.waveBend * u.waveWidth * 0.5 * life;
        float4 c = coverAt(snap, s, r, u);
        // 卡片快照在波浪过去后淡掉；时钟方式的起始线和转轴附近没有前沿可跟，最后 0.3 秒统一淡掉
        c *= (1.0 - smoothstep(u.waveWidth * 0.3, u.waveWidth * 2.5, -f) * mask) * clamp((u.waveLife - u.waveT) / 0.3, 0.0, 1.0);
        float edgeLight = 0.0;
        if (u.hasCover > 0.5) {
            float2 a = float2(1.5, 0.0), b = float2(4.0, 0.0);
            float g1 = length(float2(mark(snap, s, r + a.xy, u) - mark(snap, s, r - a.xy, u), mark(snap, s, r + a.yx, u) - mark(snap, s, r - a.yx, u)));
            float g2 = length(float2(mark(snap, s, r + b.xy, u) - mark(snap, s, r - b.xy, u), mark(snap, s, r + b.yx, u) - mark(snap, s, r - b.yx, u)));
            edgeLight = clamp(g1 * 3.0 + g2 * 1.5, 0.0, 1.0) * band;
        }
        float w = clamp((band * u.waveLight + behind * u.waveTail * 0.3 + edgeLight * u.waveEdge) * inPanel, 0.0, 1.0);
        col = c * (1.0 - w) + float4(w);
    }

    // 2 边缘走马灯：贴边细亮线 + 往里的柔光，颜色沿边流动，粗细和亮度起伏（呼吸）
    if (u.edgeOn > 0.0) {
        float e = max(-sd, 0.0);
        float ang = atan2(q.y - center.y, (q.x - center.x) * u.size.y / u.size.x) / 6.2831853 + 0.5;
        float breath = 1.0 - u.breathDepth * (0.5 + 0.5 * sin(6.2831853 * u.edgeT / u.breathPeriod));
        float lump = mix(1.0, 0.45 + 1.1 * noise1(ang * 9.0 + u.edgeT * 0.7), u.lumps);
        float lump2 = mix(1.0, 0.6 + 0.8 * noise1(ang * 4.0 - u.edgeT * 0.45 + 7.0), u.lumps);
        float w = u.glowWidth * breath * lump * lump2;
        float glow = exp(-e / max(w, 0.5)) * u.glowLight * (0.55 + 0.45 * breath);
        float line = exp(-e / max(u.lineWidth, 0.2)) * u.lineLight;
        float3 c1 = palette(ang + u.edgeT * u.flow);
        float3 c2 = palette(ang * 2.0 - u.edgeT * u.flow * 1.3 + 0.37);
        float3 ec = mix(c1, c2, 0.35 * noise1(ang * 6.0 + u.edgeT));
        float3 lightColor = mix(ec, float3(1.0), 0.25);
        float g = clamp(glow * u.edgeOn * inPanel, 0.0, 1.0);
        col = col * (1.0 - g) + float4(ec * g, g);
        float l = clamp(line * u.edgeOn * inPanel, 0.0, 1.0);
        col = col * (1.0 - l) + float4(lightColor * l, l);
    }
    return col;
}
"""
