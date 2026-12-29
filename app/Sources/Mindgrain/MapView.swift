import SwiftUI

/// 知识库的 map 树。由脚本读出，不经过 AI；一次取全，之后逐层看都不用等。
@MainActor
final class Maps: ObservableObject {
    struct Branch: Decodable, Hashable { let group: String?; let label, claim: String; let children, refs: [String] }
    struct Node: Decodable { let path, name, purpose, rule: String; let parent: String?; let branches: [Branch]; let unlinked, children, signals: [String]; let cards: Int }
    private struct Tree: Decodable { let top: String; let maps: [Node] }

    @Published private(set) var all: [String: Node] = [:]
    @Published private(set) var at = ""
    @Published private(set) var opened: Set<Branch> = []
    @Published var whole = false
    @Published var error: String?
    private(set) var top = ""
    private let core: Core
    init(_ core: Core) { self.core = core }

    var here: Node? { all[at] ?? all[top] }
    /// 从最顶层到这一层
    var trail: [Node] {
        var out: [Node] = [], now = here
        while let n = now { out.insert(n, at: 0); now = n.parent.flatMap { all[$0] } }
        return out
    }

    func reset() { (all, at, opened, whole, error) = ([:], "", [], false, nil) }
    /// 每次打开都重读：文档随时可能手动改过。停在原来那一层。
    func load() {
        Task {
            do {
                let tree = try JSONDecoder().decode(Tree.self, from: JSONSerialization.data(withJSONObject: try await core.call("map_tree")))
                let first = all.isEmpty
                (top, all, error) = (tree.top, Dictionary(uniqueKeysWithValues: tree.maps.map { ($0.path, $0) }), nil)
                if first || all[at] == nil { go(top) }
            } catch { self.error = error.localizedDescription }
        }
    }
    /// 先只看每一支的结论；内容少，或者没写结论的，直接摊开。
    func go(_ path: String) {
        at = path
        opened = here.map { n in Set(n.branches.filter { n.children.count <= 9 || $0.claim.isEmpty }) } ?? []
        whole = false
    }
    func toggle(_ b: Branch) { if opened.remove(b) == nil { opened.insert(b) } }

    struct Row: Identifiable { let id: String; let depth: Int; let node: Node?; let text: String }
    /// 往下看两层，只列 map；更深的点进去再看，空的合成一行。
    var rows: [Row] {
        var out: [Row] = []
        func walk(_ n: Node, _ depth: Int) {
            let subs = n.children.compactMap { all[$0] }
            for s in subs where !s.children.isEmpty {
                out.append(Row(id: s.path, depth: depth, node: s, text: s.name))
                if depth < 1 { walk(s, depth + 1) }
            }
            let empty = subs.filter { $0.children.isEmpty }
            if !empty.isEmpty { out.append(Row(id: n.path + "#空", depth: depth, node: nil, text: "还空着 \(empty.count) 个：" + empty.map(\.name).joined(separator: "、"))) }
        }
        if let here { walk(here, 0) }
        return out
    }
}

private func plain(_ s: String) -> String { s.replacingOccurrences(of: "`", with: "") }

struct MapView: View {
    @ObservedObject var maps: Maps
    let editable: Bool
    let open: (String) -> Void
    let manage: (String, Edit.Mode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let e = maps.error { Text(e).font(.callout).foregroundStyle(.red) }
            if let n = maps.here {
                crumbs
                if maps.whole { overview } else { level(n) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { maps.load() }
    }

    private var crumbs: some View {
        HStack(spacing: 4) {
            let trail = maps.trail
            ForEach(trail, id: \.path) { n in
                if n.path != trail.first?.path { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary) }
                if n.path == trail.last?.path { Text(n.name).fontWeight(.semibold).lineLimit(1).layoutPriority(1) }
                else { Button(n.name) { maps.go(n.path) }.buttonStyle(.plain).foregroundStyle(.secondary).lineLimit(1) }
            }
            if let n = trail.last { Text("\(n.cards) 篇").font(.caption).foregroundStyle(.secondary).fixedSize() }
            Spacer(minLength: 8)
            if let n = trail.last, n.path.hasSuffix(".md") { Button("打开") { open(n.path) }.buttonStyle(.link).help("在 Obsidian 里打开这个 map").fixedSize() }
            Button(maps.whole ? "看这一层" : "看全貌") { maps.whole.toggle() }.buttonStyle(.link).fixedSize()
        }
        .font(.callout)
    }

    private func level(_ n: Maps.Node) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 4) {
                    if !n.purpose.isEmpty { Text(plain(n.purpose)).font(.callout).lineLimit(2).help(n.purpose) }
                    if !n.rule.isEmpty { Text("分法：\(plain(n.rule))").font(.caption).foregroundStyle(.secondary).lineLimit(2).help(n.rule) }
                    ForEach(n.signals, id: \.self) { Label($0, systemImage: "lightbulb").font(.caption).foregroundStyle(.orange.opacity(0.9)).lineLimit(2).help($0) }
                }
                .padding(.bottom, 8)
                ForEach(Array(n.branches.enumerated()), id: \.offset) { i, b in
                    if let g = b.group, i == 0 || n.branches[i - 1].group != g { Text(g).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, i == 0 ? 0 : 8).padding(.leading, 8) }
                    branch(b)
                }
                if !n.unlinked.isEmpty { branch(Maps.Branch(group: nil, label: "没写进大纲", claim: n.unlinked.map(noteName).joined(separator: "、"), children: n.unlinked, refs: [])) }
            }
        }
        .id(n.path)
    }

    /// 只有一个子 map 的分支，点一下直接进去；其他的点开看下级。
    @ViewBuilder private func branch(_ b: Maps.Branch) -> some View {
        let only = b.children.count == 1 && b.refs.isEmpty ? maps.all[b.children[0]] : nil, on = b.label.isEmpty || maps.opened.contains(b)
        if !b.label.isEmpty {
            Row { if let only { maps.go(only.path) } else { maps.toggle(b) } } content: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plain(b.label)).fontWeight(.medium)
                        if !b.claim.isEmpty { Text(plain(b.claim)).font(.caption).foregroundStyle(.secondary).lineLimit(on ? 4 : 2) }
                    }
                    Spacer(minLength: 8)
                    Text(count(b)).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    Image(systemName: only != nil ? "chevron.right" : on ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).frame(width: 10)
                }
            }
        }
        if on && only == nil {
            ForEach(b.children, id: \.self) { child($0, ref: false) }
            ForEach(b.refs, id: \.self) { child($0, ref: true) }
        }
    }
    private func count(_ b: Maps.Branch) -> String {
        let n = b.children.reduce(0) { $0 + (maps.all[$1]?.cards ?? 1) }
        return n > 0 ? "\(n) 篇" : b.children.isEmpty ? "引用" : "还空着"
    }

    private func child(_ path: String, ref: Bool) -> some View {
        let map = maps.all[path]
        return Row { if map != nil { maps.go(path) } else { open(path) } } content: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: ref ? "arrow.up.right" : map != nil ? "folder" : "doc.text").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                Text(map?.name ?? noteName(path)).font(.callout).lineLimit(1)
                Spacer(minLength: 8)
                if let map { Text(map.cards > 0 ? "\(map.cards) 篇" : "还空着").font(.caption).foregroundStyle(.secondary) }
            }
            .opacity(ref || map?.children.isEmpty == true ? 0.6 : 1).padding(.leading, 12)
        }
        .help(ref ? "引用别处的：\(path)" : map != nil ? path : "在 Obsidian 里打开\n\(path)")
        .contextMenu {
            if path.hasSuffix(".md") { Button("在 Obsidian 里打开") { open(path) } }
            if map == nil && editable {
                Button("改内容") { manage(path, .content) }
                Button("改题目") { manage(path, .title) }
                Button("删除…") { manage(path, .delete) }
            }
        }
    }

    private var overview: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if maps.rows.isEmpty { Text("下面没有子 map").font(.callout).foregroundStyle(.secondary).padding(8) }
                ForEach(maps.rows) { r in
                    if let n = r.node {
                        Row { maps.go(n.path) } content: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(n.name).font(.callout.weight(r.depth < 1 ? .medium : .regular)).lineLimit(1).layoutPriority(1)
                                Text(plain(n.purpose)).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                                Spacer(minLength: 4)
                                if r.depth == 1, n.children.contains(where: { maps.all[$0] != nil }) { Image(systemName: "ellipsis").font(.caption).foregroundStyle(.tertiary).help("下面还有子 map") }
                                Text("\(n.cards)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .padding(.leading, CGFloat(r.depth) * 16)
                        }
                    } else { Text(r.text).font(.caption).foregroundStyle(.tertiary).lineLimit(1).help(r.text).padding(.leading, CGFloat(r.depth) * 16 + 8).padding(.vertical, 2) }
                }
            }
        }
    }
}

/// 整行可点，鼠标移上去有底色。
private struct Row<Content: View>: View {
    let run: () -> Void
    @ViewBuilder let content: Content
    // 只有命令行工具时编译不了 @State
    private final class Hover: ObservableObject { @Published var on = false }
    @StateObject private var hover = Hover()
    init(run: @escaping () -> Void, @ViewBuilder content: () -> Content) { (self.run, self.content) = (run, content()) }
    var body: some View {
        Button(action: run) {
            content.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 4)
                .background(.white.opacity(hover.on ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover.on = $0 }
    }
}
