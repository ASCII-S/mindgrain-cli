import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let core = Core(), nav = Nav(), fly = Firefly()
    private(set) lazy var review = Review(core)
    private(set) lazy var capture = Capture(core)
    private(set) lazy var edit = Edit(core)
    private(set) lazy var settings = Settings(core)
    private(set) lazy var notes = Notes(core)
    private(set) lazy var maps = Maps(core)
    /// 底层的刘海条，和叠在上面、只在展开时出现的面板
    private(set) var bar: NotchPanel!
    private(set) var panel: NotchPanel!
    private var host: NotchHost!
    private var panelHost: NotchHost!
    private var hovering: Task<Void, Never>?
    private(set) var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        (bar, panel) = (NotchPanel(), NotchPanel())
        panel.onCancel = { [weak self] in self?.collapse() }
        host = NotchHost(rootView: view(base: true))
        host.hot = { [weak self] in self.map { $0.hot($0.nav.home, in: $0.host.bounds) } }
        host.onHover = { [weak self] in self?.hover($0) }
        bar.contentView = host
        panelHost = NotchHost(rootView: view(base: false))
        panelHost.hot = { [weak self] in
            guard let self, nav.expanded, let r = covered else { return nil }
            return r.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
        }
        panel.contentView = panelHost
        for h in [host!, panelHost!] { h.onMove = { [weak self] in self?.fly.update() } }
        panelHost.onHover = { [weak self] _ in self?.fly.update() }
        fly.zone = { [weak self] in
            guard let self else { return nil }
            if nav.expanded { return covered.map { ($0, self.nav.notch) } }
            guard nav.hover, bar.isVisible else { return nil }
            return (hot(nav.home, in: host.bounds).offsetBy(dx: bar.frame.minX, dy: bar.frame.minY), nav.home)
        }
        bar.onPress = { [weak self] point in
            guard let self else { return false }
            // 有新回答时点到光上也算
            if !nav.unread.isEmpty || hot(nav.home, in: host.bounds).contains(point) { show(nav.target) }
            return true
        }
        // 正在缩回时又点了一下，就重新展开
        panel.onPress = { [weak self] _ in
            guard let self, !nav.expanded else { return false }
            show(nav.target)
            return true
        }
        placeBar()
        bar.orderFrontRegardless()
        edit.renamed = { [weak self] in self?.review.renamed($0, $1, $2) }
        edit.deleted = { [weak self] in self?.review.deleted($0) }
        edit.gradedPath = { [weak self] in self?.review.grade == nil ? nil : self?.review.question?.path }
        review.switched = { [weak self] in
            guard let self else { return }
            edit.open(nil)
            maps.reset(); maps.load()
            (notes.text, notes.hits, notes.searched) = ("", [], false)
            capture.open(nil)
            (capture.saved, capture.wrote, capture.queue) = (nil, nil, [])
            Task { await self.capture.refresh() }
        }
        // 要让出屏幕时收回，例如跳到 Obsidian
        review.leave = { [weak self] in if self?.nav.pinned == false { self?.collapse() } }
        // 点别的软件就收回；只看有没有点击，不读取内容
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.nav.expanded, !self.nav.pinned { self.collapse() } }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.placeBar()
                if self?.nav.expanded == true { self?.placePanel() }
            }
        }
        center.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.review.newDay() }
        }

        mainMenu()
        HotKeys.shared.run = { [weak self] in
            switch $0 { case .review: self?.toggleReview(); case .ask: self?.askSelection(); case .shoot: self?.shoot(); case .add: self?.addSelection(); case .addShot: self?.shoot(adding: true) }
        }
        HotKeys.shared.register()
        // 在提问页按 ⌘V：剪贴板里是图片或文件就加成材料，普通文字照常粘进输入框
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let taken = MainActor.assumeIsolated { () -> Bool in
                guard let self, e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, e.charactersIgnoringModifiers?.lowercased() == "v",
                      e.window === self.panel, self.nav.expanded, self.nav.tab == .capture, let found = Material.paste(.general) else { return false }
                Task { await self.capture.attach(found) }
                return true
            }
            return taken ? nil : e
        }
        // 先取好题并备好 agent，呼出时不用等
        review.appear()
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            Task { await Snapshot.run(self, to: CommandLine.arguments[i + 1]) }
        } else {
            // 第一次使用，直接展开让用户选知识库
            Task { while review.stage == .loading { try? await Task.sleep(for: .milliseconds(200)) }; if review.stage == .setup { show(.review) } }
        }
    }

    func applicationWillTerminate(_ n: Notification) { core.quit() }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { show(nav.target); return false }

    private func view(base: Bool) -> RootView {
        RootView(base: base, fly: fly, nav: nav, edit: edit, review: review, capture: capture, side: capture.side, notes: notes, maps: maps) { [weak self] in
            guard let self else { return }
            switch $0 {
            case .collapse: collapse()
            case .shoot: shoot()
            case .addShot: shoot(adding: true)
            case .settings: showSettings()
            case .quit: NSApp.terminate(nil)
            }
        }
    }

    /// 刘海条的黑色区域
    private func hot(_ notch: CGSize, in b: NSRect) -> NSRect {
        let s = nav.bar(notch)
        return NSRect(x: b.midX - s.width / 2, y: b.maxY - s.height, width: s.width, height: s.height)
    }

    /// 展开后会挡住箭头的只有实体刘海；箭头往右下画，左边多算一点，两边对称
    private var covered: NSRect? {
        guard nav.notch.width > 0 else { return nil }
        let w = nav.notch.width + 20
        return NSRect(x: panel.frame.midX - w / 2, y: panel.frame.maxY - nav.notch.height, width: w, height: nav.notch.height)
    }

    private var homeScreen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first }

    /// 两个窗口大小始终不变，收起和展开只是里面的形状在动；透明的地方点击会直接落到后面的软件。
    private func frame(_ s: NSScreen, _ size: CGSize) -> NSRect {
        NSRect(x: (s.frame.midX - size.width / 2).rounded(), y: s.frame.maxY - size.height, width: size.width, height: size.height)
    }
    /// 刘海条停在有刘海的屏幕。
    private func placeBar() {
        guard let s = homeScreen else { return }
        nav.home = Nav.measure(s)
        bar.setFrame(frame(s, CGSize(width: nav.home.width + 180, height: nav.home.height + 40)), display: true)
        host.track()
    }
    /// 面板出现在鼠标所在的屏幕。
    private func placePanel() {
        guard let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? homeScreen else { return }
        nav.notch = Nav.measure(s)
        panel.setFrame(frame(s, CGSize(width: Nav.open.width + Nav.margin * 2, height: Nav.open.height + Nav.margin)), display: true)
    }

    /// 稍等一下再反应，鼠标只是路过时不打扰。
    func hover(_ on: Bool) {
        hovering?.cancel()
        hovering = Task {
            try? await Task.sleep(for: .milliseconds(on ? 50 : 90))
            guard !Task.isCancelled, !nav.expanded, nav.hover != on else { return }
            if on { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            withAnimation(on ? .spring(duration: 0.28, bounce: 0.35) : .easeOut(duration: 0.18)) { nav.hover = on }
            host.track()
            fly.update()
        }
    }

    func show(_ tab: Tab) {
        nav.tab = tab
        if tab == .review { review.appear() }
        hovering?.cancel()
        nav.seen(tab)
        panel.typing = true
        if panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            return open()
        }
        // 先让面板以收起的样子叠上去，排好版再展开
        placePanel()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        Task {
            try? await Task.sleep(for: .milliseconds(20))
            open()
        }
    }
    private func open() {
        guard !nav.expanded else { return }
        withAnimation(.spring(duration: 0.32, bounce: 0.12)) { (nav.expanded, nav.hover) = (true, false) }
        host.track()
        panelHost.track()
        fly.update()
    }

    func collapse() {
        guard nav.expanded else { return }
        panel.typing = false
        defer { panelHost.track(); fly.update() }
        // 弹簧的尾巴很长，会拖住键盘焦点；这条曲线到点就停
        withAnimation(.timingCurve(0.25, 0.9, 0.3, 1, duration: 0.26), completionCriteria: .removed) { nav.expanded = false } completion: { [weak self] in
            // 完全停稳后撤掉面板，键盘焦点随之还给原来的软件
            MainActor.assumeIsolated { if let self, !self.nav.expanded, !self.panel.typing { self.panel.orderOut(nil) } }
        }
    }

    @objc func toggleReview() { nav.expanded && nav.tab == .review ? collapse() : show(.review) }

    @objc func askSelection() {
        // 第一次用时系统会提示授权“辅助功能”
        guard Selection.allowed else { return }
        let source = Selection.source()
        Task {
            let text = await Selection.text()
            show(.capture)
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { await capture.add(text: text, image: nil, source: source) }
            else { capture.open(nil); capture.notice = "没有取到选中的文字。可以直接问知识库，也可以截图提问。" }
        }
    }

    /// 加进正在聊的提问；没有在聊的，就用它新开一次。
    @objc func addSelection() {
        guard Selection.allowed else { return }
        let source = Selection.source()
        Task {
            // 在访达里选的是文件，取文件内容而不是文件名
            let picked = await Selection.picked()
            show(.capture)
            if picked.isEmpty { capture.notice = "没有取到选中的内容。可以按 \(HotKeys.shared.label(.addShot)) 截图加入，或者复制后在这里按 ⌘V。" }
            else { await capture.attach(picked, source: source) }
        }
    }

    @objc func shoot() { shoot(adding: false) }
    func shoot(adding: Bool) {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { return }
        let source = Selection.source()
        hovering?.cancel()
        (nav.expanded, nav.hover) = (false, false)
        fly.stop()
        panel.typing = false
        panel.orderOut(nil)
        bar.orderOut(nil)
        Task {
            let file = await Selection.screenshot()
            bar.orderFrontRegardless()
            host.track()
            guard let file else { return }
            show(.capture)
            if adding { await capture.attach([Material(image: file)], source: source) }
            else { await capture.add(text: nil, image: file, source: source) }
        }
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(settings: settings, switchVault: { [weak self] path in self?.review.switchVault(path) { Task { await self?.settings.load() } } }, chooseVault: { [weak self] in
                guard let self else { return }
                review.chooseVault { Task { await self.settings.load() } }
            })))
            w.title = "设置"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        collapse()
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func mainMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let i = NSMenuItem(), m = NSMenu(title: title)
            for (t, a, k) in items { let x = NSMenuItem(title: t, action: a, keyEquivalent: k); if a == #selector(showSettings) { x.target = self }; m.addItem(x) }
            i.submenu = m
            main.addItem(i)
        }
        add("Mindgrain", [("设置…", #selector(showSettings), ","), ("隐藏", #selector(NSApplication.hide), "h"), ("退出 Mindgrain", #selector(NSApplication.terminate), "q")])
        add("编辑", [("撤销", Selector(("undo:")), "z"), ("重做", Selector(("redo:")), "Z"), ("剪切", #selector(NSText.cut), "x"), ("复制", #selector(NSText.copy), "c"), ("粘贴", #selector(NSText.paste), "v"), ("全选", #selector(NSText.selectAll), "a"), ("关闭窗口", #selector(NSWindow.performClose), "w")])
        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
