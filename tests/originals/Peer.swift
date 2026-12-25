import AppKit

/// The other app of a drag: offers originals to the shelf, takes what the shelf hands out, and saves documents.
///
/// run.py starts one outside the sandbox and one inside, because a destination in a sandbox gets access separately.
/// It keeps running, because a pasteboard cannot extend sandbox access once its writer has quit (verification.md §44).
@main
enum Peer {
    static func main() throws {
        setlinebuf(stdout)
        // A shell can turn off downloads from iCloud for its children. Finder has them on.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_ON)
        while let line = readLine() {
            let words = line.components(separatedBy: "\t")
            lazy var board = NSPasteboard(name: .init(words[1]))
            var reply: [String: String] = [:]
            switch words[0] {
            case "offer":
                board.clearContents()
                precondition(board.writeObjects(words.dropFirst(2).map { URL(fileURLWithPath: $0) as NSURL }))
            case "drag":
                let target = CGPoint(x: Double(words[1])!, y: Double(words[2])!)
                let files = words.dropFirst(3).map { URL(fileURLWithPath: $0) }
                MainActor.assumeIsolated { reply["operation"] = RealDrag().run(files, to: target).map { "\($0.rawValue)" } ?? "" }
            case "copy":
                // Read the board as late as a destination can, then copy like Finder does.
                let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []
                for (index, url) in urls.enumerated() {
                    guard let source = url.filePathURL else { reply["\(index)"] = "gone"; continue }
                    let target = URL(fileURLWithPath: words[2]).appendingPathComponent(source.lastPathComponent)
                    do {
                        try FileManager.default.copyItem(at: source, to: target)
                        reply["\(index)"] = source.lastPathComponent
                    } catch {
                        reply["\(index)"] = "error \((error as NSError).code)"
                    }
                }
            case "read":
                let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []
                // Reading the board started access to each, and this process outlasts many drags (verification.md §64).
                defer { urls.forEach { ($0 as URL).stopAccessingSecurityScopedResource() } }
                for (index, url) in urls.enumerated() {
                    let text = try? String(contentsOf: url as URL, encoding: .utf8)
                    reply["\(index)"] = "\(url.filePathURL?.lastPathComponent ?? "gone")=\(text ?? "unreadable")"
                }
            case "save":
                // Writes a new file and swaps it in, with or without telling the apps that show the document. Or writes into it.
                let document = URL(fileURLWithPath: words[1])
                func swap(_ url: URL) throws {
                    let new = url.deletingLastPathComponent().appendingPathComponent(".new-" + url.lastPathComponent)
                    try Data(words[2].utf8).write(to: new)
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: new)
                }
                if words[3] != "untold" {
                    var failure: NSError?
                    NSFileCoordinator().coordinate(writingItemAt: document, options: [], error: &failure) { url in
                        do {
                            if words[3] == "told" { try swap(url) } else { try Data(words[2].utf8).write(to: url) }
                        } catch { reply["error"] = "\(error)" }
                    }
                    if let failure { reply["error"] = "\(failure)" }
                } else {
                    try swap(document)
                }
            case "release":
                board.releaseGlobally()
            default:
                fatalError(line)
            }
            print(String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self))
        }
    }
}

/// A drag that macOS carries to another app. Its events are posted in this process only, which needs no permission to
/// control the Mac. The pointer moves to the destination and back.
@MainActor
final class RealDrag: NSObject, NSDraggingSource {
    private var operation: NSDragOperation?

    func run(_ files: [URL], to target: CGPoint) -> NSDragOperation? {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let pointer = CGEvent(source: nil)!.location
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        DispatchQueue.main.async { [self] in
            window.orderFrontRegardless()
            begin(files, in: window, to: target)
        }
        let limit = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [self] _ in MainActor.assumeIsolated { stop() } }
        app.run()
        limit.invalidate()
        CGWarpMouseCursorPosition(pointer)
        window.orderOut(nil)
        return operation
    }

    private func begin(_ files: [URL], in window: NSWindow, to target: CGPoint) {
        let view = window.contentView!
        let items = files.map { file in
            let item = NSDraggingItem(pasteboardWriter: file as NSURL)
            item.setDraggingFrame(view.bounds, contents: nil)
            return item
        }
        view.beginDraggingSession(with: items, event: event(.leftMouseDragged, at: .zero, in: window.windowNumber), source: self)
        let point = NSPoint(x: target.x, y: NSScreen.screens[0].frame.height - target.y)
        // Until it has ended, the drag can take more than one event to notice that the button is up.
        for step in 0...100 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + Double(step) * 0.1) { [self] in
                guard operation == nil else { return }
                CGWarpMouseCursorPosition(target)
                NSApp.postEvent(event(step < 10 ? .leftMouseDragged : .leftMouseUp, at: point, in: 0), atStart: false)
            }
        }
    }

    private func event(_ type: NSEvent.EventType, at point: NSPoint, in window: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        self.operation = operation
        stop()
    }

    /// `run` returns only after another event.
    private func stop() {
        NSApp.stop(nil)
        NSApp.postEvent(.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                    context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: false)
    }
}
