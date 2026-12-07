import AppKit
import ImageIO

extension ViewerViewController {
    func runCaptureTimeWatermarkChecks(work: URL, menuItem: NSMenuItem?) {
        typealias T = WatermarkSelfTest
        let store = WatermarkStore.shared
        let capture = WatermarkBuiltIn.captureTime.make()
        let fixtureDir = work.appendingPathComponent("capture-sources")
        let first = fixtureDir.appendingPathComponent("01.jpg")
        let second = fixtureDir.appendingPathComponent("02.jpg")
        let missing = fixtureDir.appendingPathComponent("03.jpg")
        let invalid = work.appendingPathComponent("invalid.jpg")
        let sample = T.solid(720, 480)
        try? FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)

        func writeFixture(_ url: URL, time: String?) -> Bool {
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return false }
            let properties: [String: Any] = time.map {
                [kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifDateTimeOriginal as String: $0, "OffsetTimeOriginal": "+09:00"]]
            } ?? [:]
            CGImageDestinationAddImage(dest, sample, properties as CFDictionary)
            return CGImageDestinationFinalize(dest)
        }
        guard writeFixture(first, time: "2026:12:07 14:35:08"),
              writeFixture(second, time: "2021:03:14 02:30:11"),
              writeFixture(missing, time: nil), writeFixture(invalid, time: "2026:02:30 14:35:08"),
              let base = ImageLoader.decodedFull(url: first) else {
            T.check(false, "capture time: could not create JPEG fixtures")
            return
        }

        func options(_ style: WatermarkStyle, format: WatermarkCaptureFormat? = nil) -> ExportOptions {
            var o = ExportOptions()
            o.keepMetadata = false
            o.watermark = WatermarkJob(style: style, captureFormat: format)
            return o
        }

        func reference(_ base: CGImage, _ style: WatermarkStyle, _ text: String?) -> CGImage? {
            guard let text else { return base }
            return WatermarkRenderer.render(base, style: style, text: text, fileName: nil)
        }

        func matches(_ actual: CGImage?, _ expected: CGImage?) -> Bool {
            guard let actual, let expected, actual.width == expected.width, actual.height == expected.height else { return false }
            return T.changes(actual, expected, threshold: 0).count == 0
        }

        func decoded(_ result: ImageExporter.Outcome?) -> CGImage? {
            guard let data = result?.data, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }

        let examples = ["2026-12-07 14:35", "2026-12-07 14:35:08", "2026-12-07", "2026年12月7日 14:35"]
        let formats = WatermarkCaptureFormat.allCases
        let colors = [[255, 90, 54], [230, 57, 57], [255, 181, 71], [255, 255, 255], [26, 26, 26]]
        T.check(capture.usesCaptureTime && capture.captureFormat == .minute && capture.layout == .single &&
                capture.anchor == .bottomRight && capture.edge == .shadow && capture.customColor == colors[0].map { Double($0) / 255 },
                "capture time: built-in defaults to minutes, orange red and a single bottom-right mark with shadow")
        for (format, expected) in zip(formats, examples) {
            let o = options(capture, format: format)
            let expectedImage = reference(base, capture, expected)
            let preview = ExportPreviewRender.image(base: base, options: o, fileName: "01", source: first)
            let output = ImageExporter.encode(base, source: first, uti: "public.png", quality: 85, options: o)
            T.check(o.watermark?.captureTimeText(source: first) == expected && matches(preview, expectedImage) &&
                    matches(decoded(output), expectedImage), "capture time: \(expected) matches the PNG export and preview")
        }
        if let mark = reference(base, capture, examples[0]) {
            let changes = T.changes(base, mark)
            T.check(changes.count > 0 && changes.count == changes.quadrants[3], "capture time: default renders only in the bottom-right quadrant")
        }

        let oldZone = NSTimeZone.default
        var zoneIndependent = true
        let timedJob = WatermarkJob(style: capture, captureFormat: .second)
        for name in ["America/Los_Angeles", "Asia/Kathmandu"] {
            NSTimeZone.default = TimeZone(identifier: name)!
            zoneIndependent = zoneIndependent && timedJob.captureTimeText(source: second) == "2021-03-14 02:30:11"
        }
        NSTimeZone.default = oldZone
        T.check(zoneIndependent, "capture time: changing the default time zone preserves the EXIF clock, including a DST gap")
        for source in [missing, invalid] {
            guard let plain = ImageLoader.decodedFull(url: source) else { T.check(false, "capture time: fixture decode failed"); continue }
            let o = options(capture)
            let preview = ExportPreviewRender.image(base: plain, options: o, fileName: "fixture", source: source)
            let output = ImageExporter.encode(plain, source: source, uti: "public.png", quality: 85, options: o)
            T.check(ExifReader.captureDate(at: source) == nil && matches(preview, plain) && matches(decoded(output), plain),
                    "capture time: \(source.lastPathComponent) exports successfully without a watermark")
        }

        let fullDir = work.appendingPathComponent("old-watermarks")
        try? FileManager.default.createDirectory(at: fullDir, withIntermediateDirectories: true)
        var legacy = Array(WatermarkBuiltIn.allCases.dropLast()).map { $0.make() }
        while legacy.count < WatermarkStore.maxCount {
            var style = WatermarkStyle()
            style.name = capture.displayName
            legacy.append(style)
        }
        if let data = try? JSONEncoder().encode(legacy),
           var entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            for i in entries.indices {
                entries[i].removeValue(forKey: "textSource")
                entries[i].removeValue(forKey: "captureFormat")
            }
            let oldFile = try? JSONSerialization.data(withJSONObject: ["version": 1, "styles": entries])
            try? oldFile?.write(to: fullDir.appendingPathComponent("styles.json"))
        }
        let migrated = WatermarkStore(directory: fullDir)
        let loaded = migrated.styles
        let fullRow = WatermarkRowView(job: nil, memoryKey: nil, store: migrated)
        fullRow.debugSelect(loaded.count)
        migrated.reload()
        T.check(loaded == legacy + [capture] && migrated.styles == loaded && migrated.isFull &&
                fullRow.job?.style.id == capture.id, "capture time: a full v1 library preserves order and offers the new style exactly once")
        migrated.remove(id: capture.id)
        migrated.reload()
        T.check(migrated.styles == legacy, "capture time: a later deletion survives reload after migration")
        migrated.resetBuiltIns()
        T.check(migrated.style(id: capture.id) == capture && migrated.styles.filter { $0.id != capture.id } == legacy,
                "capture time: reset restores the built-in to a full library")

        let editor = WatermarkEditor.shared
        editor.prepare(selecting: capture.id, source: first, captureFormat: .second)
        T.spin(4) { editor.debugPreviewDecoded }
        editor.debugFlushPreview()
        T.check(matches(editor.lastPreview, reference(base, capture, examples[1])),
                "capture time: editor uses the original photo and the selected export format")
        let colorPopup = editor.captureColorPopup
        for (i, channels) in colors.enumerated() {
            colorPopup.selectItem(at: i)
            _ = colorPopup.sendAction(colorPopup.action, to: colorPopup.target)
            editor.debugFlushPreview()
            let rgb = channels.map { Double($0) / 255 }
            var expected = capture
            expected.customColor = rgb
            let o = options(expected, format: .second)
            let output = ImageExporter.encode(base, source: first, uti: "public.png", quality: 85, options: o)
            let rendered = reference(base, expected, examples[1])
            T.check(colorPopup.item(at: i)?.image != nil && store.style(id: capture.id)?.customColor == rgb &&
                    WatermarkStore(directory: store.directory).style(id: capture.id)?.customColor == rgb &&
                    matches(editor.lastPreview, rendered) && matches(decoded(output), rendered),
                    "capture time: sRGB preset \(channels) has a swatch, persists and renders")
        }
        editor.colorWell.color = NSColor(srgbRed: 0.125, green: 0.5, blue: 0.75, alpha: 1)
        _ = editor.colorWell.sendAction(editor.colorWell.action, to: editor.colorWell.target)
        T.check(colorPopup.indexOfSelectedItem == colors.count, "capture time: the color well updates the custom color choice")
        editor.debugAnchorButtons[0].performClick(nil)
        editor.sizeSlider.doubleValue = 0.045
        editor.opacitySlider.doubleValue = 0.65
        editor.edgePopup.selectItem(at: 2)
        editor.debugCommit()
        editor.debugFlushPreview()
        let singleStyle = store.style(id: capture.id)
        T.check(singleStyle?.anchor == .topLeft && singleStyle?.size == 0.045 && singleStyle?.opacity == 0.65 && singleStyle?.edge == .outline &&
                matches(editor.lastPreview, singleStyle.flatMap { reference(base, $0, examples[1]) }),
                "capture time: position, size, opacity and outline update the editor preview")
        editor.layoutSeg.selectedSegment = 0
        editor.debugCommit()
        guard let styled = store.style(id: capture.id) else { T.check(false, "capture time: could not reload edited style"); return }
        editor.duplicateStyle()
        let copied = editor.selectedID.flatMap(store.style(id:))
        let savedCopy = copied.flatMap { WatermarkStore(directory: store.directory).style(id: $0.id) }
        let saved = copied.map { WatermarkJob(style: $0, captureFormat: .chinese) }
        let data = saved.flatMap { try? JSONEncoder().encode($0) }
        let reopened = data.flatMap { try? JSONDecoder().decode(WatermarkJob.self, from: $0) }
        let presetRow = WatermarkRowView(job: reopened, memoryKey: nil, forPreset: true, store: store)
        if let copied { store.remove(id: copied.id) }
        store.reset(id: capture.id)
        T.check(styled.layout == .tiled && styled.customColor == [0.125, 0.5, 0.75] &&
                copied?.builtIn == nil && savedCopy == copied &&
                copied?.usesCaptureTime == true && copied?.customColor == styled.customColor && copied?.layout == styled.layout &&
                copied?.anchor == styled.anchor && copied?.opacity == styled.opacity && copied?.size == styled.size && copied?.edge == styled.edge &&
                reopened == saved && presetRow.job == saved && presetRow.formatPopup.titleOfSelectedItem == examples[3],
                "capture time: custom color and tiled appearance persist in the copy, and the preset keeps the chosen format")
        if let reopened {
            var o = options(reopened.style)
            o.watermark = reopened
            let rendered = reference(base, styled, examples[3])
            let output = ImageExporter.encode(base, source: first, uti: "public.png", quality: 85, options: o)
            T.check(matches(ExportPreviewRender.image(base: base, options: o, fileName: "01", source: first), rendered) &&
                    matches(decoded(output), rendered), "capture time: the copied style draws the source time with the saved appearance")
            #if FLIPIC_PRO
            var presetOptions = ExportOptions()
            presetOptions.watermark = reopened
            let prefs = UserDefaults(suiteName: "Flipic.capture.\(UUID())")!
            let preset = ExportPreset(name: "Capture time", format: "PNG", quality: 85, options: presetOptions,
                                      destination: PresetDestination(kind: .ask))
            ExportPresetStore(defaults: prefs).add(preset)
            T.check(ExportPresetStore(defaults: prefs).presets.first?.options.watermark == reopened,
                    "capture time: export preset storage keeps the frozen watermark job")
            #endif
        }

        guard let menuItem, let action = menuItem.action, let i = store.index(of: capture.id) else { return }
        let sourceList = [first, second, missing]
        let batchDir = work.appendingPathComponent("capture-batch")
        open(url: first)
        T.spin(4) { self.folder.current?.url == first && self.folder.count == 3 }
        _ = view.window?.makeFirstResponder(view)
        selectAll(nil)
        guard Set(exportableTargets()) == Set(sourceList) else { T.check(false, "capture time: could not select batch fixtures"); return }
        BatchExportUI.debugLastSummary = nil
        BatchExportUI.debugSkipDoneAlert = true
        BatchExportUI.debugBatchHandler = { urls, mode, accessory in
            let row = accessory.options.watermarkRow
            row.debugSelect(i + 1)
            row.formatPopup.selectItem(at: 1)
            _ = row.formatPopup.sendAction(row.formatPopup.action, to: row.formatPopup.target)
            accessory.preview.debugFlush()
            let representative = urls[0]
            let expected = representative == first ? examples[1] : representative == second ? "2021-03-14 02:30:11" : nil
            T.check(mode == .export && row.activeID == capture.id && row.field.isHiddenOrHasHiddenAncestor &&
                    !row.formatPopup.isHiddenOrHasHiddenAncestor && row.job?.style.captureFormat == .second &&
                    matches(accessory.preview.lastImage, ImageLoader.decodedFull(url: representative).flatMap { reference($0, capture, expected) }),
                    "capture time: the File menu batch dialog previews its representative photo")
            return BatchConvert.Settings(uti: "public.png", ext: "png", quality: 85,
                                         options: options(row.job?.style ?? capture), outDir: batchDir)
        }
        defer { BatchExportUI.debugBatchHandler = nil; BatchExportUI.debugSkipDoneAlert = false }
        _ = NSApp.sendAction(action, to: self, from: menuItem)
        T.spin(8) { BatchExportUI.debugLastSummary != nil }
        let summary = BatchExportUI.debugLastSummary
        T.check(summary?.converted == 3 && summary?.failed == 0, "capture time: all three mixed batch photos count as successful")
        for (source, expected) in zip(sourceList, [examples[1], "2021-03-14 02:30:11", nil]) {
            let output = batchDir.appendingPathComponent(source.deletingPathExtension().lastPathComponent + ".png")
            let rendered = ImageLoader.decodedFull(url: source).flatMap { reference($0, capture, expected) }
            T.check(matches(T.decode(output), rendered) && ExifReader.captureDate(at: output) == nil,
                    "capture time: batch \(source.lastPathComponent) uses its own EXIF clock and omits output metadata")
        }

        let single = work.appendingPathComponent("capture-single.jpg")
        try? FileManager.default.copyItem(at: first, to: single)
        open(url: single)
        T.spin(4) { self.folder.current?.url == single && self.exportableTargets() == [single] }
        guard exportableTargets() == [single] else { T.check(false, "capture time: could not open single fixture"); return }
        _ = NSApp.sendAction(action, to: self, from: menuItem)
        T.spin(4) { self.exportAccessory != nil && self.exportSavePanel?.sheetParent != nil }
        guard let accessory = exportAccessory, let panel = exportSavePanel, let parent = panel.sheetParent else {
            T.check(false, "capture time: File menu single export panel did not open")
            return
        }
        let row = accessory.options.watermarkRow
        row.debugSelect(i + 1)
        accessory.preview.debugFlush()
        T.check(row.activeID == capture.id && row.formatPopup.itemTitles == examples && row.job?.style.captureFormat == .minute &&
                matches(accessory.preview.lastImage, reference(base, capture, examples[0])),
                "capture time: the File menu single panel lists all four time formats and previews the default")
        row.formatPopup.selectItem(at: 3)
        _ = row.formatPopup.sendAction(row.formatPopup.action, to: row.formatPopup.target)
        accessory.preview.debugFlush()
        T.check(matches(accessory.preview.lastImage, reference(base, capture, examples[3])),
                "capture time: changing the format refreshes the open single-export preview")
        let defaults = UserDefaults.standard
        let keys = ["export.format", "export.quality", "export.keepMeta", "export.stripGPS", "export.stripSerial",
                    "export.longEdgeOn", "export.longEdge", "export.sizeOn", "export.sizeMB", "export.srgb"]
        let previousDefaults = keys.map { ($0, defaults.object(forKey: $0)) }
        let previousStyle = WatermarkMemory.defaults.object(forKey: WatermarkMemory.exportKey)
        defer {
            for (key, value) in previousDefaults { defaults.set(value, forKey: key) }
            WatermarkMemory.defaults.set(previousStyle, forKey: WatermarkMemory.exportKey)
        }
        accessory.popup.selectItem(at: 1)
        _ = accessory.popup.sendAction(accessory.popup.action, to: accessory.popup.target)
        if let keepMetadata = accessory.options.arrangedSubviews.first as? NSButton, keepMetadata.state == .on {
            keepMetadata.performClick(nil)
        }
        panel.nameFieldStringValue = "capture-single-compressed.png"
        let destinations = ["png", "jpg"].map { work.appendingPathComponent("capture-single-compressed.\($0)") }
        func writtenFile() -> URL? { destinations.first { FileManager.default.fileExists(atPath: $0.path) } }
        parent.endSheet(panel, returnCode: .OK)
        T.spin(8) { writtenFile() != nil && !self.isProcessing }
        if let dest = writtenFile() {
            T.check(matches(T.decode(dest), reference(base, capture, examples[3])) && ExifReader.captureDate(at: dest) == nil,
                    "capture time: the real save panel exports the selected format with metadata disabled")
        } else {
            T.check(false, "capture time: the real save panel did not write the output")
        }
    }
}
