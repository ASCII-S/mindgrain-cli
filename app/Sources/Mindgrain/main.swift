import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let core = Core(), nav = Nav()
    private(set) lazy var review = Review(core)
    private(set) lazy var capture = Capture(core)
    private(set) lazy var edit = Edit(core)
    private(set) lazy var settings = Settings(core)
    private(set) var panel: NotchPanel!
    private var host: NotchHost!
    private var hovering: Task<Void, Never>?
    private(set) var settingsWindow: NSWindow?
    private var hotKeys: [EventHotKeyRef?] = []
    private var opening = false

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = NotchPanel()
        panel.onCancel = { [weak self] in self?.collapse() }
        host = NotchHost(rootView: RootView(nav: nav, edit: edit, review: review, capture: capture) { [weak self] in
            guard let self else { return }
            switch $0 {
            case .collapse: collapse()
            case .shoot: shoot()
            case .settings: showSettings()
            case .quit: NSApp.terminate(nil)
            }
        })
        host.hot = { [weak self] in
            guard let self, !nav.expanded, !opening else { return nil }
            let s = nav.visible, b = host.bounds
            return NSRect(x: b.midX - s.width / 2, y: b.maxY - s.height, width: s.width, height: s.height)
        }
        host.onHover = { [weak self] in self?.hover($0) }
        panel.onPress = { [weak self] point in
            guard let self, !nav.expanded else { return false }
            if host.hot()?.contains(point) == true { show(nav.tab) }
            return true
        }
        panel.contentView = host
        place(expanded: false)
        panel.orderFrontRegardless()
        // 要让出屏幕时收回，例如跳到 Obsidian
        review.leave = { [weak self] in if self?.nav.pinned == false { self?.collapse() } }
        // 点别的软件就收回；只看有没有点击，不读取内容
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.nav.expanded, !self.nav.pinned { self.collapse() } }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.place(expanded: self.nav.expanded) } }
        }
        center.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.review.newDay() }
        }

        mainMenu()
        registerHotKeys()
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
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { show(nav.tab); return false }

    /// 收起时停在有刘海的屏幕；展开时出现在鼠标所在的屏幕。
    /// 窗口大小始终不变，收起和展开只是里面的形状在动，所以不会闪；透明的地方点击会直接落到后面的软件。
    /// 返回窗口有没有移动。
    @discardableResult
    private func place(expanded: Bool) -> Bool {
        let all = NSScreen.screens
        let home = all.first { $0.safeAreaInsets.top > 0 } ?? all.first
        guard let s = expanded ? all.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? home : home else { return false }
        nav.measure(s)
        let size = CGSize(width: Nav.open.width + Nav.margin * 2, height: Nav.open.height + Nav.margin)
        let frame = NSRect(x: (s.frame.midX - size.width / 2).rounded(), y: s.frame.maxY - size.height, width: size.width, height: size.height)
        guard panel.frame != frame else { return false }
        panel.setFrame(frame, display: true)
        return true
    }

    /// 稍等一下再反应，鼠标只是路过时不打扰。
    func hover(_ on: Bool) {
        hovering?.cancel()
        hovering = Task {
            try? await Task.sleep(for: .milliseconds(on ? 50 : 90))
            guard !Task.isCancelled, !nav.expanded, !opening, nav.hover != on else { return }
            if on { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            withAnimation(on ? .spring(duration: 0.28, bounce: 0.35) : .easeOut(duration: 0.18)) { nav.hover = on }
            host.track()
        }
    }

    func show(_ tab: Tab) {
        nav.tab = tab
        if tab == .review { review.appear() }
        hovering?.cancel()
        nav.unread = false
        let moved = !nav.expanded && !opening && place(expanded: true)
        panel.typing = true
        panel.makeKeyAndOrderFront(nil)
        guard !nav.expanded, !opening else { return }
        guard moved else { return open() }
        // 换了屏幕，等窗口排好版再动，才会从正中展开
        opening = true
        Task {
            panel.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
            opening = false
            open()
        }
    }
    private func open() {
        withAnimation(.spring(duration: 0.32, bounce: 0.12)) { (nav.expanded, nav.hover) = (true, false) }
        host.track()
    }

    func collapse() {
        guard nav.expanded else { return }
        panel.typing = false
        withAnimation(.spring(duration: 0.3, bounce: 0)) { nav.expanded = false }
        host.track()
        Task {
            try? await Task.sleep(for: .milliseconds(340))
            guard !nav.expanded, !opening else { return }
            // 点别处收回时，键盘焦点已经在别处；按 Esc 或箭头收回时才需要还回去
            if panel.isKeyWindow { giveBackFocus() }
            if place(expanded: false) { host.track() }
        }
    }

    /// 只有让窗口离开一下，系统才会把键盘焦点还给原来的软件。这一瞬间用一张同样的图垫着，看不出变化。
    private func giveBackFocus() {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return panel.orderOut(nil) }
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(rep)
        let cover = NSPanel(contentRect: panel.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        cover.level = panel.level
        cover.collectionBehavior = panel.collectionBehavior
        cover.backgroundColor = .clear
        cover.isOpaque = false
        cover.hasShadow = false
        cover.ignoresMouseEvents = true
        cover.isReleasedWhenClosed = false
        cover.contentView = NSImageView(image: image)
        cover.setFrame(panel.frame, display: true)
        cover.orderFrontRegardless()
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            if !nav.expanded { panel.orderOut(nil) }
            panel.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(80))
            cover.orderOut(nil)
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
            else { capture.open(nil); capture.error = "没有取到选中的文字，可以试试截图提问" }
        }
    }

    @objc func shoot() {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { return }
        let source = Selection.source()
        hovering?.cancel()
        (nav.expanded, nav.hover) = (false, false)
        panel.typing = false
        panel.orderOut(nil)
        place(expanded: false)
        Task {
            let file = await Selection.screenshot()
            panel.orderFrontRegardless()
            host.track()
            guard let file else { return }
            show(.capture)
            await capture.add(text: nil, image: file, source: source)
        }
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(settings: settings, chooseVault: { [weak self] in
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

    /// 全局快捷键 ⌃⌥R、⌃⌥Q、⌃⌥S。
    private func registerHotKeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let key = id.id
            Task { @MainActor in
                let d = NSApp.delegate as? AppDelegate
                switch key { case 1: d?.toggleReview(); case 2: d?.askSelection(); default: d?.shoot() }
            }
            return noErr
        }, 1, &spec, nil, nil)
        for (n, key) in [kVK_ANSI_R, kVK_ANSI_Q, kVK_ANSI_S].enumerated() {
            var ref: EventHotKeyRef?
            let r = RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x4D47_524E), id: UInt32(n + 1)), GetApplicationEventTarget(), 0, &ref)
            if r != noErr { NSLog("第 %d 个快捷键注册失败：%d", n + 1, r) }
            hotKeys.append(ref)
        }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
