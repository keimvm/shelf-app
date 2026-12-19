import AppKit
import CryptoKit

@MainActor
final class Panel: NSObject, NSApplicationDelegate {
    private let window = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 104))
    private let origin = ShelfDragOriginView(frame: NSRect(x: 12, y: 48, width: 276, height: 44))
    private let label = NSTextField(labelWithString: "")
    private let results: URL
    private var output: Output
    private var generation = 1
    private var drag: ShelfDragSource?
    private let start = ContinuousClock.now

    init(results: URL) throws {
        self.results = results
        output = try Output(in: results, number: generation)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        label.frame = NSRect(x: 0, y: 6, width: 276, height: 30)
        label.alignment = .center
        label.font = .boldSystemFont(ofSize: 18)
        origin.addSubview(label)
        origin.onDragOut = { [weak self] event in self?.begin(event) }
        window.contentView?.addSubview(origin)
        let replace = NSButton(title: "再変換", target: self, action: #selector(convert))
        replace.frame = NSRect(x: 30, y: 10, width: 112, height: 30)
        window.contentView?.addSubview(replace)
        let quit = NSButton(title: "終了", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        quit.frame = NSRect(x: 158, y: 10, width: 112, height: 30)
        window.contentView?.addSubview(quit)
        if let screen = NSScreen.main?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 320, y: screen.maxY - 36))
        }
        showFile()
        window.orderFrontRegardless()
        record("panel=\(window.frame)")
    }

    private func record(_ action: String) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        log("\(start.duration(to: .now)) front=\(front) \(action)")
    }

    private func showFile() {
        label.stringValue = "index.html  #\(generation)  をドラッグ"
        let bytes = page(generation)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        record("created=\(output.file.url.path) bytes=\(bytes.count) sha256=\(hash)")
    }

    @objc private func convert() {
        do {
            let next = try Output(in: results, number: generation + 1)
            output.retire()
            output = next
            generation += 1
            showFile()
        } catch { record("failed: \(error)") }
    }

    private func begin(_ event: NSEvent) {
        do {
            let token = try output.begin()
            let file = output.file
            let item = NSDraggingItem(pasteboardWriter: file.url as NSURL)
            item.setDraggingFrame(origin.bounds, contents: NSWorkspace.shared.icon(forFile: file.url.path))
            let source = ShelfDragSource(itemIDs: [file.id]) { [weak self] _, operation in
                self?.drag = nil
                self?.record("end=\(token) operation=\(operation.rawValue) file=\(file.url.path)")
            }
            drag = source
            record("begin=\(token) file=\(file.url.path)")
            origin.beginDraggingSession(with: [item], event: event, source: source)
        } catch { record("failed: \(error)") }
    }

    func applicationWillTerminate(_ notification: Notification) {
        output.retire()
        record("quit")
    }
}

@MainActor
func runPanel(_ results: URL) throws {
    let app = NSApplication.shared
    let panel = try Panel(results: results)
    app.delegate = panel
    withExtendedLifetime(panel) { app.run() }
}
