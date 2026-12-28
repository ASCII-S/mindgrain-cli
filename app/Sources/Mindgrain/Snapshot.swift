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
        // 后面可以写 review 或 ask，只检查一部分，两部分能同时跑
        let parts = CommandLine.arguments.drop { $0 != "--snapshot" }.dropFirst(2)
        if parts.isEmpty || parts.contains("review") { await reviewing() }
        if parts.isEmpty || parts.contains("ask") { await asking() }
        NSApp.terminate(nil)

        func reviewing() async {
            await wait { r.stage == .asking }
            await save("0-收起", d.bar)
            // 窗口服务器认为各点归谁：黑色区域应归我们，旁边透明处不应挡住别人
            func mine(_ dx: CGFloat, _ dy: CGFloat) -> Bool {
                let n = NSWindow.windowNumber(at: NSPoint(x: d.bar.frame.midX + dx, y: d.bar.frame.maxY - dy), belowWindowWithWindowNumber: 0)
                return n == d.bar.windowNumber || n == d.panel.windowNumber
            }
            /// 顶部那一块画出来的像素
            func pixels(_ w: NSWindow) -> [NSColor?] {
                guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return [] }
                v.cacheDisplay(in: v.bounds, to: rep)
                let k = CGFloat(rep.pixelsWide) / v.bounds.width
                return stride(from: CGFloat(-160), to: 160, by: 1).flatMap { x in stride(from: CGFloat(0), to: 50, by: 1).map { y in rep.colorAt(x: Int((v.bounds.midX + x) * k), y: Int(y * k)) } }
            }
            let half = d.nav.bar(d.nav.home).width / 2
            func report(_ when: String) {
                print("\(when)：正中 \(mine(0, 15))，左翼 \(mine(20 - half, 15))，右翼 \(mine(half - 20, 15))；透明处 \(mine(0, 65)) \(mine(half + 30, 15)) \(mine(0, 300))，面板在 \(d.panel.isVisible)，焦点 \(d.panel.isKeyWindow)")
            }
            report("收起")
            d.hover(true)
            await save("0b-悬停", d.bar)
            if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: d.bar.frame.width / 2, y: d.bar.frame.height - 15), modifierFlags: [], timestamp: 0, windowNumber: d.bar.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            try? await Task.sleep(for: .milliseconds(600))
            d.nav.pinned = true
            report("展开")
            // 按 Esc 收回：撤掉面板那一刻，两层应当一模一样
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: d.panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { NSApp.postEvent(e, atStart: false) }
            let start = Date.now
            while d.panel.isVisible && start.timeIntervalSinceNow > -3 {
                try? await Task.sleep(for: .milliseconds(4))
            }
            let used = Int(-start.timeIntervalSinceNow * 1000), last = pixels(d.panel), below = pixels(d.bar)
            print("Esc 收回用时 \(used) 毫秒，两层不同的点 \(zip(last, below).filter { $0 != $1 }.count)/\(last.count)")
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
            d.edit.preview()
            await wait { !d.edit.busy }
            await save("3-改笔记")
            // 改题目：起名、预览、写入、评判不算
            let old = r.question?.path ?? ""
            d.edit.set(.title)
            await save("3a-起名中", after: 300)
            let began = Date.now
            await wait { !d.edit.suggesting }
            print("起名用时 \(Int(-began.timeIntervalSinceNow * 1000)) 毫秒：\(d.edit.titles)")
            await save("3a2-起好名")
            d.edit.title = d.edit.titles.first ?? "新题目"
            d.edit.preview()
            await wait { !d.edit.busy }
            await save("3b-改题目")
            d.edit.write()
            await wait { !d.edit.busy }
            await save("3c-已改名")
            print("改名：\(old) → \(r.question?.path ?? "")，题目：\(r.question?.text ?? "")")
            d.edit.open(nil)
            r.ungrade()
            try? await Task.sleep(for: .milliseconds(200))
            await wait { r.stage == .asking }
            print("评判不算后重新出题：\(r.question?.text ?? "")")
            d.show(.notes)
            d.notes.text = "inode"
            await save("3d-搜索", after: 900)
            if let h = d.notes.hits.first { d.edit.open(h.id, .delete) }
            await wait { !d.edit.busy }
            await save("3e-删除")
            d.edit.open(nil)
        }
        func asking() async {
            await wait { r.stage == .asking }
            d.nav.pinned = true
            // 问知识库：找笔记、回答、出处，再接着问
            d.show(.capture)
            await save("7-提问首页")
            c.askVault("inode 里存了什么？文件名在里面吗")
            await save("7a-找笔记", after: 900)
            await wait { c.asked == nil }
            await save("7b-知识库回答")
            if let v = c.current { print("可点的编号：\(CaptureView.linked(ReviewView.markdown(v.talk.last?.text ?? ""), v.notes?.count ?? 0).runs.compactMap(\.link))") }
            print("引用：\(c.current?.talk.last?.cited ?? [])，\(c.current?.notes ?? [])")
            c.question = "那硬链接呢"
            c.ask()
            await wait { c.asked == nil }
            await save("7c-接着问")
            // 从知识库的回答沉淀，编号应变成笔记链接
            c.makeDraft()
            await wait { !c.drafting && !c.attaching }
            await save("7d-沉淀")
            print("草稿里的链接：\(c.body.matches(of: #/\[\[.+?\]\]/#).map { String($0.output) })，错误：\(c.error ?? "无")")
            c.open(nil)
            await c.refresh()
            await save("7e-待整理")

            await c.add(text: "Copy-on-write lets fork() share physical pages between parent and child until one of them writes.", image: nil,
                        source: Source(app: "Google Chrome", title: "fork(2)", url: "https://man7.org/linux/man-pages/man2/fork.2.html"))
            c.question = "这是什么意思？为什么要这样做"
            c.ask()
            await wait { c.asked == nil }
            await save("4-提问")
            c.makeDraft()
            await wait { !c.drafting && !c.attaching }
            await save("5-起草")
            c.write()
            await wait { c.saved != nil || c.error != nil }
            await save("6-写入")
        }
    }
}
