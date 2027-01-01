import AppKit
import UniformTypeIdentifiers

/// Source.app and Receiver.app use the same executable. Their bundle IDs distinguish them.
@main @MainActor
enum Peer {
    private enum Role: String { case source = "Source", receiver = "Receiver" }

    static func main() {
        guard let name = Bundle.main.bundleIdentifier?.split(separator: ".").last, let role = Role(rawValue: String(name)) else {
            fatalError("ドラッグ元か受け取り先の Bundle ID が不正です")
        }
        if CommandLine.arguments.contains("--check-role") { return print(role.rawValue) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let peer = role == .receiver ? Window.receiver() : Window.source()
        withExtendedLifetime(peer) { app.run() }
    }
}

@MainActor
private enum Window {
    private static var backdrop: NSWindow?

    /// Covers the other apps, which would read a drag that passes over them, or come to the front.
    private static func cover() {
        let window = NSWindow(contentRect: NSScreen.screens[0].visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(NSWindow.Level.normal.rawValue + 1)
        window.backgroundColor = .darkGray
        window.orderFrontRegardless()
        backdrop = window
    }

    static func source() -> NSWindow {
        cover()
        let window = make("Okineko の検証 ドラッグ元", at: CGPoint(x: 20, y: 60), size: CGSize(width: 280, height: 240))
        for (index, sample) in Sample.allCases.enumerated() {
            place(Tile(sample), sample.rawValue, at: NSRect(x: 20 + index % 2 * 125, y: 130 - index / 2 * 70, width: 115, height: 60), in: window)
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            writeEvent("key", ["characters": $0.characters ?? ""])
            // Without a text field the key would beep.
            return nil
        }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) {
            writeEvent("click")
            return $0
        }
        let blank = NSRect(x: 0, y: 0, width: 280, height: 40)
        report("blank", blank, in: window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return window
    }

    static func receiver() -> NSWindow {
        let window = make("Okineko の検証 受け取り先", at: CGPoint(x: 20, y: 400), size: CGSize(width: 280, height: 240))
        place(Drop(), "drop", at: NSRect(x: 20, y: 120, width: 240, height: 90), in: window)
        // Nothing here takes a drop, unlike the desktop.
        report("nowhere", NSRect(x: 20, y: 10, width: 240, height: 90), in: window)
        window.orderFrontRegardless()
        // Hovering over the test receiver must not redirect the next key. Set this after
        // creating its only window, as .prohibited prevents opening new ones (§91).
        guard NSApp.setActivationPolicy(.prohibited) else { fatalError("受け取り先のアクティブ化を抑えられません") }
        return window
    }

    private static func make(_ title: String, at corner: CGPoint, size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title
        // Above the backdrop and below the shelf.
        window.level = NSWindow.Level(NSWindow.Level.normal.rawValue + 2)
        window.setFrameTopLeftPoint(NSPoint(x: corner.x, y: NSScreen.screens[0].frame.maxY - corner.y))
        return window
    }

    private static func place(_ view: NSView, _ name: String, at frame: NSRect, in window: NSWindow) {
        view.frame = frame
        window.contentView!.addSubview(view)
        report(name, frame, in: window)
    }

    /// In the coordinates of a CGEvent.
    private static func report(_ name: String, _ frame: NSRect, in window: NSWindow) {
        let rect = window.convertToScreen(frame)
        writeEvent("place", ["name": name, "x": rect.midX, "y": NSScreen.screens[0].frame.maxY - rect.midY])
    }
}

private enum Sample: String, CaseIterable {
    case file, text, lazy, promise

    var contents: Data { Data("Okineko \(rawValue)\n".utf8) }
}

@MainActor
private final class Tile: NSView, NSDraggingSource, NSPasteboardItemDataProvider, NSFilePromiseProviderDelegate {
    private let sample: Sample

    init(_ sample: Sample) {
        self.sample = sample
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
        bounds.fill()
        sample.rawValue.draw(at: NSPoint(x: 8, y: 20), withAttributes: [.foregroundColor: NSColor.labelColor])
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Esc can end the session while the button is still down. Further movement
    // belongs to the same press and must not start a second drag.
    private var canStartDrag = false
    override func mouseDown(with event: NSEvent) { canStartDrag = true }
    override func mouseUp(with event: NSEvent) { canStartDrag = false }

    override func mouseDragged(with event: NSEvent) {
        guard canStartDrag else { return }
        canStartDrag = false
        let writer: NSPasteboardWriting
        switch sample {
        case .file:
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Okineko-file.txt")
            try! sample.contents.write(to: url)
            writer = url as NSURL
        case .text: writer = String(decoding: sample.contents, as: UTF8.self) as NSString
        case .lazy:
            let item = NSPasteboardItem()
            item.setDataProvider(self, forTypes: [.string])
            writer = item
        case .promise: writer = NSFilePromiseProvider(fileType: UTType.plainText.identifier, delegate: self)
        }
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(NSRect(x: 0, y: 0, width: 40, height: 40), contents: NSImage(named: NSImage.multipleDocumentsName))
        writeEvent("began", ["sample": sample.rawValue])
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        writeEvent("ended", ["operation": Int(operation.rawValue)])
    }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        writeEvent("requested", ["type": type.rawValue])
        Thread.sleep(forTimeInterval: 1.5)
        item.setData(Data("Okineko lazy\n".utf8), forType: type)
        writeEvent("provided")
    }

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String { "Okineko-promise.txt" }

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        writeEvent("requested", ["type": "promise"])
        Thread.sleep(forTimeInterval: 8)
        completionHandler(Result { try Data("Okineko promise\n".utf8).write(to: url) }.failure)
    }

    nonisolated func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }
    nonisolated private static let queue = OperationQueue()
}

private extension Result {
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}

@MainActor
private final class Drop: NSView {
    init() {
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL, .string])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemGreen.withAlphaComponent(0.3).setFill()
        bounds.fill()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let data = files.first.flatMap { try? Data(contentsOf: $0) } ?? board.data(forType: .string)
        writeEvent("received", ["contents": data?.base64EncodedString() ?? "nil"])
        return true
    }
}
