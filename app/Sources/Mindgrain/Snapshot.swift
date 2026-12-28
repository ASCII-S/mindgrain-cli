import AppKit

/// 开发时检查界面：把几个阶段各存一张图，然后退出。会真的写入，只能对着测试用的知识库运行。
@MainActor
enum Snapshot {
    static func run(_ d: AppDelegate, to dir: String) async {
        func save(_ name: String, _ w: NSWindow? = nil, after ms: Int = 600) async {
            try? await Task.sleep(for: .milliseconds(ms))
            guard let v = (w ?? d.panel).contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
        func wait(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(100)) } }
        setvbuf(stdout, nil, _IONBF, 0)
        let c = d.capture, r = d.review
        await wait { r.stage == .asking }
        await save("0-收起")
        // 窗口服务器认为各点归谁：黑色区域应归我们，旁边透明处不应挡住别人
        func mine(_ dx: CGFloat, _ dy: CGFloat) -> Bool {
            NSWindow.windowNumber(at: NSPoint(x: d.panel.frame.midX + dx, y: d.panel.frame.maxY - dy), belowWindowWithWindowNumber: 0) == d.panel.windowNumber
        }
        let w = d.nav.closed.width / 2
        func report(_ when: String) {
            print("\(when)：正中 \(mine(0, 15))，左翼 \(mine(20 - w, 15))，右翼 \(mine(w - 20, 15))；透明处 \(mine(0, d.nav.closed.height + 25)) \(mine(w + 30, 15)) \(mine(0, 300)) \(mine(-250, 400))，窗口 \(d.panel.frame)，焦点 \(d.panel.isKeyWindow)")
        }
        report("收起")
        d.hover(true)
        await save("0b-悬停")
        // 在刘海正中按下
        if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: d.panel.frame.width / 2, y: d.panel.frame.height - 15), modifierFlags: [], timestamp: 0, windowNumber: d.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
        try? await Task.sleep(for: .milliseconds(500))
        print("按下正中后展开：\(d.nav.expanded)")
        d.nav.pinned = true
        report("展开")
        d.collapse()
        try? await Task.sleep(for: .milliseconds(150))
        await save("0c-收回中", after: 0)
        try? await Task.sleep(for: .milliseconds(700))
        report("收回后")
        let md = String(ReviewView.markdown("一方要**修改（写入）**数据，`a**b**`，**让 `fork()` 快**。").characters)
        print("加粗：\(md)")
        d.showSettings()
        await wait { d.settings.models["agy"] != nil }
        await save("1-设置", d.settingsWindow)
        d.settingsWindow?.close()

        d.nav.pinned = true
        d.collapse()
        try? await Task.sleep(for: .milliseconds(600))
        d.show(.review)
        await save("1b-展开中", after: 110)
        await wait { r.stage == .asking }
        r.giveUp()
        await wait { r.canLeave }
        await save("2-复习")
        d.edit.open(r.question?.path)
        d.edit.wish = "在简略回答末尾补一句：调用可能超时"
        d.edit.propose()
        await wait { !d.edit.busy }
        await save("3-改笔记")
        d.edit.open(nil)

        d.show(.capture)
        await c.add(text: "Copy-on-write lets fork() share physical pages between parent and child until one of them writes.", image: nil,
                    source: Source(app: "Google Chrome", title: "fork(2)", url: "https://man7.org/linux/man-pages/man2/fork.2.html"))
        c.question = "这是什么意思？为什么要这样做"
        c.ask()
        await wait { c.asked == nil }
        await save("4-提问")
        c.makeDraft()
        await wait { !c.drafting }
        await save("5-起草")
        c.write()
        await wait { c.saved != nil || c.error != nil }
        await save("6-写入")
        NSApp.terminate(nil)
    }
}
