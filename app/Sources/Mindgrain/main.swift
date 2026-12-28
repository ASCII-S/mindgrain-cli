import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// 不抢走当前应用的焦点，但可以打字。
final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let review = Review()
    private var panel: Panel!
    private var status: NSStatusItem!
    private var hotKey: EventHotKeyRef?
    private let login = NSMenuItem(title: "开机时启动", action: #selector(toggleLogin), keyEquivalent: "")

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400),
                      styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Mindgrain"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: ReviewView(review: review))
        panel.center()
        panel.setFrameAutosaveName("review")

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "brain", accessibilityDescription: "Mindgrain")
        let menu = NSMenu()
        menu.delegate = self
        let open = NSMenuItem(title: "复习", action: #selector(toggle), keyEquivalent: "r")
        open.keyEquivalentModifierMask = [.control, .option]
        for i in [open, NSMenuItem(title: "更换知识库…", action: #selector(changeVault), keyEquivalent: ""), login] { i.target = self; menu.addItem(i) }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出", action: #selector(NSApplication.terminate), keyEquivalent: ""))
        status.menu = menu

        editMenu()
        registerHotKey()
        // 先取好题并备好 agent，呼出时不用等
        review.appear()
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            Task { await snapshot(to: CommandLine.arguments[i + 1]) }
        }
    }

    func applicationWillTerminate(_ n: Notification) { review.core.quit() }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { show(); return false }

    @objc func toggle() { panel.isKeyWindow ? panel.orderOut(nil) : show() }
    private func show() {
        review.appear()
        panel.makeKeyAndOrderFront(nil)
    }
    @objc private func changeVault() { show(); NSApp.activate(); review.chooseVault() }

    func menuWillOpen(_ m: NSMenu) { login.state = SMAppService.mainApp.status == .enabled ? .on : .off }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSApp.activate(); NSAlert(error: error).runModal() }
    }

    /// 菜单栏应用没有主菜单，要自己加上才能用复制粘贴的快捷键。
    private func editMenu() {
        let main = NSMenu(), item = NSMenuItem(), edit = NSMenu(title: "编辑")
        for (t, a, k) in [("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"), ("关闭", "performClose:", "w")] {
            edit.addItem(NSMenuItem(title: t, action: Selector((a)), keyEquivalent: k))
        }
        item.submenu = edit
        main.addItem(item)
        NSApp.mainMenu = main
    }

    /// 全局快捷键 ⌃⌥R。用系统自带接口，不需要辅助功能权限。
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            Task { @MainActor in (NSApp.delegate as? AppDelegate)?.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4D47_524E), id: 1)
        let r = RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
        if r != noErr { NSLog("快捷键 ⌃⌥R 注册失败：%d", r) }
    }

    /// 开发时检查界面：把几个阶段各存一张图，然后退出。会真的记录进度，只能对着测试用的知识库运行。
    private func snapshot(to dir: String) async {
        show()
        func save(_ name: String) async {
            try? await Task.sleep(for: .milliseconds(400))
            guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
        func wait(_ done: () -> Bool) async { for _ in 0..<250 where !done() { try? await Task.sleep(for: .milliseconds(100)) } }
        await wait { review.stage != .loading }
        await save("1-提问")
        review.answer = "记不太清了，大概和性能有关"
        review.submit()
        await save("2-评判中")
        await wait { !review.talking }
        await wait { review.canLeave }
        await save("3-反馈")
        review.followUp = "就是像调用本地函数那样调用别的机器上的函数，底层的网络和编码由框架处理"
        review.ask()
        await save("3b-复述中")
        await wait { review.canLeave }
        await save("3c-复述后")
        for _ in 0..<30 where review.stage != .finished {
            if review.stage == .asking { review.set(.right); await wait { review.stage == .answered } }
            await review.load()
        }
        await save("4-做完")
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
