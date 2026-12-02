import AppKit

/// 设置 › 看图 › 文字：「更准的文字识别」一行。标题、下载状态（进度条、状态文字）、下载 / 取消 / 删除 / 重试按钮、开源许可按钮。
/// 状态跟着 OCRModel 走，下载在后台，关掉设置窗口也不会停
final class OCRModelRow: NSStackView {
    private let title = NSTextField(labelWithString: L10n.t("set.ocr.title", "更准的文字识别（截图、文档、表格）"))
    private let bar = NSProgressIndicator()
    private let status = NSTextField(labelWithString: "")
    private let action = NSButton(title: "", target: nil, action: nil)
    private let licenseButton = NSButton(title: L10n.t("pro.clip.license", "开源许可…"), target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        title.font = .systemFont(ofSize: NSFont.systemFontSize)
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 1
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: 140).isActive = true
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for b in [action, licenseButton] {
            b.controlSize = .small
            b.bezelStyle = .rounded
            b.target = self
        }
        action.action = #selector(actionClicked)
        licenseButton.action = #selector(showLicense)
        let row = NSStackView(views: [bar, status, action, licenseButton])
        row.spacing = 8
        row.alignment = .centerY
        addArrangedSubview(title)
        addArrangedSubview(row)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: OCRModel.didChange, object: nil)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    static func megabytes(_ bytes: Int64) -> Int { Int((bytes + 500_000) / 1_000_000) }

    /// 测试用：当前状态文字和按钮标题
    var debugStatus: String { status.stringValue }
    var debugActionTitle: String { action.isHidden ? "" : action.title }
    var debugBarVisible: Bool { !bar.isHidden }
    func debugClickAction() { actionClicked() }

    @objc private func refresh() {
        status.textColor = .secondaryLabelColor
        bar.isHidden = true
        action.isHidden = false
        switch OCRModel.state {
        case .notInstalled:
            status.stringValue = L10n.f("set.ocr.notInstalled", "未下载，约 %d MB", Self.megabytes(OCRModel.archiveBytes))
            action.title = L10n.t("set.ocr.download", "下载")
        case .downloading(let received, let total):
            bar.isHidden = false
            bar.isIndeterminate = false
            bar.doubleValue = total > 0 ? Double(received) / Double(total) : 0
            status.stringValue = L10n.f("pro.clip.downloading", "正在下载 %1$d / %2$d MB", Self.megabytes(received), Self.megabytes(total))
            action.title = L10n.t("alert.cancel", "取消")
        case .installing:
            bar.isHidden = false
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            status.stringValue = L10n.t("pro.clip.installing", "正在校验和解压…")
            action.isHidden = true
        case .installed:
            status.stringValue = L10n.f("pro.clip.installed", "已下载，占用 %d MB", Self.megabytes(OCRModel.installedBytes ?? 0))
            action.title = L10n.t("pro.clip.delete", "删除")
        case .failed(let why):
            status.stringValue = L10n.f("pro.clip.failed", "下载失败：%@", why)
            status.textColor = .systemOrange
            action.title = L10n.t("pro.clip.retry", "重试")
        }
        if bar.isHidden { bar.stopAnimation(nil) }
    }

    @objc private func actionClicked() {
        switch OCRModel.state {
        case .notInstalled, .failed: OCRModel.download()
        case .downloading: OCRModel.cancelDownload()
        case .installed: confirmDelete()
        case .installing: break
        }
    }

    private func confirmDelete() {
        let alert = NSAlert()
        alert.messageText = L10n.t("set.ocr.deleteConfirm", "删除下载的文字识别模型？")
        alert.informativeText = L10n.t("set.ocr.deleteInfo", "「复制图中全部文字」会回到只用系统自带的识别。之后想用再下载一次。")
        alert.addButton(withTitle: L10n.t("pro.clip.delete", "删除"))
        alert.addButton(withTitle: L10n.t("alert.cancel", "取消"))
        guard let w = window else { return }
        alert.beginSheetModal(for: w) { r in
            if r == .alertFirstButtonReturn { OCRModel.delete() }
        }
    }

    /// 模型的出处和 Apache 2.0 许可证全文（已下载时读模型包里的 LICENSE、NOTICE）
    @objc private func showLicense() {
        let alert = NSAlert()
        alert.messageText = "PP-OCRv6"
        alert.informativeText = L10n.t("set.ocr.licenseInfo", "文字识别模型来自 PaddlePaddle 的 PP-OCRv6，按 Apache License 2.0 使用。Flipic 把它转换成了 Core ML 格式，没有做其他改动。")
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 260))
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        text.string = OCRModel.licenseText ?? OCRModel.attribution
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 260))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: L10n.t("pro.clip.ok", "好"))
        if let w = window { alert.beginSheetModal(for: w) } else { alert.runModal() }
    }
}
