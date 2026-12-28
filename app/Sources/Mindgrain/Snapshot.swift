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
        let c = d.capture, r = d.review
        await wait { r.stage == .asking }
        await save("0-收起")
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
