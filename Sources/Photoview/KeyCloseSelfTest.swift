import AppKit

/// `Flipic --keyclosetest <工作文件夹>`：⌘W、⌃Z、⌘Z 落下后窗口去哪了；⌘W 四种组合（照片/文件夹 × escCloses 开/关）逐一对预期。
/// 分别模拟从访达打开单张照片、打开整个文件夹两种情况，按键走菜单快捷键（⌘ 组合）或窗口（其余）这条真实分发路径，
/// 每步打印看图窗口个数、是否显示开始页、当前照片、进程是否还在。最后一行 KEYCLOSE summary
extension AppDelegate {
    func runKeyCloseTest(outDir: String) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: outDir).appendingPathComponent("photos")
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        func writeJPEG(_ url: URL, _ color: NSColor) {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 240, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            color.setFill(); NSRect(x: 0, y: 0, width: 320, height: 240).fill()
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .jpeg, properties: [:])?.write(to: url)
        }
        let a = root.appendingPathComponent("a.jpg")
        writeJPEG(a, .systemRed)
        writeJPEG(root.appendingPathComponent("b.jpg"), .systemBlue)

        func viewers() -> [ViewerViewController] {
            NSApp.windows.filter { $0.isVisible }.compactMap { $0.contentViewController as? ViewerViewController }
        }
        func state(_ tag: String) {
            let v = viewers()
            let desc = v.map { "[\($0.folder.current?.url.lastPathComponent ?? "-") start=\(!$0.emptyState.isHidden)]" }.joined()
            print("KEYCLOSE \(tag): windows=\(v.count) \(desc)")
            if let w = v.first?.view.window, let sc = w.screen ?? NSScreen.main {
                let vf = sc.visibleFrame
                print(String(format: "KEYCLOSE   center dx=%.1f dy=%.1f (window %.0fx%.0f)", w.frame.midX - vf.midX, w.frame.midY - vf.midY, w.frame.width, w.frame.height))
            }
        }
        func key(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags) {
            guard let w = viewers().first?.view.window else { print("KEYCLOSE   (no window to send to)"); return }
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: w.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            // ⌘W 就是菜单「关闭窗口」的动作，直接调；其余按键交给窗口当前的第一响应者（测试进程不在前台，菜单快捷键不分发）
            if code == 13, mods == .command { viewers().first?.closePhotosOrWindow(nil); return }
            w.sendEvent(e)
        }
        func closeAll() { for v in viewers() { v.view.window?.close() } }

        var steps: [(Double, () -> Void)] = []
        var t = 0.0
        func at(_ dt: Double, _ f: @escaping () -> Void) { t += dt; steps.append((t, f)) }

        // 1. 从访达打开单张，按 ⌃Z、⌘Z（不受 escCloses 影响，只跑一遍）
        at(0.2) { self.application(NSApp, open: [a]) }
        at(1.5) { state("1 opened file from Finder") }
        at(0.1) { key("\u{1A}", 6, .control) }
        at(1.0) { state("1a after ⌃Z") }
        at(0.1) { key("z", 6, .command) }
        at(1.0) { state("1b after ⌘Z") }
        at(0.1) { closeAll() }

        // 2. ⌘W：{打开照片, 打开文件夹} × {escCloses 开, 关}。预期：
        //    照片+开 → 一下关窗口；照片+关 → 先回开始页，再按一次才关；文件夹 → 不管设置，先回开始页，再按一次才关
        let originalEscCloses = ViewerViewController.escCloses
        let originalHintShown = UserDefaults.standard.object(forKey: "cmdWHintShown")
        UserDefaults.standard.removeObject(forKey: "cmdWHintShown")
        ViewerViewController.debugCmdWHintCount = 0
        func hints() -> Int { ViewerViewController.debugCmdWHintCount }
        var hintBefore = 0
        var checks = 0, failures = 0
        func verdict(_ name: String, _ expected: String, _ actual: String) {
            checks += 1
            let ok = expected == actual
            if !ok { failures += 1 }
            print("KEYCLOSE case \(name): expected=\(expected) actual=\(actual) \(ok ? "PASS" : "FAIL")")
        }
        func snapshot() -> String {
            let v = viewers()
            return v.isEmpty ? "closed" : (v[0].emptyState.isHidden ? "photo" : "startpage")
        }
        for (openFolder, escOn) in [(false, true), (false, false), (true, true), (true, false)] {
            let name = "\(openFolder ? "folder" : "photo")+escCloses=\(escOn ? "on" : "off")"
            let first = (!openFolder && escOn) ? "closed" : "startpage"
            at(0.5) {
                ViewerViewController.escCloses = escOn
                self.application(NSApp, open: [openFolder ? root : a])
            }
            at(1.5) { state("\(name) opened") }
            at(0.1) { hintBefore = hints(); key("w", 13, .command) }
            at(1.0) {
                verdict("\(name) first ⌘W", first, snapshot())
                // 提示只在「照片 + 关」的第一次 ⌘W 出现
                verdict("\(name) hint shown", (!openFolder && !escOn) ? "1" : "0", "\(hints() - hintBefore)")
            }
            if first != "closed" {
                at(0.1) { key("w", 13, .command) }
                at(1.0) { verdict("\(name) second ⌘W", "closed", snapshot()) }
            }
            at(0.1) { closeAll() }
        }
        // (b) 提示已经出现过：新窗口再来一遍照片 + 关，不再出现
        at(0.5) { ViewerViewController.escCloses = false; self.application(NSApp, open: [a]) }
        at(1.5) { hintBefore = hints(); key("w", 13, .command) }
        at(1.0) {
            verdict("repeat photo+off first ⌘W", "startpage", snapshot())
            verdict("repeat photo+off hint not shown again", "0", "\(hints() - hintBefore)")
            verdict("cmdWHintShown persisted", "true", "\(UserDefaults.standard.bool(forKey: "cmdWHintShown"))")
        }
        at(0.1) { closeAll() }
        // (c) 打开了 escCloses：即使从没提示过也不出现，标记也不被写入
        at(0.5) {
            UserDefaults.standard.removeObject(forKey: "cmdWHintShown")
            ViewerViewController.escCloses = true
            hintBefore = hints()
            self.application(NSApp, open: [a])
        }
        at(1.5) { key("w", 13, .command) }
        at(1.0) {
            verdict("photo+on never hints", "0", "\(hints() - hintBefore)")
            verdict("photo+on leaves flag unset", "false", "\(UserDefaults.standard.bool(forKey: "cmdWHintShown"))")
        }
        at(0.1) { closeAll() }
        // 截图：开始页上提示可见（重置标记后再来一遍）
        at(0.5) {
            UserDefaults.standard.removeObject(forKey: "cmdWHintShown")
            ViewerViewController.escCloses = false
            hintBefore = hints()
            self.application(NSApp, open: [a])
        }
        at(1.5) { key("w", 13, .command) }
        at(0.6) {
            verdict("screenshot run: hint shown", "1", "\(hints() - hintBefore)")
            if let v = viewers().first {
                verdict("hint text on start page", L10n.t("msg.cmdWHint", "想按 ⌘W 直接关掉窗口？可以在设置里打开「按 Esc 或 ⌘W 关闭窗口」。"), v.debugLastFlash)
                v.debugCapture(to: "\(outDir)/start-hint.png")
            }
        }
        at(0.1) { closeAll() }
        // 设置 › 看图 截图（按当前界面语言命名）
        at(0.3) {
            let lang = Bundle.main.preferredLocalizations.first.map { $0.hasPrefix("zh") ? "zh" : $0 } ?? "x"
            let settings = SettingsWindowController.shared
            settings.show(.viewing)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let w = settings.window,
                   let img = CGWindowListCreateImage(.null, [.optionIncludingWindow], CGWindowID(w.windowNumber), [.bestResolution, .boundsIgnoreFraming]),
                   let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(outDir)/settings-\(lang).png") as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
                    print("KEYCLOSE settings screenshot settings-\(lang).png")
                }
            }
        }
        at(1.5) {
            ViewerViewController.escCloses = originalEscCloses
            if let o = originalHintShown { UserDefaults.standard.set(o, forKey: "cmdWHintShown") } else { UserDefaults.standard.removeObject(forKey: "cmdWHintShown") }
            print("KEYCLOSE summary checks=\(checks) failures=\(failures) \(failures == 0 ? "PASS" : "FAIL") keepRunning=\(AppDelegate.keepRunning)")
            exit(failures == 0 ? 0 : 1)
        }
        for (dt, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + dt, execute: f) }
    }
}


/// `Flipic --fillshot <工作文件夹> <照片文件夹>`：窗口放到屏幕可用区域那么大，逐张翻页截图，看照片四周有没有黑边。FILLSHOT done
extension ViewerViewController {
    func runFillShot(outDir: String, folderPath: String) {
        open(url: URL(fileURLWithPath: folderPath))
        guard let w = view.window, let screen = w.screen ?? NSScreen.main else { exit(1) }
        // FILLMODE=zoom：点绿灯旁「缩放」那样最大化；fullscreen：进全屏；默认直接设成屏幕可用区域大小
        switch ProcessInfo.processInfo.environment["FILLMODE"] {
        case "zoom": w.zoom(nil)
        case "fullscreen": w.toggleFullScreen(nil)
        default: w.setFrame(screen.visibleFrame, display: true)
        }
        var n = 0
        func shoot() {
            n += 1
            let name = folder.current?.url.lastPathComponent ?? "-"
            captureWindow(to: "\(outDir)/\(n)-\(name).png", raw: true)
            let m = imageView.debugImageTransform
            print("FILLSHOT \(n) \(name) window=\(Int(w.frame.width))x\(Int(w.frame.height)) full=\(w.styleMask.contains(.fullScreen)) view=\(Int(imageView.bounds.width))x\(Int(imageView.bounds.height)) fit=\(imageView.isFit) scaleX=\(String(format: "%.3f", m.a)) layer=\(imageView.debugImageFrame)")
            if n < min(folder.count, 4) {
                navigateForward(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { shoot() }
            } else { print("FILLSHOT done"); exit(0) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { shoot() }
    }
}


/// `Flipic --peekfullscreentest <工作文件夹>`：贴合预览中点绿灯进全屏，预览要先结束，翻页不能再按照片比例改窗口。
/// 测试进程进不了真全屏，这里发「将要进入全屏」通知走同一条处理。最后一行 PEEKFS summary
extension ViewerViewController {
    func runPeekFullScreenTest(outDir: String) {
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ what: String) { checks += 1; if !ok { failures += 1 }; print("PEEKFS \(ok ? "ok  " : "FAIL") \(what)") }
        let root = URL(fileURLWithPath: outDir).appendingPathComponent("photos")
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (i, size) in [(1, NSSize(width: 3000, height: 2000)), (2, NSSize(width: 2000, height: 3000)), (3, NSSize(width: 3000, height: 2000))] {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(hue: CGFloat(i) / 4, saturation: 0.6, brightness: 0.8, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill()
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .jpeg, properties: [:])?.write(to: root.appendingPathComponent("p\(i).jpg"))
        }
        open(url: root.appendingPathComponent("p1.jpg"))
        guard let w = view.window else { exit(1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
            let normal = w.frame
            imageView.enterPeek()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [self] in
                check(imageView.isPeeking, "进入贴合预览，窗口 \(Int(w.frame.width))x\(Int(w.frame.height))（普通 \(Int(normal.width))x\(Int(normal.height))）")
                NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: w)
                check(!imageView.isPeeking, "将要进入全屏：预览已结束")
                let before = w.frame
                navigateForward(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                    check(w.frame == before, "翻到竖图：窗口大小没被改（\(Int(w.frame.width))x\(Int(w.frame.height))）")
                    navigateForward(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                        check(w.frame == before, "再翻一张：窗口大小没被改")
                        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: w)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            check(w.frame.size == normal.size, "退出全屏：回到预览前的普通大小 \(Int(w.frame.width))x\(Int(w.frame.height))")
                            print("PEEKFS summary checks=\(checks) failures=\(failures)")
                            exit(failures == 0 ? 0 : 1)
                        }
                    }
                }
            }
        }
    }
}

/// `Flipic --sortaddedtest <工作文件夹>`：按「添加时间」排序用的是放进文件夹的先后，不是修改时间。最后一行 SORTADDED summary
extension ViewerViewController {
    func runSortAddedTest(outDir: String) {
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ what: String) { checks += 1; if !ok { failures += 1 }; print("SORTADDED \(ok ? "ok  " : "FAIL") \(what)") }
        let fm = FileManager.default
        let base = URL(fileURLWithPath: outDir)
        let stage = base.appendingPathComponent("stage"), dir = base.appendingPathComponent("photos")
        for d in [stage, dir] { try? fm.removeItem(at: d); try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let names = ["c.jpg", "a.jpg", "b.jpg"]   // 放进去的先后：c、a、b
        for (i, n) in names.enumerated() {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let u = stage.appendingPathComponent(n)
            try? rep.representation(using: .jpeg, properties: [:])?.write(to: u)
            // 修改时间反过来：先放进去的修改时间最新
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(-1000 * i))], ofItemAtPath: u.path)
        }
        let sorted = folder.sortKey, reversed = folder.sortReversed
        var k = 0
        func moveNext() {
            guard k < names.count else { verify(); return }
            try? fm.moveItem(at: stage.appendingPathComponent(names[k]), to: dir.appendingPathComponent(names[k]))
            k += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { moveNext() }   // 添加时间精确到秒，隔开一点
        }
        func verify() {
            open(url: dir)
            folder.sortKey = .added; folder.sortReversed = false
            folder.resort(keeping: nil)
            let byAdded = folder.items.map(\.url.lastPathComponent)
            check(byAdded == ["b.jpg", "a.jpg", "c.jpg"], "添加时间：新放进来的在前 \(byAdded)")
            check(folder.items.allSatisfy { $0.added != nil }, "每张都读到了添加时间")
            folder.sortKey = .modified; folder.resort(keeping: nil)
            let byModified = folder.items.map(\.url.lastPathComponent)
            check(byModified == ["c.jpg", "a.jpg", "b.jpg"], "修改时间排序和添加时间不同 \(byModified)")
            check(SortKey.menuOrder.count == SortKey.allCases.count && Set(SortKey.menuOrder) == Set(SortKey.allCases), "菜单里每种排序都有")
            folder.sortKey = sorted; folder.sortReversed = reversed
            print("SORTADDED summary checks=\(checks) failures=\(failures)")
            exit(failures == 0 ? 0 : 1)
        }
        moveNext()
    }
}
