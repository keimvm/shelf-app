import AppKit

@MainActor
final class ResultTermination {
    private(set) lazy var transfers = ResultTransfers { [weak self] in self?.update() }
    private var panel: TransferPanel?

    func requestQuit() -> NSApplication.TerminateReply {
        let counts = transfers.counts
        guard counts.waiting + counts.writing > 0 else { return .terminateNow }
        if panel == nil {
            let panel = TransferPanel()
            panel.onCancelWaiting = { [weak self] in self?.transfers.cancelWaiting() }
            panel.onKeepRunning = { [weak self] in self?.reply(false) }
            panel.showCounts(counts)
            panel.center()
            self.panel = panel
        }
        panel?.orderFrontRegardless()
        return .terminateLater
    }

    private func update() {
        guard let panel else { return }
        let counts = transfers.counts
        if counts.waiting + counts.writing == 0 {
            reply(true)
        } else {
            panel.showCounts(counts)
        }
    }

    private func reply(_ quit: Bool) {
        panel?.orderOut(nil)
        panel = nil
        NSApp.reply(toApplicationShouldTerminate: quit)
    }
}

private final class TransferPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    var onCancelWaiting: (() -> Void)?
    var onKeepRunning: (() -> Void)?

    private let status = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let wait = NSButton(title: "待つ", target: nil, action: #selector(waitForTransfers))
    private let cancel = NSButton(title: "未開始分を取り消して終了", target: nil, action: #selector(cancelWaiting))

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
                   styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Okineko を終了"
        level = .modalPanel
        worksWhenModal = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        status.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        message.preferredMaxLayoutWidth = 380
        wait.target = self
        cancel.target = self
        let keep = NSButton(title: "終了をやめる", target: self, action: #selector(keepRunning))
        let buttons = NSStackView(views: [keep, NSView(), wait, cancel])
        let stack = NSStackView(views: [status, message, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView = stack
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 420),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            message.widthAnchor.constraint(equalTo: buttons.widthAnchor),
        ])
    }

    func showCounts(_ counts: (waiting: Int, writing: Int)) {
        status.stringValue = "ファイルの転送　未開始 \(counts.waiting) 件・書き込み中 \(counts.writing) 件"
        cancel.isHidden = counts.waiting == 0
        if counts.waiting == 0 {
            wait.isHidden = true
            message.stringValue = "書き込みが終わると Okineko を終了します。\n書き込み中の転送は取り消せません。"
        } else if !wait.isHidden {
            message.stringValue = "受け取り先からの要求を待っています。\n未開始分を取り消すと、そのファイルは届きません。"
        }
    }

    @objc private func waitForTransfers() {
        wait.isHidden = true
        message.stringValue = "すべての転送が終わると Okineko を終了します。\n未開始分は待っている間も取り消せます。"
    }

    @objc private func cancelWaiting() { onCancelWaiting?() }
    @objc private func keepRunning() { onKeepRunning?() }
}
