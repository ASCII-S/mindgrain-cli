import AppKit

/// 从浏览器当前页面取选中位置附近的正文。读的是浏览器已经显示的内容，不联网，也不用登录信息。
struct Page: @unchecked Sendable {
    private let area: AXUIElement
    let url: String

    /// 先从焦点元素往上找；焦点在地址栏之类的地方时，再从窗口里往下找。
    static func find(focus: AXUIElement?, window: AXUIElement?) -> Page? {
        if let p = Page(from: focus) { return p }
        var queue = [window].compactMap { $0 }, i = 0
        while i < queue.count && i < 400 {
            let now = queue[i]
            i += 1
            if value(now, kAXRoleAttribute) as? String == "AXWebArea" { return Page(from: now) }
            queue += value(now, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return nil
    }

    /// e 是焦点元素。文字取自最里层的页面，网址取最外层的，这样嵌套页面里也对。
    private init?(from e: AXUIElement?) {
        var e = e, inner: AXUIElement?, link = ""
        for _ in 0..<60 {
            guard let now = e else { break }
            if Self.value(now, kAXRoleAttribute) as? String == "AXWebArea" {
                inner = inner ?? now
                if let u = Self.value(now, "AXURL") as? URL, u.scheme?.hasPrefix("http") == true { link = u.absoluteString }
            }
            e = Self.value(now, kAXParentAttribute).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        }
        guard let inner, !link.isEmpty else { return nil }
        (area, url) = (inner, link)
    }

    static let marks = ("【选中：", "】")
    /// 选中位置前后各若干字，尽量在段落处断开。页面很大时要一点时间，放到后台做。
    func around(_ selected: String, each limit: Int = 2000) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            AXUIElementSetMessagingTimeout(area, 2)
            // 浏览器第一次被读取时，内容可能要等一下才准备好
            for wait in [0, 200, 500] {
                if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
                if let s = read(selected, limit) { return s }
            }
            return nil
        }.value
    }

    private func read(_ selected: String, _ limit: Int) -> String? {
        guard let first = Self.value(area, "AXStartTextMarker"), let last = Self.value(area, "AXEndTextMarker") else { return nil }
        let picked = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        var before = "", after = ""
        if let range = Self.value(area, "AXSelectedTextMarkerRange"), CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() {
            let r = range as! AXTextMarkerRange
            before = text(first, AXTextMarkerRangeCopyStartMarker(r)) ?? ""
            after = text(AXTextMarkerRangeCopyEndMarker(r), last) ?? ""
        }
        if before.isEmpty && after.isEmpty {
            guard let all = text(first, last), let at = all.range(of: picked) else { return nil }
            (before, after) = (String(all[..<at.lowerBound]), String(all[at.upperBound...]))
        }
        let a = Self.tidy(before), b = Self.tidy(after)
        let head = Self.cut(String(a.reversed()), limit), tail = Self.cut(b, limit)
        guard head.count + tail.count > 20 else { return nil }
        return String(head.reversed()) + Self.marks.0 + picked.prefix(500) + Self.marks.1 + tail
    }

    /// 超长时截到最近的换行；附近没有换行就直接截。
    private static func cut(_ s: String, _ limit: Int) -> String {
        guard s.count > limit else { return s }
        let part = s.prefix(limit)
        guard let nl = part.lastIndex(of: "\n"), part.distance(from: part.startIndex, to: nl) > limit / 2 else { return String(part) }
        return String(part[..<nl])
    }
    private static func tidy(_ s: String) -> String {
        // 图片占位符，以及网页图标字体用的私有字符
        s.replacingOccurrences(of: "[\u{FFFC}\u{E000}-\u{F8FF}]", with: " ", options: .regularExpression).replacingOccurrences(of: "[ \\t\u{00A0}]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\n\\s*\\n+", with: "\n", options: .regularExpression)
    }

    private func text(_ a: AnyObject, _ b: AnyObject) -> String? {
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
