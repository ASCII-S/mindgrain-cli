import AppKit

/// 从用户正在看的窗口取选中位置附近的正文。读的是屏幕上那个应用已经显示的内容，不联网，也不用登录信息。
/// 依次试三种：网页类界面（浏览器和 Electron 应用）、文本框（终端、编辑器、备忘录）、窗口里的全部文字。
struct Page: @unchecked Sendable {
    private let web: AXUIElement?, field: AXUIElement?, window: AXUIElement?
    /// 只有真正的网址才有值；应用内部的地址对用户没用。
    let url: String

    init?(focus: AXUIElement?, window: AXUIElement?) {
        guard focus != nil || window != nil else { return nil }
        // 先从焦点元素往上找；焦点在地址栏之类的地方时，再从窗口里往下找
        let found = Self.webArea(above: focus) ?? Self.webArea(in: window)
        (web, url) = (found?.0, found?.1 ?? "")
        let role = focus.flatMap { Self.value($0, kAXRoleAttribute) as? String } ?? ""
        let secret = focus.flatMap { Self.value($0, kAXSubroleAttribute) as? String } == kAXSecureTextFieldSubrole
        field = [kAXTextAreaRole, kAXTextFieldRole].contains(role) && !secret ? focus : nil
        self.window = window
    }

    private static func webArea(in window: AXUIElement?) -> (AXUIElement, String)? {
        var queue = [window].compactMap { $0 }, i = 0
        while i < queue.count && i < 400 {
            let now = queue[i]
            i += 1
            if value(now, kAXRoleAttribute) as? String == "AXWebArea" { return webArea(above: now) }
            queue += value(now, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return nil
    }

    /// 文字取自最里层的页面，网址取最外层的，这样嵌套页面里也对。
    private static func webArea(above e: AXUIElement?) -> (AXUIElement, String)? {
        var e = e, inner: AXUIElement?, link = ""
        for _ in 0..<60 {
            guard let now = e else { break }
            if value(now, kAXRoleAttribute) as? String == "AXWebArea" {
                inner = inner ?? now
                if let u = value(now, "AXURL") as? URL, u.scheme?.hasPrefix("http") == true { link = u.absoluteString }
            }
            e = value(now, kAXParentAttribute).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        }
        return inner.map { ($0, link) }
    }

    static let marks = ("【选中：", "】")
    /// 选中位置前后各若干字，尽量在段落处断开。页面很大时要一点时间，放到后台做。
    func around(_ selected: String, each limit: Int = 2000) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            for e in [web, field, window].compactMap({ $0 }) { AXUIElementSetMessagingTimeout(e, 2) }
            // 应用第一次被读取时，内容可能要等一下才准备好
            for wait in [0, 200, 500] {
                if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
                if let s = fromWeb(selected, limit) ?? fromField(selected, limit) { return s }
            }
            // 一个窗口里可能有好几个页面，焦点所在的那个里没有，再找整个窗口
            for root in [web, window].compactMap({ $0 }) { if let s = fromWindow(root, selected, limit) { return s } }
            return nil
        }.value
    }

    private func fromWeb(_ selected: String, _ limit: Int) -> String? {
        guard let web, let v = Self.value(web, "AXSelectedTextMarkerRange"), CFGetTypeID(v) == AXTextMarkerRangeGetTypeID() else { return nil }
        let range = v as! AXTextMarkerRange, from = AXTextMarkerRangeCopyStartMarker(range), to = AXTextMarkerRangeCopyEndMarker(range)
        // 没有选中时，这里给的是光标位置，不能当成选中的地方
        guard let picked = Self.ask(web, "AXStringForTextMarkerRange", range) as? String, !Self.bare(picked).isEmpty else { return nil }
        let a = Self.ask(web, "AXUIElementForTextMarker", from).flatMap { scope(of: $0 as! AXUIElement) }
        let b = Self.ask(web, "AXUIElementForTextMarker", to).flatMap { scope(of: $0 as! AXUIElement) }
        var first = Self.value(web, "AXStartTextMarker"), last = Self.value(web, "AXEndTextMarker")
        if let a, let b, CFEqual(a, b), let r = Self.ask(web, "AXTextMarkerRangeForUIElement", a), CFGetTypeID(r) == AXTextMarkerRangeGetTypeID(),
           let t = Self.ask(web, "AXStringForTextMarkerRange", r) as? String, t.count >= picked.count {
            first = AXTextMarkerRangeCopyStartMarker(r as! AXTextMarkerRange)
            last = AXTextMarkerRangeCopyEndMarker(r as! AXTextMarkerRange)
        }
        guard let first, let last else { return nil }
        return Self.join(text(web, first, from) ?? "", selected, text(web, to, last) ?? "", limit)
    }

    /// 选中位置所在的那一块，不含旁边的侧栏和列表。从里往外找，先碰到哪个算哪个：
    /// 应用标明的正文区；够高的分区；够高，而且左右还有别的栏。都没有就返回 nil，用整页。
    private func scope(of e: AXUIElement) -> AXUIElement? {
        guard let tall = (web ?? window).flatMap(Self.frame)?.height, tall > 0 else { return nil }
        var now = e
        for _ in 0..<60 {
            if let web, CFEqual(now, web) { return nil }
            let mark = Self.value(now, kAXSubroleAttribute) as? String
            if mark == "AXLandmarkMain" { return now }
            guard let up = Self.value(now, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { return nil }
            let parent = up as! AXUIElement
            if let f = Self.frame(now), f.height >= tall / 2 {
                if mark == "AXLandmarkRegion" { return now }
                let beside = (Self.value(parent, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(50).contains {
                    guard let o = Self.frame($0) else { return false }
                    return o.height >= tall / 2 && o.width > 40 && (o.maxX <= f.minX + 2 || o.minX >= f.maxX - 2)
                }
                if beside { return now }
            }
            now = parent
        }
        return nil
    }
    private static func frame(_ e: AXUIElement) -> CGRect? {
        var r = CGRect()
        guard let v = value(e, "AXFrame"), CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue(v as! AXValue, .cgRect, &r) else { return nil }
        return r
    }
    private static func ask(_ e: AXUIElement, _ name: String, _ with: AnyObject) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyParameterizedAttributeValue(e, name as CFString, with, &v) == .success ? v : nil
    }

    private func fromField(_ selected: String, _ limit: Int) -> String? {
        guard let field, let all = Self.value(field, kAXValueAttribute) as? String else { return nil }
        var r = CFRange()
        if let v = Self.value(field, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue(v as! AXValue, .cfRange, &r), r.length > 0,
           let at = Range(NSRange(location: r.location, length: r.length), in: all), Self.bare(String(all[at])) == Self.bare(selected) {
            return Self.join(String(all[..<at.lowerBound]), selected, String(all[at.upperBound...]), limit)
        }
        return Self.search(all, selected, limit)
    }

    /// 应用不说选中在哪里时，把窗口里的文字按顺序拼起来再找，找到后只留它所在的那一块。
    private func fromWindow(_ root: AXUIElement, _ selected: String, _ limit: Int) -> String? {
        let all = Self.lines(in: root), key = Self.bare(selected)
        guard !key.isEmpty else { return nil }
        // 选中的可能是一行里的一部分，也可能跨好几行
        let spot = all.first { Self.bare($0.1).contains(key) } ?? all.first { let t = Self.bare($0.1); return t.count > 3 && key.hasPrefix(t) }
        let part = spot.flatMap { scope(of: $0.0) }.map { Self.lines(in: $0) } ?? all
        return Self.search(part.map(\.1).joined(separator: "\n"), selected, limit)
    }
    /// 窗口可能很大，限定个数和时间。
    private static func lines(in root: AXUIElement) -> [(AXUIElement, String)] {
        var stack = [root], out: [(AXUIElement, String)] = [], n = 0
        let end = Date.now.addingTimeInterval(2)
        while let now = stack.popLast(), n < 5000, Date.now < end {
            n += 1
            let role = value(now, kAXRoleAttribute) as? String
            if role == kAXStaticTextRole || role == kAXTextAreaRole {
                if let t = value(now, kAXValueAttribute) as? String, !t.isEmpty { out.append((now, t)) }
                continue
            }
            stack += (value(now, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed()
        }
        return out
    }

    /// 不计空白地找选中的文字。出现多次又隔得很远时分不清是哪一处，宁可不带。
    static func search(_ all: String, _ selected: String, _ limit: Int) -> String? {
        let chars = Array(all), at = chars.indices.filter { !chars[$0].isWhitespace }, key = Array(bare(selected))
        guard !key.isEmpty, at.count >= key.count else { return nil }
        let hits = (0...(at.count - key.count)).filter { i in chars[at[i]] == key[0] && key.indices.allSatisfy { chars[at[i + $0]] == key[$0] } }
        guard let one = hits.first, let last = hits.last, at[last] - at[one] < limit else { return nil }
        return join(String(chars[..<at[one]]), selected, String(chars[(at[one + key.count - 1] + 1)...]), limit)
    }
    private static func bare(_ s: String) -> String { s.filter { !$0.isWhitespace } }

    private static func join(_ before: String, _ selected: String, _ after: String, _ limit: Int) -> String? {
        let head = cut(String(tidy(before).reversed()), limit), tail = cut(tidy(after), limit)
        guard head.count + tail.count > 20 else { return nil }
        return String(head.reversed()) + marks.0 + selected.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500) + marks.1 + tail
    }

    /// 超长时截到最近的换行；附近没有换行就直接截。
    private static func cut(_ s: String, _ limit: Int) -> String {
        guard s.count > limit else { return s }
        let part = s.prefix(limit)
        guard let nl = part.lastIndex(of: "\n"), part.distance(from: part.startIndex, to: nl) > limit / 2 else { return String(part) }
        return String(part[..<nl])
    }
    private static func tidy(_ s: String) -> String {
        // 图片占位符，以及图标字体用的私有字符
        s.replacingOccurrences(of: "[\u{FFFC}\u{E000}-\u{F8FF}]", with: " ", options: .regularExpression).replacingOccurrences(of: "[ \\t\u{00A0}]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\n\\s*\\n+", with: "\n", options: .regularExpression)
    }

    private func text(_ area: AXUIElement, _ a: AnyObject, _ b: AnyObject) -> String? {
        var range: AnyObject?, out: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(area, "AXTextMarkerRangeForUnorderedTextMarkers" as CFString, [a, b] as CFArray, &range) == .success, let range,
              AXUIElementCopyParameterizedAttributeValue(area, "AXStringForTextMarkerRange" as CFString, range, &out) == .success else { return nil }
        return out as? String
    }
    private static func value(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
}
