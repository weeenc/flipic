import Foundation
import CoreGraphics

/// 排好版的识别结果
struct OCRPage {
    /// 按阅读顺序，一行一项；表格里的行是用 Tab 隔开的单元格
    var lines: [String]
    /// 有表格时，表格部分的 TSV（多个表格之间空一行）；没有表格是 nil
    var tsv: String?
    var tableCount = 0
    var tableRows = 0
    /// 按阅读顺序排好的原始识别行（带框和置信度，不含表格合并）
    var ordered: [OCRLine] = []

    /// 放到剪贴板的文字：表格行的单元格用 Tab 隔开，粘贴到表格软件里一格一格对上
    var plainText: String { lines.joined(separator: "\n") }
}

/// 阅读顺序（XY-cut，照着 ocr-bench/scripts/fusion_router_xycut.py 移植）和表格识别。
/// XY-cut：先找最大的竖向空白把左右两栏分开（只在两边都是整段的正文栏时才切，表格和「标签：数值」的设置页不切），
/// 再找横向的大空白把标题、页脚和正文分开，切不动了就按「行」排（同一行里从左到右）；竖排字从右到左、每列从上到下
enum OCRLayout {
    struct Item {
        var text: String
        var x0: Double, y0: Double, x1: Double, y1: Double
        var index: Int
        /// 去掉检测框外扩（DB 的 unclip）之后的横向范围；表格分列用它，外扩的框在紧挨着的列之间会碰在一起
        var tx0 = 0.0, tx1 = 0.0
        var h: Double { max(y1 - y0, 1e-4) }
        var w: Double { max(x1 - x0, 1e-4) }
        var cy: Double { (y0 + y1) / 2 }
        var cx: Double { (x0 + x1) / 2 }
        var chars: Int { text.trimmingCharacters(in: .whitespaces).unicodeScalars.count }
    }

    // MARK: - 入口

    static func arrange(_ lines: [OCRLine], imageWidth: Double, imageHeight: Double) -> OCRPage {
        let items: [Item] = lines.enumerated().map { i, l in
            let b = l.box
            func c(_ v: Double) -> Double { max(0, min(1, v)) }
            var item = Item(text: l.text, x0: c(b.minX / imageWidth), y0: c(b.minY / imageHeight),
                            x1: c(b.maxX / imageWidth), y1: c(b.maxY / imageHeight), index: i)
            let d = unclipDistance(l.quad) / imageWidth
            item.tx0 = min(item.x0 + d, item.cx)
            item.tx1 = max(item.x1 - d, item.cx)
            return item
        }
        guard !items.isEmpty else { return OCRPage(lines: []) }
        let tables = findTables(items, aspect: imageHeight / max(imageWidth, 1))
        var page = OCRPage(lines: [])
        if tables.isEmpty {
            let order = xyCut(items)
            page.lines = order.map(\.text)
            page.ordered = order.map { lines[$0.index] }
            return page
        }
        // 表格行所在的单元格从整页里拿出来，剩下的（标题、说明、页脚）照常排，再按位置接到表格上下
        let inTable = Set(tables.flatMap { $0.items.map(\.index) })
        let rest = items.filter { !inTable.contains($0.index) }
        enum Block { case text([Item]), table(Table) }
        var blocks: [(y: Double, block: Block)] = tables.map { ($0.y0, .table($0)) }
        // 非表格的内容按表格的上下边界切成几段
        let cuts = tables.sorted { $0.y0 < $1.y0 }
        var buckets = [[Item]](repeating: [], count: cuts.count + 1)
        for it in rest {
            var k = 0
            for t in cuts where it.cy >= t.y1 { k += 1 }
            buckets[k].append(it)
        }
        for (k, b) in buckets.enumerated() where !b.isEmpty {
            blocks.append((k == 0 ? -1 : cuts[k - 1].y1, .text(b)))
        }
        blocks.sort { $0.y < $1.y }
        var tsvParts: [String] = []
        for (_, block) in blocks {
            switch block {
            case .text(let b):
                let order = xyCut(b)
                page.lines += order.map(\.text)
                page.ordered += order.map { lines[$0.index] }
            case .table(let t):
                let rows = t.rows.map { $0.map { clean($0) }.joined(separator: "\t") }
                page.lines += rows
                tsvParts.append(rows.joined(separator: "\n"))
                page.tableCount += 1
                page.tableRows += t.rows.count
                page.ordered += t.items.sorted { ($0.cy, $0.x0) < ($1.cy, $1.x0) }.map { lines[$0.index] }
            }
        }
        page.tsv = tsvParts.joined(separator: "\n\n")
        return page
    }

    /// 检测框是文字的最小外接矩形向外扩了 d = 面积 × 1.6 / 周长（d 不超过文字高度的一半多一点）；
    /// 已知外扩后的宽高 W、H，反过来解出 d：d = 0.8·w·h / (w + h)，w = W - 2d，h = H - 2d
    static func unclipDistance(_ q: [CGPoint]) -> Double {
        guard q.count == 4 else { return 0 }
        func dist(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }
        let W = max(dist(q[0], q[1]), dist(q[3], q[2])), H = max(dist(q[0], q[3]), dist(q[1], q[2]))
        var d = 0.3 * min(W, H)
        for _ in 0..<12 {
            let w = max(W - 2 * d, 1), h = max(H - 2 * d, 1)
            d = 0.5 * d + 0.5 * (0.8 * w * h / (w + h))
        }
        return d
    }

    /// 单元格里的 Tab、换行换成空格，不然会错位
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: - 表格

    struct Table {
        var rows: [[String]]
        var items: [Item]
        var y0: Double, y1: Double
    }

    /// 同一视觉行（竖向重叠）的框归成一行，从上到下
    static func visualRows(_ items: [Item]) -> [[Item]] {
        let byY = items.sorted { ($0.cy, $0.x0, $0.index) < ($1.cy, $1.x0, $1.index) }
        var rows: [[Item]] = []
        for it in byY {
            var placed = false
            for k in rows.indices {
                let ry0 = rows[k].map(\.y0).reduce(0, +) / Double(rows[k].count)
                let ry1 = rows[k].map(\.y1).reduce(0, +) / Double(rows[k].count)
                let rh = max(ry1 - ry0, 1e-4)
                let ov = min(it.y1, ry1) - max(it.y0, ry0)
                if ov >= 0.45 * min(it.h, rh) { rows[k].append(it); placed = true; break }
            }
            if !placed { rows.append([it]) }
        }
        rows.sort { r1, r2 in r1.map(\.y0).reduce(0, +) / Double(r1.count) < r2.map(\.y0).reduce(0, +) / Double(r2.count) }
        return rows.map { $0.sorted { ($0.x0, $0.index) < ($1.x0, $1.index) } }
    }

    /// 找表格：连续至少 3 个视觉行、每行至少两个单元格（中间最多夹一个单格的行，比如合并单元格的分组行），
    /// 单元格都是短文字（整段正文分栏不算），而且列对得齐（把所有单元格的横向范围叠起来能分出至少两列，
    /// 每个单元格只落在一列里）。表格以外的框不动
    static func findTables(_ items: [Item], aspect: Double) -> [Table] {
        guard items.count >= 6 else { return [] }
        let rows = visualRows(items)
        func multi(_ r: [Item]) -> Bool { r.count >= 2 }
        var tables: [Table] = []
        var i = 0
        while i < rows.count {
            guard multi(rows[i]) else { i += 1; continue }
            var j = i
            var last = i
            while j + 1 < rows.count {
                if multi(rows[j + 1]) { j += 1; last = j; continue }
                if j + 2 < rows.count, multi(rows[j + 2]) { j += 1; continue }
                break
            }
            let run = Array(rows[i...last])
            i = last + 1
            guard run.count >= 3, let table = buildTable(run, aspect: aspect) else { continue }
            tables.append(table)
        }
        return tables
    }

    private static func buildTable(_ run: [[Item]], aspect: Double) -> Table? {
        let cells = run.flatMap { $0 }
        // 都是短文字：单元格文字的中位数不超过 24 个字符，而且没有哪个框宽过半个画面
        let lens = cells.map(\.chars).sorted()
        guard lens[lens.count / 2] <= 24, cells.allSatisfy({ $0.w <= 0.6 }) else { return nil }
        // 半个字高，换算成横向的归一化距离（高、宽归一化的基准不一样）
        let tol = 0.5 * cells.map(\.h).sorted()[cells.count / 2] * aspect
        // 1. 把所有单元格的横向范围叠起来，重叠或离得不到半个字高的合成一个带
        struct Band { var x0: Double; var x1: Double; var spans: [(Double, Double)]; var rows: Set<Int> }
        var order: [(item: Item, row: Int)] = []
        for (r, row) in run.enumerated() { for it in row { order.append((it, r)) } }
        order.sort { $0.item.tx0 < $1.item.tx0 }
        var bands: [Band] = []
        for (it, r) in order {
            if let l = bands.last, it.tx0 <= l.x1 + tol {
                bands[bands.count - 1].x1 = max(l.x1, it.tx1)
                bands[bands.count - 1].spans.append((it.tx0, it.tx1))
                bands[bands.count - 1].rows.insert(r)
            } else {
                bands.append(Band(x0: it.tx0, x1: it.tx1, spans: [(it.tx0, it.tx1)], rows: [r]))
            }
        }
        // 2. 相邻两个带从来没有出现在同一行里，合成一列：表头靠左、数字靠右的列，表头和数字在横向上错开，会各成一个带
        var k = 0
        while k + 1 < bands.count {
            if bands[k].rows.isDisjoint(with: bands[k + 1].rows) {
                bands[k].x1 = max(bands[k].x1, bands[k + 1].x1)
                bands[k].spans += bands[k + 1].spans
                bands[k].rows.formUnion(bands[k + 1].rows)
                bands.remove(at: k + 1)
            } else {
                k += 1
            }
        }
        guard bands.count >= 2, bands.count <= 24 else { return nil }
        // 每行的单元格数不超过列数（合成列后一定成立），至少 70% 的行有 2 个以上单元格
        let multiRows = run.filter { $0.count >= 2 }.count
        guard Double(multiRows) / Double(run.count) >= 0.7 else { return nil }
        func column(of it: Item) -> Int {
            if let i = bands.firstIndex(where: { b in b.spans.contains { it.cx >= $0.0 && it.cx <= $0.1 } }) { return i }
            return bands.indices.min { abs((bands[$0].x0 + bands[$0].x1) / 2 - it.cx) < abs((bands[$1].x0 + bands[$1].x1) / 2 - it.cx) } ?? 0
        }
        var rows: [[String]] = []
        for r in run {
            var texts = [String](repeating: "", count: bands.count)
            for it in r {
                let c = column(of: it)
                texts[c] += (texts[c].isEmpty ? "" : " ") + it.text
            }
            rows.append(texts)
        }
        return Table(rows: rows, items: cells, y0: cells.map(\.y0).min()!, y1: cells.map(\.y1).max()!)
    }

    // MARK: - XY-cut

    static func xyCut(_ items: [Item], depth: Int = 0) -> [Item] {
        if items.count <= 1 { return items }
        if depth == 0 && isVertical(items) { return sortVerticalRTL(items) }
        if depth >= 12 { return sortRows(items) }
        let medH = median(items.map(\.h))
        let minGap = max(0.012, 0.6 * medH)
        // 1. 先试竖向切开（两边都是整段的正文栏才切，表格、设置页的标签与数值不切）
        if let (left, right, _) = bestCut(items, axis: 0, minGap: minGap) {
            let ly0 = left.map(\.y0).min()!, ly1 = left.map(\.y1).max()!
            let ry0 = right.map(\.y0).min()!, ry1 = right.map(\.y1).max()!
            if min(ly1, ry1) - max(ly0, ry0) > 0, isProseColumn(left, right), isProseColumn(right, left) {
                return xyCut(left, depth: depth + 1) + xyCut(right, depth: depth + 1)
            }
        }
        // 2. 横向切：标题、页脚和正文分开
        let ivs = items.map { ($0.y0, $0.y1) }.sorted { $0.0 < $1.0 }
        var gaps: [(gap: Double, at: Double, order: Int)] = []
        var curEnd = ivs[0].1
        for (s, e) in ivs.dropFirst() {
            if s - curEnd >= max(0.004, 0.35 * medH) { gaps.append((s - curEnd, 0.5 * (curEnd + s), gaps.count)) }
            if e > curEnd { curEnd = e }
        }
        if !gaps.isEmpty {
            var chosen: ([Item], [Item])?
            for g in gaps.sorted(by: { ($1.gap, $0.order) < ($0.gap, $1.order) }) {
                let top = items.filter { $0.cy < g.at }, bot = items.filter { $0.cy >= g.at }
                if top.isEmpty || bot.isEmpty { continue }
                for part in [top, bot] {
                    if let (a, b, _) = bestCut(part, axis: 0, minGap: minGap), isProseColumn(a, b), isProseColumn(b, a) {
                        chosen = (top, bot)
                        break
                    }
                }
                if chosen != nil { break }
            }
            if chosen == nil {
                let g = gaps.sorted { ($1.gap, $0.order) < ($0.gap, $1.order) }[0]
                if g.gap >= max(0.015, 1.2 * medH) {
                    let top = items.filter { $0.cy < g.at }, bot = items.filter { $0.cy >= g.at }
                    if !top.isEmpty && !bot.isEmpty { chosen = (top, bot) }
                }
            }
            if let (top, bot) = chosen { return xyCut(top, depth: depth + 1) + xyCut(bot, depth: depth + 1) }
        }
        return sortRows(items)
    }

    private static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func sortRows(_ items: [Item]) -> [Item] { items.count <= 1 ? items : visualRows(items).flatMap { $0 } }

    static func isVertical(_ items: [Item]) -> Bool {
        let non = items.filter { $0.chars >= 2 }
        guard non.count >= 3 else { return false }
        let vert = non.filter { $0.h > 1.35 * $0.w }.count
        return Double(vert) / Double(non.count) >= 0.55
    }

    static func sortVerticalRTL(_ items: [Item]) -> [Item] {
        if items.count <= 1 { return items }
        let byX = items.sorted { (-$0.cx, $0.index) < (-$1.cx, $1.index) }
        var cols: [[Item]] = []
        for it in byX {
            var placed = false
            for k in cols.indices {
                let cx0 = cols[k].map(\.x0).reduce(0, +) / Double(cols[k].count)
                let cx1 = cols[k].map(\.x1).reduce(0, +) / Double(cols[k].count)
                let cw = max(cx1 - cx0, 1e-4)
                let ov = min(it.x1, cx1) - max(it.x0, cx0)
                if ov >= 0.4 * min(it.w, cw) { cols[k].append(it); placed = true; break }
            }
            if !placed { cols.append([it]) }
        }
        cols.sort { c1, c2 in
            c1.map(\.cx).reduce(0, +) / Double(c1.count) > c2.map(\.cx).reduce(0, +) / Double(c2.count)
        }
        return cols.flatMap { $0.sorted { ($0.y0, $0.index) < ($1.y0, $1.index) } }
    }

    /// 真正的整段正文栏（两栏的论文、并排的大招牌），而不是窄的设置页、表格、左右交替的聊天气泡
    static func isProseColumn(_ sub: [Item], _ other: [Item]) -> Bool {
        if sub.count < 3 { return false }
        let widths = sub.map(\.w).sorted()
        let spanX = sub.map(\.x1).max()! - sub.map(\.x0).min()!
        let medW = widths[widths.count / 2]
        let totChars = sub.map(\.chars).reduce(0, +)
        let medChars = sub.map(\.chars).sorted()[sub.count / 2]
        // 至少有一行和对面的某一行在竖向上并排（左右交替的聊天气泡几乎不并排）
        var paired = 0
        for a in sub {
            for b in other where min(a.y1, b.y1) - max(a.y0, b.y0) >= 0.25 * min(a.h, b.h) { paired += 1; break }
        }
        if paired == 0 { return false }
        let isProse = spanX >= 0.26 && medW >= 0.18 && (medChars >= 12 || totChars >= 60)
        let wide = widths.filter { $0 >= 0.16 }.count
        let isSign = spanX >= 0.28 && sub.count >= 4 && wide >= 3 && totChars >= 28
        return isProse || isSign
    }

    /// 横向（axis 0）或纵向（axis 1）最大的一条干净空白，把框分成两半；空白不够宽就 nil
    static func bestCut(_ items: [Item], axis: Int, minGap: Double) -> ([Item], [Item], Double)? {
        let ivs = items.map { axis == 0 ? ($0.x0, $0.x1) : ($0.y0, $0.y1) }.sorted { $0.0 < $1.0 }
        var bestGap = -1.0
        var split: Double?
        var curEnd = ivs[0].1
        for (s, e) in ivs.dropFirst() {
            if s - curEnd > bestGap { bestGap = s - curEnd; split = 0.5 * (curEnd + s) }
            if e > curEnd { curEnd = e }
        }
        guard let split, bestGap >= minGap else { return nil }
        let c = { (it: Item) in axis == 0 ? it.cx : it.cy }
        let left = items.filter { c($0) < split }, right = items.filter { c($0) >= split }
        if left.isEmpty || right.isEmpty { return nil }
        return (left, right, bestGap)
    }
}
