import Foundation
import CoreGraphics

/// 文字识别用的像素缓冲：BGRX 8 位（通道顺序和 OpenCV 的 BGR 一样，模型是按这个顺序训练的）
struct Bitmap {
    let w: Int
    let h: Int
    var px: [UInt8]

    /// 画进 sRGB 的 BGRX 缓冲；透明的地方铺白
    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.w = w; self.h = h
        px = buf
    }

    /// 窗口 (x0,y0,w,h) 双线性缩放到 dw×dh，按检测模型的均值、方差（BGR 顺序）归一化后写进三个平面
    func resizeNormalized(x0: Int, y0: Int, w sw: Int, h sh: Int, dw: Int, dh: Int,
                          into out: UnsafeMutablePointer<Float>, planeStride: Int, rowStride: Int) {
        let mean: [Float] = [0.485, 0.456, 0.406]
        let std: [Float] = [0.229, 0.224, 0.225]
        let (xi0, xi1, xw) = Self.axis(src: sw, dst: dw)
        let (yi0, yi1, yw) = Self.axis(src: sh, dst: dh)
        px.withUnsafeBufferPointer { p in
            for dy in 0..<dh {
                let r0 = (y0 + yi0[dy]) * w, r1 = (y0 + yi1[dy]) * w
                let fy = yw[dy]
                for dx in 0..<dw {
                    let a = (r0 + x0 + xi0[dx]) * 4, b = (r0 + x0 + xi1[dx]) * 4
                    let c = (r1 + x0 + xi0[dx]) * 4, d = (r1 + x0 + xi1[dx]) * 4
                    let fx = xw[dx]
                    for ch in 0..<3 {
                        let top = Float(p[a + ch]) * (1 - fx) + Float(p[b + ch]) * fx
                        let bot = Float(p[c + ch]) * (1 - fx) + Float(p[d + ch]) * fx
                        let v = top * (1 - fy) + bot * fy
                        out[ch * planeStride + dy * rowStride + dx] = (v / 255 - mean[ch]) / std[ch]
                    }
                }
            }
        }
    }

    /// OpenCV INTER_LINEAR 的取样位置：src = (dst + 0.5) * 比例 - 0.5，越界取边
    static func axis(src: Int, dst: Int) -> ([Int], [Int], [Float]) {
        let scale = Double(src) / Double(dst)
        var i0 = [Int](repeating: 0, count: dst), i1 = i0
        var wt = [Float](repeating: 0, count: dst)
        for d in 0..<dst {
            var f = (Double(d) + 0.5) * scale - 0.5
            if f < 0 { f = 0 }
            var a = Int(f.rounded(.down))
            if a >= src - 1 { a = max(0, src - 1); i0[d] = a; i1[d] = a; wt[d] = 0; continue }
            i0[d] = a; i1[d] = a + 1; wt[d] = Float(f - Double(a))
        }
        return (i0, i1, wt)
    }

    // MARK: - 裁剪文字行

    /// 裁出来的一行：BGR 8 位
    struct Crop {
        let w: Int
        let h: Int
        let bgr: [UInt8]

        /// 双线性缩放到 width×height，归一化成 (x/255-0.5)/0.5，按 B、G、R 三个平面排好
        func resized(width: Int, height: Int) -> FloatImage {
            let (xi0, xi1, xw) = Bitmap.axis(src: w, dst: width)
            let (yi0, yi1, yw) = Bitmap.axis(src: h, dst: height)
            var out = [Float](repeating: 0, count: 3 * height * width)
            bgr.withUnsafeBufferPointer { p in
                out.withUnsafeMutableBufferPointer { o in
                    for dy in 0..<height {
                        let r0 = yi0[dy] * w, r1 = yi1[dy] * w
                        let fy = yw[dy]
                        for dx in 0..<width {
                            let a = (r0 + xi0[dx]) * 3, b = (r0 + xi1[dx]) * 3, c = (r1 + xi0[dx]) * 3, d = (r1 + xi1[dx]) * 3
                            let fx = xw[dx]
                            for ch in 0..<3 {
                                let top = Float(p[a + ch]) * (1 - fx) + Float(p[b + ch]) * fx
                                let bot = Float(p[c + ch]) * (1 - fx) + Float(p[d + ch]) * fx
                                o[(ch * height + dy) * width + dx] = ((top * (1 - fy) + bot * fy) / 255 - 0.5) / 0.5
                            }
                        }
                    }
                }
            }
            return FloatImage(width: width, data: out)
        }
    }

    struct FloatImage { let width: Int; let data: [Float] }

    /// RapidOCR 的 get_rotate_crop_image：按四个角把文字行拉成正的矩形（框是旋转矩形，等价于仿射），
    /// 高宽比 >= 1.5（竖排字）逆时针转 90 度。边缘取最近的像素
    func rotateCrop(_ q: [SIMD2<Float>]) -> Crop? {
        func dist(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { let d = a - b; return (d.x * d.x + d.y * d.y).squareRoot() }
        let cw = Int(max(dist(q[0], q[1]), dist(q[2], q[3])))
        let ch = Int(max(dist(q[0], q[3]), dist(q[1], q[2])))
        guard cw > 0, ch > 0 else { return nil }
        let u = (q[1] - q[0]) / Float(cw)
        let v = (q[3] - q[0]) / Float(ch)
        var out = [UInt8](repeating: 0, count: cw * ch * 3)
        let maxX = Float(w - 1), maxY = Float(h - 1)
        px.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<ch {
                    for x in 0..<cw {
                        let s = q[0] + u * Float(x) + v * Float(y)
                        let sx = min(max(s.x, 0), maxX), sy = min(max(s.y, 0), maxY)
                        let ix = min(Int(sx), w - 1), iy = min(Int(sy), h - 1)
                        let ix1 = min(ix + 1, w - 1), iy1 = min(iy + 1, h - 1)
                        let fx = sx - Float(ix), fy = sy - Float(iy)
                        let a = (iy * w + ix) * 4, b = (iy * w + ix1) * 4, c = (iy1 * w + ix) * 4, d = (iy1 * w + ix1) * 4
                        for k in 0..<3 {
                            let top = Float(p[a + k]) * (1 - fx) + Float(p[b + k]) * fx
                            let bot = Float(p[c + k]) * (1 - fx) + Float(p[d + k]) * fx
                            o[(y * cw + x) * 3 + k] = UInt8(max(0, min(255, (top * (1 - fy) + bot * fy).rounded())))
                        }
                    }
                }
            }
        }
        if Float(ch) / Float(cw) >= 1.5 {
            // np.rot90：逆时针 90 度，新图 cw 行 ch 列，new[i][j] = old[j][cw-1-i]
            var rot = [UInt8](repeating: 0, count: cw * ch * 3)
            for i in 0..<cw {
                for j in 0..<ch {
                    let s = (j * cw + (cw - 1 - i)) * 3, d = (i * ch + j) * 3
                    rot[d] = out[s]; rot[d + 1] = out[s + 1]; rot[d + 2] = out[s + 2]
                }
            }
            return Crop(w: ch, h: cw, bgr: rot)
        }
        return Crop(w: cw, h: ch, bgr: out)
    }
}

/// DBNet 的后处理（RapidOCR DBPostProcess）：概率图 > 0.3 二值化，连通域取最小外接矩形，
/// 框内平均概率 < 0.5 的去掉，矩形按 面积 × 1.6 / 周长 向外扩，缩回原图坐标
enum DBPost {
    struct Box { var q: [SIMD2<Float>]; var score: Double }

    static func boxes(prob: UnsafePointer<Float>, rowStride: Int, colStride: Int, width: Int, height: Int,
                      destWidth: Int, destHeight: Int) -> [Box] {
        let thresh = PaddleTextEngine.detThreshold
        // 连通域（8 邻域），并查集
        var labels = [Int32](repeating: 0, count: width * height)
        var parent: [Int32] = [0]
        func find(_ x: Int32) -> Int32 {
            var r = x
            while parent[Int(r)] != r { r = parent[Int(r)] }
            var c = x
            while parent[Int(c)] != r { let n = parent[Int(c)]; parent[Int(c)] = r; c = n }
            return r
        }
        for y in 0..<height {
            for x in 0..<width where prob[y * rowStride + x * colStride] > thresh {
                var m: Int32 = 0
                func take(_ yy: Int, _ xx: Int) {
                    guard yy >= 0, xx >= 0, xx < width else { return }
                    let l = labels[yy * width + xx]
                    guard l != 0 else { return }
                    if m == 0 { m = l } else {
                        let a = find(m), b = find(l)
                        if a != b { if a < b { parent[Int(b)] = a; m = a } else { parent[Int(a)] = b; m = b } }
                    }
                }
                take(y, x - 1); take(y - 1, x - 1); take(y - 1, x); take(y - 1, x + 1)
                if m == 0 {
                    m = Int32(parent.count)
                    parent.append(m)
                }
                labels[y * width + x] = m
            }
        }
        // 每个连通域每一行的最左、最右像素（凸包只需要这些点）
        var index: [Int32: Int] = [:]
        var pts: [[SIMD2<Double>]] = []
        func add(_ r: Int32, _ x: Int, _ y: Int) {
            let i: Int
            if let k = index[r] { i = k } else { i = pts.count; index[r] = i; pts.append([]) }
            pts[i].append(SIMD2(Double(x), Double(y)))
        }
        for y in 0..<height {
            var x = 0
            while x < width {
                let l = labels[y * width + x]
                if l == 0 { x += 1; continue }
                let r = find(l)
                var e = x
                while e + 1 < width, labels[y * width + e + 1] != 0, find(labels[y * width + e + 1]) == r { e += 1 }
                add(r, x, y)
                if e != x { add(r, e, y) }
                x = e + 1
            }
        }
        var result: [Box] = []
        for comp in pts.prefix(1000) {
            guard let rect = minAreaRect(comp), rect.side >= 3 else { continue }
            var box = order(rect.corners())
            let score = boxScore(prob: prob, rowStride: rowStride, colStride: colStride, width: width, height: height, box: box)
            if PaddleTextEngine.boxThreshold > score { continue }
            // unclip：矩形四边各向外 d = 面积 × 1.6 / 周长
            let d = rect.w * rect.h * PaddleTextEngine.unclipRatio / (2 * (rect.w + rect.h))
            var big = rect
            big.w += 2 * d; big.h += 2 * d
            guard big.side >= 5 else { continue }
            box = order(big.corners())
            // 缩回原图坐标，取整，夹在图内
            var out = box.map { p -> SIMD2<Float> in
                SIMD2(Float(min(max((Double(p.x) / Double(width) * Double(destWidth)).rounded(.toNearestOrEven), 0), Double(destWidth))),
                      Float(min(max((Double(p.y) / Double(height) * Double(destHeight)).rounded(.toNearestOrEven), 0), Double(destHeight))))
            }
            out = orderClockwise(out)
            for i in 0..<4 {
                out[i].x = Float(Int(min(max(out[i].x, 0), Float(destWidth - 1))))
                out[i].y = Float(Int(min(max(out[i].y, 0), Float(destHeight - 1))))
            }
            func dist(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Int { let t = a - b; return Int((t.x * t.x + t.y * t.y).squareRoot()) }
            if dist(out[0], out[1]) <= 3 || dist(out[0], out[3]) <= 3 { continue }
            result.append(Box(q: out, score: score))
        }
        return result
    }

    // MARK: 几何

    struct Rect {
        var center: SIMD2<Double>
        var u: SIMD2<Double>
        var w: Double
        var h: Double
        var side: Double { min(w, h) }
        func corners() -> [SIMD2<Double>] {
            let v = SIMD2(-u.y, u.x)
            let a = u * (w / 2), b = v * (h / 2)
            return [center - a - b, center + a - b, center + a + b, center - a + b]
        }
    }

    /// 凸包（单调链）上逐条边试，面积最小的外接矩形
    static func minAreaRect(_ points: [SIMD2<Double>]) -> Rect? {
        let hull = convexHull(points)
        guard hull.count >= 3 else {
            // 一条线或一个点：宽度为 0，用不上
            return nil
        }
        var best: Rect?
        var bestArea = Double.infinity
        for i in 0..<hull.count {
            let a = hull[i], b = hull[(i + 1) % hull.count]
            let e = b - a
            let len = (e.x * e.x + e.y * e.y).squareRoot()
            guard len > 0 else { continue }
            let u = e / len, v = SIMD2(-u.y, u.x)
            var u0 = Double.infinity, u1 = -Double.infinity, v0 = Double.infinity, v1 = -Double.infinity
            for p in hull {
                let pu = p.x * u.x + p.y * u.y, pv = p.x * v.x + p.y * v.y
                u0 = min(u0, pu); u1 = max(u1, pu); v0 = min(v0, pv); v1 = max(v1, pv)
            }
            let area = (u1 - u0) * (v1 - v0)
            if area < bestArea {
                bestArea = area
                best = Rect(center: u * ((u0 + u1) / 2) + v * ((v0 + v1) / 2), u: u, w: u1 - u0, h: v1 - v0)
            }
        }
        return best
    }

    static func convexHull(_ pts: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let s = Array(Set(pts.map { Pt($0) })).sorted { ($0.x, $0.y) < ($1.x, $1.y) }.map { SIMD2($0.x, $0.y) }
        guard s.count > 2 else { return s }
        func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var lower: [SIMD2<Double>] = []
        for p in s {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [SIMD2<Double>] = []
        for p in s.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        lower.removeLast(); upper.removeLast()
        return lower + upper
    }

    private struct Pt: Hashable {
        let x: Double, y: Double
        init(_ v: SIMD2<Double>) { x = v.x; y = v.y }
    }

    /// get_mini_boxes 的点序：按 x 排，左边两个里 y 小的在前（左上），右边两个里 y 小的是右上；输出 左上、右上、右下、左下
    static func order(_ c: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let p = c.enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }.map(\.element)
        let (i1, i4) = p[1].y > p[0].y ? (0, 1) : (1, 0)
        let (i2, i3) = p[3].y > p[2].y ? (2, 3) : (3, 2)
        return [p[i1], p[i2], p[i3], p[i4]]
    }

    /// order_points_clockwise：同样的排法，用 Float
    static func orderClockwise(_ c: [SIMD2<Float>]) -> [SIMD2<Float>] {
        let byX = c.enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }.map(\.element)
        let left = Array(byX[0..<2]).sorted { $0.y < $1.y }
        let right = Array(byX[2..<4]).sorted { $0.y < $1.y }
        return [left[0], right[0], right[1], left[1]]
    }

    /// box_score_fast：框外接矩形里、框内像素的平均概率（框坐标取整后填充，边上的像素也算）
    static func boxScore(prob: UnsafePointer<Float>, rowStride: Int, colStride: Int, width: Int, height: Int, box: [SIMD2<Double>]) -> Double {
        let xs = box.map(\.x), ys = box.map(\.y)
        let xmin = min(max(Int(xs.min()!.rounded(.down)), 0), width - 1), xmax = min(max(Int(xs.max()!.rounded(.up)), 0), width - 1)
        let ymin = min(max(Int(ys.min()!.rounded(.down)), 0), height - 1), ymax = min(max(Int(ys.max()!.rounded(.up)), 0), height - 1)
        let q = box.map { SIMD2<Double>(Double(Int($0.x - Double(xmin))), Double(Int($0.y - Double(ymin)))) }
        var sum = 0.0
        var n = 0
        for y in 0...(ymax - ymin) {
            for x in 0...(xmax - xmin) {
                if inside(Double(x), Double(y), q) {
                    sum += Double(prob[(ymin + y) * rowStride + (xmin + x) * colStride])
                    n += 1
                }
            }
        }
        return n == 0 ? 0 : sum / Double(n)
    }

    /// 点在凸四边形里（或离边不到半个像素）
    private static func inside(_ x: Double, _ y: Double, _ q: [SIMD2<Double>]) -> Bool {
        var pos = false, neg = false
        for i in 0..<4 {
            let a = q[i], b = q[(i + 1) % 4]
            let ex = b.x - a.x, ey = b.y - a.y
            let cr = ex * (y - a.y) - ey * (x - a.x)
            let len = (ex * ex + ey * ey).squareRoot()
            if len > 0, abs(cr) / len <= 0.5 { continue }
            if cr > 0 { pos = true } else if cr < 0 { neg = true }
            if pos && neg { return false }
        }
        return true
    }
}
