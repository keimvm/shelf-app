import AppKit
import CryptoKit
import UniformTypeIdentifiers

func log(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

@main @MainActor
final class Panel: NSObject, NSApplicationDelegate {
    static func main() throws {
        let fm = FileManager.default
        guard let id = Bundle.main.bundleIdentifier, id.hasPrefix("dev.keimvm.ResultLifetime."),
              fm.temporaryDirectory.pathComponents.contains(id) else { fatalError("unexpected sandbox") }
        guard CommandLine.arguments.count == 2 else { fatalError("run via run.sh") }
        let mode = CommandLine.arguments[1]
        switch mode {
        case "accept-only":
            AcceptOnly.run()
        case "receive":
            let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: false)
            log("receive \(work.path)")
            AcceptOnly.run(destination: work)
        case "product", "product-delayed":
            let app = NSApplication.shared
            let panel = Panel(delayed: mode == "product-delayed")
            app.delegate = panel
            withExtendedLifetime(panel) { app.run() }
        default:
            fatalError("unknown mode")
        }
    }

    private let window = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 104))
    private let origin = ShelfDragOriginView(frame: NSRect(x: 12, y: 48, width: 276, height: 44))
    private let label = NSTextField(labelWithString: "")
    private let delayed: Bool
    private var generation = 1
    private var output = page(1)
    private let termination = ResultTermination()
    private var drag: ShelfDragSource?
    private let start = ContinuousClock.now

    init(delayed: Bool) {
        self.delayed = delayed
        super.init()
    }

    private static func page(_ number: Int) -> FileResult {
        let html = """
        <!doctype html><meta charset="utf-8"><title>Shelf result #\(number)</title>
        <h1>Shelf result #\(number)</h1><p id="timestamp"></p>
        <script>document.getElementById("timestamp").textContent = "Loaded " + new Date().toISOString()</script>
        """
        return .html(html + "\r\n<!-- 棚 🗂️\r\n" + String(repeating: "x", count: 1_000_000) + " -->\r\n")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // ShelfPanel normally gets its background from the shelf's content view.
        window.backgroundColor = .windowBackgroundColor
        window.isOpaque = true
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
        let hash = SHA256.hash(data: output.data).map { String(format: "%02x", $0) }.joined()
        record("created=product#\(generation) bytes=\(output.data.count) sha256=\(hash)")
    }

    @objc func convert() {
        generation += 1
        output = Self.page(generation)
        showFile()
    }

    private func begin(_ event: NSEvent) {
        let offer = termination.transfers.offer(output)
        if delayed {
            guard let queue = offer.provider.delegate?.operationQueue?(for: offer.provider) else {
                offer.end([])
                record("failed: missing write queue")
                return
            }
            queue.addBarrierBlock { Thread.sleep(forTimeInterval: 20) }
        }
        let item = NSDraggingItem(pasteboardWriter: offer.provider)
        item.setDraggingFrame(origin.bounds, contents: NSWorkspace.shared.icon(for: .html))
        let token = "product#\(generation)"
        let source = ShelfDragSource(announcement: "HTML 1件をコピー、\(output.name)") { [weak self, end = offer.end] _, operation in
            self?.drag = nil
            end(operation)
            self?.record("end=\(token) operation=\(operation.rawValue)")
            if self?.delayed == true, operation == .copy {
                self?.convert()
                NSApp.terminate(nil)
            }
        }
        drag = source
        record("begin=\(token)")
        origin.beginDraggingSession(with: [item], event: event, source: source)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        record("quit requested \(termination.transfers.counts)")
        return termination.requestQuit()
    }

    func applicationWillTerminate(_ notification: Notification) {
        record("transfers \(termination.transfers.counts)")
        record("quit")
    }
}
