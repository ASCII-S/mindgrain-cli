import SwiftUI

struct CaptureView: View {
    @ObservedObject private var keys = HotKeys.shared
    @ObservedObject var capture: Capture
    @ObservedObject var side: Side
    let shoot: () -> Void
    let addShot: () -> Void
    let openNote: (String) -> Void
    let undoWrite: () async throws -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let path = capture.saved { done(path) }
            else if let c = capture.current { if capture.hasDraft { draft } else { chat(c) } }
            else { list }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: capture.current?.id, initial: true) { focused = true }
        .task { await capture.refresh() }
    }

    @ViewBuilder private var errorLine: some View {
        if let e = capture.error { Text(e).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        else if let n = capture.notice { Text(n).font(.callout).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var list: some View {
        HStack {
            TextField("问自己的知识库，先从笔记里找答案", text: $capture.vaultQuestion)
                .textFieldStyle(.roundedBorder).focused($focused).onSubmit { capture.askVault(capture.vaultQuestion) }
            Button("提问") { capture.askVault(capture.vaultQuestion) }.buttonStyle(.borderedProminent).disabled(capture.vaultQuestion.isEmpty)
        }
        .disabled(capture.asked != nil || capture.drafting)
        if capture.asked != nil { HStack { ProgressView().controlSize(.small); Text("上一个问题还在回答").font(.caption).foregroundStyle(.secondary) } }
        HStack {
            Text("待整理").font(.title3.weight(.semibold))
            Spacer()
            Button("截图提问", action: shoot)
        }
        errorLine
        if capture.items.isEmpty {
            Text("在任何软件里选中文字，按 \(keys.label(.ask)) 提问；按 \(keys.label(.shoot)) 框选截图。\n收下的内容先放在这里，确认后才写进知识库。").foregroundStyle(.secondary).lineSpacing(4)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(capture.sorted, id: \.item.id) { c, child in
                    HStack(alignment: .firstTextBaseline) {
                        Button { c.concept != nil ? capture.study(c.id) : capture.open(c) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.label).lineLimit(1)
                                Text(side.drafting.contains(c.id) ? "前置 · 正在起草" : side.ready.contains(c.id) ? "前置 · 草稿待确认" : child ? "前置" : c.concept != nil ? "前置 · 来自 \(c.concept?.from ?? "")" : c.temp ? "知识库 · 下次问知识库时清掉" : [c.app, c.title].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button("不留") { capture.discard(c) }.buttonStyle(.link)
                    }
                    .padding(.leading, child ? 18 : 0)
                }
            }
        }
    }

    @ViewBuilder private func chat(_ c: Captured) -> some View {
        HStack {
            let up = capture.parent(c)
            Button { capture.open(up) } label: { HStack(spacing: 4) { Image(systemName: "chevron.left"); if let up { Text(up.label).lineLimit(1) } } }
                .buttonStyle(.borderless).help(up == nil ? "返回待整理" : "回到原来的问题")
            if let u = URL(string: c.url), !c.url.isEmpty { Link(c.title.isEmpty ? c.url : c.title, destination: u).lineLimit(1) }
            else if c.concept != nil { Text(up == nil ? "前置 · 来自 \(c.concept?.from ?? "")" : "的前置").lineLimit(1).foregroundStyle(.secondary) }
            else if c.notes != nil { Text("问知识库").foregroundStyle(.secondary) }
            else { Text([c.app, c.title].filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1).foregroundStyle(.secondary) }
            Spacer()
        }
        .font(.caption)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let i = c.image, let img = NSImage(contentsOfFile: i) {
                        Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 180, alignment: .leading)
                    }
                    if let k = c.concept {
                        RichText(text: c.text, style: .title)
                        if !k.quote.isEmpty { RichText(text: "遇到它的地方：\(k.quote)", style: .raw) }
                        if c.talk.isEmpty { SideMaybe(side: side, item: c.id, openNote: openNote) { capture.open(capture.parent(c)) } }
                    }
                    if !c.text.isEmpty && c.notes == nil && c.concept == nil {
                        Text(c.text).lineLimit(c.talk.isEmpty ? 12 : c.rounds.count + (capture.askedID == c.id ? 1 : 0) > 1 ? 2 : 4).foregroundStyle(.secondary).padding(.leading, 10)
                            .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 2) }
                    }
                    let rounds = c.rounds, asking = capture.asked != nil && capture.askedID == c.id
                    ForEach(rounds) { r in
                        let last = r.id == rounds.count - 1 && !asking
                        if last || capture.openRounds.contains(r.id) {
                            asked(r.question, fold: last ? nil : r.id).id(r.id)
                            ForEach(Array(r.answers.enumerated()), id: \.offset) { _, t in
                                answer(t.text, c.notes, of: c)
                                if let n = c.notes { sources(t.cited, n) }
                            }
                        } else { folded(r) }
                    }
                    if let a = capture.asked, asking {
                        asked(a).id(rounds.count)
                        if !capture.reply.isEmpty { answer(capture.reply, capture.reading, of: c) }
                        HStack {
                            ProgressView().controlSize(.small)
                            if c.notes != nil && capture.reply.isEmpty {
                                Text(capture.reading == nil ? "正在找相关的笔记" : capture.found == 0 ? "没找到相关的笔记" : "找到 \(capture.found) 篇，正在读").foregroundStyle(.secondary)
                            }
                            Button("停止") { capture.core.stop("ask") }.buttonStyle(.link)
                        }
                    }
                }
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == RichText.note else { return .systemAction }
                    let all = capture.current?.id == capture.askedID ? capture.reading ?? c.notes : c.notes
                    if let n = Int(url.absoluteString.dropFirst(RichText.note.count + 1)), let all, all.indices.contains(n - 1) { openNote(all[n - 1]) }
                    return .handled
                })
            }
            // 停在新问题处，从头读起，不跟着文字往下跑
            .onChange(of: capture.asked) { _, now in if now != nil { proxy.scrollTo(c.rounds.count, anchor: .top) } }
            .onChange(of: capture.reply.isEmpty) { _, none in if !none && capture.askedID == c.id { proxy.scrollTo(c.rounds.count, anchor: .top) } }
            .onChange(of: c.id, initial: true) { if c.rounds.count > 1 { proxy.scrollTo(c.rounds.count - 1, anchor: .top) } }
        }
        errorLine
        page(c)
        extras(c)
        SideBar(side: side, owner: c.owner, openNote: openNote, study: capture.study)
        HStack {
            TextField(c.notes != nil ? "接着问" : c.talk.isEmpty ? "想问什么？例如：这是什么意思" : "接着问，或用自己的话说一遍", text: $capture.question)
                .textFieldStyle(.roundedBorder).focused($focused).onSubmit(capture.ask).disabled(capture.drafting)
            if capture.drafting { ProgressView().controlSize(.small); Text("起草中").foregroundStyle(.secondary) }
            else {
                Group {
                    if c.temp { Button("先留着") { capture.keep(c) }.help("放进待整理，下次问知识库时不清掉") }
                    else { Button("不留") { capture.discard(c) } }
                    Button(c.concept != nil && c.talk.isEmpty ? "直接起草" : "沉淀成卡片", action: capture.makeDraft).buttonStyle(.borderedProminent)
                }
                .disabled(capture.asked != nil || c.id.isEmpty)
            }
        }
    }

    /// 带没带上前后文，以及带的是什么。
    @ViewBuilder private func page(_ c: Captured) -> some View {
        Group {
            if let t = c.context {
                DisclosureGroup(isExpanded: $capture.showPage) {
                    ScrollView { RichText(text: t, style: .raw).padding(.top, 4) }.frame(height: 130)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: c.contextOn ? "doc.text" : "doc")
                        Text(c.contextOn ? "已带上选中位置前后的内容（\(t.count) 字）" : "接下来不带前后的内容")
                        Button(c.contextOn ? "去掉" : "带上") { capture.toggleContext(c) }.buttonStyle(.plain).foregroundStyle(Color(nsColor: .linkColor)).disabled(capture.asked != nil || capture.drafting)
                    }
                }
            } else if capture.readingPage { Text("正在取前后的内容…") }
            else if capture.noPage == c.id { Text("没取到前后的内容，只带了选中的文字和窗口标题") }
        }
        .font(.caption).foregroundStyle(.secondary)
        .onChange(of: c.id) { capture.showPage = false }
    }

    /// 手动加进来的材料：点开看，点叉去掉。
    @ViewBuilder private func extras(_ c: Captured) -> some View {
        if let e = c.extras.first(where: { $0.id == capture.shownExtra }) {
            VStack(alignment: .leading, spacing: 4) {
                if !e.from.isEmpty { Text(e.from).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let i = e.image, let img = NSImage(contentsOfFile: i) { Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 130, alignment: .leading) }
                else { ScrollView { RichText(text: String(e.text.prefix(5000)), style: .raw) }.frame(height: 110) }
            }
        }
        if !c.id.isEmpty {
            HStack(spacing: 6) {
                if c.extras.isEmpty { Text("选中文字按 \(keys.label(.add))，或复制图片、文件后按 ⌘V，可以加进来一起问").lineLimit(1) }
                else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) { ForEach(c.extras) { chip($0) } }
                    }
                }
                Spacer(minLength: 0)
                Button("加截图", action: addShot).buttonStyle(.plain).foregroundStyle(Color(nsColor: .linkColor)).help(keys.label(.addShot))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func chip(_ e: Captured.Extra) -> some View {
        HStack(spacing: 5) {
            Button { capture.shownExtra = capture.shownExtra == e.id ? nil : e.id } label: {
                HStack(spacing: 5) {
                    if let i = e.image, let img = NSImage(contentsOfFile: i) { Image(nsImage: img).resizable().scaledToFill().frame(width: 22, height: 16).clipShape(RoundedRectangle(cornerRadius: 3)) }
                    else { Image(systemName: "text.quote") }
                    Text(e.label).lineLimit(1).frame(maxWidth: 150).fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(e.from)
            Button { capture.drop(e) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.buttonStyle(.plain).help("去掉").disabled(capture.drafting)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(.white.opacity(capture.shownExtra == e.id ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 6))
    }

    /// 问题放在色块里，和回答分开；fold 是可以收起的旧一轮。
    private func asked(_ text: String, fold: Int? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
            if let fold { Button { capture.openRounds.remove(fold) } label: { Image(systemName: "chevron.up").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary) }.buttonStyle(.plain).help("收起") }
        }
        .padding(.horizontal, 10).padding(.vertical, 6).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
    /// 之前的一轮收成一行。
    private func folded(_ r: Captured.Round) -> some View {
        Button { capture.openRounds.insert(r.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                Text(r.question.replacingOccurrences(of: "\n", with: " ")).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("展开这一轮的回答")
    }

    private func answer(_ text: String, _ notes: [String]? = nil, of c: Captured) -> some View {
        // 问知识库的第一个回答写完才有记录，之前还不能记
        let owner = c.id.isEmpty ? nil : c.owner
        return RichText(text: text, notes: notes?.count ?? 0,
                        onMark: owner.map { o in { side.add(o, $0, $1) } }, marks: owner.map { side.of($0).map(\.term) } ?? [])
    }

    /// 回答下面列出引用的笔记，点开就是原文；没引用也说清楚。
    @ViewBuilder private func sources(_ cited: [Int], _ notes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if cited.isEmpty { Text("这段回答没有引用你的笔记").foregroundStyle(.orange) }
            ForEach(cited.filter { notes.indices.contains($0 - 1) }, id: \.self) { n in
                Button("[\(n)] \(((notes[n - 1] as NSString).lastPathComponent as NSString).deletingPathExtension)") { openNote(notes[n - 1]) }
                    .buttonStyle(.link).lineLimit(1).help("在 Obsidian 里打开\n\(notes[n - 1])")
            }
        }
        .font(.caption)
    }

    @ViewBuilder private var draft: some View {
        if capture.wrote != nil || !capture.queue.isEmpty {
            HStack {
                if let w = capture.wrote {
                    Text("已写入《\(noteName(w))》").lineLimit(1)
                    Button("撤回") { Task { do { try await undoWrite(); capture.wrote = nil; await capture.refresh() } catch { capture.error = error.localizedDescription } } }.buttonStyle(.link)
                }
                Spacer()
                if !capture.queue.isEmpty { Text("后面还有 \(capture.queue.count) 篇").foregroundStyle(.secondary) }
                Button("跳过这篇") { capture.advance() }.buttonStyle(.link).help("草稿留着，以后从待整理里打开")
            }
            .font(.caption).disabled(capture.drafting)
        }
        HStack {
            Button { capture.hasDraft = false } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help("返回对话")
            TextField("标题，也是复习时的问题", text: $capture.title).textFieldStyle(.roundedBorder).font(.headline)
        }
        HStack {
            if !capture.maps.isEmpty {
                Picker("挂到", selection: Binding(get: { capture.topic != nil ? "+" : capture.map }, set: { $0 == "+" ? capture.start() : capture.choose($0) })) {
                    Text("新主题…").tag("+")
                    Text("不挂，只放进文件夹").tag("")
                    ForEach(capture.maps, id: \.self) { Text(($0 as NSString).deletingPathExtension).tag($0) }
                }
            }
            if capture.map.isEmpty && capture.topic == nil { Picker("放在", selection: $capture.folder) { ForEach(capture.folders, id: \.self) { Text($0).tag($0) } } }
        }
        if let t = capture.topic {
            HStack {
                TextField("主题名，例如：合同法", text: field(\.name)).textFieldStyle(.roundedBorder).frame(width: 170)
                TextField("一句话目的：为什么学，范围到哪里", text: field(\.purpose)).textFieldStyle(.roundedBorder)
            }
            HStack {
                Picker("建在", selection: field(\.parent)) { ForEach(capture.parents, id: \.self) { Text(noteName($0)).tag($0) } }.fixedSize()
                Text(capture.topicReady ? "会新建“\(t.name)”文件夹和它的 map，并在《\(noteName(t.parent))》里加上一行" : "先给主题起个名字").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        if capture.attaching { HStack { ProgressView().controlSize(.small); Text("正在找合适的分支").font(.caption).foregroundStyle(.secondary) } }
        if let e = capture.attachError {
            HStack { Text("没能挂上：\(e)").font(.caption).foregroundStyle(.orange); Button("再试") { capture.choose(capture.map) }.buttonStyle(.link).font(.caption) }
        }
        ForEach(capture.attached) { DiffLines(lines: $0.near).lineLimit(1) }
        if !capture.similar.isEmpty {
            DisclosureGroup("可能相关的旧卡片（\(capture.similar.count)），先看看是不是已经有了") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(capture.similar, id: \.self) { p in
                        Button(((p as NSString).lastPathComponent as NSString).deletingPathExtension) { openNote(p) }.buttonStyle(.link).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        if let c = capture.current {
            SideBar(side: side, owner: c.owner, openNote: openNote)
            let ready = side.of(c.owner).filter { $0.path != nil }.count, to = side.owners(c.id).compactMap(\.owner.path)
            if ready > 0 || !to.isEmpty {
                Text([ready > 0 ? "写入时会记上已有的 \(ready) 个前置" : "", to.isEmpty ? "" : "这篇会记为《\(to.map(noteName).joined(separator: "》《"))》的前置，不改动那篇"].filter { !$0.isEmpty }.joined(separator: "；"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        TextEditor(text: $capture.body).font(.system(.callout, design: .monospaced)).scrollContentBackground(.hidden)
            .padding(6).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        errorLine
        HStack {
            TextField("想让 AI 怎么改？也可以直接在上面改", text: $capture.wish).textFieldStyle(.roundedBorder).onSubmit(capture.makeDraft)
            if capture.drafting { ProgressView().controlSize(.small) }
            Button("写入知识库", action: capture.write).buttonStyle(.borderedProminent).disabled(capture.drafting || capture.attaching || capture.title.isEmpty || !capture.topicReady)
        }
        .disabled(capture.drafting)
    }

    private func field(_ k: WritableKeyPath<Capture.Topic, String>) -> Binding<String> {
        Binding(get: { capture.topic?[keyPath: k] ?? "" }, set: { capture.topic?[keyPath: k] = $0 })
    }

    @ViewBuilder private func done(_ path: String) -> some View {
        Text("已写入知识库").font(.title3.weight(.semibold))
        Text(path).foregroundStyle(.secondary).textSelection(.enabled)
        Text("明天开始复习。").foregroundStyle(.secondary)
        let left = side.of(Side.Owner(path: path)).filter { $0.item != nil }
        if !left.isEmpty {
            let ready = capture.ready(for: path), busy = left.filter { $0.item.map(side.drafting.contains) ?? false }.count
            Text(busy > 0 ? "正在后台起草聊过的 \(busy) 个前置，可以收起，好了刘海会亮绿点。" : ready.isEmpty ? "还有 \(left.count) 个前置待学，可以现在接着弄懂，也可以以后从待整理里打开：" : "前置的草稿好了，看过再写入：").foregroundStyle(.secondary)
            SideBar(side: side, owner: Side.Owner(path: path), openNote: openNote, study: capture.study)
            if !ready.isEmpty { Button("逐篇确认（\(ready.count)）") { capture.confirmAll(ready) }.buttonStyle(.borderedProminent) }
        }
        errorLine
        HStack {
            Button("在 Obsidian 里打开") { openNote(path) }
            Button("撤回") {
                Task { do { try await undoWrite(); capture.open(capture.current); await capture.refresh() } catch { capture.error = error.localizedDescription } }
            }
            Spacer()
            Button("好") { capture.open(nil) }.buttonStyle(.borderedProminent)
        }
    }
}

/// 一个文件的前后对比
struct DiffLines: View {
    let lines: [FileDiff.Line]
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(lines) { l in
                Text(l.kind == "gap" ? "…" : (l.kind == "add" ? "+ " : l.kind == "del" ? "− " : "  ") + l.text)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(l.kind == "add" ? Color.green.opacity(0.18) : l.kind == "del" ? Color.red.opacity(0.18) : .clear)
                    .foregroundStyle(l.kind == "add" || l.kind == "del" ? .primary : .secondary)
            }
        }
        .font(.callout).textSelection(.enabled)
    }
}

struct EditView: View {
    @ObservedObject var edit: Edit
    let ungrade: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("", selection: Binding(get: { edit.mode }, set: edit.set)) {
                    Text("改内容").tag(Edit.Mode.content)
                    Text("改题目").tag(Edit.Mode.title)
                    Text("删除").tag(Edit.Mode.delete)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(edit.busy || edit.written)
                Spacer()
                Button("关闭") { edit.open(nil) }.keyboardShortcut(.cancelAction).disabled(edit.busy)
            }
            Text(edit.path ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            switch edit.mode {
            case .content: content
            case .title: title
            case .delete: Text(edit.name).font(.headline).textSelection(.enabled)
            }
            if let e = edit.error { Text(e).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            ScrollView { changes.frame(maxWidth: .infinity, alignment: .leading) }
            footer
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var content: some View {
        HStack {
            TextField("想怎么改？例如：简略回答太长，压到两句", text: $edit.wish).textFieldStyle(.roundedBorder).onSubmit(edit.preview)
            if edit.busy { ProgressView().controlSize(.small) }
            Button("生成修改", action: edit.preview).disabled(edit.busy || edit.wish.isEmpty)
        }
        .disabled(edit.written)
    }

    @ViewBuilder private var title: some View {
        HStack {
            TextField("新题目，也是复习时的问题", text: Binding(get: { edit.title }, set: { edit.title = $0; edit.clear() }))
                .textFieldStyle(.roundedBorder).onSubmit(edit.preview)
            if edit.busy { ProgressView().controlSize(.small) }
            Button("预览", action: edit.preview).disabled(edit.title.isEmpty || edit.title == edit.name)
        }
        .disabled(edit.busy || edit.written)
        if !edit.written {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(edit.suggesting ? "AI 正在起名，也可以直接自己写" : edit.titles.isEmpty ? "可以让 AI 起几个" : "AI 起的，点一下就用").foregroundStyle(.secondary)
                    if edit.suggesting { ProgressView().controlSize(.small) }
                    else { Button(edit.titles.isEmpty ? "AI 起名" : "换一批", action: edit.suggest).buttonStyle(.link) }
                }
                .font(.caption)
                ForEach(edit.titles, id: \.self) { t in
                    Button(t) { edit.title = t; edit.preview() }.buttonStyle(.link).multilineTextAlignment(.leading)
                }
            }
        }
    }

    @ViewBuilder private var changes: some View {
        if edit.mode == .content { if let f = edit.files.first { DiffLines(lines: f.lines) } } else {
            let others = edit.files.filter { !$0.deleted }
            if edit.ready || edit.written {
                VStack(alignment: .leading, spacing: 8) {
                    Text(others.isEmpty ? "没有其他笔记链接着它。" : edit.mode == .title ? "同时更新 \(others.count) 篇笔记里的链接：" : "有 \(others.count) 篇笔记链接着它。列表里的这一项会去掉，句子里的链接会变成普通文字：")
                        .foregroundStyle(.secondary)
                    ForEach(others) { f in DisclosureGroup(f.name) { DiffLines(lines: f.lines.filter { $0.kind == "add" || $0.kind == "del" }) } }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(edit.written ? (edit.mode == .title ? "已改名" : edit.mode == .delete ? "已移到废纸篓" : "已写入")
                : edit.mode == .content && edit.ready ? "绿色是改后，红色是改前" : "确认前不会改动文件").foregroundStyle(.secondary)
            Spacer()
            if edit.written {
                if edit.canUngrade { Button("刚才的评判不算") { ungrade() }.help("题目不清楚造成的，按新题目重新考") }
                Button("撤回", action: edit.undo)
            } else if edit.mode == .delete {
                Button("移到废纸篓", role: .destructive, action: edit.write).disabled(!edit.ready)
            } else {
                Button(edit.mode == .title ? "改名" : "写入", action: edit.write).buttonStyle(.borderedProminent).disabled(!edit.ready)
            }
        }
        .disabled(edit.busy)
    }
}

struct NotesView: View {
    @ObservedObject var notes: Notes
    let maps: Maps
    let editable: Bool
    let open: (String) -> Void
    let manage: (String, Edit.Mode) -> Void
    let ask: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("搜索笔记，多个关键词用空格隔开", text: $notes.text).textFieldStyle(.roundedBorder).focused($focused)
                    .onChange(of: notes.text) { notes.search() }.onSubmit { notes.search(after: 0) }
                Button("问 AI") { ask(notes.text) }.disabled(notes.text.isEmpty).help("让 AI 从笔记里找答案")
            }
            if let e = notes.error { Text(e).font(.callout).foregroundStyle(.red) }
            if notes.text.isEmpty { MapView(maps: maps, editable: editable, open: open, manage: manage) } else {
            if notes.hits.isEmpty && notes.searched { Text("没有找到").foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(notes.hits) { h in
                        HStack(alignment: .firstTextBaseline) {
                            Button { open(h.id) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h.name).lineLimit(1)
                                    Text(h.line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help("在 Obsidian 里打开\n\(h.id)")
                            if editable { Menu("修改") {
                                Button("改内容") { manage(h.id, .content) }
                                Button("改题目") { manage(h.id, .title) }
                                Button("删除…") { manage(h.id, .delete) }
                            }
                            .fixedSize() }
                        }
                    }
                }
            }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { focused = true; notes.search(after: 0) }
    }
}
