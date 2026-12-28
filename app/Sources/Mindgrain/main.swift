import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 不抢走当前应用的焦点，但可以打字。
final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

enum Tab { case review, capture }
@MainActor final class Nav: ObservableObject { @Published var tab = Tab.review }

struct RootView: View {
    @ObservedObject var nav: Nav
    @ObservedObject var edit: Edit
    let review: Review, capture: Capture
    let shoot: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if edit.path != nil { EditView(edit: edit) } else {
                Picker("", selection: $nav.tab) { Text("复习").tag(Tab.review); Text("提问").tag(Tab.capture) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.top, 6)
                switch nav.tab {
                case .review: ReviewView(review: review, editNote: edit.open)
                case .capture: CaptureView(capture: capture, shoot: shoot, openNote: { review.openNote($0) }, undoWrite: { _ = try await capture.core.call("undo_write") })
                }
            }
        }
        .frame(minWidth: 500, minHeight: 400)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let core = Core(), nav = Nav()
    private(set) lazy var review = Review(core)
    private(set) lazy var capture = Capture(core)
    private(set) lazy var edit = Edit(core)
    private(set) lazy var settings = Settings(core)
    private(set) var panel: Panel!
    private(set) var settingsWindow: NSWindow?
    private var status: NSStatusItem!
    private var hotKeys: [EventHotKeyRef?] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 580, height: 480),
                      styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Mindgrain"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: RootView(nav: nav, edit: edit, review: review, capture: capture, shoot: { [weak self] in self?.shoot() }))
        panel.center()
        panel.setFrameAutosaveName("main")

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "brain", accessibilityDescription: "Mindgrain")
        let menu = NSMenu()
        for (title, action, key) in [("复习", #selector(toggleReview), "r"), ("对选中的文字提问", #selector(askSelection), "q"), ("截图提问", #selector(shoot), "s"), ("待整理", #selector(showInbox), "")] {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = [.control, .option]
            i.target = self
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let s = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        s.target = self
        menu.addItem(s)
        menu.addItem(NSMenuItem(title: "退出 Mindgrain", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        status.menu = menu

        mainMenu()
        registerHotKeys()
        // 先取好题并备好 agent，呼出时不用等
        review.appear()
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            Task { await Snapshot.run(self, to: CommandLine.arguments[i + 1]) }
        } else if !CommandLine.arguments.contains("--hidden") && NSApp.isActive { show(.review) }
    }

    func applicationWillTerminate(_ n: Notification) { core.quit() }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { show(nav.tab); return false }

    func show(_ tab: Tab) {
        nav.tab = tab
        if tab == .review { review.appear() }
        panel.makeKeyAndOrderFront(nil)
    }
    @objc func toggleReview() { panel.isKeyWindow && nav.tab == .review ? panel.orderOut(nil) : show(.review) }
    @objc private func showInbox() { capture.open(nil); show(.capture) }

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
        let source = Selection.source(), visible = panel.isVisible
        panel.orderOut(nil)
        Task {
            guard let file = await Selection.screenshot() else { if visible { show(nav.tab) }; return }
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
app.setActivationPolicy(.regular)
app.run()
