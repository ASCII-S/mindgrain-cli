import AppKit
import SwiftUI

/// 停在刘海位置的窗口。不抢走当前应用的焦点，展开后可以打字。
final class NotchPanel: NSPanel {
    var onCancel: () -> Void = {}
    /// 收起时整块都是按钮，按下就触发；返回 false 表示交给界面自己处理。
    var onPress: () -> Bool = { false }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown, onPress() { return }
        super.sendEvent(e)
    }
    /// 默认会被挤到菜单栏下面。
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
    }
}

/// 收起时自己判断鼠标进出，应用不在前台也灵敏。
final class NotchHost: NSHostingView<RootView> {
    /// 当前可见的黑色区域（左下角为原点）；展开时为 nil
    var hot: () -> NSRect? = { nil }
    var onHover: (Bool) -> Void = { _ in }
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        track()
    }
    func track() {
        if let area { removeTrackingArea(area) }
        area = nil
        guard var r = hot(), let window else { return }
        if isFlipped { r.origin.y = bounds.height - r.maxY }
        var o: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        if r.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { o.insert(.assumeInside) }
        area = NSTrackingArea(rect: r, options: o, owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with e: NSEvent) { e.trackingArea === area ? onHover(true) : super.mouseEntered(with: e) }
    override func mouseExited(with e: NSEvent) { e.trackingArea === area ? onHover(false) : super.mouseExited(with: e) }
}

enum Tab { case review, capture }

@MainActor
final class Nav: ObservableObject {
    @Published var tab = Tab.review
    @Published var expanded = false
    /// 固定后点别处不收回
    @Published var pinned = false
    @Published var hover = false
    /// 收起期间 AI 答完了，还没看
    @Published var unread = false
    /// 当前屏幕的刘海；没有刘海时宽度为 0
    @Published var notch = CGSize(width: 0, height: 24)

    static let wing: CGFloat = 38, open = CGSize(width: 620, height: 520), margin: CGFloat = 30
    static let hint: CGFloat = 30
    var closed: CGSize { CGSize(width: notch.width + Self.wing * 2 + 12, height: notch.height) }
    /// 鼠标移上去时：两边变宽，下面多出一行提示
    var hovered: CGSize { CGSize(width: max(closed.width, 200) + 28, height: closed.height + Self.hint) }
    var visible: CGSize { expanded ? Self.open : hover ? hovered : closed }

    func measure(_ s: NSScreen) {
        let left = s.auxiliaryTopLeftArea?.width ?? 0, right = s.auxiliaryTopRightArea?.width ?? 0
        let has = s.safeAreaInsets.top > 0 && left > 0
        notch = CGSize(width: has ? s.frame.width - left - right : 0, height: has ? s.safeAreaInsets.top : max(24, s.frame.maxY - s.visibleFrame.maxY))
    }
}

/// 上边贴着屏幕、向外圆滑过渡，下边是圆角。
struct NotchShape: Shape {
    var top: CGFloat, bottom: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(top, bottom) }
        set { (top, bottom) = (newValue.first, newValue.second) }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + top, y: r.minY + top), control: CGPoint(x: r.minX + top, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + top, y: r.maxY - bottom))
        p.addQuadCurve(to: CGPoint(x: r.minX + top + bottom, y: r.maxY), control: CGPoint(x: r.minX + top, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - top - bottom, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - top, y: r.maxY - bottom), control: CGPoint(x: r.maxX - top, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - top, y: r.minY + top))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - top, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct RootView: View {
    @ObservedObject var nav: Nav
    @ObservedObject var edit: Edit
    @ObservedObject var review: Review
    @ObservedObject var capture: Capture
    let act: (Action) -> Void
    enum Action { case collapse, shoot, settings, quit }

    private var busy: Bool { review.talking || capture.asked != nil || capture.drafting || edit.busy }

    var body: some View {
        let size = nav.visible
        VStack(spacing: 0) {
            if nav.expanded {
                header.frame(height: nav.notch.height)
                content.transition(.opacity)
            } else {
                wings.frame(height: nav.closed.height)
                if nav.hover {
                    Text(hint).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                        .frame(height: Nav.hint - 6).transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(.black)
        .clipShape(NotchShape(top: nav.expanded ? 12 : 6, bottom: nav.expanded ? 26 : nav.hover ? 18 : 12))
        .shadow(color: .black.opacity(nav.expanded ? 0.45 : nav.hover ? 0.35 : 0), radius: nav.expanded ? 14 : 7, y: nav.expanded ? 6 : 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: busy) { _, now in if !now && !nav.expanded { nav.unread = true } }
    }

    private var hint: String {
        if busy { return "AI 正在想，点击查看" }
        if nav.unread { return "AI 答完了，点击查看" }
        if nav.tab == .capture { return "点击继续提问" }
        if let n = review.remaining, n > 0 { return "点击复习，今天还剩 \(n) 题" }
        return "点击展开"
    }

    private var wings: some View {
        HStack(spacing: 0) {
            Group {
                if busy { ProgressView().controlSize(.small).scaleEffect(0.8) }
                else { Image(systemName: "brain").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(nav.hover ? 1 : 0.8)) }
            }
            .frame(width: Nav.wing)
            Spacer(minLength: nav.notch.width)
            Group {
                if nav.unread { Circle().fill(.green).frame(width: 7, height: 7) }
                else if let n = review.remaining { Text("\(n)").font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.white.opacity(nav.hover ? 1 : 0.8)) }
                else if review.stage == .finished { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.45)) }
            }
            .frame(width: Nav.wing)
        }
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .contextMenu {
            Button("设置…") { act(.settings) }
            Button("退出 Mindgrain") { act(.quit) }
        }
    }

    /// 标签和按钮分在刘海两侧，中间留空。
    private var header: some View {
        HStack(spacing: 4) {
            tab("复习", .review)
            tab("提问", .capture)
            Spacer(minLength: nav.notch.width + 16)
            icon(nav.pinned ? "pin.fill" : "pin", nav.pinned ? "取消固定" : "固定，点别处也不收回") { nav.pinned.toggle() }
            icon("gearshape", "设置") { act(.settings) }
            icon("chevron.up", "收回（Esc）") { act(.collapse) }
        }
        .padding(.horizontal, 28)
    }
    private func tab(_ name: String, _ t: Tab) -> some View {
        let on = nav.tab == t && edit.path == nil
        return Button { edit.open(nil); nav.tab = t } label: {
            Text(name).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(.white.opacity(on ? 1 : 0.55))
                .padding(.horizontal, 10).padding(.vertical, 4).background(.white.opacity(on ? 0.16 : 0), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(edit.busy)
    }
    private func icon(_ name: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: name).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help)
    }

    @ViewBuilder private var content: some View {
        Group {
            if edit.path != nil { EditView(edit: edit) } else {
                switch nav.tab {
                case .review: ReviewView(review: review, editNote: edit.open)
                case .capture: CaptureView(capture: capture, shoot: { act(.shoot) }, openNote: { review.openNote($0) }, undoWrite: { _ = try await capture.core.call("undo_write") })
                }
            }
        }
        .padding(.horizontal, 12)
    }
}
