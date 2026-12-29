import SwiftUI

/// 旁路：把前置知识先记在旁边。不管用在哪里，说清楚主人是谁就行：一次提问（id）或一篇文档（path）。
@MainActor
final class Side: ObservableObject {
    struct Owner: Equatable {
        var id: String?, path: String?, title = ""
        var json: JSON { ["id": id, "path": path, "title": title].compactMapValues { $0 } }
        func same(_ o: Owner) -> Bool { (id != nil && id == o.id) || (path != nil && path == o.path) }
    }
    struct Note: Identifiable {
        let id, term: String, owner: Owner, item, path: String?, maybe: [String]
        init(_ j: JSON) {
            let o = j["owner"] as? JSON ?? [:]
            id = j["key"] as? String ?? ""
            term = j["term"] as? String ?? ""
            owner = Owner(id: o["id"] as? String, path: o["path"] as? String, title: o["title"] as? String ?? "")
            (item, path, maybe) = (j["item"] as? String, j["path"] as? String, j["maybe"] as? [String] ?? [])
        }
    }
    @Published private(set) var notes: [Note] = []
    @Published var error: String?
    /// 正在后台起草的、起草好等确认的待学条目
    @Published private(set) var drafting: Set<String> = []
    @Published private(set) var ready: Set<String> = []
    /// 待学条目变了，用到它的界面跟着更新
    var changed: (JSON) -> Void = { _ in }
    let core: Core
    init(_ core: Core) { self.core = core }

    func load(_ r: JSON) {
        notes = (r["side"] as? [JSON] ?? []).map(Note.init)
        ready = Set((r["items"] as? [JSON] ?? []).filter { i in (i["ahead"] as? JSON)?["talk"] as? Int == (i["talk"] as? [JSON])?.count }.compactMap { $0["id"] as? String })
    }
    /// 主人成文后，把已经聊过的前置在后台起草好。没聊过的不动。
    func ahead(_ o: Owner, talked: (String) -> Bool) {
        for id in of(o).compactMap(\.item) where talked(id) && !ready.contains(id) && !drafting.contains(id) {
            drafting.insert(id)
            Task {
                do { let r = try await core.call("draft_ahead", ["id": id]); load(r); changed(r) }
                catch { self.error = "“\(notes.first { $0.item == id }?.term ?? "前置")”没能起草：\(error.localizedDescription)" }
                drafting.remove(id)
            }
        }
    }
    func of(_ o: Owner) -> [Note] { notes.filter { $0.owner.same(o) } }
    /// 这一条待学的是谁的前置
    func owners(_ item: String) -> [Note] { notes.filter { $0.item == item } }

    private func run(_ method: String, _ p: JSON) {
        error = nil
        Task {
            do { let r = try await core.call(method, p); load(r); changed(r) } catch { self.error = error.localizedDescription }
        }
    }
    func add(_ o: Owner, _ term: String, _ quote: String) { run("side_add", ["owner": o.json, "term": term, "quote": quote]) }
    func remove(_ n: Note) { run("side_remove", ["key": n.id]) }
    func link(_ n: Note, _ path: String) { run("side_link", ["key": n.id, "path": path]) }
}

func noteName(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

/// 一行前置：已有的点开原文，待学的点开它自己的对话。没有就不占地方。
struct SideBar: View {
    @ObservedObject var side: Side
    let owner: Side.Owner
    let openNote: (String) -> Void
    /// nil 表示现在不能离开去学
    var study: ((String) -> Void)?

    var body: some View {
        let notes = side.of(owner)
        if !notes.isEmpty {
            HStack(spacing: 8) {
                Text("前置").foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(notes) { chip($0) } }
                }
            }
            .font(.caption)
        }
        if let e = side.error { Text(e).font(.caption).foregroundStyle(.red) }
    }

    private func chip(_ n: Side.Note) -> some View {
        HStack(spacing: 5) {
            Button { if let p = n.path { openNote(p) } else if let i = n.item { study?(i) } } label: {
                HStack(spacing: 4) {
                    let ready = n.item.map(side.ready.contains) ?? false
                    if n.item.map(side.drafting.contains) ?? false { ProgressView().controlSize(.mini) } else {
                        Image(systemName: n.path != nil ? "checkmark.circle.fill" : ready ? "doc.text.fill" : "circle.dashed").foregroundStyle(n.path != nil ? .green : ready ? .blue : .orange)
                    }
                    Text(n.term).lineLimit(1)
                    if ready { Text("待确认").foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(n.path == nil && study == nil)
            .help(n.path.map { "库里已有，点开看：\(noteName($0))" } ?? "待学，点开单独弄懂它")
            Button { side.remove(n) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).padding(3).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("不算前置")
        }
        .padding(.leading, 8).padding(.trailing, 5).padding(.vertical, 3)
        .background(.white.opacity(0.1), in: Capsule())
    }
}

/// 库里有名字相近的，请用户认一下，免得重复学。
struct SideMaybe: View {
    @ObservedObject var side: Side
    let item: String
    let openNote: (String) -> Void
    let linked: () -> Void
    var body: some View {
        if let n = side.owners(item).first, !n.maybe.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("库里有名字相近的，是同一个就不用再学：").foregroundStyle(.secondary)
                ForEach(n.maybe, id: \.self) { p in
                    HStack {
                        Button(noteName(p)) { openNote(p) }.buttonStyle(.link).lineLimit(1).help("在 Obsidian 里打开")
                        Button("就是它") { side.link(n, p); linked() }.controlSize(.mini)
                    }
                }
            }
            .font(.caption)
        }
    }
}
