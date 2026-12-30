import AppKit

/// Guides one person through the trials. It never says whether a drag counted as a shake, because that would
/// change how the next one is made.
@MainActor
final class MeasuringWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let stage = Stage()
    /// Called when a trial is on screen, or nil when all of them are done.
    var onStep: ((Operation?) -> Void)?

    private let session: Session
    private let heading = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let devices = NSStackView()
    private let redoButton = NSButton(title: "1 つ前をやり直す", target: nil, action: nil)
    private let changeButton = NSButton(title: "装置か画面を替える", target: nil, action: nil)
    private let finishButton = NSButton(title: "終了して結果を見る", target: nil, action: nil)
    private var isChoosing = true
    /// The drag being made, and what the observer reported about it.
    private var hasDrag = false
    private var hasEnded = false
    private var movement: Movement?
    private var timeout: DispatchWorkItem?

    init(session: Session) {
        self.session = session
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Stage.size.width + 60, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "シェイクの計測"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = makeContent()
        stage.onDragBegan = { [unowned self] in
            timeout?.cancel()
            (hasDrag, hasEnded, movement) = (true, false, nil)
        }
        stage.onDragEnded = { [unowned self] in
            hasEnded = true
            finishTrial()
            guard hasDrag else { return }
            let work = DispatchWorkItem { [unowned self] in
                hasDrag = false
                show(status: "動きを記録できませんでした。もう一度お願いします。続くときは終了してください。", isError: true)
            }
            timeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        }
        choose()
    }

    func open() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        // The terminal that started the tool may keep the front.
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Trials

    func begin(with device: Device) {
        session.begin(with: device)
        isChoosing = false
        showTrial()
    }

    /// Also hears about drags in other apps. Those are dropped here.
    func observed(_ movement: Movement) {
        guard hasDrag else { return }
        self.movement = movement
        finishTrial()
    }

    /// The drag session and the observer report the same mouse-up in either order.
    private func finishTrial() {
        guard hasDrag, hasEnded, let movement else { return }
        timeout?.cancel()
        hasDrag = false
        do {
            try session.record(movement)
        } catch {
            return show(status: "保存できませんでした。\(error.localizedDescription)", isError: true)
        }
        refresh()
    }

    /// Shows what the session has come to.
    func refresh() {
        session.operation == nil ? choose() : showTrial()
    }

    private func showTrial() {
        guard let operation = session.operation else { return }
        stage.show(operation)
        let text = instruction(for: operation)
        heading.stringValue = text.heading
        detail.stringValue = text.detail
        show(status: "\(session.device.title)　\(session.step + 1) / \(Session.order.count)")
        updateControls()
        onStep?(operation)
    }

    private func instruction(for operation: Operation) -> (heading: String, detail: String) {
        switch operation {
        case .shake:
            ("札をつかんで、シェルフを出すつもりで振る", "普段と同じ振り方を 1 回だけ。どこで離しても構いません。シェルフは出ません。")
        case .far:
            ("札を、離れた枠へ運ぶ", "振らずに、普段の速さで運んでください。")
        case .small:
            ("札を、小さい枠へ入れる", "振らずに、枠に合わせて離してください。")
        case .reorder:
            ("札を、青い線の位置へ並べ替える", "振らずに、一覧の順番を替えるつもりで運んでください。")
        case .compare:
            ("2 つの枠を見比べ、迷ってからどちらかに入れる", "一方の枠に運んだ後、もう一方と行き来してから決めてください。")
        case .search:
            ("「請求書」を探して入れる", "名前は、札をつかむと出ます。毎回違う場所にあります。")
        case .edge:
            ("札を画面の\(outerEdge)まで運んで止め、戻って枠へ入れる", "ウインドウの外に出て、ポインタが止まるまで運んでください。")
        }
    }

    /// A side of the display where the pointer stops because no other display is next to it.
    private var outerEdge: String {
        guard let screen = (window.screen ?? NSScreen.main)?.frame else { return "右端" }
        let others = NSScreen.screens.map(\.frame).filter { $0 != screen }
        func isFree(_ side: NSRect) -> Bool { !others.contains { $0.intersects(side) } }
        if isFree(NSRect(x: screen.maxX, y: screen.minY, width: 1, height: screen.height)) { return "右端" }
        if isFree(NSRect(x: screen.minX - 1, y: screen.minY, width: 1, height: screen.height)) { return "左端" }
        if isFree(NSRect(x: screen.minX, y: screen.minY - 1, width: screen.width, height: 1)) { return "下端" }
        return "上端"
    }

    /// Between two devices or displays, and before the first.
    private func choose() {
        isChoosing = true
        let count = session.trials.count
        heading.stringValue = count == 0 ? "使う装置を選んで始める" : "\(count) 回分を保存しました"
        detail.stringValue = count == 0
            ? """
            画面の指示に沿って、札を \(Session.order.count) 回ドラッグします。1 つの装置と画面で約 3 分です。

            始める前に、Okineko のメニューバーの猫から「設定… → 一般」を開き、「シェイクで開く」をオフにしてください。\
            計測中にシェルフが出ると、動きが変わります。

            シェルフが出る動きだったかは、終了後にターミナルでまとめて表示します。
            """
            : "続けるときは、次に使う装置を選んでください。別の画面で測るときは、先にこのウインドウをその画面へ移します。"
        showDisplay()
        updateControls()
        onStep?(nil)
    }

    private func showDisplay() {
        guard isChoosing else { return }
        show(status: (window.screen ?? NSScreen.main).map { "測る画面　\(Display($0).title)" } ?? "")
    }

    private func show(status text: String, isError: Bool = false) {
        status.stringValue = text
        status.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    private func updateControls() {
        stage.isHidden = isChoosing
        devices.isHidden = !isChoosing
        redoButton.isEnabled = session.canRedo
        changeButton.isHidden = isChoosing
        finishButton.title = session.trials.isEmpty ? "終了する" : "終了して結果を見る"
    }

    // MARK: Controls

    private func makeContent() -> NSView {
        heading.font = .systemFont(ofSize: 24, weight: .semibold)
        detail.font = .systemFont(ofSize: 15)
        detail.preferredMaxLayoutWidth = Stage.size.width
        status.font = .systemFont(ofSize: 13)
        for device in Device.allCases {
            let button = NSButton(title: device.title, target: self, action: #selector(choose(_:)))
            button.identifier = .init(device.rawValue)
            button.controlSize = .large
            devices.addArrangedSubview(button)
        }
        for (button, action) in [(redoButton, #selector(redo)), (changeButton, #selector(change)), (finishButton, #selector(finish))] {
            button.target = self
            button.action = action
        }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: Stage.size.width + 60, height: 640))
        for view in [heading, detail, status, devices, stage, redoButton, changeButton, finishButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30),
            heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            detail.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            detail.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            detail.widthAnchor.constraint(equalToConstant: Stage.size.width),
            devices.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 24),
            devices.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            stage.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            stage.widthAnchor.constraint(equalToConstant: Stage.size.width),
            stage.heightAnchor.constraint(equalToConstant: Stage.size.height),
            stage.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -16),
            status.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            status.bottomAnchor.constraint(equalTo: redoButton.topAnchor, constant: -16),
            redoButton.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            redoButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            changeButton.leadingAnchor.constraint(equalTo: redoButton.trailingAnchor, constant: 12),
            changeButton.centerYAnchor.constraint(equalTo: redoButton.centerYAnchor),
            finishButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
            finishButton.centerYAnchor.constraint(equalTo: redoButton.centerYAnchor),
        ])
        return content
    }

    @objc private func choose(_ sender: NSButton) {
        guard let device = sender.identifier.flatMap({ Device(rawValue: $0.rawValue) }) else { return }
        begin(with: device)
    }

    @objc private func redo() {
        do {
            try session.redo()
        } catch {
            return show(status: "保存できませんでした。\(error.localizedDescription)", isError: true)
        }
        isChoosing = false
        showTrial()
    }

    @objc private func change() { choose() }

    @objc private func finish() { NSApp.terminate(nil) }

    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }

    func windowDidChangeScreen(_ notification: Notification) { showDisplay() }
}
