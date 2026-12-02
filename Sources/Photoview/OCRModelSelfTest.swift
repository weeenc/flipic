import AppKit
import Foundation

/// `Flipic --ocrmodeltest <输出目录> <工作文件夹>`：「更准的文字识别」模型的下载、安装、路由、识别、表格、长图、闲置卸载。
/// 工作文件夹里由 prepare 放好 5 张实拍照片、10 张带标准答案的截图（从 ocr-bench/data 拷来）和几张现生成的截图（文档、深色界面、表格、超长图）。
/// 本机 python3 -m http.server 只绑 127.0.0.1，提供 build/ocr-model/ppocr-v6-small-1.aar 和一个改坏了的副本。
/// 最后一行 OCRMODEL summary
enum OCRModelSelfTest {
    static let benchRoot = ProcessInfo.processInfo.environment["OCRBENCH_DATA"] ?? (NSHomeDirectory() + "/opc/ios/ocr-bench/data")
    static let aarPath = ProcessInfo.processInfo.environment["OCRTEST_AAR"] ?? (NSHomeDirectory() + "/opc/ios/photoview/build/ocr-model/ppocr-v6-small-1.aar")
    static let screenshotIDs = ["A01_chat_feishu_light", "A04_chat_support_light", "A11_web_tech_light", "A13_web_wiki_songti",
                                "A21_table_financial_light", "A22_table_ocr_bench_dark", "A31_code_swift_dark",
                                "A41_ui_macos_settings_light", "A52_pdf_contract_songti", "A57_pdf_medical_report"]
    static let photoIDs = ["B01_menu_guangzhou", "B02_menu_hk_metropol", "B07_sign_china_street", "B15_sign_hk_sycamore", "B41_rcpt_rail_bj_hd"]

    /// 生成的表格：5 列 8 行（含表头）
    static let tableCells: [[String]] = [
        ["项目", "第一季度", "第二季度", "第三季度", "合计"],
        ["苹果", "1,204", "1,388", "1,512", "4,104"],
        ["香蕉", "860", "902", "955", "2,717"],
        ["橙子", "432", "517", "498", "1,447"],
        ["葡萄", "2,310", "2,150", "2,640", "7,100"],
        ["西瓜", "98", "1,420", "2,036", "3,554"],
        ["芒果", "375", "410", "389", "1,174"],
        ["荔枝", "12", "640", "801", "1,453"],
    ]
    static let tallRows = 70

    // MARK: - 准备文件

    static func prepare(workDir: String) {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: workDir, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for id in screenshotIDs {
            for ext in ["png", "txt"] { copy("\(benchRoot)/A_screenshots/\(id).\(ext)", to: dir) }
        }
        for id in photoIDs {
            for ext in ["jpg", "txt"] { copy("\(benchRoot)/B_photos/\(id).\(ext)", to: dir) }
        }
        write(doc(), "G1_doc.png", dir)
        write(dark(), "G2_dark.png", dir)
        write(table(), "G3_table.png", dir)
        write(tall(), "G4_tall.png", dir)
    }

    private static func copy(_ src: String, to dir: URL) {
        let dst = dir.appendingPathComponent((src as NSString).lastPathComponent)
        guard !FileManager.default.fileExists(atPath: dst.path) else { return }
        try? FileManager.default.copyItem(atPath: src, toPath: dst.path)
    }

    private static func write(_ rep: NSBitmapImageRep, _ name: String, _ dir: URL) {
        let u = dir.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: u.path) else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: u)
    }

    private static func canvas(_ w: Int, _ h: Int, background: NSColor, draw: (CGFloat) -> Void) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        background.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        draw(CGFloat(h))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func text(_ s: String, at p: CGPoint, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular, rightEdge: CGFloat? = nil, canvasHeight: CGFloat) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        let str = NSAttributedString(string: s, attributes: a)
        let w = str.size().width
        // 坐标按左上原点给
        str.draw(at: CGPoint(x: rightEdge.map { $0 - w } ?? p.x, y: canvasHeight - p.y - size * 1.25))
    }

    static func doc() -> NSBitmapImageRep {
        canvas(1200, 800, background: .white) { H in
            text("关于第三季度门店巡检安排的通知", at: CGPoint(x: 60, y: 50), size: 34, color: .black, weight: .bold, canvasHeight: H)
            let lines = ["各门店负责人：", "为保证节前经营安全，总部将于 10 月 8 日至 10 月 20 日开展集中巡检。",
                         "巡检内容包括消防设施、收银系统、库存盘点和员工培训记录四个方面。",
                         "请各门店在 10 月 6 日前完成自查，并将自查表发送至 audit@example.com。",
                         "联系电话：021-5550-1024，联系人：陈老师。", "如遇特殊情况需要调整时间，请提前三个工作日书面说明。",
                         "特此通知。", "运营管理部  2026 年 9 月 28 日"]
            for (i, l) in lines.enumerated() { text(l, at: CGPoint(x: 60, y: 140 + CGFloat(i) * 60), size: 24, color: .black, canvasHeight: H) }
        }
    }

    static func dark() -> NSBitmapImageRep {
        canvas(1100, 700, background: NSColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 1)) { H in
            let c = NSColor(white: 0.9, alpha: 1)
            text("Network Settings", at: CGPoint(x: 50, y: 40), size: 30, color: c, weight: .semibold, canvasHeight: H)
            let items = [("Wi-Fi", "Home-5G"), ("IP 地址", "192.168.1.24"), ("子网掩码", "255.255.255.0"), ("路由器", "192.168.1.1"), ("DNS 服务器", "223.5.5.5")]
            for (i, it) in items.enumerated() {
                text(it.0, at: CGPoint(x: 50, y: 130 + CGFloat(i) * 80), size: 24, color: c, canvasHeight: H)
                text(it.1, at: CGPoint(x: 0, y: 130 + CGFloat(i) * 80), size: 24, color: NSColor(white: 0.65, alpha: 1), rightEdge: 1050, canvasHeight: H)
            }
        }
    }

    static func table() -> NSBitmapImageRep {
        let colW: [CGFloat] = [260, 230, 230, 230, 230], rowH: CGFloat = 70
        let W = Int(colW.reduce(0, +)) + 80, H = Int(rowH) * tableCells.count + 160
        return canvas(W, H, background: .white) { Hh in
            text("2026 年度水果销量表（单位：箱）", at: CGPoint(x: 40, y: 30), size: 30, color: .black, weight: .bold, canvasHeight: Hh)
            let top: CGFloat = 100
            for (r, row) in tableCells.enumerated() {
                var x: CGFloat = 40
                for (c, cell) in row.enumerated() {
                    let rect = NSRect(x: x, y: Hh - top - CGFloat(r + 1) * rowH, width: colW[c], height: rowH)
                    if r == 0 { NSColor(red: 0.85, green: 0.9, blue: 0.97, alpha: 1).setFill(); rect.fill() }
                    NSColor(white: 0.55, alpha: 1).setStroke()
                    NSBezierPath(rect: rect).stroke()
                    let y = top + CGFloat(r) * rowH + 20
                    if c == 0 || r == 0 {
                        text(cell, at: CGPoint(x: x + 16, y: y), size: 26, color: .black, weight: r == 0 ? .semibold : .regular, canvasHeight: Hh)
                    } else {
                        text(cell, at: CGPoint(x: 0, y: y), size: 26, color: .black, rightEdge: x + colW[c] - 16, canvasHeight: Hh)
                    }
                    x += colW[c]
                }
            }
        }
    }

    static func tall() -> NSBitmapImageRep {
        canvas(600, 5200, background: .white) { H in
            for i in 1...tallRows {
                text(String(format: "第%02d行 测试文字 Row %02d 编号 %d", i, i, 38000 + i * 7), at: CGPoint(x: 30, y: 40 + CGFloat(i - 1) * 72), size: 24, color: .black, canvasHeight: H)
            }
        }
    }

    // MARK: - 度量

    static func normChars(_ s: String) -> String {
        var t = s.precomposedStringWithCompatibilityMapping
        let map: [Character: String] = ["“": "\"", "”": "\"", "‘": "'", "’": "'", "—": "-", "–": "-", "－": "-", "·": ".",
                                         "「": "\"", "」": "\"", "『": "\"", "』": "\"", "【": "[", "】": "]", "《": "<", "》": ">",
                                         "、": ",", "。": ".", "，": ",", "：": ":", "；": ";", "！": "!", "？": "?", "（": "(", "）": ")"]
        t = t.map { map[$0] ?? String($0) }.joined()
        return String(t.unicodeScalars.filter { !$0.properties.isWhitespace }.map(Character.init)).lowercased()
    }

    static func levenshtein(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Int {
        if a == b { return 0 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [Int](repeating: 0, count: b.count + 1)
            cur[0] = i
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    /// 返回（编辑距离, 标准答案字数）
    static func errors(truth: String, predicted: String) -> (Int, Int) {
        let gt = truth.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { normChars($0.replacingOccurrences(of: "?", with: "")) }.filter { !$0.isEmpty }.joined()
        let pr = normChars(predicted)
        return (levenshtein(Array(pr.unicodeScalars), Array(gt.unicodeScalars)), max(gt.unicodeScalars.count, 1))
    }

    static func rssMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}

extension ViewerViewController {
    func runOCRModelTest(outDir: String, workDir: String) {
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        Task { @MainActor in await self.ocrModelBody(outDir: outDir, workDir: workDir) }
    }

    @MainActor
    private func ocrModelBody(outDir: String, workDir: String) async {
        typealias T = OCRModelSelfTest
        func log(_ s: String) { NSLog("OCRMODEL %@", s) }
        var checks = 0, failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            checks += 1
            if !ok { failures += 1 }
            log("\(ok ? "PASS" : "FAIL") \(name) \(detail)")
        }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func waitState(_ timeout: Double, _ done: () -> Bool) async -> Bool {
            let t0 = CFAbsoluteTimeGetCurrent()
            while CFAbsoluteTimeGetCurrent() - t0 < timeout {
                if done() { return true }
                await sleep(0.02)
            }
            return done()
        }
        func index(of stem: String) -> Int? { folder.items.firstIndex { $0.url.deletingPathExtension().lastPathComponent == stem } }
        let pb = NSPasteboard.general
        let savedPB: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { old in
            let item = NSPasteboardItem()
            for t in old.types { if let d = old.data(forType: t) { item.setData(d, forType: t) } }
            return item
        }
        let out = URL(fileURLWithPath: outDir, isDirectory: true)
        let work = URL(fileURLWithPath: workDir, isDirectory: true)
        let modelsRoot = out.appendingPathComponent("models", isDirectory: true)
        try? FileManager.default.removeItem(at: modelsRoot)
        OCRModel.testRoot = modelsRoot
        OCRModel.refresh()
        guard FileManager.default.fileExists(atPath: T.aarPath) else { log("missing \(T.aarPath)"); NSApp.terminate(nil); return }
        log("folder items=\(folder.count) aar=\(T.aarPath) macOS=\(ProcessInfo.processInfo.operatingSystemVersionString)")

        // ===== 本机服务器 =====
        let serve = out.appendingPathComponent("serve", isDirectory: true)
        try? FileManager.default.removeItem(at: serve)
        try? FileManager.default.createDirectory(at: serve, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(atPath: T.aarPath, toPath: serve.appendingPathComponent("good.aar").path)
        if var bytes = try? Data(contentsOf: URL(fileURLWithPath: T.aarPath)) {
            for i in 0..<16 { bytes[bytes.count / 2 + i] ^= 0xFF }
            try? bytes.write(to: serve.appendingPathComponent("bad.aar"))
        }
        let port = 18700 + Int.random(in: 0..<200)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-I", "-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", serve.path]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        do { try server.run() } catch { log("cannot start http.server: \(error)"); NSApp.terminate(nil); return }
        defer { server.terminate() }
        let base = "http://127.0.0.1:\(port)"
        var up = false
        for _ in 0..<50 {
            if let (_, r) = try? await URLSession.shared.data(from: URL(string: base + "/good.aar")!), (r as? HTTPURLResponse)?.statusCode == 200 { up = true; break }
            await sleep(0.1)
        }
        check("server-up", up, "127.0.0.1:\(port) bound=loopback")

        func install(_ urls: [String], timeout: Double = 60) async -> [OCRModel.State] {
            var seen: [OCRModel.State] = []
            let obs = NotificationCenter.default.addObserver(forName: OCRModel.didChange, object: nil, queue: .main) { _ in
                if seen.last != OCRModel.state { seen.append(OCRModel.state) }
            }
            OCRModel.testURLs = urls.compactMap { URL(string: $0) }
            OCRModel.download()
            _ = await waitState(timeout) {
                switch OCRModel.state { case .installed, .failed: return true; default: return false }
            }
            NotificationCenter.default.removeObserver(obs)
            return seen
        }
        func describe(_ s: [OCRModel.State]) -> String {
            s.map { st -> String in
                switch st {
                case .notInstalled: return "notInstalled"
                case .downloading(let r, let t): return "downloading(\(r)/\(t))"
                case .installing: return "installing"
                case .installed: return "installed"
                case .failed(let m): return "failed(\(m))"
                }
            }.joined(separator: " > ")
        }

        // ===== 1. 下载、校验、安装、状态 =====
        check("initial-not-installed", OCRModel.state == .notInstalled && !OCRModel.isInstalled, "state=\(OCRModel.state)")
        let row = OCRModelRow()
        check("row-initial", row.debugStatus.contains("未下载") || row.debugStatus.lowercased().contains("not"), "status=「\(row.debugStatus)」 action=「\(row.debugActionTitle)」")
        let t0 = CFAbsoluteTimeGetCurrent()
        let seen1 = await install([base + "/good.aar"])
        let installMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        check("download-install", OCRModel.state == .installed && OCRModel.isInstalled, String(format: "%.0fms states=%@", installMs, describe(seen1)))
        check("saw-downloading-and-installing", seen1.contains { if case .downloading = $0 { return true } else { return false } } && seen1.contains(.installing), describe(seen1))
        let bytes = OCRModel.installedBytes ?? 0
        check("installed-size", bytes > 8_000_000 && bytes < 40_000_000, "installedBytes=\(bytes)")
        check("row-installed", row.debugStatus.contains("已下载") || row.debugStatus.lowercased().contains("downloaded"), "status=「\(row.debugStatus)」 action=「\(row.debugActionTitle)」")
        let lic = OCRModel.licenseText ?? ""
        check("license-text", lic.contains("PP-OCRv6 Small by PaddlePaddle Authors, Apache-2.0, converted to Core ML FP16") && lic.contains("Apache License") && lic.contains("Version 2.0"), "len=\(lic.count)")
        let dirFiles = (try? FileManager.default.contentsOfDirectory(atPath: OCRModel.directory?.path ?? "/nonexistent").sorted()) ?? []
        check("package-files", dirFiles == ["LICENSE", "NOTICE", "PPOCRv6_det_small_1280.mlmodelc", "PPOCRv6_rec_small_w960.mlmodelc", "manifest.json", "ppocrv6_dict.txt"], dirFiles.joined(separator: ","))
        // 设置页截图（装好之后）
        func shoot(_ name: String) async {
            SettingsWindowController.shared.show(.viewing)
            await sleep(0.8)
            if let w = SettingsWindowController.shared.window,
               let img = CGWindowListCreateImage(.null, [.optionIncludingWindow], CGWindowID(w.windowNumber), [.bestResolution, .boundsIgnoreFraming]),
               let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, img, nil)
                CGImageDestinationFinalize(dest)
            }
            SettingsWindowController.shared.close()
        }
        await shoot("settings-installed.png")

        // ===== 2. 删除 =====
        OCRModel.delete()
        let gone = !FileManager.default.fileExists(atPath: modelsRoot.appendingPathComponent(OCRModel.packageName).path)
        check("delete", OCRModel.state == .notInstalled && !OCRModel.isInstalled && gone && !PaddleTextEngine.shared.isLoaded, "state=\(OCRModel.state) removed=\(gone ? 1 : 0)")
        await shoot("settings-not-installed.png")

        // ===== 3. 校验失败 / 404 / 换源 =====
        let seen2 = await install([base + "/bad.aar"])
        var failedMsg = ""
        if case .failed(let m) = OCRModel.state { failedMsg = m }
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: modelsRoot.path))?.filter { !$0.hasPrefix(".") || $0.hasPrefix(".download") || $0.hasPrefix(".unpack") } ?? []
        check("bad-sha-rejected", !failedMsg.isEmpty && !OCRModel.isInstalled && leftover.isEmpty, "message=「\(failedMsg)」 leftover=\(leftover) states=\(describe(seen2))")
        _ = await install([base + "/missing.aar"])
        var failed404 = false
        if case .failed = OCRModel.state { failed404 = true }
        check("404-fails", failed404 && !OCRModel.isInstalled, "state=\(OCRModel.state)")
        let seen3 = await install([base + "/missing.aar", base + "/bad.aar", base + "/good.aar"])
        check("mirror-fallback", OCRModel.isInstalled, "states=\(describe(seen3))")
        check("engine-available", PaddleTextEngine.shared.isAvailable, "")

        // ===== 4. 路由 =====
        func classifyAll(_ name: String, files: [(URL, ImageTypeRouter.Kind)]) {
            var ok = 0, msBest: [Double] = [], bad: [String] = []
            for (u, kind) in files {
                guard let r = ImageTypeRouter.classify(url: u) else { bad.append(u.lastPathComponent + "(nil)"); continue }
                msBest.append(r.featureMs)
                if r.kind == kind { ok += 1 } else { bad.append("\(u.lastPathComponent)[\(String(format: "%.2f", r.score)) flat1=\(String(format: "%.3f", r.features.flat1)) top3=\(String(format: "%.3f", r.features.top3)) blk=\(String(format: "%.3f", r.features.flatBlock))]") }
            }
            let med = msBest.sorted()[msBest.count / 2]
            check(name, ok == files.count, "correct=\(ok)/\(files.count) featureMs median=\(String(format: "%.2f", med)) max=\(String(format: "%.2f", msBest.max() ?? 0)) wrong=\(bad)")
        }
        let genURLs = ["G1_doc", "G2_dark", "G3_table", "G4_tall"].map { work.appendingPathComponent($0 + ".png") }
        let photoURLs = T.photoIDs.map { work.appendingPathComponent($0 + ".jpg") }
        classifyAll("router-generated-screenshots", files: genURLs.map { ($0, .screenshot) })
        classifyAll("router-real-photos", files: photoURLs.map { ($0, .photo) })
        classifyAll("router-screenshots-from-set", files: T.screenshotIDs.map { (work.appendingPathComponent($0 + ".png"), .screenshot) })
        // 全部 140 张（A=截图，B、C=照片），不依赖工作文件夹
        var all: [(URL, ImageTypeRouter.Kind)] = []
        for (g, kind) in [("A_screenshots", ImageTypeRouter.Kind.screenshot), ("B_photos", .photo), ("C_hard", .photo)] {
            let d = URL(fileURLWithPath: "\(T.benchRoot)/\(g)")
            for u in ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path }) where ["png", "jpg", "jpeg", "webp"].contains(u.pathExtension.lowercased()) {
                all.append((u, kind))
            }
        }
        classifyAll("router-all-bench-thumbnail-path", files: all)
        // 解码后的图（识别用的 4096 原图）走同一套特征，结果应该一样
        var okImg = 0
        var latencies: [Double] = []
        for (u, kind) in all {
            guard let img = ImageLoader.decodedFull(url: u, maxPixel: 4096) else { continue }
            let t = CFAbsoluteTimeGetCurrent()
            let r = ImageTypeRouter.classify(image: img, url: u)
            latencies.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
            if r?.kind == kind { okImg += 1 }
        }
        latencies.sort()
        check("router-all-bench-decoded-path", okImg == all.count, "correct=\(okImg)/\(all.count) incl. downscale to 256px: median=\(String(format: "%.1f", latencies[latencies.count / 2]))ms")

        // ===== 5. 复制全部文字：有模型 vs 没有模型 =====
        TextRecognition.autoAnalyze = true
        func copyOnce(_ stem: String, ext: String = "png", waitForSystem: Bool) async -> (text: String, tsv: String?, ms: Double, source: String)? {
            guard let idx = index(of: stem) else { return nil }
            goTo(idx)
            if waitForSystem, let lt = liveText {
                // 系统识别：停一会儿等叠加层认完（这是平时看图的节奏），复制时直接用缓存
                let t = CFAbsoluteTimeGetCurrent()
                while CFAbsoluteTimeGetCurrent() - t < 12, !(lt.analysis != nil && lt.analyzedKey?.url.deletingPathExtension().lastPathComponent == stem) { await sleep(0.05) }
            }
            pb.clearContents()
            let count = pb.changeCount
            let t = CFAbsoluteTimeGetCurrent()
            copyAllText(nil)
            _ = await waitState(30) { pb.changeCount != count }
            let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
            return (pb.string(forType: .string) ?? "", pb.string(forType: SmartText.tsvType), ms, debugCopyTextSource)
        }
        // 先让没有模型的跑一遍（系统识别）
        OCRModel.disabledForTest = true
        var sysErr = 0, sysRef = 0, sysMs: [Double] = []
        var perSys: [String: Double] = [:]
        var sysSources = Set<String>()
        for id in T.screenshotIDs {
            guard let r = await copyOnce(id, waitForSystem: true), let gt = try? String(contentsOfFile: work.appendingPathComponent(id + ".txt").path, encoding: .utf8) else { continue }
            let (e, n) = T.errors(truth: gt, predicted: r.text)
            sysErr += e; sysRef += n; sysMs.append(r.ms); sysSources.insert(r.source)
            perSys[id] = Double(e) / Double(n)
        }
        OCRModel.disabledForTest = false
        check("no-model-behaves-as-before", sysSources.isSubset(of: ["analysis", "vision"]) && !sysSources.isEmpty, "sources=\(sysSources.sorted())")
        // 再让有模型的跑
        var modErr = 0, modRef = 0, modMs: [Double] = []
        var modSources = Set<String>()
        var perMod: [String: Double] = [:]
        var firstMs = 0.0
        var tsvA21: String?
        for (k, id) in T.screenshotIDs.enumerated() {
            guard let r = await copyOnce(id, waitForSystem: false), let gt = try? String(contentsOfFile: work.appendingPathComponent(id + ".txt").path, encoding: .utf8) else { continue }
            let (e, n) = T.errors(truth: gt, predicted: r.text)
            modErr += e; modRef += n; modMs.append(r.ms); modSources.insert(r.source)
            perMod[id] = Double(e) / Double(n)
            if k == 0 { firstMs = r.ms }
            if id.hasPrefix("A21") { tsvA21 = r.tsv }
            try? r.text.write(to: out.appendingPathComponent(id + ".model.txt"), atomically: true, encoding: .utf8)
        }
        for id in T.screenshotIDs {
            log(String(format: "CER %@ system=%.1f%% model=%.1f%%", id, (perSys[id] ?? -1) * 100, (perMod[id] ?? -1) * 100))
        }
        let sysCER = Double(sysErr) / Double(max(sysRef, 1)), modCER = Double(modErr) / Double(max(modRef, 1))
        func med(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        log(String(format: "CER-SUMMARY n=%d chars=%d system(VisionKit)=%.2f%% model(PP-OCRv6+XY-cut)=%.2f%% | copyAllText latency system(cached analysis) median=%.0fms | model first(cold, incl. model load)=%.0fms median=%.0fms max=%.0fms",
                   T.screenshotIDs.count, modRef, sysCER * 100, modCER * 100, med(sysMs), firstMs, med(modMs), modMs.max() ?? 0))
        check("routed-to-model", modSources == ["paddle"], "sources=\(modSources.sorted())")
        check("cer-improves", modCER < sysCER * 0.6 && modCER < 0.06, String(format: "system=%.2f%% model=%.2f%%", sysCER * 100, modCER * 100))

        // ===== 6. 照片仍走系统识别 =====
        var photoSources = Set<String>()
        for id in T.photoIDs {
            if let r = await copyOnce(id, ext: "jpg", waitForSystem: true) { photoSources.insert(r.source) }
        }
        check("photos-use-system", !photoSources.isEmpty && photoSources.isSubset(of: ["analysis", "vision"]), "sources=\(photoSources.sorted())")
        // 照片的结果和没装模型时一模一样（同一份缓存里的文字）
        if let id = T.photoIDs.first, let r = await copyOnce(id, ext: "jpg", waitForSystem: true), let t = liveText?.cachedTranscript(url: folder.current!.url, turns: 0) {
            check("photo-text-identical-to-system", r.text == TextRecognition.lines(of: t).joined(separator: "\n"), "len=\(r.text.count)")
        }

        // ===== 7. 表格 → TSV =====
        func rows(_ tsv: String) -> [[String]] { tsv.split(separator: "\n", omittingEmptySubsequences: true).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) } }
        if let t = tsvA21 {
            let r = rows(t)
            let width = Dictionary(grouping: r, by: \.count).max { $0.value.count < $1.value.count }?.key ?? 0
            let hit = r.first { $0.first == "营业总收入" }
            check("table-A21-tsv", r.count >= 8 && width == 5 && hit == ["营业总收入", "14,820.50", "16,945.80", "19,310.25", "+28.4%"], "rows=\(r.count) modeWidth=\(width) row=\(hit ?? [])")
        } else { check("table-A21-tsv", false, "no TSV on pasteboard") }
        if let r = await copyOnce("G3_table", waitForSystem: false) {
            let got = rows(r.tsv ?? "")
            var cellsOK = 0
            for (i, row) in T.tableCells.enumerated() where i + 1 < got.count + 1 {
                // 表格前面还有一行标题，不在 TSV 里（标题不是表格行）
                if let g = got.first(where: { $0.first == row[0] }), g == row { cellsOK += row.count }
            }
            let total = T.tableCells.flatMap { $0 }.count
            check("table-generated-tsv", cellsOK == total && r.source == "paddle", "cells \(cellsOK)/\(total) tsvRows=\(got.count) source=\(r.source)")
            let plain = r.text.split(separator: "\n").map(String.init)
            check("table-plain-text-tab-separated", plain.contains("苹果\t1,204\t1,388\t1,512\t4,104") && plain.first?.contains("水果销量表") == true, "first=「\(plain.first ?? "")」 tabs=\(r.text.filter { $0 == "\t" }.count)")
            check("table-pasteboard-types", pb.types?.contains(SmartText.tsvType) == true && pb.types?.contains(.string) == true, "types=\(pb.types?.map(\.rawValue) ?? [])")
            log("TABLE-TSV\n" + (r.tsv ?? "").replacingOccurrences(of: "\t", with: " | "))
        } else { check("table-generated-tsv", false, "not found") }
        // 非表格的图不放 TSV
        if let r = await copyOnce("G1_doc", waitForSystem: false) {
            check("doc-no-tsv", r.tsv == nil && r.source == "paddle" && r.text.contains("巡检"), "source=\(r.source) tsv=\(r.tsv == nil ? "none" : "present") first=「\(r.text.split(separator: "\n").first ?? "")」")
        }
        if let r = await copyOnce("G2_dark", waitForSystem: false) {
            check("dark-ui", r.source == "paddle" && r.text.contains("192.168.1.24"), "source=\(r.source) tsv=\(r.tsv == nil ? "none" : "present") text=\(r.text.replacingOccurrences(of: "\n", with: " | ").prefix(120))")
        }

        // ===== 8. 长图切窗 =====
        if let img = ImageLoader.decodedFull(url: work.appendingPathComponent("G4_tall.png"), maxPixel: 4096) {
            let eng = PaddleTextEngine.shared
            let t = CFAbsoluteTimeGetCurrent()
            let page = eng.read(img)
            let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
            let tm = eng.lastTiming
            let lines = page?.lines ?? []
            var seen = [Int: Int]()
            for l in lines {
                if let r = l.range(of: "Row ") {
                    let digits = l[r.upperBound...].prefix(2)
                    if let n = Int(digits) { seen[n, default: 0] += 1 }
                }
            }
            let found = (1...T.tallRows).filter { seen[$0] != nil }.count
            let dup = seen.values.filter { $0 > 1 }.count
            let orderOK = zip(lines, lines.dropFirst()).allSatisfy { a, b in
                guard let x = Int(a.drop { !$0.isNumber }.prefix(2)), let y = Int(b.drop { !$0.isNumber }.prefix(2)) else { return true }
                return x < y
            }
            check("tall-image-tiling", tm.windows > 1 && found >= Int(Double(T.tallRows) * 0.97) && dup == 0 && orderOK, String(format: "image=%dx%d windows=%d boxes=%d lines=%d found=%d/%d duplicates=%d ordered=%d total=%.0fms (det %.0f rec %.0f)", img.width, img.height, tm.windows, tm.boxes, lines.count, found, T.tallRows, dup, orderOK ? 1 : 0, ms, tm.detMs, tm.recMs))
            // 不切窗时的对照：整张缩进 1280 检测会漏
            // 宽度 1100×高 1000 的普通图不切窗
            if let doc = ImageLoader.decodedFull(url: work.appendingPathComponent("G1_doc.png"), maxPixel: 4096) {
                _ = eng.recognize(doc)
                check("normal-image-single-window", eng.lastTiming.windows == 1, String(format: "windows=%d boxes=%d det=%.0fms rec=%.0fms total=%.0fms", eng.lastTiming.windows, eng.lastTiming.boxes, eng.lastTiming.detMs, eng.lastTiming.recMs, eng.lastTiming.totalMs))
            }
        } else { check("tall-image-tiling", false, "cannot decode") }

        // ===== 9. 闲置卸载 =====
        do {
            let eng = PaddleTextEngine.shared
            eng.idleSeconds = 2
            if let img = ImageLoader.decodedFull(url: work.appendingPathComponent("G1_doc.png"), maxPixel: 4096) {
                let loadsBefore = eng.loadCount
                _ = eng.recognize(img)
                let rssLoaded = T.rssMB()
                let loaded = eng.isLoaded
                await sleep(3.5)
                let unloaded = !eng.isLoaded
                let rssAfter = T.rssMB()
                _ = eng.recognize(img)
                check("idle-unload", loaded && unloaded && eng.isLoaded && eng.loadCount > loadsBefore, String(format: "loaded=%d unloadedAfter3.5s=%d reloaded=%d loads %d -> %d footprint loaded=%.0fMB after-unload=%.0fMB", loaded ? 1 : 0, unloaded ? 1 : 0, eng.isLoaded ? 1 : 0, loadsBefore, eng.loadCount, rssLoaded, rssAfter))
            }
            eng.idleSeconds = 60
        }

        // ===== 清理 =====
        OCRModel.delete()
        OCRModel.testURLs = nil
        OCRModel.testRoot = nil
        OCRModel.refresh()
        if !savedPB.isEmpty { pb.clearContents(); pb.writeObjects(savedPB) }
        log("summary checks=\(checks) failures=\(failures) \(failures == 0 ? "PASS" : "FAIL")")
        NSApp.terminate(nil)
    }
}
