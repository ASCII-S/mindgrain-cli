import AppKit
import SwiftUI

/// 鼠标移进刘海会被挡住一截，这时藏起箭头，换成一团跟着走的光。
@MainActor
final class Firefly: ObservableObject {
    /// 光的位置：离刘海正中的横向距离、离屏幕顶边的距离；nil 表示不显示
    @Published private(set) var spot: CGPoint?
    /// 钻进实体刘海有多深，0 到 1
    private(set) var depth: CGFloat = 0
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
        let s = CGPoint(x: p.x - z.area.midX, y: z.area.maxY - p.y)
        // 实体刘海里没有像素，光点进去自然就看不见了；越深光晕越大，从边缘透出来
        depth = min(1, max(0, min(z.notch.width / 2 - abs(s.x), z.notch.height - s.y)) / 24)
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
    private static let tint = Color.firefly

    var body: some View {
        GeometryReader { g in
            if on, let s = fly.spot {
                let r = 26 + 30 * fly.depth
                // 呼吸只按时间算亮度。不能用动画，否则位置也会被拖慢，不跟手
                TimelineView(.animation(minimumInterval: 1 / 30)) { t in
                    let breath = 0.9 + 0.1 * sin(t.date.timeIntervalSinceReferenceDate * 3.5)
                    ZStack {
                        Circle().fill(RadialGradient(colors: [Self.tint.opacity(0.55), Self.tint.opacity(0.16 + 0.16 * fly.depth), .clear], center: .center, startRadius: 0, endRadius: r))
                            .frame(width: r * 2, height: r * 2).opacity(breath)
                        Circle().fill(Self.tint).frame(width: 5, height: 5).blur(radius: 1.2)
                    }
                }
                .position(x: g.size.width / 2 + s.x, y: s.y)
                .transaction { $0.animation = nil }
            }
        }
        .allowsHitTesting(false)
    }
}

extension Color { static let firefly = Color(red: 0.86, green: 1, blue: 0.5) }
