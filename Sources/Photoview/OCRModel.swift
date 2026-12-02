import Foundation

/// 「更准的文字识别」模型（PP-OCRv6 Small，Apache 2.0）：不打进 App，用户在设置里点下载时才下载，所有人可用。
/// 一个 Apple Archive（.aar）里是检测、识别两个编译好的 Core ML 模型、字典、Apache 2.0 许可证和 NOTICE；
/// 下载后先核对 SHA-256，再解到 Application Support/<App 名>/Models/ 下。装好了「复制图中全部文字」
/// 和（Pro）按照片里的文字查找，对截图、文档、表格就改用它；没装时一切照旧
enum OCRModel {
    static let didChange = Notification.Name("FlipicOCRModelDidChange")

    // MARK: - 发布的模型包

    static let packageName = "ppocr-v6-small"
    /// 模型包的版本，换模型就加一（Pro 文字索引的缓存版本跟着变，见 TextEngine.version）
    static let revision = 1
    /// 下载地址（GitHub Release）。可以写多个，按顺序试，失败或文件不对就换下一个
    static let archiveURLs = [
        URL(string: "https://github.com/xmasdong/flipic/releases/download/models-ocr-1/ppocr-v6-small-1.aar")!,
    ]
    static let archiveSHA256 = "5ab5886088992e77ff8729304e8e4047a940d9bd6b6b4b9288f30ce54fe3e6dc"
    static let archiveBytes: Int64 = 12_727_911

    /// 模型是 macOS 14 的 Core ML 格式，macOS 13 上用不了：设置里整项不出现
    static var isSupported: Bool {
        if #available(macOS 14, *) { return true }
        return false
    }

    // MARK: - 测试用的开关

    /// 测试里直接设：从这些地址下载（本机测试服务器）、放到这个目录（不碰真正的 Application Support）
    static var testURLs: [URL]?
    static var testRoot: URL?
    /// 测试里临时当作没装（对比系统识别）
    static var disabledForTest = false

    /// 环境变量或偏好设置：直接用这个文件夹里已经解开的模型（测试、跑分用，不用联网，也算已装好）
    private static var localOverride: URL? {
        let p = ProcessInfo.processInfo.environment["FLIPIC_OCR_MODEL_DIR"] ?? UserDefaults.standard.string(forKey: "OCRModelDir")
        return p.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
    }

    /// 环境变量：从这个地址下载（本机测试服务器），SHA-256 照样核对；多个地址用空格隔开，可以测换源
    private static var downloadURLs: [URL] {
        if let testURLs, !testURLs.isEmpty { return testURLs }
        let env = ProcessInfo.processInfo.environment["FLIPIC_OCR_MODEL_URL"]?.split(separator: " ").compactMap { URL(string: String($0)) }
        return env?.isEmpty == false ? env! : archiveURLs
    }
    private static var mirror = 0

    /// 放模型的上级目录；环境变量 FLIPIC_OCR_MODELS_ROOT 可换到别处
    static var modelsRoot: URL? {
        if let testRoot { return testRoot }
        if let p = ProcessInfo.processInfo.environment["FLIPIC_OCR_MODELS_ROOT"], !p.isEmpty {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("\(AppInfo.dataFolderName)/Models", isDirectory: true)
    }

    private static var installedDir: URL? { modelsRoot?.appendingPathComponent(packageName, isDirectory: true) }

    // MARK: - 状态

    enum State: Equatable {
        case notInstalled
        case downloading(received: Int64, total: Int64)
        /// 下载完了，正在核对和解压
        case installing
        case installed
        case failed(String)
    }

    private(set) static var state: State = isSupported && (installedDir.map(isComplete) == true) ? .installed : .notInstalled

    /// 可以用的模型文件夹：装好了、文件齐全才有（macOS 13 一律没有）
    static var directory: URL? {
        guard isSupported, !disabledForTest else { return nil }
        if let local = localOverride { return isComplete(local) ? local : nil }
        guard state == .installed, let dir = installedDir, isComplete(dir) else { return nil }
        return dir
    }

    static var isInstalled: Bool { directory != nil }

    /// 已下载的模型占多大（没下载返回 nil）
    static var installedBytes: Int64? {
        guard state == .installed, let dir = installedDir else { return nil }
        return ModelArchive.directorySize(dir)
    }

    /// 许可证和 NOTICE（已下载时从模型包里读）
    static var licenseText: String? {
        guard let dir = localOverride ?? (state == .installed ? installedDir : nil) else { return nil }
        let notice = (try? String(contentsOf: dir.appendingPathComponent("NOTICE"), encoding: .utf8)) ?? ""
        guard let license = try? String(contentsOf: dir.appendingPathComponent("LICENSE"), encoding: .utf8) else { return nil }
        return notice + "\n\n" + license
    }

    /// 还没下载时显示的出处（许可证全文在模型包里，下载后显示全文）
    static let attribution = """
        PP-OCRv6 Small
        Copyright (c) 2016 PaddlePaddle Authors. All Rights Reserved.
        https://github.com/PaddlePaddle/PaddleOCR

        Licensed under the Apache License, Version 2.0.
        https://www.apache.org/licenses/LICENSE-2.0

        PP-OCRv6 Small by PaddlePaddle Authors, Apache-2.0, converted to Core ML FP16.
        The full licence text and NOTICE are included in the downloaded model package.
        """

    private static func isComplete(_ dir: URL) -> Bool {
        let fm = FileManager.default
        return ["PPOCRv6_det_small_1280.mlmodelc", "PPOCRv6_rec_small_w960.mlmodelc", "ppocrv6_dict.txt", "LICENSE", "NOTICE"].allSatisfy {
            fm.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
    }

    private static func setState(_ s: State) {
        state = s
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// 测试用：重新看一眼磁盘上有没有装好（换了 testRoot 之后）
    static func refresh() {
        guard downloader == nil else { return }
        state = isSupported && (installedDir.map(isComplete) == true) ? .installed : .notInstalled
    }

    // MARK: - 下载

    private static var downloader: ModelDownloader?

    static func download() {
        guard isSupported, downloader == nil, let root = modelsRoot else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        mirror = 0
        startDownload(root: root)
    }

    private static func startDownload(root: URL) {
        setState(.downloading(received: 0, total: archiveBytes))
        let urls = downloadURLs
        NSLog("OCRModel: download from %@", urls[mirror].absoluteString)
        let d = ModelDownloader(url: urls[mirror], root: root, tag: "OCRModel",
                                progress: { d, received, total in progressed(d, received: received, total: total) },
                                finished: { d, file, error in downloaded(d, file: file, error: error) })
        downloader = d
        d.start()
    }

    /// 这个地址没成功：还有下一个就接着试，返回 true
    private static func tryNextMirror() -> Bool {
        guard mirror + 1 < downloadURLs.count, let root = modelsRoot else { return false }
        mirror += 1
        downloader = nil
        startDownload(root: root)
        return true
    }

    static func cancelDownload() {
        guard let d = downloader else { return }
        downloader = nil
        d.cancel()
        setState(installedDir.map(isComplete) == true ? .installed : .notInstalled)
    }

    /// 删除已下载的模型
    static func delete() {
        cancelDownload()
        if let dir = installedDir { try? FileManager.default.removeItem(at: dir) }
        PaddleTextEngine.shared.unload()
        setState(.notInstalled)
    }

    private static func progressed(_ d: ModelDownloader, received: Int64, total: Int64) {
        guard downloader === d else { return }
        setState(.downloading(received: received, total: total > 0 ? total : archiveBytes))
    }

    private static func downloaded(_ d: ModelDownloader, file: URL?, error: String?) {
        guard downloader === d else { if let file { try? FileManager.default.removeItem(at: file) }; return }
        guard let file, let root = modelsRoot else {
            if tryNextMirror() { return }
            downloader = nil
            setState(.failed(error ?? L10n.t("clip.err.network", "下载没有完成，请检查网络后重试")))
            return
        }
        setState(.installing)
        DispatchQueue.global(qos: .utility).async {
            let result = ModelArchive.install(archive: file, root: root, expectedSHA256: archiveSHA256, packageName: packageName,
                                              dest: installedDir, tag: "OCRModel", isComplete: isComplete,
                                              checksumMessage: L10n.t("clip.err.checksum", "下载的文件不完整或已损坏，请重试"),
                                              unpackMessage: L10n.t("clip.err.unpack", "解压失败，请确认磁盘空间足够后重试"))
            try? FileManager.default.removeItem(at: file)
            DispatchQueue.main.async {
                guard downloader === d else { return }
                if result != nil, tryNextMirror() { return }
                downloader = nil
                if let result { setState(.failed(result)) } else { setState(.installed) }
            }
        }
    }
}
