import AppKit
import CryptoKit
import UniformTypeIdentifiers

enum PanelMode: String {
    case drag, promise, delayed, early
}

@MainActor
final class Panel: NSObject, NSApplicationDelegate {
    private enum Delivery {
        case file(Output)
        case promise(PromisedHTML)
    }

    private let window = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 104))
    private let origin = ShelfDragOriginView(frame: NSRect(x: 12, y: 48, width: 276, height: 44))
    private let label = NSTextField(labelWithString: "")
    private let mode: PanelMode
    private let make: (Int) throws -> Delivery
    private var output: Delivery
    private var generation = 1
    // Safari may ask for the bytes after a successful drag has ended.
    private var pending = Set<UUID>()
    private var quitTimer: Timer?
    private var drag: ShelfDragSource?
    private let start = ContinuousClock.now

    init(mode: PanelMode, results: URL) throws {
        self.mode = mode
        switch mode {
        case .drag: make = { .file(try Output(in: results, number: $0)) }
        case .promise, .delayed, .early: make = { .promise(PromisedHTML(number: $0, mode: mode)) }
        }
        output = try make(generation)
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
        let bytes: Data
        let location: String
        switch output {
        case .file(let result):
            bytes = page(generation)
            location = result.file.url.path
        case .promise(let html):
            bytes = html.data
            location = "promise#\(generation)"
        }
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        record("created=\(location) bytes=\(bytes.count) sha256=\(hash)")
    }

    @objc func convert() {
        do {
            let next = try make(generation + 1)
            if case .file(let result) = output { result.retire() }
            output = next
            generation += 1
            showFile()
        } catch { record("failed: \(error)") }
    }

    private func begin(_ event: NSEvent) {
        do {
            let item: NSDraggingItem
            let ids: [ShelfItem.ID]
            let id: UUID
            let token: String
            let location: String
            switch output {
            case .file(let result):
                id = try result.begin()
                token = id.uuidString
                let file = result.file
                item = NSDraggingItem(pasteboardWriter: file.url as NSURL)
                item.setDraggingFrame(origin.bounds, contents: NSWorkspace.shared.icon(forFile: file.url.path))
                ids = [file.id]
                location = " file=\(file.url.path)"
            case .promise(let html):
                id = UUID()
                pending.insert(id)
                item = NSDraggingItem(pasteboardWriter: html.provider(id: id))
                item.setDraggingFrame(origin.bounds, contents: NSWorkspace.shared.icon(for: .html))
                ids = []
                token = "promise#\(html.number)"
                location = ""
            }
            let source = ShelfDragSource(itemIDs: ids) { [weak self] _, operation in
                self?.drag = nil
                if operation.isEmpty { self?.finished(id) }
                self?.record("end=\(token) operation=\(operation.rawValue)\(location)")
                if self?.mode == .early, operation == .copy {
                    self?.record("terminate on drag end")
                    NSApp.terminate(nil)
                }
            }
            drag = source
            record("begin=\(token)\(location)")
            origin.beginDraggingSession(with: [item], event: event, source: source)
        } catch { record("failed: \(error)") }
    }

    func finished(_ id: UUID) {
        guard pending.remove(id) != nil, pending.isEmpty, let quitTimer else { return }
        quitTimer.invalidate()
        self.quitTimer = nil
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !pending.isEmpty else { return .terminateNow }
        record("waiting for writes")
        let timer = Timer(timeInterval: 10, target: self, selector: #selector(cancelQuit), userInfo: nil, repeats: false)
        quitTimer = timer
        RunLoop.main.add(timer, forMode: .modalPanel)
        return .terminateLater
    }

    // A receiver can accept a copy without ever asking us to write.
    @objc private func cancelQuit() {
        quitTimer = nil
        record("INCONCLUSIVE quit cancelled pending=\(pending.count)")
        NSApp.reply(toApplicationShouldTerminate: false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if case .file(let result) = output { result.retire() }
        record("quit")
    }
}

@MainActor
func runPanel(_ mode: PanelMode, results: URL) throws {
    let app = NSApplication.shared
    let panel = try Panel(mode: mode, results: results)
    app.delegate = panel
    withExtendedLifetime(panel) { app.run() }
}
