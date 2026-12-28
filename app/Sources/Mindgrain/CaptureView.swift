import SwiftUI

struct CaptureView: View {
    @ObservedObject var capture: Capture
    let shoot: () -> Void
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
        .onChange(of: capture.current?.id, initial: true) { focused = capture.current != nil }
        .task { await capture.refresh() }
    }

    @ViewBuilder private var errorLine: some View {
        if let e = capture.error { Text(e).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
    }

    @ViewBuilder private var list: some View {
        HStack {
            Text("待整理").font(.title3.weight(.semibold))
            Spacer()
            Button("截图提问", action: shoot)
        }
        errorLine
        if capture.items.isEmpty {
            Text("在任何软件里选中文字，按 ⌃⌥Q 提问；按 ⌃⌥S 框选截图。\n收下的内容先放在这里，确认后才写进知识库。").foregroundStyle(.secondary).lineSpacing(4)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(capture.items) { c in
                    HStack(alignment: .firstTextBaseline) {
                        Button { capture.open(c) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.label).lineLimit(1)
                                Text([c.app, c.title].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button("不留") { capture.discard(c) }.buttonStyle(.link)
                    }
                }
            }
        }
    }

    @ViewBuilder private func chat(_ c: Captured) -> some View {
        HStack {
            Button { capture.open(nil) } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help("返回待整理")
            if let u = URL(string: c.url), !c.url.isEmpty { Link(c.title.isEmpty ? c.url : c.title, destination: u).lineLimit(1) }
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
                    if !c.text.isEmpty {
                        Text(c.text).lineLimit(c.talk.isEmpty ? 12 : 4).foregroundStyle(.secondary).padding(.leading, 10)
                            .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 2) }
                    }
                    ForEach(Array(c.talk.enumerated()), id: \.offset) { _, t in turn(t.mine, t.text) }
                    if let a = capture.asked {
                        turn(true, a)
                        turn(false, capture.reply)
                        HStack { ProgressView().controlSize(.small); Button("停止") { capture.core.stop("ask") }.buttonStyle(.link) }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: capture.reply) { proxy.scrollTo("end", anchor: .bottom) }
        }
        errorLine
        HStack {
            TextField(c.talk.isEmpty ? "想问什么？例如：这是什么意思" : "接着问，或用自己的话说一遍", text: $capture.question)
                .textFieldStyle(.roundedBorder).focused($focused).onSubmit(capture.ask).disabled(capture.drafting)
            if capture.drafting { ProgressView().controlSize(.small); Text("起草中").foregroundStyle(.secondary) }
            else {
                Button("不留") { capture.discard(c) }.disabled(capture.asked != nil)
                Button("沉淀成卡片", action: capture.makeDraft).buttonStyle(.borderedProminent).disabled(capture.asked != nil)
            }
        }
    }

    private func turn(_ mine: Bool, _ text: String) -> some View {
        Text(mine ? AttributedString(text) : ReviewView.markdown(text)).fontWeight(mine ? .semibold : .regular).lineSpacing(3)
    }

    @ViewBuilder private var draft: some View {
        HStack {
            Button { capture.hasDraft = false } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help("返回对话")
            TextField("标题，也是复习时的问题", text: $capture.title).textFieldStyle(.roundedBorder).font(.headline)
        }
        Picker("放在", selection: $capture.folder) { ForEach(capture.folders, id: \.self) { Text($0).tag($0) } }
        if !capture.similar.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("可能相关的旧笔记，先看看是不是已经有了：").foregroundStyle(.secondary)
                ForEach(capture.similar, id: \.self) { p in
                    Button((p as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "")) { openNote(p) }.buttonStyle(.link).lineLimit(1)
                }
            }
            .font(.caption)
        }
        TextEditor(text: $capture.body).font(.system(.callout, design: .monospaced)).scrollContentBackground(.hidden)
            .padding(6).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        errorLine
        HStack {
            TextField("想让 AI 怎么改？也可以直接在上面改", text: $capture.wish).textFieldStyle(.roundedBorder).onSubmit(capture.makeDraft)
            if capture.drafting { ProgressView().controlSize(.small) }
            Button("写入知识库", action: capture.write).buttonStyle(.borderedProminent).disabled(capture.drafting || capture.title.isEmpty)
        }
        .disabled(capture.drafting)
    }

    @ViewBuilder private func done(_ path: String) -> some View {
        Text("已写入知识库").font(.title3.weight(.semibold))
        Text(path).foregroundStyle(.secondary).textSelection(.enabled)
        Text("明天开始复习。").foregroundStyle(.secondary)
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

struct EditView: View {
    @ObservedObject var edit: Edit

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("改笔记").font(.title3.weight(.semibold))
                Spacer()
                Button("关闭") { edit.open(nil) }.keyboardShortcut(.cancelAction)
            }
            Text(edit.path ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            HStack {
                TextField("想怎么改？例如：简略回答太长，压到两句", text: $edit.wish).textFieldStyle(.roundedBorder).onSubmit(edit.propose)
                if edit.busy { ProgressView().controlSize(.small) }
                Button("生成修改", action: edit.propose).disabled(edit.busy || edit.wish.isEmpty)
            }
            if let e = edit.error { Text(e).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(edit.lines) { l in
                        Text(l.kind == "gap" ? "…" : (l.kind == "add" ? "+ " : l.kind == "del" ? "− " : "  ") + l.text)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(l.kind == "add" ? Color.green.opacity(0.18) : l.kind == "del" ? Color.red.opacity(0.18) : .clear)
                            .foregroundStyle(l.kind == "add" || l.kind == "del" ? .primary : .secondary)
                    }
                }
                .font(.callout).textSelection(.enabled)
            }
            HStack {
                Text(edit.written ? "已写入" : edit.lines.isEmpty ? "确认前不会改动文件" : "绿色是改后，红色是改前").foregroundStyle(.secondary)
                Spacer()
                if edit.written { Button("撤回", action: edit.undo) }
                else { Button("写入", action: edit.write).buttonStyle(.borderedProminent).disabled(edit.lines.isEmpty || edit.busy) }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
