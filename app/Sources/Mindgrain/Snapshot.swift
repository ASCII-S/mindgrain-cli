import AppKit
import Carbon.HIToolbox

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
        if parts.isEmpty || parts.contains("notch") { await notch() }
        if parts.isEmpty || parts.contains("wait") { await waiting() }
        if parts.contains("calm") { await calming() }
        if parts.isEmpty || parts.contains("map") { await mapping() }
        if parts.contains("topic") { await topics() }
        if parts.contains("chat") { await chatting() }
        if parts.contains("extra") { await adding() }
        if let i = parts.firstIndex(of: "page"), parts.count > 1, let pid = Int32(parts[i + 1]) { await page(pid) }
        if parts.isEmpty || parts.contains("side") { await sideways() }
        if parts.isEmpty || parts.contains("keys") { await hotkeys() }
        if parts.isEmpty || parts.contains("copy") { await formats() }
        if parts.isEmpty || parts.contains("ask") { await asking() }
        NSApp.terminate(nil)

        func links(_ s: NSAttributedString) -> [String] {
            var out: [String] = []
            s.enumerateAttribute(.link, in: NSRange(location: 0, length: s.length)) { v, _, _ in if let v { out.append("\(v)") } }
            return out
        }
        func texts(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(texts) }
        func copying() async {
            guard let v = texts(d.panel.contentView!).first(where: { !$0.isEditable && $0.string.contains("核心结论") }) else { return print("复制：没找到文字") }
            let board = NSPasteboard.general, count = board.changeCount
            // 先记住剪贴板，检查完还原
            let old = (board.pasteboardItems ?? []).map { i in let n = NSPasteboardItem(); for t in i.types { if let x = i.data(forType: t) { n.setData(x, forType: t) } }; return n }
            func mouse(_ t: NSEvent.EventType, _ p: NSPoint) {
                if let e = NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: d.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            for key in [true, false] {
                if key {
                    // 平时的状态：别的软件在前台，只有面板能打字
                    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
                    try? await Task.sleep(for: .milliseconds(500))
                    d.panel.makeKeyAndOrderFront(nil)
                } else { d.showSettings(); d.show(.review); d.settingsWindow?.makeKeyAndOrderFront(nil); try? await Task.sleep(for: .milliseconds(500)) }
                v.setSelectedRange(NSRange(location: 0, length: 0))
                try? await Task.sleep(for: .milliseconds(200))
                let before = d.panel.isKeyWindow, top = v.visibleRect.minY
                mouse(.leftMouseDown, NSPoint(x: 1, y: 8)); mouse(.leftMouseDragged, NSPoint(x: 120, y: 32)); mouse(.leftMouseUp, NSPoint(x: 120, y: 32))
                try? await Task.sleep(for: .milliseconds(400))
                print("拖选（之前有焦点 \(before)，之后 \(d.panel.isKeyWindow)；滚动位置 \(top) → \(v.visibleRect.minY)）：\((v.string as NSString).substring(with: v.selectedRange()).debugDescription)")
                let had = board.changeCount
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: d.panel.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8) { NSApp.postEvent(e, atStart: false) }
                try? await Task.sleep(for: .milliseconds(300))
                print("⌘C：\(board.changeCount == had ? "没有复制" : (board.string(forType: .string) ?? "").debugDescription)，应用在前台 \(NSApp.isActive)")
            }
            await save("2c-选中")
            if board.changeCount != count { board.clearContents(); board.writeObjects(old) }
        }
        /// 手动加材料：文字、图片、文件，问一次，再加一份接着问。
        func adding() async {
            await wait { r.stage != .loading }
            d.nav.pinned = true
            d.show(.capture)
            try? await Task.sleep(for: .seconds(2))
            print("快捷键 \(HotKeys.Action.allCases.map(HotKeys.shared.label))，失败 \(HotKeys.shared.errors)，展开 \(d.nav.expanded)")
            await c.attach([Material(text: "fork() 之后父子进程共享物理页，直到有一方写入。")], source: Source(app: "Google Chrome", title: "fork(2)"))
            await save("e1-第一份")
            let tmp = FileManager.default.temporaryDirectory, board = NSPasteboard(name: .init("mindgrain-test"))
            let img = NSImage(size: NSSize(width: 420, height: 120), flipped: false) { b in
                NSColor.white.setFill(); b.fill()
                ("暗号：蓝色河马 42" as NSString).draw(at: NSPoint(x: 20, y: 45), withAttributes: [.font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.black]); return true
            }
            board.clearContents(); board.writeObjects([img])
            print("图片 → \(Material.paste(board)?.map { $0.image != nil } ?? [])")
            await c.attach(Material.paste(board) ?? [])
            let f = tmp.appending(path: "笔记.txt"), bad = tmp.appending(path: "坏的.bin")
            try? "缺页异常由内核处理。第二个暗号：红色鲸鱼 7。".write(to: f, atomically: true, encoding: .utf8)
            try? Data([0, 255, 254, 0, 1]).write(to: bad)
            board.clearContents(); board.writeObjects([f as NSURL, bad as NSURL])
            await c.attach(Material.paste(board) ?? [])
            print("材料 \(c.current?.extras.map(\.label) ?? [])，错误 \(c.error ?? "无")")
            await save("e2-三份")
            board.clearContents(); board.setString("普通文字", forType: .string)
            print("普通文字交给输入框：\(Material.paste(board) == nil)")
            // 真的按一次 ⌘V；用完把剪贴板还原
            let general = NSPasteboard.general
            let old = (general.pasteboardItems ?? []).map { i in let n = NSPasteboardItem(); for t in i.types { if let x = i.data(forType: t) { n.setData(x, forType: t) } }; return n }
            general.clearContents(); general.writeObjects([img])
            d.panel.makeKeyAndOrderFront(nil)
            let had = c.current?.extras.count ?? 0
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: d.panel.windowNumber, context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9) { NSApp.postEvent(e, atStart: false) }
            await wait { (c.current?.extras.count ?? 0) > had }
            general.clearContents(); if !old.isEmpty { general.writeObjects(old) }
            print("⌘V 图片：\(had) → \(c.current?.extras.count ?? 0)")
            if let x = c.current?.extras.last { c.drop(x) }
            await wait { c.current?.extras.count == had }
            print("去掉后 \(c.current?.extras.count ?? 0)")
            c.shownExtra = c.current?.extras.first?.id
            await save("e3-点开看")
            c.shownExtra = nil
            c.question = "材料里的两个暗号分别是什么？只答暗号"; c.ask()
            for _ in 0..<2 { await wait { c.asked == nil } }
            print("回答：\(c.current?.talk.last?.text ?? c.error ?? "")")
            await c.attach([Material(text: "第三个暗号：绿色企鹅 99")], source: Source(app: "备忘录"))
            c.question = "新加的暗号是什么？只答暗号"; c.ask()
            for _ in 0..<2 { await wait { c.asked == nil } }
            print("接着问：\(c.current?.talk.last?.text ?? c.error ?? "")")
            await save("e4-接着问")
            [f, bad].forEach { try? FileManager.default.removeItem(at: $0) }
            board.releaseGlobally()
        }
        /// 接着问几轮：旧的收起，新的从头看。
        func chatting() async {
            await wait { r.stage != .loading }
            d.nav.pinned = true
            d.show(.capture)
            await c.add(text: "Copy-on-write lets fork() share physical pages between parent and child until one of them writes.", image: nil, source: Source(app: "Google Chrome", title: "fork(2)", url: "https://man7.org/linux/man-pages/man2/fork.2.html"))
            for (i, q) in ["这是什么意思？为什么要这样做", "那子进程马上 exec 呢", "写的时候具体发生什么"].enumerated() {
                c.question = q; c.ask()
                await wait { !c.reply.isEmpty || c.asked == nil }
                if i == 2 { await save("c2-正在答", after: 100) }
                for _ in 0..<2 { await wait { c.asked == nil } }
                print("第 \(i + 1) 轮 \(c.current?.talk.last?.text.split(separator: "\n").count ?? 0) 行，\(c.current?.talk.last?.text.count ?? 0) 字，错误 \(c.error ?? "无")")
                if i != 1 { await save("c\(i + (i == 2 ? 1 : 1))-第\(i + 1)轮") }
            }
            c.openRounds.insert(0)
            await save("c4-展开旧的")
        }
        /// 从空库开始：沉淀时建议新主题，写入后看 map 和设置。
        func topics() async {
            await wait { r.stage == .finished || r.stage == .asking || r.stage == .failed }
            d.nav.pinned = true
            d.show(.capture)
            await c.add(text: "违约金过分高于造成的损失的，当事人可以请求适当减少。", image: nil, source: Source(app: "测试", title: "民法典第五百八十五条"))
            c.question = "多高算过高？"; c.ask()
            for _ in 0..<2 { await wait { c.asked == nil } }
            c.makeDraft()
            for _ in 0..<3 { await wait { !c.drafting && !c.attaching } }
            print("建议 \(c.topic.map { "\($0)" } ?? "无")，挂到 \(c.map)，文件夹 \(c.folder)，错误 \(c.error ?? "无")")
            await save("t1-建议新主题")
            if c.topic == nil { c.start(); c.topic?.name = "合同法"; await save("t1b-自己填") }
            c.write()
            await wait { c.saved != nil || c.error != nil }
            print("写入 \(c.saved ?? "没有")，错误 \(c.error ?? "无")")
            d.show(.notes)
            await save("t2-写入后的 map", after: 1200)
            d.showSettings()
            await save("t3-设置", d.settingsWindow, after: 1500)
        }
        /// map 树：顶层、拥挤的一层、小标题分组的一层、全貌。
        func mapping() async {
            d.nav.pinned = true
            d.show(.notes)
            await wait { d.maps.here != nil }
            await save("m1-顶层")
            print("外部库 \(r.external)")
            if r.external { d.notes.text = "页"; await wait { d.notes.searched }; await save("m8-外部库搜索"); return }
            for (i, name) in ["PyTorch", "PyTorch 分布式与并行", "SiPUArchitecture", "Scale-Out Fabric"].enumerated() {
                guard let n = d.maps.all.values.first(where: { $0.name == name }) else { print("没有 \(name)"); continue }
                d.maps.go(n.path)
                await save("m\(i + 2)-\(name)")
                if i == 0, let b = n.branches.first { d.maps.toggle(b); await save("m2b-展开一支") }
            }
            d.maps.go(d.maps.top); d.maps.whole = true
            await save("m6-全貌")
            d.maps.whole = false
            d.notes.text = "inode"
            await wait { d.notes.searched }
            await save("m7-搜索时")
            d.notes.text = ""
        }
        /// 假装鼠标在这些位置，看光画在哪、箭头藏没藏；不动真的鼠标。
        func notch() async {
            await wait { r.stage == .asking }
            let shown = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGCursorIsVisible").map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }
            let f = d.bar.frame
            func at(_ name: String, _ dx: CGFloat, _ dy: CGFloat, _ w: NSWindow) async {
                d.fly.pointer = { NSPoint(x: f.midX + dx, y: f.maxY - dy) }
                d.fly.update()
                await save(name, w, after: w === d.bar ? 40 : 350)
                print("\(name)：光在 \(d.fly.spot.map { "\($0)" } ?? "无")，箭头可见 \(shown?() ?? -1)")
            }
            d.fly.pointer = { NSPoint(x: f.midX, y: f.maxY - 15) }
            d.nav.hover = true
            try? await Task.sleep(for: .milliseconds(400))
            await at("n1-左翼", -125, 20, d.bar)
            await at("n2a-刚进去", 20, 32, d.bar)
            await at("n2b-钻进去", 20, 12, d.bar)
            await at("n2c-从侧面进", -100, 18, d.bar)
            await at("n3-移开", 0, 200, d.bar)
            d.nav.hover = false
            d.nav.pinned = true
            d.show(.review)
            await at("n4-展开", 0, 200, d.panel)
            await at("n5-展开后进刘海", -40, 15, d.panel)
            await at("n6-展开后点标签", -200, 15, d.panel)
            await at("n5-展开后进刘海", -40, 15, d.panel)
            d.collapse()
            try? await Task.sleep(for: .milliseconds(500))
            print("收回后：光 \(d.fly.spot == nil ? "没了" : "还在")，箭头可见 \(shown?() ?? -1)")
            d.fly.pointer = { NSEvent.mouseLocation }
            d.fly.stop()
        }
        /// 收起时答完：光、计数、点光打开到对应的页面。
        func waiting() async {
            await wait { r.stage == .asking }
            func mine(_ dx: CGFloat, _ dy: CGFloat) -> Bool {
                NSWindow.windowNumber(at: NSPoint(x: d.bar.frame.midX + dx, y: d.bar.frame.maxY - dy), belowWindowWithWindowNumber: 0) == d.bar.windowNumber
            }
            func click(_ dy: CGFloat) async {
                if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: d.bar.frame.width / 2, y: d.bar.frame.height - dy), modifierFlags: [], timestamp: 0, windowNumber: d.bar.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                try? await Task.sleep(for: .milliseconds(600))
            }
            let h = d.nav.home.height
            func report(_ when: String) { print("\(when)：未看 \(d.nav.unread)，刘海高 \(h)，归我们的下沿外 \((0..<36).filter { mine(0, h + CGFloat($0) + 0.5) }.count) 点，两侧外 \((0..<40).filter { mine(d.nav.bar(d.nav.home).width / 2 + CGFloat($0) + 0.5, 12) }.count) 点，展开 \(d.nav.expanded)，页面 \(d.nav.tab)") }
            // 给光垫一块底色，看浅色和深色背景上的样子
            let back = NSWindow(contentRect: d.bar.frame.insetBy(dx: -60, dy: -30), styleMask: .borderless, backing: .buffered, defer: false)
            back.isReleasedWhenClosed = false
            back.level = NSWindow.Level(rawValue: d.bar.level.rawValue - 1)
            func shoot(_ name: String) async {
                for (n, c) in [("浅", NSColor.white), ("深", NSColor(white: 0.15, alpha: 1))] {
                    back.backgroundColor = c
                    back.orderFrontRegardless(); d.bar.orderFrontRegardless()
                    try? await Task.sleep(for: .milliseconds(150))
                    // 只拍自己的两个窗口，不拍到别的内容
                    var ids = [d.bar, back].map { UnsafeRawPointer(bitPattern: UInt($0!.windowNumber)) }
                    if let list = CFArrayCreate(nil, &ids, ids.count, nil), let i = CGImage(windowListFromArrayScreenBounds: .null, windowArray: list, imageOption: .bestResolution) {
                        try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name)-\(n).png"))
                    }
                }
                back.orderOut(nil)
                await save(name, d.bar, after: 0)
            }
            report("平时")
            r.giveUp()
            await wait { r.canLeave }
            let t0 = d.nav.since
            func phase(_ p: Double) async { // 等到呼吸的某个位置
                let s = Date.now.timeIntervalSince(t0) / 2.8, n = (p - s.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
                try? await Task.sleep(for: .seconds(n * 2.8))
            }
            await phase(0.45); await shoot("w1-最亮"); await phase(0.5); report("复习答完，最亮")
            await phase(0.95); await shoot("w2-最暗"); report("最暗")
            await click(h + 5)
            report("点光后")
            d.nav.pinned = true
            // 停在复习页时，提问那边答完也要提示
            c.askVault("inode 里存了什么")
            await wait { c.asked == nil }
            try? await Task.sleep(for: .milliseconds(100))
            report("展开在复习页，提问答完")
            d.collapse()
            try? await Task.sleep(for: .milliseconds(600))
            report("收回后")
            await click(15)
            report("点刘海后")
            await save("w3-打开到提问")
            d.collapse()
            try? await Task.sleep(for: .milliseconds(600))
            report("看完再收回")
        }
        /// 呼吸时占多少处理器，一分钟后是否停下。
        func calming() async {
            await wait { r.stage == .asking }
            func load(_ name: String) async {
                let a = clock(), t = Date.now
                try? await Task.sleep(for: .seconds(4))
                print("\(name)：处理器 \(String(format: "%.1f", Double(clock() - a) / Double(CLOCKS_PER_SEC) / -t.timeIntervalSinceNow * 100))%，呼吸 \(d.nav.breathing)，未看 \(d.nav.unread)")
            }
            await load("平时")
            d.nav.arrived(.review)
            await load("呼吸时")
            try? await Task.sleep(for: .seconds(Glow.lasts - 3))
            await load("停下后")
        }
        /// 录制、冲突、恢复默认，以及只配 ⌥ 的组合真的能触发。结束后还原设置。
        func hotkeys() async {
            let k = HotKeys.shared, old = k.combos, run = k.run
            var hit: [HotKeys.Action] = []
            k.run = { hit.append($0) }
            func press(_ code: UInt16, _ c: String, _ m: NSEvent.ModifierFlags) {
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: 0, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) { k.take(e) }
            }
            print("默认：\(HotKeys.Action.allCases.map(k.label))，注册失败 \(k.errors)")
            k.record(.ask); press(12, "q", []); print("单独按 Q：\(k.errors[.ask] ?? "")，还在录 \(k.recording != nil)")
            press(15, "r", [.control, .option]); print("和复习相同：\(k.errors[.ask] ?? "")")
            d.showSettings()
            await save("k1-录制中", d.settingsWindow)
            k.record(.ask); press(53, "\u{1b}", []); print("Esc 后：\(k.label(.ask))，还在录 \(k.recording != nil)")
            k.record(.ask); press(80, "", [.option, .function]); print("录好：\(k.label(.ask))，注册失败 \(k.errors)")
            await save("k2-录好", d.settingsWindow)
            // 像真的手按：先按住修饰键，再按 F19，再松开
            for (name, mods, flags, held) in [("⌥F19", optionKey, CGEventFlags.maskAlternate, [58]), ("⌃⌥F19", controlKey | optionKey, [.maskControl, .maskAlternate], [59, 58])] {
                k.set(.ask, HotKeys.Combo(80, mods, "F19"))
                hit = []
                func send(_ key: Int, _ down: Bool, _ f: CGEventFlags) async {
                    let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: CGKeyCode(key), keyDown: down)
                    e?.flags = f
                    e?.post(tap: .cghidEventTap)
                    try? await Task.sleep(for: .milliseconds(30))
                }
                for h in held { await send(h, true, flags) }
                await send(80, true, flags.union(.maskSecondaryFn)); await send(80, false, flags.union(.maskSecondaryFn))
                for h in held { await send(h, false, []) }
                try? await Task.sleep(for: .milliseconds(400))
                print("按下 \(name)，触发 \(hit)，允许模拟按键 \(AXIsProcessTrusted())，可发送 \(CGPreflightPostEventAccess())，注册失败 \(k.errors)")
            }
            k.reset(); print("恢复默认：\(HotKeys.Action.allCases.map(k.label))")
            for (a, c) in old where k.combos[a] != c { k.set(a, c) }
            k.run = run
            d.settingsWindow?.close()
        }
        /// 旁路：拖选、点“记为前置”、单独弄懂、分别成文。
        func sideways() async {
            await wait { r.stage == .asking }
            d.nav.pinned = true
            d.show(.capture)
            await c.add(text: "Copy-on-write lets fork() share physical pages via the page table until one process writes.", image: nil, source: Source(app: "Google Chrome", title: "fork(2)", url: "https://man7.org/x"))
            c.question = "这是什么意思？和页表有什么关系"
            c.ask()
            await wait { c.asked == nil }
            try? await Task.sleep(for: .milliseconds(300))
            func mark(_ term: String, _ shot: String?) async {
                d.panel.makeKey()
                guard let v = texts(d.panel.contentView!).last(where: { $0.string.contains(term) && $0.string.count > 60 }), let l = v.layoutManager, let box = v.textContainer else { return print("没找到“\(term)”") }
                let r = l.boundingRect(forGlyphRange: l.glyphRange(forCharacterRange: (v.string as NSString).range(of: term), actualCharacterRange: nil), in: box)
                func mouse(_ t: NSEvent.EventType, _ p: NSPoint) {
                    if let e = NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: d.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                }
                mouse(.leftMouseDown, NSPoint(x: r.minX + 1, y: r.midY)); mouse(.leftMouseDragged, NSPoint(x: r.maxX - 1, y: r.midY)); mouse(.leftMouseUp, NSPoint(x: r.maxX - 1, y: r.midY))
                try? await Task.sleep(for: .milliseconds(300))
                guard let b = v.subviews.first(where: { $0 is NSButton }) else { return print("选中“\((v.string as NSString).substring(with: v.selectedRange()))”，没有浮出按钮") }
                if let shot { await save(shot, after: 100) }
                let p = NSPoint(x: b.frame.midX, y: b.frame.midY)
                mouse(.leftMouseDown, p); mouse(.leftMouseUp, p)
                try? await Task.sleep(for: .milliseconds(500))
            }
            print("回答：\(c.current?.talk.last?.text ?? "")")
            let main = c.current!
            await mark("页表", nil)
            for t in ["TLB", "缺页异常"] { c.side.add(main.owner, t, "") }
            try? await Task.sleep(for: .milliseconds(600))
            // 前两个聊过，第三个没聊
            for t in ["页表", "TLB"] {
                guard let id = c.side.of(main.owner).first(where: { $0.term == t })?.item else { print("没记下 \(t)"); continue }
                c.study(id)
                c.ask()
                await wait { c.asked == nil }
            }
            c.open(main)
            c.makeDraft()
            await wait { !c.drafting && !c.attaching }
            c.write()
            await wait { c.saved != nil || c.error != nil }
            let card = c.saved ?? "", began = Date.now
            await save("s1-主卡写好")
            await wait { c.side.drafting.isEmpty }
            await wait { c.side.drafting.isEmpty }
            print("后台起草用时 \(Int(-began.timeIntervalSinceNow)) 秒，待确认 \(c.ready(for: card).count)，错误 \(c.side.error ?? "无")")
            await save("s2-草稿好了")
            if let one = c.ready(for: card).first { c.study(one) }
            await wait { c.hasDraft && !c.drafting && !c.attaching }
            await save("s3-确认第一篇")
            let first = c.title
            c.write()
            await wait { c.wrote != nil || c.error != nil }
            await wait { c.hasDraft && !c.drafting && !c.attaching }
            await save("s4-自动到第二篇")
            print("第一篇《\(first)》，接着《\(c.title)》，错误 \(c.error ?? "无")，挂载 \(c.attachError ?? "正常 \(c.attached.count)")")
            c.write()
            await wait { c.saved != nil || c.error != nil }
            await save("s5-都写好")
            c.open(nil)
            await c.refresh()
            await save("s6-待整理")
            print("旁路剩 \(c.side.notes.map(\.term))；主卡：\((try? String(contentsOfFile: d.review.vault + "/" + card, encoding: .utf8))?.prefix(260) ?? "读不到")")
        }
        /// 从指定浏览器进程取选中位置附近的正文。
        func page(_ pid: Int32) async {
            guard let app = NSRunningApplication(processIdentifier: pid) else { return print("没有这个进程") }
            let began = Date.now, s = Selection.source(of: app), mid = Date.now
            let text = await s.page?.around(CommandLine.arguments.last ?? "")
            print("网址 \(s.url)｜找页面 \(Int(mid.timeIntervalSince(began) * 1000))ms，取正文 \(Int(-mid.timeIntervalSinceNow * 1000))ms，\(text?.count ?? 0) 字")
            if CommandLine.arguments.contains("ui") {
                await wait { r.stage == .asking }
                d.nav.pinned = true
                d.show(.capture)
                await c.add(text: CommandLine.arguments.last, image: nil, source: s)
                await wait { !c.readingPage }
                c.showPage = true
                await save("p1-带上网页")
                c.showPage = false
                c.question = "这里是什么意思"
                c.ask()
                await wait { c.asked == nil }
                await save("p2-回答")
                print("回答：\(c.current?.talk.last?.text ?? c.error ?? "")")
                if let x = c.current { c.toggleContext(x) }
                try? await Task.sleep(for: .milliseconds(300))
                await save("p3-去掉")
            }
            if let text, let r = text.range(of: Page.marks.0) { print("  …\(text[..<r.lowerBound].suffix(90))\(text[r.lowerBound...].prefix(150))…".replacingOccurrences(of: "\n", with: "⏎")) }
        }
        func formats() async {
            await wait { r.stage == .asking }
            d.nav.pinned = true
            d.show(.review)
            r.answer = "- 第一点：`inode`\n- **第二点**"
            r.giveUp()
            await wait { r.canLeave }
            // 各种格式；再用鼠标拖选、按 ⌘C，看能不能复制
            r.feedback = """
            ## 核心结论
            注册内存**很慢（控制路径）**，见 `ibv_reg_mr()`：
            1. 进内核，*逐页*固定
               - 防止换出，这一条故意写得很长，用来看换行之后的第二行有没有和上一行的文字对齐
               - 建立映射
            2. 写翻译表

            | 做法 | 代价 | 次数 |
            |---|:--:|--:|
            | 启动时注册 | 低 | `1` |
            | 每次都注册 | **高** | 很多 |

            ```c
            mr = ibv_reg_mr(pd, buf, len,
                            flags);
            ```
            > 大页会快得多。
            > 第二行引用。

            ---
            最后一段。
            """
            await save("2b-格式")
            await copying()
        }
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
            // 鼠标在别的屏幕时面板按那边的刘海画，换成同一块才能比
            d.nav.notch = d.nav.home
            try? await Task.sleep(for: .milliseconds(200))
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: d.panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { NSApp.postEvent(e, atStart: false) }
            let start = Date.now
            while d.panel.isVisible && start.timeIntervalSinceNow > -3 {
                try? await Task.sleep(for: .milliseconds(4))
            }
            let used = Int(-start.timeIntervalSinceNow * 1000), last = pixels(d.panel), below = pixels(d.bar)
            print("Esc 收回用时 \(used) 毫秒，两层不同的点 \(zip(last, below).filter { $0 != $1 }.count)/\(last.count)")
            report("收回后")
            try? await Task.sleep(for: .milliseconds(500))
            report("再过半秒")
            let md = Markdown.render("一方要**修改（写入）**数据，`a**b**`，**让 `fork()` 快**。", .normal).string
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
            if r.brief {
                r.explain()
                await wait { r.canLeave }
                await save("2b-AI讲解")
            }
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
            if let v = c.current { print("可点的编号：\(links(Markdown.render(v.talk.last?.text ?? "", .normal, notes: v.notes?.count ?? 0)))") }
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
