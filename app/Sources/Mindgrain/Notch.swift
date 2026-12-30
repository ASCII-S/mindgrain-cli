import AppKit
import SwiftUI

/// 停在刘海位置的窗口。不抢走当前应用的焦点，展开后可以打字。
final class NotchPanel: NSPanel {
    var onCancel: () -> Void = {}
    /// 收起时整块都是按钮，按下就触发；返回 false 表示交给界面自己处理。
    var onPress: (NSPoint) -> Bool = { _ in false }
    /// 只有展开时才接收键盘输入
    var typing = false
    override var canBecomeKey: Bool { typing }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    /// 应用不在前台时菜单快捷键不一定生效，复制粘贴这几个自己转给正在用的控件。
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: e) { return true }
        guard e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        let action: Selector? = switch e.charactersIgnoringModifiers {
        case "c": #selector(NSText.copy(_:))
        case "x": #selector(NSText.cut(_:))
        case "v": #selector(NSText.paste(_:))
        case "a": #selector(NSText.selectAll(_:))
        default: nil
        }
        return action.map { firstResponder?.tryToPerform($0, with: self) ?? false } ?? false
    }
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown, onPress(e.locationInWindow) { return }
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
        // 系统默认的出现和消失效果会造成闪烁
        animationBehavior = .none
    }
}

/// 收起时自己判断鼠标进出，应用不在前台也灵敏。
final class NotchHost: NSHostingView<RootView> {
    /// 当前可见的黑色区域（左下角为原点）；展开时为 nil
    var hot: () -> NSRect? = { nil }
    var onHover: (Bool) -> Void = { _ in }
    var onMove: () -> Void = {}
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
        var o: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways]
        if r.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { o.insert(.assumeInside) }
        area = NSTrackingArea(rect: r, options: o, owner: self)
        addTrackingArea(area!)
    }
    override func mouseMoved(with e: NSEvent) { onMove(); super.mouseMoved(with: e) }
    override func mouseEntered(with e: NSEvent) { e.trackingArea === area ? onHover(true) : super.mouseEntered(with: e) }
    override func mouseExited(with e: NSEvent) { e.trackingArea === area ? onHover(false) : super.mouseExited(with: e) }
}

enum Tab { case review, capture, notes }

@MainActor
final class Nav: ObservableObject {
    @Published var tab = Tab.review { didSet { if expanded { unread.remove(tab) } } }
    @Published var expanded = false
    /// 固定后点别处不收回
    @Published var pinned = false
    @Published var hover = false
    /// AI 答完了、还没看到的页面
    @Published private(set) var unread: Set<Tab> = []
    /// 最近一次答完的时间；呼吸一阵后停在微光，不一直动
    @Published private(set) var since = Date.distantPast
    @Published private(set) var breathing = false
    private var calming: Task<Void, Never>?

    func arrived(_ t: Tab) {
        guard !expanded || tab != t else { return }
        unread.insert(t)
        (since, breathing) = (.now, true)
        calming?.cancel()
        calming = Task {
            try? await Task.sleep(for: .seconds(Glow.lasts))
            if !Task.isCancelled { breathing = false }
        }
    }
    func seen(_ t: Tab) { unread.remove(t) }
    /// 点刘海时打开哪一页：先去有新回答的
    var target: Tab { unread.contains(tab) ? tab : unread.first ?? tab }

    /// 面板所在屏幕、底层刘海条所在屏幕的刘海；没有刘海时宽度为 0
    @Published var notch = CGSize(width: 0, height: 24)
    @Published var home = CGSize(width: 0, height: 24)

    static let wing: CGFloat = 38, open = CGSize(width: 620, height: 520), margin: CGFloat = 30
    /// 收起时的大小；鼠标移上去时放大一圈
    func bar(_ notch: CGSize) -> CGSize {
        CGSize(width: notch.width + Self.wing * 2 + 12 + (hover ? 32 : 0), height: notch.height + (hover ? 12 : 0))
    }

    static func measure(_ s: NSScreen) -> CGSize {
        let left = s.auxiliaryTopLeftArea?.width ?? 0, right = s.auxiliaryTopRightArea?.width ?? 0
        let has = s.safeAreaInsets.top > 0 && left > 0
        return CGSize(width: has ? s.frame.width - left - right : 0, height: has ? s.safeAreaInsets.top : max(24, s.frame.maxY - s.visibleFrame.maxY))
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

/// 有新回答时，刘海边缘透出和萤火虫同色的光，缓缓呼吸。
struct Glow: View {
    @ObservedObject var nav: Nav
    let bottom: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still
    private static let period = 2.8
    /// 停在呼吸的正中，和之后不动的亮度接得上
    static let lasts = period * 21.25

    var body: some View {
        let on = !nav.unread.isEmpty && !nav.expanded
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !on || still || !nav.breathing)) { t in
            let s = t.date.timeIntervalSince(nav.since)
            let level = still || !nav.breathing ? 0.65 : 0.3 + 0.35 * (1 - cos(s / Self.period * 2 * .pi))
            ZStack {
                // 外圈颜色深一些，浅色背景上也看得见
                NotchShape(top: 6, bottom: bottom).fill(Color(red: 0.55, green: 0.85, blue: 0.1)).blur(radius: 6).offset(y: 3)
                NotchShape(top: 6, bottom: bottom).stroke(Color.firefly, lineWidth: 3).blur(radius: 1.5)
            }
            .opacity(on ? level : 0)
        }
        .transaction { $0.animation = nil }
        .allowsHitTesting(false)
    }
}

/// 同一个界面用在两个窗口里：底层的刘海条一直在、从不展开；面板叠在上面负责展开。
/// 面板缩回后和底层完全重合，这时撤掉它就看不出变化。
struct RootView: View {
    let base: Bool
    let fly: Firefly
    @ObservedObject var nav: Nav
    @ObservedObject var edit: Edit
    @ObservedObject var review: Review
    @ObservedObject var capture: Capture
    @ObservedObject var side: Side
    let notes: Notes
    let maps: Maps
    let act: (Action) -> Void
    enum Action { case collapse, shoot, addShot, settings, quit }

    private var busy: Bool { review.talking || capture.asked != nil || capture.drafting || edit.busy || !side.drafting.isEmpty }

    private var expanded: Bool { nav.expanded && !base }
    private var notch: CGSize { base ? nav.home : nav.notch }

    var body: some View {
        let size = expanded ? Nav.open : nav.bar(notch)
        ZStack(alignment: .top) {
            if expanded {
                VStack(spacing: 0) {
                    header.frame(height: notch.height)
                    content
                }
                .transition(.opacity)
            }
            // 图标和计数一直在原位，展开时不动
            wings.frame(width: expanded ? notch.width + Nav.wing * 2 + 12 : size.width, height: expanded ? notch.height : size.height)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .overlay { FireflyView(fly: fly, on: base != nav.expanded) }
        .background(.black)
        .clipShape(NotchShape(top: expanded ? 12 : 6, bottom: expanded ? 26 : nav.hover ? 18 : 12))
        .shadow(color: .black.opacity(expanded ? 0.45 : nav.hover ? 0.35 : 0), radius: expanded ? 14 : 7, y: expanded ? 6 : 3)
        .background { if base { Glow(nav: nav, bottom: nav.hover ? 18 : 12) } }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: review.talking) { _, now in if base && !now { nav.arrived(.review) } }
        .onChange(of: capture.asked != nil || capture.drafting) { _, now in if base && !now { nav.arrived(.capture) } }
        .onChange(of: side.drafting.isEmpty) { _, now in if base && now { nav.arrived(.capture) } }
        .onChange(of: edit.busy) { _, now in if base && !now { nav.arrived(nav.tab) } }
    }

    private var wings: some View {
        HStack(spacing: 0) {
            Group {
                if busy { ProgressView().controlSize(.small).scaleEffect(0.8) }
                else { Image(systemName: "brain").font(.system(size: 13, weight: .medium)).scaleEffect(nav.hover ? 1.2 : 1).foregroundStyle(.white.opacity(nav.hover ? 1 : 0.8)) }
            }
            .overlay(alignment: .topTrailing) { if !nav.unread.isEmpty { Circle().fill(Color.firefly).frame(width: 5, height: 5).offset(x: 4, y: -1) } }
            .frame(width: Nav.wing)
            Spacer(minLength: notch.width)
            Group {
                if let n = review.remaining { Text("\(n)").font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().scaleEffect(nav.hover ? 1.2 : 1).foregroundStyle(.white.opacity(nav.hover ? 1 : 0.8)) }
                else if review.stage == .finished && review.summary["no_questions"] == nil { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.45)) }
            }
            .frame(width: Nav.wing)
        }
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture { if expanded { act(.collapse) } }
        .contextMenu {
            Button("设置…") { act(.settings) }
            Button("退出 Mindgrain") { act(.quit) }
        }
    }

    /// 标签和按钮分在刘海两侧，中间留空。
    private var header: some View {
        HStack(spacing: 2) {
            tab("复习", .review)
            tab("提问", .capture)
            tab("笔记", .notes)
            Spacer(minLength: notch.width + Nav.wing * 2 + 12)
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
                .padding(.horizontal, 8).padding(.vertical, 4).background(.white.opacity(on ? 0.16 : 0), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(edit.busy)
    }
    private func icon(_ name: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: name).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help)
    }

    @ViewBuilder private var content: some View {
        Group {
            if edit.path != nil { EditView(edit: edit) { edit.open(nil); nav.tab = .review; review.ungrade() } } else {
                switch nav.tab {
                case .review: ReviewView(review: review, editNote: { edit.open($0) })
                case .notes: NotesView(notes: notes, maps: maps, editable: !review.external, open: { review.openNote($0) }, manage: { edit.open($0, $1) }, ask: { nav.tab = .capture; capture.askVault($0) })
                case .capture: CaptureView(capture: capture, side: capture.side, shoot: { act(.shoot) }, addShot: { act(.addShot) }, openNote: { review.openNote($0) }, undoWrite: { _ = try await capture.core.call("undo_write") })
                }
            }
        }
        .padding(.horizontal, 12)
    }
}
