import AppKit
import VisionKit

/// `Flipic --livetextspeedtest <输出目录> <文件夹>`：图中文字的速度与准确率。
/// 文件夹里放 10 张以上带文字的大图（3000–9000 像素）和 truth.txt（文件名 TAB 文字 TAB 像素框 x y w h，左上原点）。
/// 测：首次打开到叠加层就绪、停 1 秒后翻页命中缓存、连翻不增加翻页延迟、设置关时不分析、缓存最多 8 张、
/// 小字图上 4096 原图比 2048 预览多认出的文字、叠加层在适应窗口和 100% 时对齐、旋转、复制全部文字复用缓存。
/// 最后一行 LIVETEXTSPEED summary
extension ViewerViewController {
    func runLiveTextSpeedTest(outDir: String) {
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        Task { @MainActor in await self.liveTextSpeedBody() }
    }

    @MainActor
    private func liveTextSpeedBody() async {
        func log(_ s: String) { NSLog("LIVETEXTSPEED %@", s) }
        var checks = 0, failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            checks += 1
            if !ok { failures += 1 }
            log("\(ok ? "PASS" : "FAIL") \(name) \(detail)")
        }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func ms(_ t: Double) -> String { String(format: "%.0fms", t * 1000) }
        func stat(_ v: [Double]) -> String {
            guard !v.isEmpty else { return "n=0" }
            let s = v.sorted()
            return String(format: "n=%d mean=%.0fms median=%.0fms max=%.0fms", v.count, v.reduce(0, +) / Double(v.count) * 1000, s[s.count / 2] * 1000, s.last! * 1000)
        }
        let store = TextAnalysisStore.shared
        let savedAuto = TextRecognition.autoAnalyze
        let pb = NSPasteboard.general
        let savedPB: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { old in
            let item = NSPasteboardItem()
            for t in old.types { if let d = old.data(forType: t) { item.setData(d, forType: t) } }
            return item
        }
        guard let lt = liveText else { log("no liveText"); NSApp.terminate(nil); return }
        guard folder.count >= 12 else { log("need >= 12 images, have \(folder.count)"); NSApp.terminate(nil); return }
        log("supported liveText=1 images=\(folder.count) previewTarget=\(Int(previewPixelTarget)) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 0)")

        // 真值
        struct Truth { let file: String; let text: String; let box: CGRect }
        var truth: [Truth] = []
        if let dir = folder.items.first?.url.deletingLastPathComponent(),
           let txt = try? String(contentsOf: dir.appendingPathComponent("truth.txt"), encoding: .utf8) {
            for line in txt.split(separator: "\n") {
                let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard p.count == 3 else { continue }
                let n = p[2].split(separator: " ").compactMap { Double($0) }
                if n.count == 4 { truth.append(Truth(file: p[0], text: p[1], box: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))) }
            }
        }
        func index(of name: String) -> Int? { folder.items.firstIndex { $0.url.lastPathComponent == name } }
        func name(_ i: Int) -> String { folder.items[i].url.lastPathComponent }
        func isSharp(_ n: String) -> Bool { debugShownLevel.hasPrefix("sharp") && debugShownLevel.hasSuffix(n) }
        func setAuto(_ on: Bool) { TextRecognition.autoAnalyze = on; SettingsWindowController.notify("liveText") }
        func coldReset() { store.removeAll(); ImageLoader.shared.purge() }
        /// 等叠加层为这张图就绪；返回（出清晰图用时, 叠加层就绪用时），超时为 nil
        func waitReady(_ n: String, since t0: CFAbsoluteTime, timeout: Double = 10) async -> (sharp: Double?, ready: Double)? {
            var sharpAt: Double?
            while CFAbsoluteTimeGetCurrent() - t0 < timeout {
                if sharpAt == nil, isSharp(n) { sharpAt = CFAbsoluteTimeGetCurrent() - t0 }
                if lt.debugVisible, lt.analyzedKey?.url.lastPathComponent == n, lt.readyAt >= t0 { return (sharpAt, lt.readyAt - t0) }
                await sleep(0.001)
            }
            return nil
        }
        func waitSharp(_ n: String, since t0: CFAbsoluteTime, timeout: Double = 6) async -> Double? {
            while CFAbsoluteTimeGetCurrent() - t0 < timeout {
                if isSharp(n) { return CFAbsoluteTimeGetCurrent() - t0 }
                await sleep(0.001)
            }
            return nil
        }
        // 主线程卡顿监视：4ms 一次的计时器，记最大间隔
        var lastTick = CFAbsoluteTimeGetCurrent(), maxGap = 0.0
        let ticker = Timer.scheduledTimer(withTimeInterval: 0.004, repeats: true) { _ in
            let now = CFAbsoluteTimeGetCurrent()
            maxGap = max(maxGap, now - lastTick)
            lastTick = now
        }
        func tokens(_ file: String) -> [String] { truth.filter { $0.file == file }.map { t in
            t.text.split(separator: " ").map(String.init).first { $0.contains(where: \.isNumber) } ?? t.text
        } }

        setAuto(true)

        // 1. 首次打开：冷缓存，从 goTo 到叠加层就绪
        coldReset()
        _ = ticker
        goTo(1); await sleep(0.3)
        coldReset()
        var t0 = CFAbsoluteTimeGetCurrent()
        goTo(0)
        let first = await waitReady(name(0), since: t0)
        if let first {
            // 旧做法的估算：停留 0.5s + 出清晰预览 + 分析屏幕预览（用同一台机器现测的推理时间）
            let preview = imageView.currentImage
            let tOld = CFAbsoluteTimeGetCurrent()
            _ = await store.analyze(preview ?? imageView.currentImage!, prefetch: false)
            let oldInfer = CFAbsoluteTimeGetCurrent() - tOld
            let oldTotal = 0.5 + (first.sharp ?? 0) + oldInfer
            log("FIRSTOPEN \(name(0)) sharpShown=\(ms(first.sharp ?? 0)) overlayReady=\(ms(first.ready)) | before(estimated: 0.5s dwell + sharp + preview \(preview?.width ?? 0)px analysis \(ms(oldInfer)))=\(ms(oldTotal))")
            check("firstopen-ready", first.ready < 3.0 && first.ready < oldTotal + 0.5, "overlayReady=\(ms(first.ready)) vs before≈\(ms(oldTotal))")
        } else { check("firstopen-ready", false, "timeout") }

        // 2. 停 1 秒后翻页：命中缓存。往后 +1 +1，再往回 -1 -1
        await sleep(1.0)
        log("after 1s dwell: cached=\(store.count) prefetched=\(store.prefetchedCount)")
        var hitMs: [Double] = []
        var hits = 0
        for (step, delta) in [(1, 1), (2, 1), (3, -1), (4, -1)] {
            t0 = CFAbsoluteTimeGetCurrent()
            navigate(delta)
            let target = name(folder.index)
            let r = await waitReady(target, since: t0)
            let hit = lt.lastWasCacheHit
            if hit { hits += 1 }
            if let r { hitMs.append(r.ready) }
            log("PAGE#\(step) delta=\(delta) -> \(target) sharp=\(ms(r?.sharp ?? -1)) ready=\(ms(r?.ready ?? -1)) cacheHit=\(hit ? 1 : 0) cached=\(store.count)")
            await sleep(1.0)
        }
        check("page-cache-hits", hits >= 3, "hits=\(hits)/4 \(stat(hitMs)) (ready includes the preview decode; overlay attach itself is synchronous)")
        check("page-ready-fast", (hitMs.max() ?? 99) < 0.4, "max=\(ms(hitMs.max() ?? 99))")

        // 3. 翻页延迟：设置关 vs 开（各两轮，每轮前清缓存），每 350ms 翻一张，量到清晰图上屏
        func pagingRun(_ on: Bool) async -> [Double] {
            setAuto(on)
            coldReset()
            goTo(0)
            await sleep(on ? 2.0 : 1.2)
            var out: [Double] = []
            for _ in 1...10 {
                // 每步前清掉解码缓存：翻到的每一张都现场解码，识别（前台和预取）和解码抢资源时才看得出来
                ImageLoader.shared.purge()
                let t = CFAbsoluteTimeGetCurrent()
                navigate(1)
                let n = name(folder.index)
                if let d = await waitSharp(n, since: t) { out.append(d) }
                await sleep(0.35)
            }
            return out
        }
        maxGap = 0
        var offAll: [Double] = [], onAll: [Double] = []
        var gapOff = 0.0, gapOn = 0.0
        for round in 0..<2 {
            maxGap = 0
            offAll += await pagingRun(false); gapOff = max(gapOff, maxGap)
            maxGap = 0
            onAll += await pagingRun(true); gapOn = max(gapOn, maxGap)
            log("PAGING round \(round + 1) off \(stat(offAll)) | on \(stat(onAll))")
        }
        let mOff = offAll.isEmpty ? 0 : offAll.reduce(0, +) / Double(offAll.count)
        let mOn = onAll.isEmpty ? 0 : onAll.reduce(0, +) / Double(onAll.count)
        log("PAGING latency to sharp (350ms/step, 10 steps x2, cold loader) setting-off \(stat(offAll)) maxMainGap=\(ms(gapOff))")
        log("PAGING latency to sharp (350ms/step, 10 steps x2, cold loader) setting-on  \(stat(onAll)) maxMainGap=\(ms(gapOn)) prefetched=\(store.prefetchedCount)")
        check("paging-not-slower", mOn <= mOff * 1.25 + 0.015, String(format: "mean on=%.0fms off=%.0fms", mOn * 1000, mOff * 1000))

        // 3b. 真正的连翻：30ms 一张翻 10 张，期间不该分析
        setAuto(true)
        coldReset()
        goTo(0)
        await sleep(2.0)
        let a0 = lt.analysisCount, c0 = store.computedCount
        for _ in 1...10 { navigate(1); await sleep(0.03) }
        let a1 = lt.analysisCount, c1 = store.computedCount
        await sleep(2.0)
        log("BURST 10 steps @30ms: fresh analyses during burst=\(a1 - a0) store computed during burst=\(c1 - c0) | after settle fresh=\(lt.analysisCount - a0) computed=\(store.computedCount - c0) on=\(name(folder.index))")
        check("burst-no-analysis", a1 - a0 <= 2 && c1 - c0 <= 2, "analyses=\(a1 - a0) computed=\(c1 - c0)")

        // 4. 设置关：不分析（含预取），叠加层不出现
        setAuto(false)
        coldReset()
        goTo(0)
        await sleep(0.5)
        let aOff = lt.analysisCount, cOff = store.computedCount
        for _ in 1...3 { navigate(1); await sleep(1.0) }
        check("setting-off-no-analysis", lt.analysisCount == aOff && store.computedCount == cOff && !lt.debugVisible && store.count == 0,
              "fresh \(aOff)->\(lt.analysisCount) computed \(cOff)->\(store.computedCount) cached=\(store.count) visible=\(lt.debugVisible ? 1 : 0)")

        // 5. 缓存上限：依次看完 12 张，最多留 8 张，发生过淘汰
        setAuto(true)
        coldReset()
        let ev0 = store.evictions
        for i in 0..<12 { goTo(i); await sleep(0.8) }
        await sleep(1.0)
        let newestOK = store.keysMostRecentLast.count <= 8
        check("cache-lru-8", store.count <= 8 && newestOK && store.evictions > ev0, "count=\(store.count) evictions=\(store.evictions - ev0) computed=\(store.computedCount)")

        // 6. 小字图：4096 原图 vs 2048（旧）和屏幕预览
        var accNew = 0, acc2048 = 0, accTotal = 0
        for file in ["07-small.png", "08-small.png", "09-huge.png"] {
            guard let idx = index(of: file) else { continue }
            coldReset()
            goTo(idx)
            t0 = CFAbsoluteTimeGetCurrent()
            guard let r = await waitReady(file, since: t0, timeout: 15) else { check("accuracy-\(file)", false, "timeout"); continue }
            let toks = tokens(file)
            let newText = lt.transcript ?? ""
            let screenImg = imageView.currentImage
            let screenText = await screenImg.asyncMap { await store.analyze($0, prefetch: false) }?.transcript ?? ""
            let url2048 = folder.items[idx].url
            let img2048 = ImageLoader.decodedFull(url: url2048, maxPixel: 2048)
            let text2048 = await img2048.asyncMap { await store.analyze($0, prefetch: false) }?.transcript ?? ""
            func found(_ t: String) -> [String] { toks.filter { t.contains($0) } }
            let fNew = found(newText), f2048 = found(text2048), fScr = found(screenText)
            let onlyNew = fNew.filter { !f2048.contains($0) }
            log("TRANSCRIPT \(file) lines=\(TextRecognition.lines(of: newText).count) first=\(TextRecognition.lines(of: newText).prefix(3).joined(separator: " | "))")
            log("ACCURACY \(file) tokens=\(toks.count) new4096=\(fNew.count) screenPreview(\(screenImg?.width ?? 0)px)=\(fScr.count) old2048=\(f2048.count) ready=\(ms(r.ready)) onlyIn4096(first 5)=\(onlyNew.prefix(5).joined(separator: ","))")
            // 系统分析器对稀疏的合成文字本身就漏行，不要求全中；4096 不能明显比 2048 差（允许 2 个的识别抖动）
            accNew += fNew.count; acc2048 += f2048.count; accTotal += toks.count
            check("accuracy-\(file)", fNew.count + 2 >= f2048.count && !fNew.isEmpty, "new=\(fNew.count) old2048=\(f2048.count) of \(toks.count)")
            if file == "07-small.png" {
                check("accuracy-demonstrates-gain", fNew.count > f2048.count, "07-small: 4096 finds \(fNew.count), 2048 finds \(f2048.count), e.g. \(onlyNew.first ?? "-")")
            }
        }

        check("accuracy-total-gain", accNew > acc2048, "tokens found: 4096=\(accNew) 2048=\(acc2048) of \(accTotal)")

        // 7. 叠加层对齐：适应窗口和 100%
        func viewPoint(_ px: CGPoint) -> CGPoint {
            let f = imageView.imageFrame, size = imageView.pixelSize
            return CGPoint(x: f.minX + px.x / size.width * f.width, y: f.minY + px.y / size.height * f.height)
        }
        func align(_ tag: String, _ file: String, line: Int) {
            let b = imageView.bounds, f = imageView.imageFrame
            let cr = lt.debugOverlay.contentsRect
            let mapped = CGRect(x: cr.minX * b.width, y: cr.minY * b.height, width: cr.width * b.width, height: cr.height * b.height)
            let err = max(abs(mapped.minX - f.minX), abs(mapped.minY - f.minY), abs(mapped.maxX - f.maxX), abs(mapped.maxY - f.maxY))
            let boxes = truth.filter { $0.file == file }
            var hit = false, inView = false
            if boxes.indices.contains(line) {
                let bx = boxes[line].box
                let p = viewPoint(CGPoint(x: bx.minX + bx.width * 0.3, y: bx.midY))
                inView = b.contains(p)
                hit = inView && lt.hasInteractiveItem(at: p)
            }
            check("align-\(tag)", err < 2 && hit, String(format: "%@ scale=%.3f maxErr=%.2fpt textInView=%d hasText=%d", file, imageView.displayedScale, err, inView ? 1 : 0, hit ? 1 : 0))
        }
        for file in ["04-board.jpg", "07-small.png"] {
            guard let idx = index(of: file) else { continue }
            coldReset()
            goTo(idx)
            t0 = CFAbsoluteTimeGetCurrent()
            _ = await waitReady(file, since: t0, timeout: 15)
            imageView.fit(); await sleep(0.5)
            if file == "04-board.jpg" { align("fit-\(file)", file, line: 0) }
            let line = file == "07-small.png" ? 6 : 0
            if let bx = truth.filter({ $0.file == file }).dropFirst(line).first?.box {
                let size = imageView.pixelSize
                imageView.zoomActual(centeredOn: CGPoint(x: (bx.minX + bx.width * 0.3) / size.width, y: bx.midY / size.height), animated: false)
                await sleep(0.6)
                align("100pct-\(file)", file, line: line)
                imageView.debugPan(dx: 0, dy: 0)
                imageView.fit(); await sleep(0.4)
            }
        }

        // 8. 复制全部文字：用缓存
        if let idx = index(of: "01-sign.jpg") {
            goTo(idx)
            t0 = CFAbsoluteTimeGetCurrent()
            _ = await waitReady("01-sign.jpg", since: t0)
            copyAllText(nil)
            await sleep(0.3)
            let s = pb.string(forType: .string) ?? ""
            check("copy-reuses-cache", debugCopyTextSource == "analysis" && s.contains("HARBOUR"), "source=\(debugCopyTextSource) pasteboard=\(s.replacingOccurrences(of: "\n", with: " | "))")
            // 缓存清空且设置关：按 4096 现场识别
            setAuto(false)
            store.removeAll()
            copyAllText(nil)
            await sleep(3.0)
            let s2 = pb.string(forType: .string) ?? ""
            check("copy-setting-off-fresh", debugCopyTextSource == "analysis" && s2.contains("HARBOUR"), "source=\(debugCopyTextSource) cached=\(store.count)")
            setAuto(true)
        }

        // 9. 旋转：识别按旋转后的图，键里带旋转圈数
        if let idx = index(of: "02-menu.jpg") {
            coldReset()
            goTo(idx)
            t0 = CFAbsoluteTimeGetCurrent()
            _ = await waitReady("02-menu.jpg", since: t0)
            rotateCW(nil)
            t0 = CFAbsoluteTimeGetCurrent()
            let r = await waitReady("02-menu.jpg", since: t0)
            let ok = r != nil && lt.analyzedKey?.turns == 1 && (lt.transcript ?? "").contains("TEAHOUSE")
            check("rotate-turns", ok, "turns=\(lt.analyzedKey?.turns ?? -1) ready=\(ms(r?.ready ?? -1)) text=\((lt.transcript ?? "").replacingOccurrences(of: "\n", with: "|"))")
            rotateCCW(nil)
            await sleep(0.3)
        }

        ticker.invalidate()
        TextRecognition.autoAnalyze = savedAuto
        if !savedPB.isEmpty { pb.clearContents(); pb.writeObjects(savedPB) }
        log("summary checks=\(checks) failures=\(failures) \(failures == 0 ? "PASS" : "FAIL")")
        NSApp.terminate(nil)
    }
}

private extension Optional {
    func asyncMap<T>(_ f: (Wrapped) async -> T?) async -> T? {
        guard let self else { return nil }
        return await f(self)
    }
}
