import AppKit
import SwiftUI

/// 鼠标移进刘海会被挡住一截，这时藏起箭头，换成一团跟着走的光。
@MainActor
final class Firefly: ObservableObject {
    /// 光的位置：离刘海正中的横向距离、离屏幕顶边的距离；nil 表示不显示
    @Published private(set) var spot: CGPoint?
    /// 会挡住箭头的区域，和其中实体刘海的大小；都用屏幕坐标
    var zone: () -> (area: NSRect, notch: CGSize)? = { nil }
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    private var watch: Timer?

    /// 应用平时不在前台，要打开这个系统内部开关才能藏箭头。没有它就保持普通箭头。
    private static let allowed: Bool = {
        typealias Connection = @convention(c) () -> Int32
        typealias Set = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let all = UnsafeMutableRawPointer(bitPattern: -2)
        guard let a = dlsym(all, "_CGSDefaultConnection"), let b = dlsym(all, "CGSSetConnectionProperty") else { return false }
        let me = unsafeBitCast(a, to: Connection.self)()
        return unsafeBitCast(b, to: Set.self)(me, me, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }()

    func update() {
        let p = pointer()
        guard Self.allowed, let z = zone(), z.area.contains(p) || z.area.insetBy(dx: 0, dy: -1).contains(p) else { return stop() }
        var s = CGPoint(x: p.x - z.area.midX, y: z.area.maxY - p.y)
        // 实体刘海里没有像素，光改走它的下沿
        if abs(s.x) < z.notch.width / 2 + 4 { s.y = max(s.y, z.notch.height + 4) }
        if s != spot { spot = s }
        guard watch == nil else { return }
        NSCursor.hide()
        // 万一漏掉离开的通知，也要尽快把箭头还回来
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        RunLoop.main.add(t, forMode: .common)
        watch = t
    }
    func stop() {
        guard let t = watch else { return }
        t.invalidate()
        (watch, spot) = (nil, nil)
        NSCursor.unhide()
    }
}

struct FireflyView: View {
    @ObservedObject var fly: Firefly
    /// 两层窗口里只有当前用的那层画光
    let on: Bool
    private static let tint = Color(red: 0.86, green: 1, blue: 0.5)

    var body: some View {
        GeometryReader { g in
            if on, let s = fly.spot {
                ZStack {
                    Circle().fill(RadialGradient(colors: [Self.tint.opacity(0.55), Self.tint.opacity(0.16), .clear], center: .center, startRadius: 0, endRadius: 26)).frame(width: 52, height: 52)
                        .phaseAnimator([0.7, 1.0]) { v, k in v.opacity(k).scaleEffect(k) } animation: { _ in .easeInOut(duration: 0.9) }
                    Circle().fill(Self.tint).frame(width: 5, height: 5).blur(radius: 1.2)
                }
                .position(x: g.size.width / 2 + s.x, y: s.y)
                .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.8), value: s)
                .transition(.opacity.animation(.easeOut(duration: 0.15)))
            }
        }
        .allowsHitTesting(false)
    }
}
