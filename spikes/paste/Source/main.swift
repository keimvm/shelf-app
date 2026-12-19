import AppKit

@MainActor
func writeSample(_ sample: Sample, to board: NSPasteboard, keys: Int = 0) -> Bool {
    let items = sample.items
    let offersFile = items.contains { $0.types.contains(.fileURL) }
    let ok = write(items, to: board)
    report("source sample=\(sample.rawValue) fileType=\(offersFile) written=\(ok) keys=\(keys)")
    guard ok else { return false }
    if let types = board.pasteboardItems?.map(\.types) {
        report("source readback \(fileTypeSummary(board: board.types, items: types))")
    } else {
        report("source readback items=nil")
    }
    return true
}

if let (sample, board) = testBoard() {
    exit(writeSample(sample, to: board) ? 0 : 1)
}

final class SourceWindow: NSWindow {
    let status = NSTextField(labelWithString: "ボタンで一般クリップボードを上書きします")
    var keys = 0

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            keys += 1
            status.stringValue = "キー入力 \(keys) 回"
            report("source keys=\(keys) key=\(isKeyWindow)")
            return
        }
        super.sendEvent(event)
    }

    @objc func supply(_ sender: NSButton) {
        let sample = Sample.allCases[sender.tag]
        let ok = writeSample(sample, to: .general, keys: keys)
        status.stringValue = "\(sample.rawValue) • 書き込み \(ok ? "成功" : "失敗")"
    }

    @objc func finish() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen = NSScreen.main!.visibleFrame
let source = SourceWindow(contentRect: NSRect(x: screen.midX - 428, y: screen.midY, width: 420, height: 174),
                          styleMask: [.titled], backing: .buffered, defer: false)
source.title = "Shelf #9 • 検証データとキー入力先"
source.status.frame = NSRect(x: 14, y: 138, width: 326, height: 22)
source.contentView!.addSubview(source.status)
for (index, sample) in Sample.allCases.enumerated() {
    let button = NSButton(title: sample.rawValue, target: source, action: #selector(SourceWindow.supply(_:)))
    button.tag = index
    button.frame = NSRect(x: 8 + index % 3 * 132, y: 99 - index / 3 * 31, width: 128, height: 30)
    source.contentView!.addSubview(button)
}
let quit = NSButton(title: "終了", target: source, action: #selector(SourceWindow.finish))
quit.frame = NSRect(x: 342, y: 130, width: 70, height: 34)
source.contentView!.addSubview(quit)
source.makeKeyAndOrderFront(nil)
reportButtons(in: source)
app.run()
