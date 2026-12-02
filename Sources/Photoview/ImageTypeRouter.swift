import Foundation
import CoreGraphics
import ImageIO

/// 判断一张图是「截图、文档、表格」还是「照片」：前者交给文字识别模型（更准），后者照旧用系统的识别。
/// 只看 256×256 缩略图的像素特征和相机 EXIF，不看文字：
///   flat1      相邻像素三个通道最大差 <= 1 的比例（截图的纯色背景、平涂色块很多）
///   top3       4 位量化 RGB 直方图前三个颜色的占比
///   flat_block 8×8 小块里三个通道标准差的最大值 < 2.0 的块占比
///   EXIF       有相机拍摄信息就是照片
/// 文件格式 .png、常见屏幕宽度只当平票用的弱提示，推翻不了像素上的证据。
/// 参数和阈值来自 ocr-bench/FUSION.md 3.1：140 张实测全部分对，截图转成 JPEG 质量 80 也一样
enum ImageTypeRouter {
    enum Kind: String { case screenshot, photo }

    struct Features {
        var flat1 = 0.0
        var top3 = 0.0
        var flatBlock = 0.0
        var hasCameraEXIF = false
        var isPNG = false
        var screenWidthHint = false
    }

    struct Result {
        let kind: Kind
        let score: Double
        let features: Features
        /// 特征计算本身（256×256 缩略图上）用了多少毫秒，不含解码、缩小
        let featureMs: Double
    }

    static let side = 256
    /// 长边 / 短边超过它算细长图（和长图切窗识别的界限一样）
    static let extremeRatio = 3.0
    /// 细长图分段重判时，改判为截图要达到的得分
    static let tallOverrideScore = 4.0

    private static let screenWidths: Set<Int> = [1280, 1440, 1500, 1600, 1800, 1920, 2000, 2400, 2560, 2800, 2880, 3000, 3200, 3400, 3840]

    // MARK: - 入口

    /// 从文件判断：用系统缩略图（JPEG、HEIC 不用整张解码），再缩成 256×256
    static func classify(url: URL) -> Result? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let pw = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0, ph = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let ratio = Double(max(pw, ph)) / Double(max(min(pw, ph), 1))
        // 太细长的图（长边 / 短边 > 3）要分段看，缩略图的短边也得留够像素
        let maxPixel = ratio > extremeRatio ? min(4096, Int(Double(side * 2) * ratio)) : side * 2
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return classify(image: thumb, props: props, isPNG: url.pathExtension.lowercased() == "png",
                        originalWidth: (props?[kCGImagePropertyPixelWidth] as? Int) ?? thumb.width)
    }

    /// 已经解码好的图（比如识别用的 4096 原图）：缩成 256×256 再算。url 只用来读 EXIF 和扩展名
    static func classify(image: CGImage, url: URL?) -> Result? {
        var props: [CFString: Any]?
        if let url, let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
            props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        }
        return classify(image: image, props: props, isPNG: url?.pathExtension.lowercased() == "png",
                        originalWidth: (props?[kCGImagePropertyPixelWidth] as? Int) ?? image.width)
    }

    private static func classify(image: CGImage, props: [CFString: Any]?, isPNG: Bool, originalWidth: Int) -> Result? {
        var f = Features()
        f.hasCameraEXIF = hasCameraEXIF(props)
        f.isPNG = isPNG
        f.screenWidthHint = screenWidths.contains(originalWidth)
        var featureMs = 0.0
        let w = image.width, h = image.height
        // 整张图压成 256×256，量三个特征
        guard let px = thumbnailPixels(image) else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()
        measure(px, into: &f)
        featureMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        var (kind, score) = classify(f)
        // 细长的图（长边 / 短边 > 3）压成正方形后，密密的文字行会被平均成灰带，像素特征失真，长截图可能被当成照片。
        // 这时再沿长边切成接近正方形的几段、各压成 256×256 再看一遍；只有证据很强（得分 >= 4，平坦度、主色占比都过线）才改判截图，
        // 评测集里唯一的细长照片（C20，得分 1.9）不受影响
        let ratio = Double(max(w, h)) / Double(max(min(w, h), 1))
        if kind == .photo, ratio > extremeRatio, !f.hasCameraEXIF {
            let n = min(8, max(2, Int(ratio.rounded())))
            var tile = Features()
            var used = 0
            for k in 0..<n {
                let rect = h > w
                    ? CGRect(x: 0, y: k * h / n, width: w, height: (k + 1) * h / n - k * h / n)
                    : CGRect(x: k * w / n, y: 0, width: (k + 1) * w / n - k * w / n, height: h)
                guard let part = image.cropping(to: rect), let tpx = thumbnailPixels(part) else { continue }
                var g = Features()
                let t1 = CFAbsoluteTimeGetCurrent()
                measure(tpx, into: &g)
                featureMs += (CFAbsoluteTimeGetCurrent() - t1) * 1000
                tile.flat1 += g.flat1; tile.top3 += g.top3; tile.flatBlock += g.flatBlock
                used += 1
            }
            if used > 0 {
                tile.flat1 /= Double(used); tile.top3 /= Double(used); tile.flatBlock /= Double(used)
                tile.isPNG = f.isPNG; tile.screenWidthHint = f.screenWidthHint
                let (_, tileScore) = classify(tile)
                if tileScore >= tallOverrideScore { kind = .screenshot; score = tileScore; f.flat1 = tile.flat1; f.top3 = tile.top3; f.flatBlock = tile.flatBlock }
            }
        }
        return Result(kind: kind, score: score, features: f, featureMs: featureMs)
    }

    // MARK: - 打分

    /// >0 截图，否则照片
    static func classify(_ f: Features) -> (Kind, Double) {
        var score = 0.0
        if f.hasCameraEXIF { score -= 2.5 }
        if f.flat1 >= 0.68 { score += 2.5 } else if f.flat1 <= 0.60 { score -= 2.0 }
        if f.top3 >= 0.84 { score += 1.5 } else if f.top3 <= 0.72 { score -= 1.0 }
        if f.flatBlock >= 0.54 { score += 1.5 } else if f.flatBlock <= 0.45 { score -= 1.0 }
        if f.isPNG { score += 0.4 }
        if f.screenWidthHint && !f.hasCameraEXIF { score += 0.3 }
        return (score > 0 ? .screenshot : .photo, score)
    }

    private static func hasCameraEXIF(_ props: [CFString: Any]?) -> Bool {
        guard let props else { return false }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           tiff[kCGImagePropertyTIFFMake] != nil || tiff[kCGImagePropertyTIFFModel] != nil { return true }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            for k in [kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber, kCGImagePropertyExifISOSpeedRatings,
                      kCGImagePropertyExifFocalLength, kCGImagePropertyExifDateTimeOriginal] where exif[k] != nil { return true }
        }
        return false
    }

    // MARK: - 像素特征

    /// 整张图压成 256×256（不保持比例，和评测一样），RGBA 8 位
    private static func thumbnailPixels(_ image: CGImage) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: side * side * 4)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            // 透明的地方铺白（带透明的 PNG 截图）
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return ok ? buf : nil
    }

    static func measure(_ px: [UInt8], into f: inout Features) {
        let n = side
        px.withUnsafeBufferPointer { p in
            @inline(__always) func v(_ y: Int, _ x: Int, _ c: Int) -> Int { Int(p[(y * n + x) * 4 + c]) }
            // flat1：dx[:-1,:] 和 dy[:, :-1]，都是 255×255
            var flat = 0
            for y in 0..<(n - 1) {
                for x in 0..<(n - 1) {
                    var dx = 0, dy = 0
                    for c in 0..<3 {
                        let a = v(y, x, c)
                        dx = max(dx, abs(v(y, x + 1, c) - a))
                        dy = max(dy, abs(v(y + 1, x, c) - a))
                    }
                    if dx <= 1 && dy <= 1 { flat += 1 }
                }
            }
            f.flat1 = Double(flat) / Double((n - 1) * (n - 1))
            // top3：4 位 RGB 直方图
            var hist = [Int](repeating: 0, count: 4096)
            for i in 0..<(n * n) {
                hist[(Int(p[i * 4]) >> 4) << 8 | (Int(p[i * 4 + 1]) >> 4) << 4 | (Int(p[i * 4 + 2]) >> 4)] += 1
            }
            var top = (0, 0, 0)
            for c in hist {
                if c > top.0 { top = (c, top.0, top.1) } else if c > top.1 { top = (top.0, c, top.1) } else if c > top.2 { top.2 = c }
            }
            f.top3 = Double(top.0 + top.1 + top.2) / Double(n * n)
            // flat_block：8×8 小块三个通道的标准差（总体标准差）最大值 < 2.0
            var flatBlocks = 0
            for by in 0..<(n / 8) {
                for bx in 0..<(n / 8) {
                    var maxStd = 0.0
                    for c in 0..<3 {
                        var s = 0.0, s2 = 0.0
                        for y in 0..<8 { for x in 0..<8 {
                            let a = Double(v(by * 8 + y, bx * 8 + x, c))
                            s += a; s2 += a * a
                        } }
                        let mean = s / 64
                        maxStd = max(maxStd, (max(0, s2 / 64 - mean * mean)).squareRoot())
                    }
                    if maxStd < 2.0 { flatBlocks += 1 }
                }
            }
            f.flatBlock = Double(flatBlocks) / Double((n / 8) * (n / 8))
        }
    }
}
