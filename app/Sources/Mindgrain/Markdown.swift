import AppKit
import SwiftUI

/// 显示一段 Markdown。用系统的文本控件，可以跨段选中和复制。
struct RichText: NSViewRepresentable {
    enum Style { case normal, muted, strong, title, raw }
    let text: String
    var style = Style.normal
    /// 大于 0 时，[2]、[1, 3] 里不超过它的编号变成可以点的链接
    var notes = 0
    static let note = "mindgrain-note"
    /// 有它时，选中一个词会浮出“记为前置”；给出选中的词和它所在的句子
    var onMark: ((String, String) -> Void)?
    /// 已经记过的词，在第一次出现的地方加下划线
    var marks: [String] = []

    final class Coordinator: NSObject, NSTextViewDelegate {
        var shown: (String, Style, Int, [String])?
        var open: OpenURLAction?
        func textView(_ v: NSTextView, clickedOnLink link: Any, at i: Int) -> Bool {
            guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return false }
            open?(url)
            return true
        }
    }
    /// 面板没有焦点时，第一下点击也直接开始选字。
    final class Field: NSTextView {
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) {
            if window?.isKeyWindow == false { window?.makeKey() }
            window?.makeFirstResponder(self)
            chip.removeFromSuperview()
            // 这里会一直等到松开鼠标
            super.mouseDown(with: e)
            offer()
        }

        var onMark: ((String, String) -> Void)?
        private lazy var chip: NSButton = {
            let b = NSButton(title: "记为前置", target: self, action: #selector(mark))
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            b.layer?.cornerRadius = 6
            b.attributedTitle = NSAttributedString(string: "记为前置", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
            b.frame.size = CGSize(width: 64, height: 21)
            return b
        }()
        /// 只对一个词或短语有意义，选中一大段多半是要复制
        private var picked: (term: String, quote: String)? {
            let r = selectedRange(), all = string as NSString
            guard onMark != nil, r.length > 0, r.length <= 60 else { return nil }
            let term = all.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, !term.contains("\n") else { return nil }
            let ends = CharacterSet(charactersIn: "。！？\n")
            let a = all.rangeOfCharacter(from: ends, options: .backwards, range: NSRange(location: 0, length: r.location))
            let b = all.rangeOfCharacter(from: ends, range: NSRange(location: r.upperBound, length: all.length - r.upperBound))
            let from = a.location == NSNotFound ? 0 : a.upperBound, to = b.location == NSNotFound ? all.length : b.upperBound
            return (term, all.substring(with: NSRange(location: from, length: to - from)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        /// 放在选中文字的下面；下面放不下就放上面，只有一行时放右边。
        func offer() {
            guard picked != nil, let l = layoutManager, let box = textContainer else { return chip.removeFromSuperview() }
            let r = l.boundingRect(forGlyphRange: l.glyphRange(forCharacterRange: selectedRange(), actualCharacterRange: nil), in: box), s = chip.frame.size
            var p = NSPoint(x: min(max(0, r.minX), bounds.width - s.width), y: r.maxY + 2)
            if p.y + s.height > bounds.height { p.y = r.minY - s.height - 2 }
            if p.y < 0 { p = NSPoint(x: min(r.maxX + 6, bounds.width - s.width), y: max(0, r.midY - s.height / 2)) }
            chip.setFrameOrigin(p)
            addSubview(chip)
        }
        @objc func mark() {
            guard let p = picked else { return }
            chip.removeFromSuperview()
            setSelectedRange(NSRange(location: selectedRange().upperBound, length: 0))
            onMark?(p.term, p.quote)
        }
        override func menu(for e: NSEvent) -> NSMenu? {
            let m = super.menu(for: e)
            if picked != nil {
                let i = NSMenuItem(title: "记为前置", action: #selector(mark), keyEquivalent: "")
                i.target = self
                m?.insertItem(i, at: 0)
                m?.insertItem(.separator(), at: 1)
            }
            return m
        }
        override func setSelectedRanges(_ r: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
            super.setSelectedRanges(r, affinity: affinity, stillSelecting: stillSelecting)
            if r.allSatisfy({ $0.rangeValue.length == 0 }) { chip.removeFromSuperview() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        // 表格和代码块的底色要用旧版排版引擎
        let v = Field(usingTextLayoutManager: false)
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = false
        v.isVerticallyResizable = false
        v.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        v.delegate = context.coordinator
        return v
    }

    func updateNSView(_ v: NSTextView, context: Context) {
        let c = context.coordinator
        c.open = context.environment.openURL
        (v as? Field)?.onMark = onMark
        if let s = c.shown, s == (text, style, notes, marks) { return }
        c.shown = (text, style, notes, marks)
        let selected = v.selectedRanges
        let out = NSMutableAttributedString(attributedString: Markdown.render(text, style, notes: notes))
        for m in marks where !m.isEmpty {
            let r = (out.string as NSString).range(of: m, options: .caseInsensitive)
            if r.location != NSNotFound { out.addAttributes([.underlineStyle: NSUnderlineStyle([.single, .patternDot]).rawValue, .underlineColor: NSColor.systemOrange.withAlphaComponent(0.8)], range: r) }
        }
        v.textStorage?.setAttributedString(out)
        // 边输出边选文字时，选中的部分不丢
        if selected.allSatisfy({ $0.rangeValue.upperBound <= out.length }) { v.selectedRanges = selected }
    }

    func sizeThatFits(_ p: ProposedViewSize, nsView v: NSTextView, context: Context) -> CGSize? {
        guard let w = p.width, w > 0, w.isFinite, let box = v.textContainer, let l = v.layoutManager else { return nil }
        if box.size.width != w { box.size = CGSize(width: w, height: .greatestFiniteMagnitude) }
        l.ensureLayout(for: box)
        return CGSize(width: w, height: ceil(l.usedRect(for: box).height))
    }
}

/// 把 AI 常用的 Markdown 转成带格式的文字：标题、列表、引用、代码块、表格、分隔线和行内格式。
@MainActor
enum Markdown {
    private static let size: CGFloat = 13
    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let fence = re("^\\s*(`{3,}|~{3,})"), heading = re("^ {0,3}(#{1,6})\\s+(.*?)\\s*#*$"), rule = re("^ {0,3}([-*_])(?:\\s*\\1){2,}\\s*$")
    private static let item = re("^(\\s*)([-*+]|\\d+[.)])\\s+(.*)$"), quote = re("^\\s*>\\s?(.*)$"), divider = re("^\\s*\\|?\\s*:?-+:?\\s*(\\|\\s*:?-+:?\\s*)*\\|?\\s*$")
    private static let cite = re("\\[\\d+(?:\\s*[,，、]\\s*\\d+)*\\]"), number = re("\\d+")

    private static func match(_ r: NSRegularExpression, _ s: String) -> [String]? {
        let n = s as NSString
        return r.firstMatch(in: s, range: NSRange(location: 0, length: n.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : n.substring(with: m.range(at: $0)) }
        }
    }

    static func render(_ text: String, _ style: RichText.Style, notes: Int = 0) -> NSAttributedString {
        let color: NSColor = style == .muted || style == .raw ? .secondaryLabelColor : .labelColor
        let base: NSFont = switch style {
        case .title: .systemFont(ofSize: 15, weight: .semibold)
        case .strong: .systemFont(ofSize: size, weight: .semibold)
        case .raw: .systemFont(ofSize: size - 1)
        default: .systemFont(ofSize: size)
        }
        let out = NSMutableAttributedString()
        // 题目、用户自己的提问和网页原文照原样显示
        if style == .title || style == .strong || style == .raw {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 3
            return NSAttributedString(string: text, attributes: [.font: base, .foregroundColor: color, .paragraphStyle: p])
        }

        func add(_ s: NSAttributedString, before: CGFloat = 0, indent: CGFloat = 0, hang: CGFloat = 0, block: NSTextBlock? = nil, align: NSTextAlignment = .natural) {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 3
            p.paragraphSpacingBefore = out.length == 0 ? 0 : before
            p.firstLineHeadIndent = indent
            p.headIndent = indent + hang
            p.alignment = align
            if hang > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: indent + hang)] }
            if let block { p.textBlocks = [block] }
            let line = NSMutableAttributedString(attributedString: s)
            line.append(NSAttributedString(string: "\n", attributes: [.font: base]))
            line.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: line.length))
            out.append(line)
        }

        /// 单独一格的表格，用来画底色和边线；普通文字块画不出来。
        func single(padding: CGFloat) -> NSTextTableBlock {
            let t = NSTextTable()
            t.numberOfColumns = 1
            t.setContentWidth(100, type: .percentageValueType)
            return box(NSTextTableBlock(table: t, startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1), padding: padding)
        }
        /// 表格和代码块上下留一点空
        func spacer() {
            guard out.length > 0 else { return }
            out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 4)]))
        }

        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0, gap = false
        /// 当前列表各层的缩进
        var levels: [Int] = []
        var quoted: NSTextTableBlock?
        while i < lines.count {
            let line = lines[i]
            i += 1
            if line.allSatisfy(\.isWhitespace) { (gap, quoted) = (true, nil); continue }
            let space: CGFloat = gap ? 8 : 2
            gap = false
            let lead = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let inside = CGFloat(levels.count) * 18

            if let f = match(fence, line) {
                var code: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    i += 1
                    if t.hasPrefix(f[1]) && t.allSatisfy({ $0 == f[1].first }) { break }
                    code.append(String(lines[i - 1].dropFirst(min(lead, lines[i - 1].prefix { $0 == " " }.count))))
                }
                spacer()
                let b = single(padding: 8)
                b.backgroundColor = NSColor.white.withAlphaComponent(0.09)
                if lead > 0 { b.setWidth(inside, type: .absoluteValueType, for: .margin, edge: .minX) }
                let mono: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular), .foregroundColor: color]
                for c in code.isEmpty ? [""] : code { add(NSAttributedString(string: c, attributes: mono), block: b) }
                spacer()
                continue
            }
            if line.contains("|"), i < lines.count, lines[i].contains("-"), match(divider, lines[i]) != nil, cells(lines[i]).count == cells(line).count {
                let head = cells(line), align = cells(lines[i]).map { c -> NSTextAlignment in c.hasSuffix(":") ? (c.hasPrefix(":") ? .center : .right) : .left }
                i += 1
                var rows = [head]
                while i < lines.count, lines[i].contains("|") { rows.append(cells(lines[i])); i += 1 }
                spacer()
                let table = NSTextTable()
                table.numberOfColumns = head.count
                table.collapsesBorders = true
                table.setContentWidth(100, type: .percentageValueType)
                for (r, row) in rows.enumerated() {
                    for c in head.indices {
                        let b = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                        _ = box(b, padding: 5)
                        b.setWidth(1, type: .absoluteValueType, for: .border)
                        b.setBorderColor(NSColor.white.withAlphaComponent(0.2))
                        if r == 0 { b.backgroundColor = NSColor.white.withAlphaComponent(0.09) }
                        let cell = c < row.count ? row[c] : ""
                        add(inline(cell, r == 0 ? .systemFont(ofSize: size, weight: .semibold) : base, color), block: b, align: align[c])
                    }
                }
                spacer()
                levels = []
                continue
            }
            if let h = match(heading, line) {
                levels = []
                let big: CGFloat = h[1].count == 1 ? 16 : h[1].count == 2 ? 15 : 14
                add(inline(h[2], .systemFont(ofSize: big, weight: .semibold), color), before: 10)
                continue
            }
            if match(rule, line) != nil {
                levels = []
                let b = single(padding: 0)
                b.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                b.setBorderColor(NSColor.white.withAlphaComponent(0.25))
                b.setWidth(8, type: .absoluteValueType, for: .margin, edge: .minY)
                add(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 3)]), block: b)
                continue
            }
            if let m = match(item, line) {
                while let last = levels.last, lead < last { levels.removeLast() }
                if levels.last.map({ lead > $0 }) ?? true { levels.append(lead) }
                var body = m[3], mark = m[2].first!.isNumber ? m[2] : levels.count % 2 == 1 ? "•" : "◦"
                if body.hasPrefix("[ ] ") { (mark, body) = ("☐", String(body.dropFirst(4))) }
                else if body.lowercased().hasPrefix("[x] ") { (mark, body) = ("☑", String(body.dropFirst(4))) }
                let s = NSMutableAttributedString(string: mark + "\t", attributes: [.font: base, .foregroundColor: NSColor.secondaryLabelColor])
                s.append(inline(body, base, color))
                add(s, before: min(space, 5), indent: CGFloat(levels.count - 1) * 18, hang: mark.count > 2 ? 26 : 18)
                continue
            }
            if let q = match(quote, line) {
                levels = []
                // 连着的几行引用放在同一块里，竖线才不断开
                let b = quoted ?? single(padding: 0)
                quoted = b
                b.setWidth(2, type: .absoluteValueType, for: .border, edge: .minX)
                b.setBorderColor(.tertiaryLabelColor)
                b.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
                add(inline(q[1], base, .secondaryLabelColor), before: space, block: b)
                continue
            }
            quoted = nil
            // 缩进的普通行接着上一个列表项
            if lead == 0 { levels = [] }
            add(inline(line.trimmingCharacters(in: .whitespaces), base, color), before: space, indent: levels.isEmpty ? 0 : inside)
        }
        if out.length > 0 { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        if notes > 0 { link(out, notes) }
        return out
    }

    private static func box<B: NSTextBlock>(_ b: B, padding: CGFloat) -> B {
        b.setWidth(padding, type: .absoluteValueType, for: .padding)
        return b
    }

    /// 拆开表格的一行；代码里的和转义的 | 不算分隔。
    private static func cells(_ line: String) -> [String] {
        var out = [""], code = false, escaped = false
        for ch in line.trimmingCharacters(in: .whitespaces) {
            if escaped { out[out.count - 1] += ch == "|" ? "|" : "\\\(ch)"; escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "`" { code.toggle() }
            if ch == "|" && !code { out.append("") } else { out[out.count - 1].append(ch) }
        }
        out = out.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "<br>", with: "\u{2028}") }
        if out.first == "" { out.removeFirst() }
        if out.last == "" { out.removeLast() }
        return out
    }

    /// 行内格式。加粗自己处理：标准规则在中文标点旁边认不出 **。
    private static func inline(_ s: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString(), all = s as NSString
        var last = 0
        func put(_ s: String, bold: Bool) {
            let a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
            for run in a.runs {
                let intent = run.inlinePresentationIntent ?? []
                var f = font, at: [NSAttributedString.Key: Any] = [.foregroundColor: color]
                let heavy = bold || intent.contains(.stronglyEmphasized)
                if intent.contains(.code) {
                    f = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: heavy ? .semibold : .regular)
                    at[.backgroundColor] = NSColor.white.withAlphaComponent(0.12)
                } else if heavy { f = .systemFont(ofSize: font.pointSize, weight: .semibold) }
                if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                if intent.contains(.strikethrough) { at[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let l = run.link { at[.link] = l }
                at[.font] = f
                out.append(NSAttributedString(string: String(a[run.range].characters), attributes: at))
            }
        }
        for m in re("`[^`\\n]*`|\\*\\*(?=\\S)([^\\n]*?\\S)\\*\\*").matches(in: s, range: NSRange(location: 0, length: all.length)) where m.range(at: 1).location != NSNotFound {
            put(all.substring(with: NSRange(location: last, length: m.range.location - last)), bold: false)
            put(all.substring(with: m.range(at: 1)), bold: true)
            last = m.range.upperBound
        }
        put(all.substring(from: last), bold: false)
        return out
    }

    private static func link(_ out: NSMutableAttributedString, _ count: Int) {
        let s = out.string
        for g in cite.matches(in: s, range: NSRange(location: 0, length: out.length)) {
            // 代码里的 a[1] 不是出处
            if (out.attribute(.font, at: g.range.location, effectiveRange: nil) as? NSFont)?.isFixedPitch == true { continue }
            for m in number.matches(in: s, range: g.range) {
                guard let n = Int((s as NSString).substring(with: m.range)), n >= 1, n <= count else { continue }
                out.addAttribute(.link, value: URL(string: "\(RichText.note):\(n)")!, range: m.range)
            }
        }
    }
}
