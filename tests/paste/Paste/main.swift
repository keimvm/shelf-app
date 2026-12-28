import AppKit

if let (sample, board) = testBoard() {
    let product = (try? checkPaste(sample, on: board)) == true
    let probe = Probe { board }
    let result = probe.paste()
    board.releaseGlobally()
    let observed = switch sample {
    case .text: result == .text(Sample.body) && probe.queries == 4
    case .web: result == .web(Sample.link) && probe.queries == 4
    case .empty: result == nil && probe.queries == 1
    case .separate: result == nil && probe.queries == 4
    default: result == nil && probe.queries == 3
    }
    let ok = product && observed && probe.outside == 0
    report("\(ok ? "PASS" : "FAIL") exchange \(sample.rawValue) product=\(product) \(probe.summary)")
    exit(ok ? 0 : 1)
}

if CommandLine.arguments.dropFirst() == ["test"] {
    exit(runTests() ? 0 : 1)
}
guard CommandLine.arguments.dropFirst() == ["panel"] else {
    report("usage: Paste test | panel")
    exit(2)
}

@MainActor
final class PanelView: NSView {
    let probe = Probe { .general }
    let status = NSTextField(labelWithString: "ペースト検証用 • 追加 0 件")
    let copyButton = NSButton(title: "本文をコピー", target: nil, action: #selector(copySample))
    private var start = ProcessInfo.processInfo.systemUptime

    func observe(_ event: String) {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        let key = window?.isKeyWindow == true
        report("t=\(String(format: "%.3f", elapsed)) \(event) front=\(front) key=\(key) \(probe.summary) " +
               "selected=\(probe.selected) copyEnabled=\(copyButton.isEnabled)")
    }

    func prepare() {
        probe.onQuery = { [weak self] name in self?.observe("query=\(name)") }
        status.frame = NSRect(x: 14, y: 65, width: 388, height: 22)
        addSubview(status)
        let button = NSButton(checkboxWithTitle: "例文を選択", target: self, action: #selector(selectSample))
        let paste = NSButton(title: "ペースト", target: self, action: #selector(pasteSample))
        let quit = NSButton(title: "終了", target: self, action: #selector(finish))
        copyButton.target = self
        copyButton.isEnabled = false
        var x: CGFloat = 12
        for (control, width) in zip([button, copyButton, paste, quit], [100, 118, 98, 70]) {
            control.frame = NSRect(x: x, y: 15, width: CGFloat(width), height: 34)
            addSubview(control)
            x = control.frame.maxX + 2
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved],
                                       owner: self, userInfo: nil))
    }

    func startObservation() {
        start = ProcessInfo.processInfo.systemUptime
        reportButtons(in: window!)
        observe("show")
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            self.observe("checkpoint")
        }
    }

    override func mouseMoved(with event: NSEvent) {
        probe.hover()
        if probe.moves == 1 { observe("hover") }
    }

    @objc func selectSample() {
        probe.select()
        copyButton.isEnabled = probe.selected
        observe("select")
    }

    @objc func copySample() {
        observe("copied=\(probe.copyBody())")
    }

    @objc func pasteSample() {
        observe("before-paste")
        report("accessBefore=\(NSPasteboard.general.accessBehavior.rawValue)")
        let result = switch probe.paste() {
        case .text: "text"
        case .web: "web"
        case nil: "none"
        }
        report("accessAfter=\(NSPasteboard.general.accessBehavior.rawValue)")
        status.stringValue = "追加 \(probe.accepted) 件 • 直前の結果 \(result)"
        observe("result=\(result)")
        let attempt = probe.attempts
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.observe("after-paste=\(attempt)") }
    }

    @objc func finish() {
        observe("quit")
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let screen = NSScreen.main!.visibleFrame
let panel = ShelfPanel(contentRect: NSRect(x: screen.midX + 8, y: screen.midY, width: 410, height: 108))
panel.becomesKeyOnlyIfNeeded = true
panel.acceptsMouseMovedEvents = true
let view = PanelView(frame: panel.contentView!.bounds)
panel.contentView = view
view.prepare()
panel.orderFrontRegardless()
view.startObservation()
app.run()
