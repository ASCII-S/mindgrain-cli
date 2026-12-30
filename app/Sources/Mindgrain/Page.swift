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
            return fromWindow(selected, limit)
        }.value
    }

    private func fromWeb(_ selected: String, _ limit: Int) -> String? {
        guard let web, let first = Self.value(web, "AXStartTextMarker"), let last = Self.value(web, "AXEndTextMarker") else { return nil }
        if let range = Self.value(web, "AXSelectedTextMarkerRange"), CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() {
            let r = range as! AXTextMarkerRange
            let before = text(web, first, AXTextMarkerRangeCopyStartMarker(r)) ?? "", after = text(web, AXTextMarkerRangeCopyEndMarker(r), last) ?? ""
            if !before.isEmpty || !after.isEmpty { return Self.join(before, selected, after, limit) }
        }
        return text(web, first, last).flatMap { Self.search($0, selected, limit) }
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

    /// 应用不说选中在哪里时，把窗口里的文字按顺序拼起来再找。窗口可能很大，限定个数和时间。
    private func fromWindow(_ selected: String, _ limit: Int) -> String? {
        var stack = [web ?? window].compactMap { $0 }, lines: [String] = [], n = 0
        let end = Date.now.addingTimeInterval(2)
        while let now = stack.popLast(), n < 5000, Date.now < end {
            n += 1
            let role = Self.value(now, kAXRoleAttribute) as? String
            if role == kAXStaticTextRole || role == kAXTextAreaRole {
                if let t = Self.value(now, kAXValueAttribute) as? String, !t.isEmpty { lines.append(t) }
                continue
            }
            stack += (Self.value(now, kAXChildrenAttribute) as? [AXUIElement] ?? []).reversed()
        }
        return Self.search(lines.joined(separator: "\n"), selected, limit)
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
