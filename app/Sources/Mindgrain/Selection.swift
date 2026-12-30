import AppKit

struct Source {
    var app = "", title = "", url = ""
    var page: Page?
    var json: JSON { ["app": app, "title": title, "url": url].filter { !$0.value.isEmpty } }
}

/// 取当前应用里选中的文字。只在用户按快捷键时调用，不在后台监听。
@MainActor
enum Selection {
    /// 没有授权时弹出系统提示。
    static var allowed: Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    static func source() -> Source {
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return Source() }
        return source(of: app)
    }
    static func source(of app: NSRunningApplication) -> Source {
        var s = Source(app: app.localizedName ?? "")
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if let w = element(root, kAXFocusedWindowAttribute) { s.title = value(w, kAXTitleAttribute) as? String ?? "" }
        s.page = Page(focus: element(root, kAXFocusedUIElementAttribute), window: element(root, kAXFocusedWindowAttribute) ?? element(root, kAXMainWindowAttribute))
        s.url = s.page?.url ?? ""
        return s
    }

    static func text() async -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if let f = element(root, kAXFocusedUIElementAttribute), let t = value(f, kAXSelectedTextAttribute) as? String,
           !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return t }
        return await copied()
    }

    /// 选中的文字，或者在访达里选中的文件。
    static func picked() async -> [Material] {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" { return await copied { Material.paste($0) } ?? [] }
        guard let t = await text(), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return [Material(text: t)]
    }

    /// 有些应用不提供选中的文字，就模拟一次复制，再把剪贴板恢复原样。
    private static func copied() async -> String? { await copied { $0.string(forType: .string) } }
    private static func copied<T>(_ read: (NSPasteboard) -> T?) async -> T? {
        for _ in 0..<20 where !CGEventSource.flagsState(.combinedSessionState).intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]).isEmpty {
            try? await Task.sleep(for: .milliseconds(30))
        }
        let board = NSPasteboard.general
        let saved = (board.pasteboardItems ?? []).map { old in
            let new = NSPasteboardItem()
            for t in old.types { if let d = old.data(forType: t) { new.setData(d, forType: t) } }
            return new
        }
        let before = board.changeCount
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: down)
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
        for _ in 0..<20 where board.changeCount == before { try? await Task.sleep(for: .milliseconds(25)) }
        guard board.changeCount != before else { return nil }
        let got = read(board)
        board.clearContents()
        if !saved.isEmpty { board.writeObjects(saved) }
        return got
    }

    private static func value(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = value(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// 用系统自带的框选截图。用户取消时返回 nil。
    static func screenshot() async -> String? {
        let file = FileManager.default.temporaryDirectory.appending(path: "mindgrain-\(UUID().uuidString).png").path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-i", "-x", file]
        await withCheckedContinuation { c in
            p.terminationHandler = { _ in c.resume() }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume() }
        }
        return FileManager.default.fileExists(atPath: file) ? file : nil
    }
}
