import Foundation
import CoreGraphics
import CoreML
import Accelerate

/// 一行识别结果：文字、置信度、四个角（原图像素坐标，左上原点，顺序：左上、右上、右下、左下）
struct OCRLine {
    var text: String
    var confidence: Float
    var quad: [CGPoint]

    var box: CGRect {
        let xs = quad.map(\.x), ys = quad.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .zero }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// PP-OCRv6 Small 的 Core ML 文字识别：DBNet 检测（固定 1280×1280 输入）+ CRNN/CTC 识别（固定 48×960 输入）。
/// 前后处理照着 ocr-bench/scripts/bench_ppocr_coreml.py（RapidOCR 的 DBPostProcess、CTCLabelDecode）逐步移植。
/// 第一次用才加载模型（.cpuAndNeuralEngine），闲置约 60 秒自动卸载；整个识别过程串行，不会同时加载两份。
/// 太高的长图（长边 / 短边 > 3）按 1280 的窗口、留重叠切开分别检测，再合并
final class PaddleTextEngine {
    static let shared = PaddleTextEngine()

    static let detSize = 1280
    static let recHeight = 48
    static let recWidth = 960
    static let detThreshold: Float = 0.3
    static let boxThreshold: Double = 0.5
    static let unclipRatio = 1.6
    static let minConfidence: Float = 0.35
    /// 长图切窗：窗口之间重叠多少个检测像素
    static let tileOverlap = 160

    /// 闲置多久卸载模型（秒）；测试里会改短
    var idleSeconds: TimeInterval = 60

    private let lock = NSLock()
    private var det: MLModel?
    private var rec: MLModel?
    private var dict: [String] = []
    private var detInput: MLMultiArray?
    private var recInput: MLMultiArray?
    private var idleItem: DispatchWorkItem?
    private let idleQueue = DispatchQueue(label: "flipic.paddle.idle", qos: .utility)
    private var _isLoaded = false
    private var _loadCount = 0

    /// 最近一次识别：检测、识别各用了多少毫秒，切了几个窗口
    struct Timing { var detMs = 0.0, recMs = 0.0, totalMs = 0.0, windows = 0, boxes = 0, loadMs = 0.0 }
    private(set) var lastTiming = Timing()

    var isLoaded: Bool { lock.lock(); defer { lock.unlock() }; return _isLoaded }
    /// 模型一共加载过几次（测试用：闲置卸载后再用要重新加载）
    var loadCount: Int { lock.lock(); defer { lock.unlock() }; return _loadCount }

    private init() {}

    /// 模型文件在、系统够新就能用
    var isAvailable: Bool { OCRModel.isInstalled }

    // MARK: - 加载和卸载

    func unload() {
        lock.lock(); defer { lock.unlock() }
        unloadLocked()
    }

    private func unloadLocked() {
        det = nil; rec = nil; dict = []; detInput = nil; recInput = nil
        _isLoaded = false
        idleItem?.cancel(); idleItem = nil
    }

    private func scheduleIdleUnload() {
        idleItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.unload() }
        idleItem = item
        idleQueue.asyncAfter(deadline: .now() + idleSeconds, execute: item)
    }

    private func loadLocked() -> Bool {
        if _isLoaded { return true }
        guard #available(macOS 14, *), let dir = OCRModel.directory else { return false }
        let t0 = CFAbsoluteTimeGetCurrent()
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndNeuralEngine
        guard let d = try? MLModel(contentsOf: dir.appendingPathComponent("PPOCRv6_det_small_1280.mlmodelc"), configuration: cfg),
              let r = try? MLModel(contentsOf: dir.appendingPathComponent("PPOCRv6_rec_small_w960.mlmodelc"), configuration: cfg),
              let raw = try? Data(contentsOf: dir.appendingPathComponent("ppocrv6_dict.txt")) else {
            NSLog("PaddleTextEngine: load failed")
            return false
        }
        // 按字节拆行（Swift 的 String 把 \r\n 当一个字符，字典里每行一个字符，拆错一个后面全错位）
        var chars = ["blank"]
        for line in raw.split(separator: 0x0A, omittingEmptySubsequences: false) { chars.append(String(decoding: line, as: UTF8.self)) }
        chars.append(" ")
        // 字典：Python 的 splitlines 不会产生末尾空行，文件末尾没有换行
        if raw.last == 0x0A { chars.removeLast(2); chars.append(" ") }
        guard let di = try? MLMultiArray(shape: [1, 3, NSNumber(value: Self.detSize), NSNumber(value: Self.detSize)], dataType: .float32),
              let ri = try? MLMultiArray(shape: [1, 3, NSNumber(value: Self.recHeight), NSNumber(value: Self.recWidth)], dataType: .float32) else { return false }
        det = d; rec = r; dict = chars; detInput = di; recInput = ri
        _isLoaded = true
        _loadCount += 1
        lastTiming.loadMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        return true
    }

    // MARK: - 入口

    /// 识别整张图。模型没装或加载失败返回 nil；图里没字返回空数组。同步，在后台线程调用
    func recognize(_ image: CGImage) -> [OCRLine]? {
        lock.lock(); defer { lock.unlock() }
        guard loadLocked(), let bmp = Bitmap(image) else { return nil }
        defer { scheduleIdleUnload() }
        let t0 = CFAbsoluteTimeGetCurrent()
        var timing = Timing(loadMs: lastTiming.loadMs)
        let boxes = detectAll(bmp, timing: &timing)
        timing.boxes = boxes.count
        let t1 = CFAbsoluteTimeGetCurrent()
        var out: [OCRLine] = []
        for q in Self.sortedBoxes(boxes) {
            guard let crop = bmp.rotateCrop(q) else { continue }
            let (txt, conf) = recognizeCrop(crop)
            let text = txt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && conf >= Self.minConfidence {
                out.append(OCRLine(text: text, confidence: conf, quad: q.map { CGPoint(x: Double($0.x), y: Double($0.y)) }))
            }
        }
        timing.recMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000
        timing.totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        lastTiming = timing
        return out
    }

    /// 识别 + 阅读顺序 + 表格。模型没装返回 nil
    func read(_ image: CGImage) -> OCRPage? {
        guard let lines = recognize(image) else { return nil }
        return OCRLayout.arrange(lines, imageWidth: Double(image.width), imageHeight: Double(image.height))
    }

    // MARK: - 检测

    struct DetBox { var q: [SIMD2<Float>]; var score: Double }

    /// 整张图的文字框：普通图一次，太高的长图切窗
    private func detectAll(_ bmp: Bitmap, timing: inout Timing) -> [[SIMD2<Float>]] {
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { timing.detMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000 }
        let w = bmp.w, h = bmp.h
        guard Double(h) / Double(max(w, 1)) > 3 else {
            timing.windows = 1
            return detect(bmp, x0: 0, y0: 0, w: w, h: h)
        }
        // 长图：窗口高度 = 检测输入边长换算回原图的像素数，窗口之间重叠 tileOverlap（同样换算）
        let s = min(1.0, Double(Self.detSize) / Double(w))
        let winH = min(h, Int((Double(Self.detSize) / s).rounded(.up)))
        let overlap = Int((Double(Self.tileOverlap) / s).rounded(.up))
        let stride = max(1, winH - overlap)
        var starts: [Int] = []
        var y = 0
        while true {
            if y + winH >= h { starts.append(max(0, h - winH)); break }
            starts.append(y)
            y += stride
        }
        timing.windows = starts.count
        var all: [[SIMD2<Float>]] = []
        for (k, y0) in starts.enumerated() {
            // 这个窗口只留中心落在自己负责的那一段里的框：和上、下一个窗口的重叠区从中间分开，每一行字只出现一次
            let lo = k == 0 ? -Float.infinity : Float(starts[k - 1] + winH + y0) / 2
            let hi = k == starts.count - 1 ? Float.infinity : Float(y0 + winH + starts[k + 1]) / 2
            for var q in detect(bmp, x0: 0, y0: y0, w: w, h: winH) {
                for i in 0..<4 { q[i].y += Float(y0) }
                let cy = (q[0].y + q[1].y + q[2].y + q[3].y) / 4
                if cy >= lo && cy < hi { all.append(q) }
            }
        }
        return all
    }

    /// 在一个窗口里检测：缩放到不超过 1280、边长取 32 的倍数，贴到 1280×1280 的画布左上角（其余补 0）
    private func detect(_ bmp: Bitmap, x0: Int, y0: Int, w: Int, h: Int) -> [[SIMD2<Float>]] {
        guard let det, let input = detInput else { return [] }
        let S = Self.detSize
        let scale = min(Double(S) / Double(max(h, w)), 1.0)
        func side(_ v: Int) -> Int { max(32, min(S, Int((Double(v) * scale / 32.0).rounded(.toNearestOrEven)) * 32)) }
        let nh = side(h), nw = side(w)
        let plane = S * S
        let base = input.dataPointer.assumingMemoryBound(to: Float.self)
        memset(base, 0, 3 * plane * MemoryLayout<Float>.size)
        bmp.resizeNormalized(x0: x0, y0: y0, w: w, h: h, dw: nw, dh: nh, into: base, planeStride: plane, rowStride: S)
        guard let out = try? det.prediction(from: MLDictionaryFeatureProvider(dictionary: ["x": MLFeatureValue(multiArray: input)])),
              let prob = out.featureValue(for: "out")?.multiArrayValue, prob.dataType == .float32 else { return [] }
        let strides = prob.strides.map(\.intValue)
        let p = prob.dataPointer.assumingMemoryBound(to: Float.self)
        let rowS = strides[strides.count - 2], colS = strides[strides.count - 1]
        return DBPost.boxes(prob: p, rowStride: rowS, colStride: colS, width: nw, height: nh, destWidth: w, destHeight: h)
            .map(\.q)
    }

    /// RapidOCR 的 sorted_boxes：先按左上角（y, x）排，再把 y 相差不到 10 的相邻两个按 x 调整
    static func sortedBoxes(_ boxes: [[SIMD2<Float>]]) -> [[SIMD2<Float>]] {
        var b = boxes.enumerated().sorted {
            ($0.element[0].y, $0.element[0].x, $0.offset) < ($1.element[0].y, $1.element[0].x, $1.offset)
        }.map(\.element)
        guard b.count > 1 else { return b }
        for i in 0..<(b.count - 1) {
            var j = i
            while j >= 0 {
                if abs(b[j + 1][0].y - b[j][0].y) < 10 && b[j + 1][0].x < b[j][0].x {
                    b.swapAt(j, j + 1)
                    j -= 1
                } else { break }
            }
        }
        return b
    }

    // MARK: - 识别

    /// 一个裁好的文字行：缩到高 48，不超过 960 宽补零一次识别；更宽的按 960 窗口、重叠 64 切开，接缝处各去掉一半重叠
    private func recognizeCrop(_ crop: Bitmap.Crop) -> (String, Float) {
        let H = Self.recHeight, W = Self.recWidth
        let ratio = Double(crop.w) / Double(max(crop.h, 1))
        let rw = max(1, Int((Double(H) * ratio).rounded(.up)))
        let resized = crop.resized(width: rw, height: H)   // BGR 的 Float，已经 (x/255-0.5)/0.5
        if rw <= W {
            guard let preds = predictRec(resized, from: 0, count: rw, totalWidth: rw) else { return ("", 0) }
            let tTotal = preds.steps
            let tValid = max(1, min(tTotal, Int((Double(tTotal) * (Double(rw) / Double(W))).rounded(.up))))
            return ctcDecode(preds, from: 0, to: tValid)
        }
        let overlap = 64
        let stride = W - overlap
        var texts: [String] = []
        var confs: [Float] = []
        var pos = 0
        while pos < rw {
            let end = min(pos + W, rw)
            let cw = end - pos
            guard let preds = predictRec(resized, from: pos, count: cw, totalWidth: rw) else { break }
            let tTotal = preds.steps
            let tValid = max(1, min(tTotal, Int((Double(tTotal) * (Double(cw) / Double(W))).rounded(.up))))
            let trim = Int((Double(tTotal) * (Double(overlap) / 2.0 / Double(W))).rounded(.toNearestOrEven))
            let tLeft = pos == 0 ? 0 : trim
            let tRight = end >= rw ? tValid : max(tLeft + 1, tValid - trim)
            let (t, c) = ctcDecode(preds, from: tLeft, to: tRight)
            if !t.isEmpty { texts.append(t); confs.append(c) }
            if end >= rw { break }
            pos += stride
        }
        return (texts.joined(), confs.isEmpty ? 0 : confs.reduce(0, +) / Float(confs.count))
    }

    struct RecOutput { let array: MLMultiArray; let steps: Int; let classes: Int; let stepStride: Int; let classStride: Int }

    private func predictRec(_ img: Bitmap.FloatImage, from: Int, count: Int, totalWidth: Int) -> RecOutput? {
        guard let rec, let input = recInput else { return nil }
        let H = Self.recHeight, W = Self.recWidth
        let base = input.dataPointer.assumingMemoryBound(to: Float.self)
        memset(base, 0, 3 * H * W * MemoryLayout<Float>.size)
        for c in 0..<3 {
            for y in 0..<H {
                let src = img.data.withUnsafeBufferPointer { $0.baseAddress! + (c * H + y) * img.width + from }
                memcpy(base + (c * H + y) * W, src, count * MemoryLayout<Float>.size)
            }
        }
        guard let out = try? rec.prediction(from: MLDictionaryFeatureProvider(dictionary: ["x": MLFeatureValue(multiArray: input)])),
              let arr = out.featureValue(for: "out")?.multiArrayValue, arr.dataType == .float32, arr.shape.count == 3 else { return nil }
        let st = arr.strides.map(\.intValue)
        return RecOutput(array: arr, steps: arr.shape[1].intValue, classes: arr.shape[2].intValue, stepStride: st[1], classStride: st[2])
    }

    /// CTC 贪心解码：每步取最大的类，连续重复的合并，去掉空白（第 0 类）；置信度是留下来的那些步的概率平均
    private func ctcDecode(_ o: RecOutput, from: Int, to: Int) -> (String, Float) {
        let p = o.array.dataPointer.assumingMemoryBound(to: Float.self)
        var prev = -1
        var text = ""
        var sum: Float = 0
        var n = 0
        let hi = min(to, o.steps)
        guard from < hi else { return ("", 0) }
        for t in from..<hi {
            var maxV: Float = 0
            var maxI: vDSP_Length = 0
            if o.classStride == 1 {
                vDSP_maxvi(p + t * o.stepStride, 1, &maxV, &maxI, vDSP_Length(o.classes))
            } else {
                vDSP_maxvi(p + t * o.stepStride, o.classStride, &maxV, &maxI, vDSP_Length(o.classes))
                maxI /= vDSP_Length(o.classStride)
            }
            let idx = Int(maxI)
            // 每个切片的第一步总是保留（和 numpy 的 selection[0] = True 一致）
            let isNew = t == from || idx != prev
            prev = idx
            if isNew && idx != 0 && idx < dict.count {
                text += dict[idx]
                sum += maxV
                n += 1
            }
        }
        return (text, n == 0 ? 0 : sum / Float(n))
    }
}
