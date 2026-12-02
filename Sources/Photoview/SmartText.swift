import Foundation
import AppKit

/// 「复制图中全部文字」和（Pro）文字索引的路由：装了识别模型、图是截图 / 文档 / 表格就用模型，其余照旧交给系统识别。
/// 这里返回 nil 就是「请用系统识别」：模型没装、图是照片、解码或识别失败、模型没认出字
enum SmartText {
    /// 最长边 4096：和系统识别用的原图一样大，小字看得清
    static let maxPixel: CGFloat = 4096

    /// 后台调用（会读文件、跑模型）。按文件判断类型，再解码、识别
    static func page(url: URL, turns: Int) -> OCRPage? {
        guard OCRModel.isInstalled, let routed = ImageTypeRouter.classify(url: url), routed.kind == .screenshot else { return nil }
        let img: CGImage? = DiskIO.run(for: url, priority: .interactive) {
            guard let d = ImageLoader.decodedFull(url: url, maxPixel: maxPixel) else { return nil }
            return turns % 4 == 0 ? d : ImageLoader.rotated(d, quarterTurns: turns)
        }
        guard let img else { return nil }
        return read(img)
    }

    /// 已经解码好的图（文字索引用）：先判断类型
    static func page(image: CGImage) -> OCRPage? {
        guard OCRModel.isInstalled, let routed = ImageTypeRouter.classify(image: image, url: nil), routed.kind == .screenshot else { return nil }
        return read(image)
    }

    private static func read(_ image: CGImage) -> OCRPage? {
        guard let page = PaddleTextEngine.shared.read(image), !page.lines.isEmpty else { return nil }
        return page
    }

    /// 剪贴板上的表格类型：粘贴到「表格」、Excel 时一格一格对上
    static let tsvType = NSPasteboard.PasteboardType("public.utf8-tab-separated-values-text")

    /// 把识别结果放到剪贴板：纯文字（表格行用 Tab 隔开），有表格时再放一份 TSV
    static func write(_ page: OCRPage, to pb: NSPasteboard = .general) {
        pb.clearContents()
        pb.setString(page.plainText, forType: .string)
        if let tsv = page.tsv { pb.setString(tsv, forType: tsvType) }
    }
}
