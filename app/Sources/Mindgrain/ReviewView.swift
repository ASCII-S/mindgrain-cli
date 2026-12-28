import SwiftUI

struct ReviewView: View {
    @ObservedObject var review: Review
    let editNote: (String) -> Void
    @FocusState private var focus: Field?
    enum Field { case answer, followUp }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch review.stage {
            case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .setup: setup
            case .failed: failed
            case .finished: finished
            case .asking, .grading, .answered: card
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: review.stage, initial: true) { _, s in focus = s == .asking ? .answer : s == .answered ? .followUp : nil }
    }

    @ViewBuilder private var card: some View {
        if let q = review.question {
            HStack {
                Text(q.folder).lineLimit(1).truncationMode(.head)
                Spacer()
                if q.kind == "new" { Text("新题") }
                if let p = q.position { Text(p).monospacedDigit() }
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(q.text).font(.title3.weight(.semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let n = q.note { Text(n).font(.caption).foregroundStyle(.orange) }
            if review.stage == .answered { result } else { answering }
        }
    }

    @ViewBuilder private var answering: some View {
        let busy = review.stage == .grading
        TextField("用自己的话回答，按回车提交", text: $review.answer, axis: .vertical)
            .textFieldStyle(.plain).lineLimit(5...12).focused($focus, equals: .answer)
            .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .disabled(busy).onSubmit(review.submit)
        errorLine
        Spacer(minLength: 0)
        HStack {
            Button("不知道", action: review.giveUp).disabled(busy)
            if review.error != nil { gradeMenu("自己评") }
            Spacer()
            if busy { ProgressView().controlSize(.small); Text("评判中").foregroundStyle(.secondary) }
            Button("提交", action: review.submit).keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent).disabled(busy || review.answer.isEmpty)
        }
    }

    @ViewBuilder private var result: some View {
        HStack(spacing: 8) {
            if let g = review.grade { Text(g.label).fontWeight(.semibold).foregroundStyle(g.color) }
            Text(review.due).foregroundStyle(.secondary)
            Spacer()
            gradeMenu("改判")
            Button("改笔记") { if let p = review.question?.path { editNote(p) } }
            Button("打开") { review.openNote() }.help("在 Obsidian 里打开")
        }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !review.answer.isEmpty { Text(review.answer).foregroundStyle(.secondary) }
                    Text(Self.markdown(review.feedback)).lineSpacing(3)
                    if review.talking {
                        HStack { ProgressView().controlSize(.small); Button("停止") { review.core.stop("review") }.buttonStyle(.link) }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            // 第一次反馈从头看；追问之后跟着最新的回复走
            .onChange(of: review.feedback) { if review.followedUp { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: review.talking) { if review.followedUp { proxy.scrollTo("end", anchor: .bottom) } }
        }
        errorLine
        HStack {
            TextField(retell ? "用自己的话再说一遍，或接着问" : "还有疑问就接着问", text: $review.followUp)
                .textFieldStyle(.roundedBorder).focused($focus, equals: .followUp).onSubmit(review.ask)
            if !review.followUp.isEmpty { Button("先记下", action: review.saveForLater).help("不现在弄懂，存为待解问题") }
            nextButton
        }
    }

    /// 答错后先请用户再说一遍；不强制，“下一题”只是不突出。
    private var retell: Bool { review.grade == .wrong && !review.followedUp }
    @ViewBuilder private var nextButton: some View {
        let b = Button("下一题", action: review.next).keyboardShortcut(.rightArrow, modifiers: .command).help("⌘→").disabled(!review.canLeave)
        if retell { b } else { b.buttonStyle(.borderedProminent) }
    }

    @ViewBuilder private var finished: some View {
        let empty = review.summary["no_questions"] != nil
        Text(empty ? "这个知识库还没有可以复习的问题" : "今天的量做完了").font(.title3.weight(.semibold))
        if let t = review.summary["total"] as? [String: Int] {
            Text("学习中 \(t["learning"] ?? 0)，已掌握 \(t["mastered"] ?? 0)，未开始 \(t["unstarted"] ?? 0)").foregroundStyle(.secondary)
        }
        if empty { Text("先让 agent 给笔记出题，再回来复习。").foregroundStyle(.secondary) }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(review.today.enumerated()), id: \.offset) { _, r in
                    let g = (r["grade"] as? String).flatMap(Grade.init)
                    HStack(alignment: .firstTextBaseline) {
                        Text(g?.label ?? "未记录").foregroundStyle(g?.color ?? .secondary).frame(width: 46, alignment: .leading)
                        Button(r["question"] as? String ?? "") { review.openNote(r["path"] as? String) }.buttonStyle(.plain).multilineTextAlignment(.leading)
                        Spacer()
                        Text(String((r["next_due"] as? String ?? "").suffix(5))).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        errorLine
        HStack {
            if let n = review.summary["new_questions"] as? Int, n > 0 {
                Button("把 \(n) 个新问题写进知识库", action: review.saveQuestions)
            }
            Spacer()
            if review.summary["can_continue"] as? Bool == true { Button("再来几题", action: review.keepGoing).buttonStyle(.borderedProminent) }
        }
    }

    @ViewBuilder private var setup: some View {
        Text("选择知识库").font(.title3.weight(.semibold))
        Text("需要是已经用 mindgrain init 初始化过的文件夹。").foregroundStyle(.secondary)
        errorLine
        Button("选择文件夹", action: { review.chooseVault() }).buttonStyle(.borderedProminent)
    }

    @ViewBuilder private var failed: some View {
        Text("没能取到题目").font(.title3.weight(.semibold))
        errorLine
        Button("重试") { Task { await review.load() } }.buttonStyle(.borderedProminent)
    }

    @ViewBuilder private var errorLine: some View {
        if let e = review.error { Text(e).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        else if let n = review.notice { Text(n).font(.callout).foregroundStyle(.secondary) }
    }

    private func gradeMenu(_ title: String) -> some View {
        Menu(title) { ForEach(Grade.allCases, id: \.self) { g in Button(g.label) { review.set(g) } } }.fixedSize()
    }

    /// 加粗自己处理：标准规则在中文标点旁边认不出 **。
    static func markdown(_ s: String) -> AttributedString {
        let re = try! NSRegularExpression(pattern: "`[^`\\n]*`|\\*\\*(?=\\S)([^\\n]*?\\S)\\*\\*"), all = s as NSString
        var out = AttributedString(), last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: all.length)) where m.range(at: 1).location != NSNotFound {
            out += inline(all.substring(with: NSRange(location: last, length: m.range.location - last)))
            var bold = inline(all.substring(with: m.range(at: 1)))
            for run in bold.runs { bold[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(.stronglyEmphasized) }
            out += bold
            last = m.range.upperBound
        }
        return out + inline(all.substring(from: last))
    }
    /// 只处理行内格式，保留换行。
    private static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
