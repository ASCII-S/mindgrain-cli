import AppKit
import PDFKit

/// 要加进提问的一份材料：文字，或一张存成临时 PNG 的图片。
struct Material {
    var text: String?, image: String?, title = ""
    /// 读不了时的原因
    var problem: String?

    /// 剪贴板里的文件或图片。只有普通文字时返回 nil，让输入框自己粘贴。
    static func paste(_ board: NSPasteboard) -> [Material]? {
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty { return files.map(file) }
        // 表格等软件复制文字时也会附一张图，以文字为准
        guard board.string(forType: .string) == nil, let i = NSImage(pasteboard: board), let p = png(i) else { return nil }
        return [Material(image: p)]
    }

    static func file(_ u: URL) -> Material {
        let name = u.lastPathComponent
        func no(_ why: String) -> Material { Material(title: name, problem: "《\(name)》\(why)") }
        let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
        guard v?.isRegularFile == true else { return no("不是文件，加不了") }
        guard (v?.fileSize ?? 0) < 30_000_000 else { return no("太大了，加不了") }
        if v?.contentType?.conforms(to: .pdf) == true {
            guard let t = PDFDocument(url: u)?.string, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return no("里没有文字，可能是扫描件，请截图加入") }
            return Material(text: t, title: name)
        }
        if v?.contentType?.conforms(to: .image) == true {
            guard let i = NSImage(contentsOf: u), let p = png(i) else { return no("打不开") }
            return Material(image: p, title: name)
        }
        guard let t = try? String(contentsOf: u, encoding: .utf8), !t.contains("\0") else { return no("不是文字、图片或 PDF，加不了") }
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return no("是空的") }
        return Material(text: t, title: name)
    }

    private static func png(_ i: NSImage) -> String? {
        guard let t = i.tiffRepresentation, let d = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) else { return nil }
        let f = FileManager.default.temporaryDirectory.appending(path: "mindgrain-\(UUID().uuidString).png")
        return (try? d.write(to: f)) == nil ? nil : f.path
    }
}
