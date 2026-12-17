import AppKit
import Metal
import QuartzCore

/// 智能建议等结果时，卡片区正中间的“执行中”动画（技术设计“AI 状态动画”），照新版 Siri 还原：
/// 一圈 6 个纯白实心点，亮度不变、大小在变——相邻两三个点鼓大（约小点的 2 倍），顺着圈的方向略拉长、带一圈不大的柔光，
/// 这片“鼓起”顺时针约 1 秒转一圈，整圈也慢慢顺时针转，点的位置和大小有轻微漂移。
/// - 出现：在原位从模糊、透明变清楚，大点的柔光亮一下再回落；
/// - 结束（出结果、出问题或离开建议）：各点先变成一样小，再缩回中心，模糊淡出；
/// - 深色外观是白色、亮度相加；浅色外观白点看不见，改成深灰、按透明叠。
/// 每个点的位置、大小、拉长方向在 CPU 上算（最多十几个），Metal 片元着色器逐像素画出点本体和柔光，任何缩放都清晰。
/// 参数是 2026-12-17 照用户给的 Siri 视频逐帧量的，在网页演示（Tools/orb-content/spinner-demo）里核对过，算法和演示一致。
/// 系统打开“减弱动态效果”时换成系统的转圈（`NSProgressIndicator`，菊花圈），淡入淡出（2026-12-17 用户定：
/// 原来是光点静止不动、只明暗起伏，看不出在执行）。不要动画时（自检）光点静止。不接收鼠标。
@MainActor
final class IntelligenceSpinnerView: NSView {
    enum State: Equatable { case hidden, appearing, spinning, finishing }

    private(set) var state: State = .hidden

    /// 视图边长（点）：圈半径 15、大点和柔光都在里面。
    static let side: CGFloat = 96

    // 照视频量的参数（同演示的默认值）
    private static let count = 6
    private static let ringRadius: Float = 15
    private static let smallRadius: Float = 2.3
    private static let bigRadius: Float = 4.6
    /// 鼓起的集中程度：大小按 (0.5 + 0.5·cos 角距)^它 在小点和大点之间变。
    private static let bumpPower: Float = 2.2
    /// 大点顺着圈的方向拉长的比例。
    private static let stretch: Float = 0.2
    private static let sizeJitter: Float = 0.06
    private static let glowReach: Float = 2.0
    private static let glowLight: Float = 0.45
    private static let waveSpeed: Double = 1.0      // 鼓起绕圈，圈/秒，顺时针
    private static let spinSpeed: Double = 0.1      // 整圈自转，圈/秒，顺时针
    private static let wobble: Float = 0.06
    private static let appearDuration: Double = 0.3
    /// 出现后柔光亮一下的强度和回落时长。
    private static let bloom: Float = 0.8
    private static let bloomFall: Double = 0.35
    private static let finishDuration: Double = 0.5
    /// 减弱动态效果时淡入淡出的时长。
    private static let fadeDuration: Double = 0.25

    private var canvas: CAMetalLayer?
    private var link: CADisplayLink?
    private var occlusionKnown = false
    private var still = false
    /// 每次开始加一，晚到的“建画面层”任务据此作废。
    private var startToken = 0

    // 动画时间（媒体时间）
    private var appearStart: CFTimeInterval = 0
    private var finishStart: CFTimeInterval = 0
    private var lastTick: CFTimeInterval?
    /// 累计转过的圈数：鼓起绕圈、整圈自转（结束时自转稍加快，所以按帧累加）。
    private var wavePhase: Double = 0
    private var spinPhase: Double = 0
    /// 每个点的漂移相位，固定的伪随机数。
    private static let seeds: [Float] = (0..<16).map { i in
        let s = sin(Float(i) * 12.9898 + 4.1) * 43758.5453
        return s - s.rounded(.down)
    }

    /// 减弱动态效果时用的系统转圈。
    private let systemSpinner = NSProgressIndicator()
    /// 这一次用的是系统转圈。
    private var usesSystemSpinner = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.side).isActive = true
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
        systemSpinner.style = .spinning
        systemSpinner.controlSize = .regular
        systemSpinner.isDisplayedWhenStopped = false
        systemSpinner.isHidden = true
        systemSpinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(systemSpinner)
        NSLayoutConstraint.activate([
            systemSpinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            systemSpinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: 状态

    /// 开始等结果。`delay`：过这么久才出现（点下后白光波浪先从中间散开）；`animated` 为 false 时只淡入。
    func start(delay: CFTimeInterval = 0, animated: Bool = true) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        still = reduceMotion || !animated
        let now = CACurrentMediaTime()
        if reduceMotion {
            // 减弱动态效果：系统转圈，淡入；不建 Metal 画面层
            startToken += 1
            removeCanvas()
            usesSystemSpinner = true
            appearStart = now
            state = .spinning
            systemSpinner.isHidden = false
            systemSpinner.alphaValue = 0
            systemSpinner.startAnimation(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeDuration
                systemSpinner.animator().alphaValue = 1
            }
            updateLink()
            return
        }
        usesSystemSpinner = false
        appearStart = now + (still ? 0 : max(delay, 0))
        lastTick = nil
        wavePhase = 0
        spinPhase = 0
        state = .appearing
        startToken += 1
        let token = startToken
        // 画面层到下一轮主循环再建：点下那一刻面板要把清空列表、白光第一帧放在同一次上屏，
        // 这里再加一块新的 Metal 层并异步出一帧，可能让那一次上屏不同步，面板闪一下。反正光点要过一会儿才出现。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.startToken == token, self.state == .appearing || self.state == .spinning else { return }
            if self.canvas == nil { self.canvas = self.makeCanvas() }
            self.updateDrawableSize()
            self.updateLink()
        }
    }

    /// 结果来了、出了问题或离开建议：变小、缩回中心后消失。返回缩回动画还要多久（秒），
    /// 调用方据此等光点缩下去再让卡片出来；还没露面或不要动画时直接收掉，返回 0。
    @discardableResult
    func finish(animated: Bool = true) -> CFTimeInterval {
        guard state == .appearing || state == .spinning else { return 0 }
        let now = CACurrentMediaTime()
        if usesSystemSpinner {
            guard animated else { hide(); return 0 }
            state = .finishing
            finishStart = now
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Self.fadeDuration
                systemSpinner.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.state == .finishing, self.usesSystemSpinner else { return }
                    self.hide()
                }
            })
            return Self.fadeDuration
        }
        guard animated, canvas != nil, now > appearStart else { hide(); return 0 }
        state = .finishing
        finishStart = now
        updateLink()
        return still ? Self.fadeDuration : Self.finishDuration
    }

    /// 立即收掉（收起面板、关掉建议时）。
    func hide() {
        state = .hidden
        systemSpinner.stopAnimation(nil)
        systemSpinner.isHidden = true
        usesSystemSpinner = false
        removeCanvas()
        updateLink()
    }

    /// 关掉智能建议后调用：释放着色器管线。
    static func releaseResources() { SpinnerRenderer.release() }

    /// 有动画在跑（自检用）。
    var isAnimating: Bool { link != nil || (usesSystemSpinner && !systemSpinner.isHidden) }

    #if DEBUG
    var debugHasCanvas: Bool { canvas != nil }
    var debugUsesSystemSpinner: Bool { usesSystemSpinner && !systemSpinner.isHidden }
    /// 正显示着（光点画面层或系统转圈）。
    var debugIsShowing: Bool { canvas != nil || debugUsesSystemSpinner }
    static var debugRendererLoaded: Bool { SpinnerRenderer.isLoaded }
    #endif

    // MARK: 画面层

    private func makeCanvas() -> CAMetalLayer? {
        guard let renderer = SpinnerRenderer.shared else { return nil }
        let canvas = CAMetalLayer()
        canvas.device = renderer.device
        canvas.isOpaque = false
        canvas.pixelFormat = .bgra8Unorm
        canvas.framebufferOnly = true
        canvas.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.frame = bounds
        layer?.addSublayer(canvas)
        CATransaction.commit()
        return canvas
    }

    private func removeCanvas() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas?.removeFromSuperlayer()
        CATransaction.commit()
        canvas = nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas?.frame = bounds
        CATransaction.commit()
        updateDrawableSize()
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

    private func updateLink() {
        let run = state != .hidden && canvas != nil && window != nil
        if run {
            if link == nil {
                let link = displayLink(target: self, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
            let occluded = window.map { !$0.occlusionState.contains(.visible) } ?? true
            link?.isPaused = occluded && occlusionKnown
            link?.preferredFrameRateRange = still ? CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
                                                  : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 60)
        } else if let link {
            link.invalidate()
            self.link = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if state == .finishing, now - finishStart >= (still ? Self.fadeDuration : Self.finishDuration) {
            hide()
            return
        }
        render(at: now)
    }

    // MARK: 计算每个点

    private static func smooth(_ x: Float) -> Float {
        let k = min(max(x, 0), 1)
        return k * k * (3 - 2 * k)
    }

    /// 这一帧的点：`a` 是中心 x、y（点，原点左上）、半径、不透明度；`b` 是拉长倍数、切向 x、切向 y、柔光强度；
    /// `blur` 是所有点共用的模糊（占半径的比例）。
    private struct Frame {
        var a: [SIMD4<Float>] = []
        var b: [SIMD4<Float>] = []
        var blur: Float = 0
    }

    private func frame(at now: CFTimeInterval) -> Frame {
        let dt = lastTick.map { min(now - $0, 0.1) } ?? 0
        lastTick = now
        let n = Self.count
        let t = Float(now.truncatingRemainder(dividingBy: 3600))   // 漂移用的时间，取余避免浮点精度变差
        var ringK: Float = 1, sizeK: Float = 1, alphaK: Float = 1, flatten: Float = 0, blur: Float = 0, bloomK: Float = 0
        var spinBoost: Double = 0
        switch state {
        case .hidden:
            return Frame()
        case .appearing:
            let since = now - appearStart
            if since < 0 { return Frame() }
            let duration = still ? Self.fadeDuration : Self.appearDuration
            let x = Float(since / duration)
            alphaK = Self.smooth(x)
            if !still {
                blur = 1 - Self.smooth(x)
                ringK = 1 + 0.08 * (1 - Self.smooth(x))
                bloomK = x < 1 ? Self.smooth(x) : 1 - Self.smooth(Float((since - duration) / Self.bloomFall))
            }
            if since > duration + (still ? 0 : Self.bloomFall) { state = .spinning }
        case .spinning:
            break
        case .finishing:
            let duration = still ? Self.fadeDuration : Self.finishDuration
            let x = Float((now - finishStart) / duration)
            if still {
                alphaK = 1 - Self.smooth(x)
            } else {
                flatten = Self.smooth(x / 0.4)                          // 先变成一样小
                sizeK = 1 - 0.55 * Self.smooth(x)
                ringK = 1 - 0.8 * Self.smooth((x - 0.15) / 0.85)        // 再缩回中心
                blur = Self.smooth((x - 0.35) / 0.65)
                alphaK = 1 - Self.smooth((x - 0.45) / 0.55)
                spinBoost = 0.3
            }
        }
        if !still {
            wavePhase += Self.waveSpeed * dt
            spinPhase += (Self.spinSpeed + spinBoost) * dt
        }

        let center = Float(Self.side / 2)
        let head = Float(wavePhase.truncatingRemainder(dividingBy: 1)) * 2 * .pi
        let spin = Float(spinPhase.truncatingRemainder(dividingBy: 1)) * 2 * .pi
        var result = Frame()
        result.blur = blur
        for i in 0..<n {
            let s = Self.seeds[i]
            // 着色器里 y 向下，角度增大就是顺时针
            let base = Float(i) / Float(n) * 2 * .pi - .pi / 2 + spin
            let angle = base + (still ? 0 : Self.wobble * sin(t * (0.8 + s) + s * 20) / Float(n) * .pi)
            var bump: Float = still ? 0.35 : pow(0.5 + 0.5 * cos(base - head), Self.bumpPower)
            bump *= 1 - flatten
            let jitter = still ? 0 : Self.sizeJitter * sin(t * (1.3 + s * 1.7) + s * 31)
            let radius = (Self.smallRadius + (Self.bigRadius - Self.smallRadius) * bump) * (1 + jitter) * sizeK
            let radial = still ? 0 : Self.wobble * Self.ringRadius * 0.5 * sin(t * (1.1 + s) + s * 9)
            let distance = (Self.ringRadius + radial) * ringK
            let glow = Self.glowLight * bump + Self.bloom * bloomK * (0.3 + bump)
            guard radius > 0.01, alphaK > 0.001 else { continue }
            result.a.append(SIMD4(center + cos(angle) * distance, center + sin(angle) * distance, radius, alphaK))
            result.b.append(SIMD4(1 + Self.stretch * bump, -sin(angle), cos(angle), glow))
        }
        return result
    }

    private func render(at now: CFTimeInterval) {
        guard let canvas, let renderer = SpinnerRenderer.shared, !bounds.isEmpty else { return }
        let frame = frame(at: now)
        guard let drawable = canvas.nextDrawable() else { return }
        var u = SpinnerUniforms()
        u.scale = Float(canvas.contentsScale)
        u.glowReach = Self.glowReach
        u.blur = frame.blur
        u.antialias = 0.6 / u.scale
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // 深色：白色、亮度相加；浅色：白点看不见，改成深灰、按透明叠
        u.color = dark ? SIMD4(1, 1, 1, 1) : SIMD4(70 / 255, 70 / 255, 80 / 255, 0)
        u.count = Float(min(frame.a.count, 16))
        withUnsafeMutableBytes(of: &u.dotA) { raw in
            let slots = raw.bindMemory(to: SIMD4<Float>.self)
            for (index, dot) in frame.a.prefix(slots.count).enumerated() { slots[index] = dot }
        }
        withUnsafeMutableBytes(of: &u.dotB) { raw in
            let slots = raw.bindMemory(to: SIMD4<Float>.self)
            for (index, dot) in frame.b.prefix(slots.count).enumerated() { slots[index] = dot }
        }
        renderer.draw(into: drawable, uniforms: &u)
    }
}

private typealias Dots16 = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                            SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
private let noDots: Dots16 = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)

/// 和着色器里的 `SpinnerUniforms` 一一对应。
private struct SpinnerUniforms {
    /// 每个点：x、y（点，原点左上）、半径、不透明度。
    var dotA: Dots16 = noDots
    /// 每个点：拉长倍数、切向 x、切向 y、柔光强度。
    var dotB: Dots16 = noDots
    /// rgb 是颜色；a 为 1 时亮度相加（深色外观），为 0 时按透明叠（浅色外观）。
    var color = SIMD4<Float>()
    var scale: Float = 2
    var glowReach: Float = 1
    var blur: Float = 0
    var antialias: Float = 0.3
    var count: Float = 0
}

/// 转圈动画的渲染管线，全应用共用一份；着色器运行时编译（同软胶球和光效）。
@MainActor
private final class SpinnerRenderer {
    private static var instance: SpinnerRenderer?
    private static var unavailable = false

    static var shared: SpinnerRenderer? {
        if instance == nil, !unavailable {
            instance = SpinnerRenderer()
            unavailable = instance == nil
        }
        return instance
    }

    static var isLoaded: Bool { instance != nil }
    static func release() { instance = nil }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: spinnerShaderSource, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "spinnerVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "spinnerFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    func draw(into drawable: CAMetalDrawable, uniforms: inout SpinnerUniforms) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SpinnerUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

/// 转圈动画的着色器（同网页演示的 WebGL 版）。坐标是点，原点在左上角、y 向下。输出预乘透明。
/// 每个点：沿切向拉长的椭圆距离；本体是边缘只有约 1 像素过渡的实心圆（模糊时过渡加宽），
/// 柔光从 0.6 倍半径到 `glowReach` 倍半径按平方衰减。
private let spinnerShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct SpinnerUniforms {
    float4 dotA[16];
    float4 dotB[16];
    float4 color;
    float scale; float glowReach; float blur; float antialias; float count;
};

struct SpinnerVarying { float4 position [[position]]; };

vertex SpinnerVarying spinnerVertex(uint vid [[vertex_id]]) {
    float2 corner = float2((vid << 1) & 2, vid & 2);
    SpinnerVarying out;
    out.position = float4(corner * 2.0 - 1.0, 0, 1);
    return out;
}

fragment float4 spinnerFragment(SpinnerVarying in [[stage_in]], constant SpinnerUniforms &u [[buffer(0)]]) {
    float2 p = in.position.xy / u.scale;
    float sum = 0.0;      // 深色：亮度相加
    float keep = 1.0;     // 浅色：透过率连乘
    int n = int(u.count);
    for (int i = 0; i < n; i++) {
        float4 a = u.dotA[i], b = u.dotB[i];
        float2 v = p - a.xy;
        float2 t = b.yz, nrm = float2(-t.y, t.x);
        float d = length(float2(dot(v, t) / b.x, dot(v, nrm)));
        float r = a.z;
        float soft = u.antialias + u.blur * r * 0.9;
        float core = a.w * (1.0 - smoothstep(r - soft, r + soft, d));
        float g = clamp(1.0 - (d - r * 0.6) / max(r * u.glowReach - r * 0.6, 0.001), 0.0, 1.0);
        float glow = a.w * b.w * g * g;
        sum += core + glow;
        keep *= (1.0 - min(core, 1.0)) * (1.0 - min(glow, 1.0));
    }
    float alpha = u.color.a > 0.5 ? min(sum, 1.0) : 1.0 - keep;
    return float4(u.color.rgb * alpha, alpha);
}
"""
