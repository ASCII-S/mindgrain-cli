import AppKit
import SwiftUI

struct Captured: Identifiable {
    /// cited：引用了 notes 里的第几篇，从 1 开始
    struct Turn { let mine: Bool; let text: String; let cited: [Int] }
    let id, text, app, title, url: String
    let image: String?
    let talk: [Turn]
    /// 问知识库时才有：给 AI 看过的笔记
    let notes: [String]?
    /// 没说要留，下次问知识库时会清掉
    let temp: Bool
    /// 选中位置前后的正文，以及带不带上
    let context: String?
    let contextOn: Bool
    /// 手动加进来一起看的材料
    struct Extra: Identifiable {
        static let file = "文件"
        let id, text, app, title: String, image: String?
        var from: String { [app, title].filter { !$0.isEmpty }.joined(separator: " · ") }
        var label: String { app == Self.file ? title : text.isEmpty ? (title.isEmpty ? "图片" : title) : String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24)).replacingOccurrences(of: "\n", with: " ") }
    }
    let extras: [Extra]
    /// 旁路记下的前置：在哪里、哪句话里遇到的
    let concept: (from: String, quote: String)?
    init?(_ j: JSON) {
        guard let id = j["id"] as? String else { return nil }
        let s = j["source"] as? JSON ?? [:]
        self.id = id
        text = j["text"] as? String ?? ""
        image = j["image"] as? String
        (app, title, url) = (s["app"] as? String ?? "", s["title"] as? String ?? "", s["url"] as? String ?? "")
        talk = (j["talk"] as? [JSON] ?? []).map { Turn(mine: $0["from"] as? String == "user", text: $0["text"] as? String ?? "", cited: $0["cited"] as? [Int] ?? []) }
        notes = j["notes"] as? [String]
        temp = j["temp"] as? Bool ?? false
        extras = (j["extras"] as? [JSON] ?? []).map {
            let s = $0["source"] as? JSON ?? [:]
            return Extra(id: $0["id"] as? String ?? "", text: $0["text"] as? String ?? "", app: s["app"] as? String ?? "", title: s["title"] as? String ?? "", image: $0["image"] as? String)
        }
        let page = j["context"] as? JSON
        context = page?["text"] as? String
        concept = (j["concept"] as? JSON).map { ($0["from"] as? String ?? "", $0["quote"] as? String ?? "") }
        contextOn = page != nil && page?["off"] as? Bool != true
    }
    /// 一问一答算一轮
    struct Round: Identifiable { let id: Int; let question: String; var answers: [Turn] = [] }
    var rounds: [Round] {
        talk.reduce(into: []) { out, t in
            if t.mine || out.isEmpty { out.append(Round(id: out.count, question: t.mine ? t.text : "")) }
            if !t.mine { out[out.count - 1].answers.append(t) }
        }
    }
    /// 刚开始问知识库，核心那边还没有记录
    static let asking = Captured(["id": "", "notes": [String](), "temp": true])!
    var owner: Side.Owner { Side.Owner(id: id, title: label) }
    var label: String { text.isEmpty ? "截图" : String(text.prefix(80)).replacingOccurrences(of: "\n", with: " ") }
}

@MainActor
final class Capture: ObservableObject {
    @Published var items: [Captured] = []
    @Published var current: Captured?
    @Published var question = ""
    @Published var asked: String?
    @Published var reply = ""
    @Published var error: String?
    @Published var notice: String?
    /// 点开来看的旧问答；最新一轮总是展开的
    @Published var openRounds: Set<Int> = []
    /// 问知识库的输入框
    @Published var vaultQuestion = ""
    /// 正在答的是哪一条；这次给 AI 看的笔记，nil 表示还在找
    @Published var askedID: String?
    @Published var reading: [String]?
    @Published var found = 0

    /// 正在起草或修改要写进知识库的内容
    @Published var drafting = false
    @Published var title = ""
    @Published var folder = ""
    @Published var body = ""
    @Published var folders: [String] = []
    @Published var similar: [String] = []
    @Published var wish = ""
    @Published var hasDraft = false
    @Published var saved: String?
    /// 挂到哪个目录；空表示不挂
    @Published var maps: [String] = []
    @Published var map = ""
    /// 要新建的主题：文件夹、它的 map 和上级里的一行，和卡片一起写入
    struct Topic: Equatable {
        var name = "", parent = "", purpose = ""
        var json: JSON { ["name": name, "parent": parent, "purpose": purpose] }
    }
    @Published var topic: Topic?
    /// 能放新主题的上级；总目录排在最前
    var parents: [String] { maps.filter { !$0.hasSuffix("_inbox.md") }.sorted { $0.filter { $0 == "/" }.count < $1.filter { $0 == "/" }.count } }
    var topicReady: Bool { topic.map { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty } ?? true }
    @Published var attaching = false
    @Published var attachError: String?
    @Published var attached: [FileDiff] = []
    private var attach: JSON?
    private var attachRun = 0

    let core: Core, side: Side
    init(_ core: Core) {
        self.core = core
        side = Side(core)
        side.changed = { [weak self] in self?.show($0) }
    }

    func refresh() async {
        do { let r = try await core.call("capture_list"); side.load(r); show(r) }
        catch { self.error = error.localizedDescription }
    }
    private func show(_ r: JSON) {
        items = (r["items"] as? [JSON] ?? []).compactMap(Captured.init)
        // 记了前置的问知识库会随之留下
        if asked == nil, let c = items.first(where: { $0.id == current?.id }) { current = c }
    }
    /// 前置排在它的主人下面，缩进显示。
    var sorted: [(item: Captured, child: Bool)] {
        var out: [(Captured, Bool)] = [], used = Set<String>()
        for c in items where !side.owners(c.id).contains(where: { n in items.contains { $0.id == n.owner.id } }) {
            out.append((c, false))
            for n in side.of(c.owner) { if let i = n.item, used.insert(i).inserted, let x = items.first(where: { $0.id == i }) { out.append((x, true)) } }
        }
        return out + items.filter { i in !out.contains { $0.0.id == i.id } }.map { ($0, false) }
    }
    /// 去单独弄懂一个前置；还没聊过就先帮忙把问题写好。
    func study(_ id: String) {
        guard let c = items.first(where: { $0.id == id }) else { return }
        open(c)
        if side.ready.contains(id) { return openAhead(c) }
        if c.talk.isEmpty { question = "\(c.text)是什么？" }
    }
    /// 打开后台备好的草稿。
    private func openAhead(_ c: Captured) {
        guard !drafting else { return }
        drafting = true
        Task {
            do { try await fill(try await core.call("side_draft", ["id": c.id])) } catch { self.error = error.localizedDescription }
            drafting = false
        }
    }
    /// 一篇篇确认：写入或跳过后自动到下一篇。
    @Published var queue: [String] = []
    /// 连着确认时，刚写好的上一篇
    @Published var wrote: String?
    /// 已经在逐篇确认；跳过的不再重新排进来
    private var confirming = false
    func confirmAll(_ ids: [String]) { (queue, wrote, confirming) = (ids, nil, true); advance() }
    func advance() {
        while let id = queue.first {
            queue.removeFirst()
            if side.ready.contains(id) { return study(id) }
        }
        let last = wrote
        (wrote, confirming) = (nil, false)
        open(nil)
        if let last { notice = "已写入《\(noteName(last))》" }
    }
    func ready(for path: String) -> [String] { side.of(Side.Owner(path: path)).compactMap(\.item).filter(side.ready.contains) }
    /// 从前置回到它的主人。
    func parent(_ c: Captured) -> Captured? { side.owners(c.id).lazy.compactMap { n in self.items.first { $0.id == n.owner.id } }.first }

    /// 正在取前后的内容；提问要等它取完
    @Published var readingPage = false
    @Published var showPage = false
    /// 这一条试过，但没取到
    @Published var noPage: String?
    private var page: Task<Void, Never>?
    static let pageKey = "pageContext"
    static var pageOn: Bool { UserDefaults.standard.object(forKey: pageKey) as? Bool ?? true }

    private func readPage(_ page: Page, _ text: String, for id: String) {
        readingPage = true
        self.page = Task {
            let found = await page.around(text)
            if let found { await setContext(id, ["text": found]) } else { noPage = id }
            readingPage = false
        }
    }
    private func setContext(_ id: String, _ p: JSON) async {
        do {
            let c = Captured(try await core.call("capture_context", p.merging(["id": id]) { a, _ in a }))
            if current?.id == id { current = c }
        } catch { self.error = error.localizedDescription }
    }
    func toggleContext(_ c: Captured) {
        guard asked == nil, !drafting else { return }
        Task { await setContext(c.id, ["off": c.contextOn]); await refresh() }
    }

    func add(text: String?, image: String?, source: Source) async {
        var p: JSON = ["source": source.json]
        if let text { p["text"] = text }
        if let image { p["image"] = image }
        do {
            let c = Captured(try await core.call("capture_new", p))
            if let image { try? FileManager.default.removeItem(atPath: image) }
            if asked == nil && !drafting { open(c) }
            if let c, let text, let p = source.page, Self.pageOn { readPage(p, text, for: c.id) }
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    /// 点开看的那份材料
    @Published var shownExtra: String?
    /// 加进正在聊的提问；没有在聊的，第一份用来新开一次。source 是选中时所在的窗口。
    func attach(_ list: [Material], source: Source? = nil) async {
        var into = saved == nil && current?.id.isEmpty == false ? current?.id : nil
        // 知识库的第一个问题还在答，这时还没有记录可以加
        if into == nil && (asked != nil || drafting) { list.compactMap(\.image).forEach { try? FileManager.default.removeItem(atPath: $0) }; notice = "等这个回答完再加"; return }
        var added = 0, problems: [String] = []
        for m in list {
            if let p = m.problem { problems.append(p); continue }
            let from = m.title.isEmpty ? source ?? Source(app: "剪贴板") : Source(app: Captured.Extra.file, title: m.title)
            guard let id = into else {
                await add(text: m.text, image: m.image, source: from)
                into = current?.id
                continue
            }
            var p: JSON = ["id": id, "source": from.json]
            if let t = m.text { p["text"] = t }
            if let i = m.image { p["image"] = i }
            do {
                let c = Captured(try await core.call("capture_add", p))
                if current?.id == id { current = c }
                added += 1
            } catch { problems.append(error.localizedDescription) }
            if let i = m.image { try? FileManager.default.removeItem(atPath: i) }
        }
        error = problems.isEmpty ? nil : problems.joined(separator: "\n")
        if added > 0 { notice = hasDraft ? "已加入，重新起草时会用到" : asked != nil ? "已加入，下一个问题会带上" : nil }
    }
    func drop(_ e: Captured.Extra) {
        guard let id = current?.id else { return }
        Task {
            do { let c = Captured(try await core.call("capture_drop", ["id": id, "key": e.id])); if current?.id == id { current = c } } catch { self.error = error.localizedDescription }
        }
    }

    func open(_ c: Captured?) {
        current = c
        shownExtra = nil
        (question, wish, error, notice, saved) = ("", "", nil, nil, nil)
        (hasDraft, similar, topic) = (false, [], nil)
        openRounds = []
        dropAttach()
    }

    func ask() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = current, !text.isEmpty, asked == nil else { return }
        (question, reply, error) = ("", "", nil)
        openRounds = []
        (asked, askedID, reading) = (text, c.id, nil)
        let vault = c.notes != nil
        var p: JSON = ["text": text]
        if !c.id.isEmpty { p["id"] = c.id }
        Task {
            await page?.value
            do {
                let r = try await core.call(vault ? "vault_ask" : "capture_ask", p, onEvent: { [weak self] in
                    guard let self else { return }
                    if let n = $0["notes"] as? [String] { (reading, found) = (n, $0["found"] as? Int ?? 0) }
                    reply += $0["text"] as? String ?? ""
                })
                if current?.id == c.id { current = Captured(r) }
            } catch {
                self.error = error.localizedDescription
                if current?.id == c.id { question = text }
            }
            (asked, askedID, reply) = (nil, nil, "")
            if vault { await refresh() }
        }
    }

    /// 新开一次对知识库的提问。
    func askVault(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, asked == nil, !drafting else { return }
        open(.asking)
        (question, vaultQuestion) = (text, "")
        ask()
    }

    func keep(_ c: Captured) {
        Task {
            do {
                let kept = Captured(try await core.call("capture_keep", ["id": c.id]))
                if current?.id == c.id { current = kept }
            } catch { self.error = error.localizedDescription }
            await refresh()
        }
    }

    func discard(_ c: Captured) {
        Task {
            do { _ = try await core.call("capture_remove", ["id": c.id]) } catch { self.error = error.localizedDescription }
            if current?.id == c.id { open(nil) }
            await refresh()
        }
    }

    private var draft: JSON { ["title": title, "folder": folder, "text": body] }

    /// 起草；已有草稿时按 wish 再改。
    func makeDraft() {
        guard let c = current, !drafting, asked == nil else { return }
        var p: JSON = ["id": c.id]
        if hasDraft {
            guard !wish.isEmpty else { return }
            p["draft"] = draft
            p["text"] = wish
        }
        (drafting, error) = (true, nil)
        Task {
            do {
                // 重写时保留用户选过的目录
                let chosen = hasDraft ? map : nil, kept = topic
                try await fill(try await core.call("draft", p), map: chosen, topic: kept)
            } catch { self.error = error.localizedDescription }
            drafting = false
        }
    }
    private func fill(_ r: JSON, map chosen: String? = nil, topic kept: Topic? = nil) async throws {
        let f = try await core.call("folders")
        folders = f["folders"] as? [String] ?? []
        maps = f["maps"] as? [String] ?? []
        title = r["title"] as? String ?? ""
        folder = r["folder"] as? String ?? ""
        body = r["text"] as? String ?? ""
        similar = r["similar"] as? [String] ?? []
        (hasDraft, wish) = (true, "")
        let t = r["topic"] as? JSON
        if let new = chosen == nil ? t.map({ Topic(name: $0["name"] as? String ?? "", parent: $0["parent"] as? String ?? "", purpose: $0["purpose"] as? String ?? "") }) : kept { return start(new) }
        let m = chosen ?? r["map"] as? String ?? ""
        if let a = r["attach"] as? JSON, chosen == nil {
            dropAttach()
            (map, attach, attached) = (m, a, FileDiff.list(r))
        } else { choose(m) }
    }

    private func dropAttach() {
        attachRun += 1
        (attach, attached, attachError, attaching) = (nil, [], nil, false)
    }
    /// 改成放进新主题；不给就从空白开始填。
    func start(_ t: Topic? = nil) {
        dropAttach()
        map = ""
        topic = t ?? Topic(parent: parents.first ?? "")
    }
    /// 选目录：卡片放进它的文件夹，并预览挂在哪个分支下。
    func choose(_ m: String) {
        (map, topic) = (m, nil)
        dropAttach()
        guard !m.isEmpty else { return }
        let dir = (m as NSString).deletingLastPathComponent
        folder = dir.isEmpty ? "." : dir
        attaching = true
        let run = attachRun
        Task {
            do {
                let r = try await core.call("attach", ["path": m, "draft": draft])
                guard run == attachRun else { return }
                attach = r["attach"] as? JSON
                attached = FileDiff.list(r)
            } catch {
                guard run == attachRun else { return }
                attachError = error.localizedDescription
            }
            attaching = false
        }
    }

    func write() {
        guard let c = current else { return }
        error = nil
        var p: JSON = ["draft": draft, "id": c.id]
        if let topic { p["topic"] = topic.json } else if let attach { p["attach"] = attach }
        // 单独点开一篇写入的，同一个主人的其他草稿也接着确认
        if !confirming { queue = side.owners(c.id).flatMap { side.of($0.owner) }.compactMap(\.item).filter { $0 != c.id && side.ready.contains($0) } }
        Task {
            do {
                let path = try await core.call("write", p)["path"] as? String ?? ""
                await refresh()
                side.ahead(Side.Owner(path: path)) { id in self.items.first { $0.id == id }?.talk.isEmpty == false }
                if queue.contains(where: side.ready.contains) { (wrote, confirming) = (path, true); advance() } else { (queue, wrote, confirming, saved) = ([], nil, false, path) }
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// 一个文件的改动预览
struct FileDiff: Identifiable {
    struct Line: Identifiable { let id: Int; let kind, text: String }
    let path: String, deleted: Bool, lines: [Line]
    var id: String { path }
    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    init(_ j: JSON) {
        path = j["path"] as? String ?? ""
        deleted = j["deleted"] as? Bool ?? false
        lines = (j["diff"] as? [JSON] ?? []).enumerated().map { Line(id: $0, kind: $1["kind"] as? String ?? "", text: $1["text"] as? String ?? "") }
    }
    /// 只看改动和紧挨着的一行
    var near: [Line] {
        lines.indices.filter { i in lines[i].kind != "gap" && [i - 1, i, i + 1].contains { lines.indices.contains($0) && ["add", "del"].contains(lines[$0].kind) } }.map { lines[$0] }
    }
    static func list(_ j: JSON) -> [FileDiff] { (j["files"] as? [JSON] ?? []).map(FileDiff.init) }
}

/// 改内容、改题目或删除一篇笔记：先看改动，确认后写入，可以撤回。
@MainActor
final class Edit: ObservableObject {
    enum Mode { case content, title, delete }
    @Published var path: String?
    @Published var mode = Mode.content
    @Published var wish = ""
    @Published var title = ""
    @Published var titles: [String] = []
    /// 正在后台起名，不影响自己输入
    @Published var suggesting = false
    private var titled: String?
    @Published var busy = false
    @Published var files: [FileDiff] = []
    @Published var error: String?
    @Published var written = false
    /// 改名后，刚才那题的评判可以不算
    @Published var canUngrade = false
    /// 改名或撤回改名后通知复习界面：旧路径、新路径、新的问题 ID
    var renamed: (String, String, String?) -> Void = { _, _, _ in }
    var gradedPath: () -> String? = { nil }
    var deleted: (String) -> Void = { _ in }
    private var plan: JSON?
    let core: Core
    init(_ core: Core) { self.core = core }

    var name: String { (((path ?? "") as NSString).lastPathComponent as NSString).deletingPathExtension }

    func open(_ p: String?, _ m: Mode = .content) {
        path = p
        if p != nil { Task { _ = try? await core.call("warm") } }
        set(m)
    }
    func set(_ m: Mode) {
        mode = m
        (wish, title, written, canUngrade) = ("", name, false, false)
        clear()
        if m == .title && titled != path { suggest() }
        if m == .delete { preview() }
    }
    func clear() { (files, plan, error) = ([], nil, nil) }

    private func run(_ method: String, _ params: JSON, _ done: @escaping (JSON) -> Void) {
        guard let path, !busy else { return }
        clear()
        busy = true
        Task {
            do {
                let r = try await core.call(method, params.merging(["path": path]) { a, _ in a })
                if self.path == path { done(r) }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func preview() {
        written = false
        let (method, params): (String, JSON) = switch mode {
        case .content: ("edit", ["text": wish])
        case .title: ("plan_rename", ["title": title])
        case .delete: ("plan_delete", [:])
        }
        run(method, params) { [weak self] r in
            self?.plan = r["plan"] as? JSON
            self?.files = FileDiff.list(r)
        }
    }
    func suggest() {
        guard let path else { return }
        (titled, titles, suggesting) = (path, [], true)
        Task {
            var got: [String] = [], failed: String?
            do { got = try await core.call("suggest_titles", ["path": path])["titles"] as? [String] ?? [] } catch { failed = error.localizedDescription }
            // 等的时候换了别的笔记，这次的结果就不要了
            guard titled == path else { return }
            (titles, suggesting) = (got, false)
            if let failed { titled = nil; if self.path == path && mode == .title { error = failed } }
        }
    }
    var ready: Bool { plan != nil && !busy }

    func write() {
        guard let plan, let old = path, !busy else { return }
        busy = true
        Task {
            do {
                let graded = gradedPath() == old
                let r = try await core.call("write", ["plan": plan])
                written = true
                if mode == .title, let to = r["path"] as? String {
                    path = to
                    renamed(old, to, r["id"] as? String)
                    canUngrade = graded
                }
                if mode == .delete { deleted(old) }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func undo() {
        guard !busy else { return }
        busy = true
        Task {
            do {
                let r = try await core.call("undo_write")
                if mode == .title, let to = r["path"] as? String, let from = r["from"] as? String {
                    path = to
                    renamed(from, to, r["id"] as? String)
                }
                (written, canUngrade) = (false, false)
                clear()
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

/// 在知识库里搜索笔记。
@MainActor
final class Notes: ObservableObject {
    struct Hit: Identifiable { let id, line: String; var name: String { ((id as NSString).lastPathComponent as NSString).deletingPathExtension } }
    @Published var text = ""
    @Published var hits: [Hit] = []
    @Published var error: String?
    @Published var searched = false
    private var task: Task<Void, Never>?
    let core: Core
    init(_ core: Core) { self.core = core }
    /// 停下打字片刻后再搜。
    func search(after ms: Int = 250) {
        task?.cancel()
        let text = text
        task = Task {
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled else { return }
            do {
                let r = try await core.call("search", ["text": text])
                guard !Task.isCancelled else { return }
                hits = (r["hits"] as? [JSON] ?? []).map { Hit(id: $0["path"] as? String ?? "", line: $0["line"] as? String ?? "") }
                (error, searched) = (nil, !text.isEmpty)
            } catch { self.error = error.localizedDescription }
        }
    }
}
