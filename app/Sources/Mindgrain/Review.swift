import AppKit
import SwiftUI

enum Grade: String, CaseIterable {
    case right, partial, wrong
    var label: String { ["right": "对", "partial": "部分对", "wrong": "不对"][rawValue]! }
    var color: Color { self == .right ? .green : self == .partial ? .orange : .red }
}

struct Question {
    let id, text, path, kind: String
    let position, note: String?
    init?(_ j: JSON) {
        guard let id = j["id"] as? String, let text = j["question"] as? String, let path = j["path"] as? String else { return nil }
        (self.id, self.text, self.path) = (id, text, path)
        kind = j["kind"] as? String ?? ""
        position = j["position"] as? String
        note = j["note"] as? String
    }
    /// 元数据里的问题改名后不变；卡片的问题就是文件名。
    func moved(to: String, id: String?) -> Question? {
        var j: JSON = ["id": id ?? self.id, "question": id == nil ? text : ((to as NSString).lastPathComponent as NSString).deletingPathExtension, "path": to, "kind": kind]
        j["position"] = position
        j["note"] = note
        return Question(j)
    }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

@MainActor
final class Review: ObservableObject {
    enum Stage { case loading, asking, grading, answered, finished, setup, failed }

    @Published var stage = Stage.loading
    @Published var question: Question?
    @Published var answer = ""
    @Published var followUp = ""
    @Published var grade: Grade?
    @Published var due = ""
    @Published var feedback = ""
    @Published var talking = false
    /// 反馈说完并稍停之后才能去下一题，免得连点“提交”时直接跳走。
    @Published var canLeave = false
    /// 答错后有没有再说一遍或追问过。
    @Published var followedUp = false
    /// 现在看到的是笔记里现成的答案，还没让 AI 讲
    @Published var brief = false
    @Published var error: String?
    @Published var notice: String?
    @Published var summary: JSON = [:]
    @Published var today: [JSON] = []

    let core: Core
    /// 要去别的窗口时调用
    var leave: () -> Void = {}
    /// 换了知识库，别的页面跟着清空
    var switched: () -> Void = {}
    private(set) var vault = ""
    /// 外部库：只新建文档，不改原有的，所以不显示修改入口
    @Published private(set) var external = false
    private var more = false
    private var loadedOn = ""

    init(_ core: Core) { self.core = core }

    /// 本地日期，和核心那边一致。
    private var day: String { Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }

    /// 今天还剩几题，包括当前这题。
    var remaining: Int? {
        guard stage != .finished, let p = question?.position?.split(separator: "/").compactMap({ Int($0) }), p.count == 2 else { return nil }
        return max(0, p[1] - p[0] + (grade == nil ? 1 : 0))
    }

    /// 过了零点，没有正在答的题就换成新一天的。
    func newDay() { if stage == .finished || (stage == .asking && answer.isEmpty) { appear() } }

    /// 打开小窗时调用：正在答的题保留，隔天或已做完就重新取。
    func appear() {
        if stage == .grading || talking { return }
        if question == nil || loadedOn != day || stage == .finished || stage == .failed {
            if loadedOn != day { more = false }
            Task { await load() }
        }
    }

    func load() async {
        stage = .loading
        (answer, followUp, feedback, due) = ("", "", "", "")
        (grade, error, notice) = (nil, nil, nil)
        (canLeave, followedUp, brief) = (false, false, false)
        do {
            let s = try await core.call("state")
            vault = s["vault"] as? String ?? ""
            external = s["external"] as? Bool ?? false
        } catch {
            self.error = error.localizedDescription
            stage = .setup
            return
        }
        do {
            let r = try await core.call("next", ["more": more])
            loadedOn = day
            question = Question(r)
            if question != nil { stage = .asking; return }
            summary = r
            today = try await core.call("today")["reviewed"] as? [JSON] ?? []
            stage = .finished
        } catch {
            self.error = error.localizedDescription
            stage = .failed
        }
    }

    private func receive(_ e: JSON) {
        switch e["event"] as? String {
        case "graded": show(e); brief = e["brief"] as? Bool ?? false
        case "delta": feedback += e["text"] as? String ?? ""
        default: break
        }
    }

    private func show(_ r: JSON) {
        grade = (r["recorded"] as? String).flatMap(Grade.init)
        let days = (r["interval_days"] as? JSON)?["after"] as? Int
        due = days.map { $0 == 1 ? "明天再考" : "\($0) 天后再考" } ?? ""
        if r["newly_mastered"] != nil { due += "，已掌握" }
        stage = .answered
    }

    /// 运行一次会流式返回文字的请求。
    private func talk(_ method: String, _ params: JSON) {
        (error, notice) = (nil, nil)
        (talking, canLeave) = (true, false)
        Task {
            do { _ = try await core.call(method, params, onEvent: { [weak self] in self?.receive($0) }) } catch {
                self.error = error.localizedDescription
                if grade == nil { stage = .asking }
            }
            talking = false
            try? await Task.sleep(for: .milliseconds(700))
            canLeave = !talking
        }
    }

    func submit() {
        guard let q = question, stage == .asking, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        stage = .grading
        talk("answer", ["id": q.id, "text": answer])
    }

    func giveUp() {
        guard let q = question, stage == .asking else { return }
        stage = .grading
        talk("explain", ["id": q.id])
    }

    /// 看过现成的答案，还想听讲解。
    func explain() {
        guard let q = question, brief, !talking else { return }
        brief = false
        feedback += "\n\n**AI 讲解**\n\n"
        talk("explain", ["id": q.id, "more": true])
    }

    func ask() {
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let q = question, !text.isEmpty, !talking else { return }
        (followUp, brief) = ("", false)
        feedback += (feedback.isEmpty ? "" : "\n\n") + "**我：\(text)**\n\n"
        talk("ask", ["id": q.id, "text": text, "retell": grade == .wrong && !followedUp])
        followedUp = true
    }

    func next() {
        guard stage == .answered, canLeave else { return }
        Task { await load() }
    }

    func keepGoing() { more = true; Task { await load() } }

    /// 已经评过就是改判，否则是自己评。
    func set(_ g: Grade) {
        guard let q = question else { return }
        error = nil
        Task {
            do { let own = grade == nil; show(try await core.call(own ? "grade" : "regrade", ["id": q.id, "grade": g.rawValue])); if own { canLeave = true } }
            catch { self.error = error.localizedDescription }
        }
    }

    /// 笔记改名后，当前这题跟着换。
    func renamed(_ from: String, _ to: String, _ id: String?) {
        guard let q = question, q.path == from else { return }
        question = q.moved(to: to, id: id)
    }
    /// 这一题的笔记删掉了，直接去下一题。
    func deleted(_ path: String) { if question?.path == path { Task { await load() } } }
    /// 题目不好造成的评判不算，按新题目重新考。
    func ungrade() {
        guard let q = question, grade != nil else { return }
        Task {
            do { _ = try await core.call("ungrade", ["id": q.id]); await load() } catch { self.error = error.localizedDescription }
        }
    }

    func saveForLater() {
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let q = question, !text.isEmpty else { return }
        Task {
            do {
                _ = try await core.call("capture", ["id": q.id, "text": text])
                followUp = ""
                notice = "已记下，复习完再写进知识库"
            } catch { self.error = error.localizedDescription }
        }
    }

    func saveQuestions() {
        Task {
            do {
                let r = try await core.call("save_questions")
                summary["new_questions"] = 0
                notice = "已写进 \(r["file"] as? String ?? "知识库")"
            } catch { self.error = error.localizedDescription }
        }
    }

    func openNote(_ path: String? = nil) {
        leave()
        if let path = path ?? question?.path { openInObsidian("\(vault)/\(path)") }
    }

    private func use(_ path: String) async throws {
        _ = try await core.call("set_vault", ["path": path])
        switched()
        await load()
    }
    /// 换到用过的知识库。
    func switchVault(_ path: String, _ done: @escaping () -> Void) {
        guard path != vault else { return }
        Task { do { try await use(path) } catch { self.error = error.localizedDescription }; done() }
    }

    func chooseVault(_ done: @escaping () -> Void = {}) {
        leave()
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "选择知识库文件夹；新建一个空文件夹，就从头开始建"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let p = try await core.call("init_plan", ["path": url.path])
                if p["ready"] as? Bool != true {
                    guard Self.confirmInit(url.lastPathComponent, p) else { return }
                    _ = try await core.call("init_vault", ["path": url.path])
                }
                try await use(url.path); done()
            }
            catch { self.error = error.localizedDescription }
        }
    }
}

extension Review {
    /// 第一次用这个文件夹：说清会写什么，同意了才写。
    static func confirmInit(_ name: String, _ p: JSON) -> Bool {
        let a = NSAlert(), files = (p["files"] as? [String] ?? []).map { "· \($0)" }.joined(separator: "\n"), n = p["questions"] as? Int ?? 0
        if p["empty"] as? Bool == true {
            a.messageText = "把“\(name)”建成新的知识库？"
            a.informativeText = "会放好写作规范和总目录：\n\(files)"
        } else {
            a.messageText = "使用已有的“\(name)”？"
            a.informativeText = (p["mode"] as? String == "standard" ? "它已经是主题和卡片的格式，可以直接用。" : "它有自己的结构：可以复习、搜索和提问，也可以写入新卡片，但不会改动原有文档。")
                + "\n\n现在有 \(n) 篇可以直接复习。只会写入：\n\(files)"
        }
        a.addButton(withTitle: "开始使用")
        a.addButton(withTitle: "取消")
        return a.runModal() == .alertFirstButtonReturn
    }
}

/// 目前用 Obsidian 展示笔记。
func openInObsidian(_ file: String) {
    var c = URLComponents(string: "obsidian://open")!
    c.queryItems = [URLQueryItem(name: "path", value: file)]
    if let url = c.url { NSWorkspace.shared.open(url) }
}
