import AppKit

/// 屏幕布局变化（拔掉外接屏、改分辨率或缩放）后，把已打开的窗口挪回能操作的位置（审查 09）。
@MainActor
enum WindowPlacement {
    /// 窗口至少这么多留在某块屏幕的可用区域里，并且标题栏一带能抓到，才算还能操作。
    static let minimumVisibleFraction: CGFloat = 0.5

    /// 鼠标所在的屏幕，也就是用户正在操作的那块。
    static var pointerScreen: NSScreen {
        var pointer = NSEvent.mouseLocation
        #if DEBUG
        if let debugPointer { pointer = debugPointer }
        #endif
        // 指针顶到屏幕最上沿（点菜单栏时常见）时 y 等于 `frame.maxY`，`contains` 会判成不在屏幕里，`NSMouseInRect` 算在内。
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    #if DEBUG
    /// 自检用：代替真实的鼠标位置。
    static var debugPointer: NSPoint?
    #endif

    /// 记住的窗口（`saved`）要在目标屏幕上打开时放哪：本来就在目标屏上，原样不动；在别的屏幕上，按离那块屏左上角的距离
    /// 换算到目标屏，并整个放进可用区域；原来的屏幕已经不在了，返回 nil，由调用方用默认位置。
    static func moved(_ saved: NSRect, to target: (frame: NSRect, visible: NSRect), screens: [(frame: NSRect, visible: NSRect)]) -> NSRect? {
        guard let source = screens.max(by: { area(saved.intersection($0.frame)) < area(saved.intersection($1.frame)) }),
              area(saved.intersection(source.frame)) > 0 else { return nil }
        if source.frame == target.frame { return saved }
        let shifted = saved.offsetBy(dx: target.visible.minX - source.visible.minX, dy: target.visible.maxY - source.visible.maxY)
        return clamped(shifted, to: target.visible)
    }

    /// 窗口落在哪块屏幕上不够用时，把它整个挪进与它重叠最多的屏幕（没有就主屏）的可用区域，放不下就缩小。
    static func keepOnScreen(_ window: NSWindow) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let frame = window.frame
        let best = screens.max { area(frame.intersection($0.visibleFrame)) < area(frame.intersection($1.visibleFrame)) }
        let target = (best.flatMap { area(frame.intersection($0.visibleFrame)) > 0 ? $0 : nil } ?? NSScreen.main ?? screens[0]).visibleFrame
        guard !isUsable(frame, in: target) else { return }
        window.setFrame(clamped(frame, to: target), display: true)
    }

    static func isUsable(_ frame: NSRect, in visible: NSRect) -> Bool {
        let shown = area(frame.intersection(visible))
        // 顶部 24 点（标题栏或可拖动的上缘）要在屏幕里。
        let top = NSRect(x: frame.minX, y: frame.maxY - 24, width: frame.width, height: 24)
        return shown >= area(frame) * minimumVisibleFraction && area(top.intersection(visible)) >= area(top) * minimumVisibleFraction
    }

    static func clamped(_ frame: NSRect, to visible: NSRect) -> NSRect {
        var result = frame
        result.size.width = min(frame.width, visible.width)
        result.size.height = min(frame.height, visible.height)
        result.origin.x = min(max(frame.minX, visible.minX), visible.maxX - result.width)
        result.origin.y = min(max(frame.minY, visible.minY), visible.maxY - result.height)
        return result
    }

    private static func area(_ rect: NSRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}
