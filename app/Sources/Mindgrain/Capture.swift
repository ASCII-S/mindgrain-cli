import AppKit
import SwiftUI

struct Captured: Identifiable {
    struct Turn { let mine: Bool; let text: String }
    let id, text, app, title, url: String
    let image: String?
    let talk: [Turn]
    init?(_ j: JSON) {
        guard let id = j["id"] as? String else { return nil }
        let s = j["source"] as? JSON ?? [:]
        self.id = id
        text = j["text"] as? String ?? ""
        image = j["image"] as? String
        (app, title, url) = (s["app"] as? String ?? "", s["title"] as? String ?? "", s["url"] as? String ?? "")
        talk = (j["talk"] as? [JSON] ?? []).map { Turn(mine: $0["from"] as? String == "user", text: $0["text"] as? String ?? "") }
    }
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

    let core: Core
    init(_ core: Core) { self.core = core }

    func refresh() async {
        do { items = (try await core.call("capture_list")["items"] as? [JSON] ?? []).compactMap(Captured.init) }
        catch { self.error = error.localizedDescription }
    }

    func add(text: String?, image: String?, source: Source) async {
        var p: JSON = ["source": source.json]
        if let text { p["text"] = text }
        if let image { p["image"] = image }
        do {
            let c = Captured(try await core.call("capture_new", p))
            if let image { try? FileManager.default.removeItem(atPath: image) }
            if asked == nil && !drafting { open(c) }
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func open(_ c: Captured?) {
        current = c
        (question, reply, wish, error, saved) = ("", "", "", nil, nil)
        (hasDraft, similar) = (false, [])
    }

    func ask() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = current, !text.isEmpty, asked == nil else { return }
        (question, reply, error) = ("", "", nil)
        asked = text
        Task {
            do {
                let r = try await core.call("capture_ask", ["id": c.id, "text": text], onEvent: { [weak self] in self?.reply += $0["text"] as? String ?? "" })
                if current?.id == c.id { current = Captured(r) }
            } catch {
                self.error = error.localizedDescription
                question = text
            }
            (asked, reply) = (nil, "")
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
                folders = try await core.call("folders")["folders"] as? [String] ?? []
                let r = try await core.call("draft", p)
                title = r["title"] as? String ?? ""
                folder = r["folder"] as? String ?? ""
                body = r["text"] as? String ?? ""
                similar = r["similar"] as? [String] ?? []
                (hasDraft, wish) = (true, "")
            } catch { self.error = error.localizedDescription }
            drafting = false
        }
    }

    func write() {
        guard let c = current else { return }
        error = nil
        Task {
            do {
                saved = try await core.call("write", ["draft": draft, "id": c.id])["path"] as? String
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// 按要求修改一篇已有的笔记：先看改动，确认后写入。
@MainActor
final class Edit: ObservableObject {
    struct Line: Identifiable { let id: Int; let kind, text: String }
    @Published var path: String?
    @Published var wish = ""
    @Published var busy = false
    @Published var lines: [Line] = []
    @Published var error: String?
    @Published var written = false
    private var change: JSON?
    let core: Core
    init(_ core: Core) { self.core = core }

    func open(_ p: String?) {
        path = p
        (wish, lines, error, written, change) = ("", [], nil, false, nil)
    }
    func propose() {
        guard let path, !busy, !wish.isEmpty else { return }
        (busy, error, lines, change, written) = (true, nil, [], nil, false)
        Task {
            do {
                let r = try await core.call("edit", ["path": path, "text": wish])
                if self.path == path {
                    change = r["change"] as? JSON
                    lines = (r["diff"] as? [JSON] ?? []).enumerated().map { Line(id: $0, kind: $1["kind"] as? String ?? "", text: $1["text"] as? String ?? "") }
                }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func write() {
        guard let change else { return }
        Task { do { _ = try await core.call("write", ["change": change]); written = true } catch { self.error = error.localizedDescription } }
    }
    func undo() {
        Task { do { _ = try await core.call("undo_write"); written = false } catch { self.error = error.localizedDescription } }
    }
}
