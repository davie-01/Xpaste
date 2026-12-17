import AppKit
import ImageIO
import Metal
import QuartzCore

/// 面板左上角的“建议”按钮（技术设计“AI 状态动画”）：一团琥珀色的软胶，表面在原地缓慢起伏。
/// - 画面：离线渲染的 150 帧循环（Tools/orb-content），打成帧图集 `orb-frames.heic`，用 Metal 按每秒 30 帧播放，
///   相邻两帧混合，所以变速时也是连续的；
/// - 平时：一圈 5 秒，自己起伏；
/// - 鼠标移入：弹性放大一点、起伏加快，朝鼠标那一侧被拉长，像液体被吸过去，跟着鼠标走；移出时晃一晃回原样；
/// - 点下：先压扁再弹回，一圈波纹荡开，随后被面板的铺光“吞没”（由面板隐藏它）；
/// - 面板出现时从小弹到正常大小。
/// 减弱动态效果时只画静止的一帧，没有交互变形。
@MainActor
final class IntelligenceOrbView: NSView {
    var onClick: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?

    /// 球的直径（点）。原来是 19，用户看过实物后定为 1.5 倍。
    static let diameter: CGFloat = 28.5
    /// 画面层比按钮大一圈：悬停放大、朝鼠标拉长时会超出按钮边，不裁切。
    private static let canvasSide: CGFloat = 52
    /// 帧图里一格相对球直径的大小：渲染时视野 2.9、球半径 1，打包时裁中间 0.82（见 Tools/orb-content/pack）。
    private static let cellPerDiameter: CGFloat = 0.82 * 2.9 / 2
    /// 播放速度：每秒 30 帧，150 帧一圈 5 秒。
    private static let framesPerSecond: Double = 30

    private let content = CALayer()
    private let canvas = CAMetalLayer()
    private let still = CALayer()  // Metal 不可用时的静止画面
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var renderedOnce = false

    // 播放和交互状态
    private var playhead: Double = 0
    private var speed = Spring(1)
    private var size = Spring(1)
    private var leanX = Spring(0)
    private var leanY = Spring(0)
    private var ripple: Double = 0
    private var ripplePhase: Double = 0
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: PanelMetrics.toolbarButtonSize).isActive = true
        heightAnchor.constraint(equalToConstant: PanelMetrics.toolbarButtonSize).isActive = true

        canvas.isOpaque = false
        canvas.pixelFormat = .bgra8Unorm
        canvas.framebufferOnly = true
        canvas.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // 帧图集和着色器等第一次真要画的时候才加载（`render`）：面板在启动时就创建，智能建议关着时不该花这个时间和显存。
        content.addSublayer(canvas)
        still.contentsGravity = .resizeAspect
        content.addSublayer(still)
        layer?.addSublayer(content)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "建议"))
        setAccessibilityHelp(String(localized: "按你要粘贴到的应用，从历史里挑出最可能用到的几条"))
        toolTip = String(localized: "建议")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.bounds = bounds
        content.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let side = Self.canvasSide
        canvas.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        let cell = Self.diameter * Self.cellPerDiameter
        still.frame = CGRect(x: bounds.midX - cell / 2, y: bounds.midY - cell / 2, width: cell, height: cell)
        CATransaction.commit()
        updateDrawableSize()
        if !renderedOnce, !isHidden { render() }
        updateLink()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
        render()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 2
        canvas.contentsScale = scale
        still.contentsScale = scale
        canvas.drawableSize = CGSize(width: Self.canvasSide * scale, height: Self.canvasSide * scale)
    }

    // MARK: 播放

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updateLink()
    }

    /// 收到过一次“是否被挡住”的通知之后，才按它暂停。
    private var occlusionKnown = false

    @objc private func occlusionChanged() {
        occlusionKnown = true
        updateLink()
    }

    /// 只在看得见时逐帧画：不在窗口里、窗口没显示（面板收起）、隐藏、减弱动态效果时停掉；窗口被完全挡住时暂停。
    /// 面板收起、再次出现时系统都会发“是否被挡住”的通知，借它重新判断；刚放进窗口时还没收到过，先照常画。
    private func updateLink() {
        let visible = window?.isVisible == true && !isHidden
        let run = visible && !reduceMotion && !bounds.isEmpty && OrbRenderer.shared != nil
        if run {
            if link == nil {
                let link = displayLink(target: self, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
                lastTimestamp = nil
            }
            let occluded = window.map { !$0.occlusionState.contains(.visible) } ?? true
            if link?.isPaused != occluded { lastTimestamp = nil }
            link?.isPaused = occluded && occlusionKnown
            updateFrameRate()
        } else if let link {
            link.invalidate()
            self.link = nil
            if reduceMotion { resetMotion(); render() }
        }
    }

    /// 平时内容本身是每秒 30 帧，没必要画更快；有交互时提到屏幕刷新率，弹簧更顺。
    private func updateFrameRate() {
        let busy = hovering || !settled
        link?.preferredFrameRateRange = busy ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                                             : CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
    }

    private var settled: Bool {
        ripple < 0.01 && [speed, size, leanX, leanY].allSatisfy { $0.isSettled }
    }

    /// 装上了逐帧播放（和光晕的 isAnimating 一样：面板收起或被挡住时暂停不算停）。
    var isWobbling: Bool { link != nil }

    /// 关掉智能建议后调用：球已经藏起，释放帧图集和管线。
    static func releaseResources() { OrbRenderer.release() }

    #if DEBUG
    /// 自检用：帧图集和着色器都加载成功，在用 Metal 播放。
    var debugPlaysFrames: Bool { OrbRenderer.isLoaded && renderedOnce }
    /// 自检用：帧图集和着色器是否在内存里。
    static var debugRendererLoaded: Bool { OrbRenderer.isLoaded }
    #endif

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let dt = min(max(now - (lastTimestamp ?? now - 1.0 / 60), 0), 0.1)
        lastTimestamp = now
        step(dt)
        render()
        updateFrameRate()
    }

    private func step(_ dt: Double) {
        // 弹簧按小步积分，掉帧时也稳定
        var remaining = dt
        while remaining > 0 {
            let h = min(remaining, 1.0 / 240)
            speed.step(h, stiffness: 30, damping: 11)
            size.step(h, stiffness: 260, damping: 13)
            leanX.step(h, stiffness: 120, damping: 8)
            leanY.step(h, stiffness: 120, damping: 8)
            remaining -= h
        }
        playhead = (playhead + dt * Self.framesPerSecond * speed.value).truncatingRemainder(dividingBy: Double(OrbRenderer.frameCount))
        ripple *= exp(-dt * 3.2)
        ripplePhase += dt * 14
    }

    private func resetMotion() {
        speed = Spring(1); size = Spring(1); leanX = Spring(0); leanY = Spring(0)
        ripple = 0; hovering = false
    }

    private func render() {
        guard !isHidden, !bounds.isEmpty else { return }
        guard let renderer = OrbRenderer.shared else {
            // Metal 不可用：显示图集的第一帧
            if still.contents == nil { still.contents = OrbRenderer.firstFrame() }
            return
        }
        if canvas.device == nil { canvas.device = renderer.device }
        guard let drawable = canvas.nextDrawable() else { return }
        renderedOnce = true
        // 帧格在画面层里的大小（相对画面层半宽）；按下时按速度压扁、拉长
        let base = Float(Self.diameter * Self.cellPerDiameter / Self.canvasSide)
        let squash = Float(max(-0.1, min(0.1, -0.025 * size.velocity)))
        let s = Float(size.value) * base
        var uniforms = OrbUniforms(scale: SIMD2(s * (1 + squash), s * (1 - squash)),
                                   lean: SIMD2(Float(leanX.value), Float(leanY.value)),
                                   frame: Float(playhead), frameCount: Float(OrbRenderer.frameCount),
                                   columns: Float(OrbRenderer.columns), rows: Float(OrbRenderer.rows),
                                   ripple: Float(ripple), ripplePhase: Float(ripplePhase))
        renderer.draw(into: drawable, uniforms: &uniforms)
    }

    // MARK: 出现与消失

    /// 面板出现、或从建议回到列表时：从小弹到正常大小（约 0.38 秒，带回弹）。
    func popIn(delay: CFTimeInterval = 0) {
        isHidden = false
        content.removeAnimation(forKey: "press")
        guard !reduceMotion else { return }
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [0.25, 1.12, 0.96, 1]
        pop.keyTimes = [0, 0.55, 0.8, 1]
        pop.duration = 0.38
        pop.beginTime = CACurrentMediaTime() + delay
        pop.fillMode = .backwards
        pop.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        content.add(pop, forKey: "pop")
    }

    /// 点下后：缩小淡出，融进面板的铺光里。结束后隐藏。按下那一下的压扁和波纹由 mouseDown 给。
    func dissolve() {
        guard !reduceMotion else { hide(); return }
        let shrink = CAKeyframeAnimation(keyPath: "transform.scale")
        shrink.values = [1, 1.08, 0.2]
        shrink.keyTimes = [0, 0.4, 1]
        shrink.duration = 0.32
        shrink.beginTime = 0.06
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = 0.18
        fade.duration = 0.2
        let group = CAAnimationGroup()
        group.animations = [shrink, fade]
        group.duration = 0.38
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.hide() }
        }
        content.add(group, forKey: "press")
        CATransaction.commit()
    }

    func hide() {
        isHidden = true
        content.removeAllAnimations()
        resetMotion()
    }

    override var isHidden: Bool {
        didSet { updateLink() }
    }

    // MARK: 鼠标

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        guard !reduceMotion else { return }
        hovering = true
        speed.target = 1.6
        size.target = 1.07
        follow(event)
        updateFrameRate()
    }

    override func mouseMoved(with event: NSEvent) {
        guard hovering else { return }
        follow(event)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        speed.target = 1
        size.target = 1
        leanX.target = 0
        leanY.target = 0
    }

    /// 朝鼠标拉长：方向是球心指向鼠标，离球心越远拉得越多（到按钮边为止）。
    private func follow(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - bounds.midX, dy = p.y - bounds.midY
        let distance = hypot(dx, dy)
        guard distance > 0.5 else { leanX.target = 0; leanY.target = 0; return }
        let amount = 0.16 * min(distance / (bounds.width / 2), 1)
        leanX.target = dx / distance * amount
        leanY.target = dy / distance * amount
    }

    override func mouseDown(with event: NSEvent) {
        if !reduceMotion {
            size.velocity -= 2.6
            ripple = 1
            ripplePhase = 0
            updateFrameRate()
        }
        onClick?()
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

/// 阻尼弹簧，交互时用。
private struct Spring {
    var value: Double
    var velocity: Double = 0
    var target: Double

    init(_ value: Double) { self.value = value; target = value }

    mutating func step(_ dt: Double, stiffness: Double, damping: Double) {
        velocity += (stiffness * (target - value) - damping * velocity) * dt
        value += velocity * dt
    }

    var isSettled: Bool { abs(target - value) < 0.002 && abs(velocity) < 0.01 }
}

/// 和着色器里的 OrbUniforms 一一对应。
private struct OrbUniforms {
    var scale: SIMD2<Float>
    var lean: SIMD2<Float>
    var frame: Float
    var frameCount: Float
    var columns: Float
    var rows: Float
    var ripple: Float
    var ripplePhase: Float
}

/// 帧图集和渲染管线，全应用共用一份，第一次用到时加载（解码约 5.5 MB 显存）。
@MainActor
private final class OrbRenderer {
    static let frameCount = 150
    static let columns = 15
    static let rows = 10
    private static var instance: OrbRenderer?
    private static var unavailable = false

    /// 第一次用到时加载；加载失败（没有 Metal）记住，不再重试。
    static var shared: OrbRenderer? {
        if instance == nil, !unavailable {
            instance = OrbRenderer()
            unavailable = instance == nil
        }
        return instance
    }

    static var isLoaded: Bool { instance != nil }

    /// 关掉智能建议时释放帧图集（约 7 MB 显存）和管线；再打开时重新加载。
    static func release() { instance = nil }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let atlas: MTLTexture

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: orbShaderSource, options: nil), let image = Self.atlasImage() else { return nil }
        let width = image.width, height = image.height
        // 解成预乘透明的 RGBA，播放时两帧直接混合
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: true)
        descriptor.usage = .shaderRead
        guard let atlas = device.makeTexture(descriptor: descriptor) else { return nil }
        atlas.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        // 缩小显示时取 mip，边缘不起锯齿（每格 96 像素，前几级都按格对齐）
        if let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: atlas)
            blit.endEncoding()
            buffer.commit()
        }
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = library.makeFunction(name: "orbVertex")
        pipelineDescriptor.fragmentFunction = library.makeFunction(name: "orbFragment")
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: pipelineDescriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.atlas = atlas
    }

    func draw(into drawable: CAMetalDrawable, uniforms: inout OrbUniforms) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
        encoder.setFragmentTexture(atlas, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    private static func atlasImage() -> CGImage? {
        guard let url = Bundle.main.url(forResource: "orb-frames", withExtension: "heic"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// 第一帧，Metal 不可用时当静止画面。
    static func firstFrame() -> CGImage? {
        guard let image = atlasImage() else { return nil }
        let cell = image.width / columns
        return image.cropping(to: CGRect(x: 0, y: 0, width: cell, height: cell))
    }
}

/// 着色器源码，第一次用到时在运行时编译（不需要构建机装 Metal 工具链）。
/// 画面来自离线渲染的 150 帧循环（Tools/orb-content/make_holo.py），打成一张帧图集；
/// 这里按连续的帧位置取相邻两帧混合，再按交互状态对取样坐标做变形：
/// 朝鼠标那一侧被拉长（像液体被吸过去），点下时一圈波纹向外荡开。
private let orbShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct OrbUniforms {
    float2 scale;        // 帧格在视图里的大小（相对视图半宽），x/y 分开，按下时压扁用
    float2 lean;         // 朝鼠标方向拉长：方向 × 程度（0 = 不拉）
    float frame;         // 连续的帧位置，0 ..< frameCount
    float frameCount;
    float columns;
    float rows;
    float ripple;        // 波纹强度，点下时为 1，随后衰减
    float ripplePhase;   // 波纹相位，随时间增加，向外传播
};

struct OrbVarying {
    float4 position [[position]];
    float2 point;        // 视图里的位置，中心为 0，边缘为 ±1，y 向上
};

vertex OrbVarying orbVertex(uint vid [[vertex_id]]) {
    // 一个盖满视图的大三角形
    float2 corner = float2((vid << 1) & 2, vid & 2);
    OrbVarying out;
    out.position = float4(corner * 2.0 - 1.0, 0, 1);
    out.point = corner * 2.0 - 1.0;
    return out;
}

static float4 sampleCell(texture2d<float> atlas, sampler s, float index, float columns, float rows, float2 uv) {
    float col = fmod(index, columns);
    float row = floor(index / columns);
    float2 atlasUV = (float2(col, row) + uv) / float2(columns, rows);
    return atlas.sample(s, atlasUV);
}

fragment float4 orbFragment(OrbVarying in [[stage_in]],
                            constant OrbUniforms &u [[buffer(0)]],
                            texture2d<float> atlas [[texture(0)]]) {
    // 缩略图最多用到第 1 级：显示时一格约 68 像素、贴图 96 像素，用不到更粗的；
    // 不限制的话，取样坐标在格边跳变处会选到很粗的级别，把相邻格的画面混进来。
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_zero, lod_clamp(0.0f, 1.0f));
    float2 q = in.point / u.scale;  // 帧格里的位置，±1 是格边

    // 朝鼠标拉长：在朝向鼠标的半边把取样坐标往回收，看起来那一侧鼓出去。用平滑的 max 免得中线处有折痕。
    float leanAmount = length(u.lean);
    if (leanAmount > 1e-4) {
        float2 dir = u.lean / leanAmount;
        float along = dot(q, dir);
        float front = 0.5 * (along + sqrt(along * along + 0.04));
        q -= dir * front * leanAmount;
    }

    // 点下的波纹：半径方向的小幅起伏，从中心往外传。
    float r = length(q);
    q *= 1.0 + u.ripple * 0.05 * sin(r * 16.0 - u.ripplePhase) * smoothstep(1.0, 0.3, r);

    if (any(abs(q) > 1.0)) { return float4(0); }
    float2 uv = float2(q.x, -q.y) * 0.5 + 0.5;  // 图集的行从上往下
    float f0 = floor(u.frame);
    float f1 = fmod(f0 + 1.0, u.frameCount);
    float t = u.frame - f0;
    float4 a = sampleCell(atlas, s, f0, u.columns, u.rows, uv);
    float4 b = sampleCell(atlas, s, f1, u.columns, u.rows, uv);
    return mix(a, b, t);  // 预乘透明，直接混合
}
"""
