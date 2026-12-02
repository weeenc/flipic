import Foundation
import CryptoKit
import AppleArchive
import System

/// 下载来的模型包（.aar）的公共部分：核对 SHA-256、解压、统计占用、断点续传的下载。
/// 中文 CLIP（Pro）和文字识别模型（所有人）共用，各自只管自己的状态、地址和校验值
enum ModelArchive {
    /// 分块读，一百多 MB 不用整个读进内存
    static func sha256(of file: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 系统自带的 Apple Archive 解压（沙盒里也能用，不调外部命令）
    static func extract(archive: URL, to dir: URL) throws {
        struct Failed: Error {}
        guard let file = ArchiveByteStream.fileStream(path: FilePath(archive.path), mode: .readOnly, options: [],
                                                       permissions: FilePermissions(rawValue: 0o644)) else { throw Failed() }
        defer { try? file.close() }
        guard let decompress = ArchiveByteStream.decompressionStream(readingFrom: file) else { throw Failed() }
        defer { try? decompress.close() }
        guard let decode = ArchiveStream.decodeStream(readingFrom: decompress) else { throw Failed() }
        defer { try? decode.close() }
        guard let extract = ArchiveStream.extractStream(extractingTo: FilePath(dir.path),
                                                        flags: [.ignoreOperationNotPermitted]) else { throw Failed() }
        defer { try? extract.close() }
        _ = try ArchiveStream.process(readingFrom: decode, writingTo: extract)
    }

    static func directorySize(_ dir: URL) -> Int64 {
        var total: Int64 = 0
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        while let u = e?.nextObject() as? URL {
            total += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    /// 后台：核对 SHA-256，解到临时文件夹，包里要有名为 packageName 的文件夹且 isComplete 通过，再换到 dest。
    /// 出错返回给用户看的原因（nil 就是装好了）。错误文字由调用方给，各自有自己的本地化 key
    static func install(archive: URL, root: URL, expectedSHA256: String, packageName: String, dest: URL?,
                        tag: String, isComplete: (URL) -> Bool, checksumMessage: String, unpackMessage: String) -> String? {
        let bytes = (try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        NSLog("%@: downloaded %d bytes", tag, bytes)
        guard sha256(of: archive) == expectedSHA256 else {
            NSLog("%@: checksum mismatch", tag)
            return checksumMessage
        }
        let fm = FileManager.default
        let staging = root.appendingPathComponent(".unpack-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try extract(archive: archive, to: staging)
        } catch {
            NSLog("%@: extract failed %@", tag, String(describing: error))
            return unpackMessage
        }
        let unpacked = staging.appendingPathComponent(packageName, isDirectory: true)
        guard isComplete(unpacked), let dest else { return unpackMessage }
        try? fm.removeItem(at: dest)
        do {
            try fm.moveItem(at: unpacked, to: dest)
        } catch {
            return unpackMessage
        }
        return nil
    }
}

/// 一次下载：进度回到主线程，下载完的文件先挪到模型目录下（系统给的临时文件回调一结束就删）。
/// 断线后接着下：国内连 GitHub 常常只有几十 KB/s，下到一半断开很常见，不能每次从头来
final class ModelDownloader: NSObject, URLSessionDownloadDelegate {
    private let url: URL
    private let root: URL
    private let tag: String
    private let onProgress: (ModelDownloader, Int64, Int64) -> Void
    private let onFinish: (ModelDownloader, URL?, String?) -> Void
    private var session: URLSession?
    private var lastPing: CFAbsoluteTime = 0
    private var resumes = 0
    private static let maxResumes = 8

    /// progress、finished 都在主线程回调；finished 的文件为 nil 表示这个地址没下成
    init(url: URL, root: URL, tag: String,
         progress: @escaping (ModelDownloader, Int64, Int64) -> Void,
         finished: @escaping (ModelDownloader, URL?, String?) -> Void) {
        self.url = url
        self.root = root
        self.tag = tag
        self.onProgress = progress
        self.onFinish = finished
    }

    func start() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 4 * 3600
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        s.downloadTask(with: url).resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
        session = nil
    }

    /// 下载中途断了：服务器支持续传时系统会给出 resumeData，隔几秒从断开的地方接着下
    private func resume(with data: Data) -> Bool {
        guard resumes < Self.maxResumes, let s = session else { return false }
        resumes += 1
        let wait = Double(min(30, 2 << resumes))
        NSLog("%@: connection dropped, resuming in %.0fs (%d/%d)", tag, wait, resumes, Self.maxResumes)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.session === s else { return }
            s.downloadTask(withResumeData: data).resume()
        }
        return true
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        // 进度限流，一秒十次够了
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPing > 0.1 else { return }
        lastPing = now
        DispatchQueue.main.async { self.onProgress(self, totalBytesWritten, totalBytesExpectedToWrite) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            DispatchQueue.main.async { self.onFinish(self, nil, nil) }
            return
        }
        let dest = root.appendingPathComponent(".download-\(UUID().uuidString).aar")
        let moved = (try? FileManager.default.moveItem(at: location, to: dest)) != nil
        DispatchQueue.main.async { self.onFinish(self, moved ? dest : nil, nil) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as NSError).code != NSURLErrorCancelled else {
            session.finishTasksAndInvalidate()
            return
        }
        if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data, resume(with: data) { return }
        session.finishTasksAndInvalidate()
        DispatchQueue.main.async { self.onFinish(self, nil, nil) }
    }
}
