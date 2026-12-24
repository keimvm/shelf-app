import AppKit

/// One decision for a normal quit or a restart requested by the updater. A transfer may outlive either request.
@MainActor
final class AppTermination {
    private(set) lazy var transfers = ResultTransfers { [weak self] in self?.update($0) }
    private var panel: TransferPanel?
    private let answer: (Bool) -> Void

    init(answer: @escaping (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }) {
        self.answer = answer
    }

    private enum Restart { case idle, requested, confirming }
    private var restart = Restart.idle

    func requestRestart() -> Bool {
        guard restart == .idle else { return false }
        restart = .requested
        return true
    }

    func endUpdateSession() {
        if restart == .requested { restart = .idle }
    }

    func requestQuit(with shelf: ShelfController? = nil,
                     present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) -> NSApplication.TerminateReply {
        guard restart != .confirming else { return .terminateCancel }
        let updating = restart == .requested
        defer { restart = .idle }
        if let shelf {
            shelf.finishNaming()
            let workspaces = shelf.workspaces
            let saved = workspaces.save(reporting: false)
            if !saved || updating && workspaces.hasTemporaryItems {
                restart = .confirming
                let alert = confirmation(for: workspaces, saved: saved, updating: updating)
                guard present(alert) == .alertSecondButtonReturn else { return .terminateCancel }
            }
            for cat in workspaces.cats { cat.workbench.cancelZIPCreation() }
        }
        return waitForTransfers()
    }

    private func confirmation(for workspaces: WorkspaceController, saved: Bool, updating: Bool) -> NSAlert {
        let alert = NSAlert()
        if !saved {
            alert.messageText = "作業場の変更を保存できませんでした"
            alert.informativeText = "このまま終了すると、保存できなかった変更が失われることがあります。"
                + (workspaces.hasTemporaryItems ? "手元の項目と受信中のファイルも失われます。" : "")
                + "キャンセルして保存先や Mac の空き容量を確認してください。"
        } else {
            let hasWorkspaces = workspaces.cats.count > 1
            alert.messageText = hasWorkspaces ? "手元を空にして Okineko を再起動しますか？" : "シェルフを空にして Okineko を再起動しますか？"
            alert.informativeText = hasWorkspaces
                ? "アップデートのために再起動すると、手元の項目と受信中のファイルは失われます。作業場の項目と元のファイルは残ります。"
                : "アップデートのために再起動すると、シェルフの項目と受信中のファイルは失われます。元のファイルは残ります。"
        }
        alert.addButton(withTitle: "キャンセル").keyEquivalent = "\r"
        alert.addButton(withTitle: updating ? "再起動してアップデート" : "このまま終了")
        return alert
    }

    private func waitForTransfers() -> NSApplication.TerminateReply {
        let counts = transfers.countsForTermination
        guard counts.waiting + counts.writing > 0 else { return .terminateNow }
        if panel == nil {
            let panel = TransferPanel()
            panel.onWait = { [weak self] in self?.update(nil) }
            panel.onCancelWaiting = { [weak self] in self?.transfers.cancelWaiting() }
            panel.onReply = { [weak self] in self?.reply($0) }
            panel.show(counts)
            panel.center()
            self.panel = panel
        }
        panel?.orderFrontRegardless()
        return .terminateLater
    }

    private func update(_ failure: ResultTransfers.Failure?) {
        guard let panel else { return }
        if let failure { panel.failures.append(failure) }
        let counts = transfers.countsForTermination
        // Quitting discards the result, which is then the only copy of what did not arrive.
        if counts.waiting + counts.writing == 0 && panel.failures.isEmpty {
            reply(true)
        } else {
            panel.show(counts)
        }
    }

    private func reply(_ quit: Bool) {
        panel?.orderOut(nil)
        panel = nil
        answer(quit)
    }
}

private final class TransferPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    var onWait: (() -> Void)?
    var onCancelWaiting: (() -> Void)?
    /// Called with whether to quit.
    var onReply: ((Bool) -> Void)?
    /// The writes that failed since the user asked to quit.
    var failures: [ResultTransfers.Failure] = []

    private let status = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let wait = NSButton(title: "待つ", target: nil, action: #selector(waitForTransfers))
    private let cancel = NSButton(title: "未開始分を取り消して終了", target: nil, action: #selector(cancelWaiting))
    private let quit = NSButton(title: "終了", target: nil, action: #selector(quitAnyway))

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
        quit.target = self
        let keep = NSButton(title: "終了をやめる", target: self, action: #selector(keepRunning))
        let buttons = NSStackView(views: [keep, NSView(), wait, cancel, quit])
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

    func show(_ counts: (waiting: Int, writing: Int)) {
        quit.isHidden = counts.waiting + counts.writing > 0
        guard quit.isHidden else {
            wait.isHidden = true
            cancel.isHidden = true
            status.stringValue = "渡せなかったファイルが \(failures.count) 件あります"
            let reasons = failures.map { "\($0.name)：\($0.reason.atDestination)。" }
            let distinct = reasons.enumerated().filter { reasons.firstIndex(of: $1) == $0 }.map(\.element)
            message.stringValue = (distinct + ["終了すると作成した結果は消えます。渡し直すには終了をやめてください。"]).joined(separator: "\n")
            setContentSize(contentView!.fittingSize)
            return
        }
        status.stringValue = "ファイルの転送　未開始 \(counts.waiting) 件・書き込み中 \(counts.writing) 件"
        cancel.isHidden = counts.waiting == 0
        if counts.waiting == 0 {
            wait.isHidden = true
            message.stringValue = "書き込みが終わると Okineko を終了します。\n書き込み中の転送は取り消せません。"
        } else if wait.isHidden {
            message.stringValue = "すべての転送が終わると Okineko を終了します。\n未開始分は待っている間も取り消せます。"
        } else {
            message.stringValue = "受け取り先からの要求を待っています。\n未開始分を取り消すと、そのファイルは届きません。"
        }
    }

    @objc private func waitForTransfers() {
        wait.isHidden = true
        onWait?()
    }

    @objc private func cancelWaiting() { onCancelWaiting?() }
    @objc private func keepRunning() { onReply?(false) }
    @objc private func quitAnyway() { onReply?(true) }
}
