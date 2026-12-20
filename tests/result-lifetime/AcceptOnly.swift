import AppKit

final class AcceptOnly: NSView {
    private var destination: URL?

    static func run(destination: URL? = nil) {
        let app = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 320, height: 100)
        let panel = ShelfPanel(contentRect: frame)
        panel.backgroundColor = .windowBackgroundColor
        panel.isOpaque = true
        let view = AcceptOnly(frame: frame)
        view.destination = destination
        let label = NSTextField(labelWithString: destination == nil
            ? "ここにドロップ（書き込み要求なし）" : "ここにドロップ（ファイルを受信）")
        label.setFrameOrigin(NSPoint(x: 30, y: 42))
        view.addSubview(label)
        view.registerForDraggedTypes(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        panel.contentView = view
        if destination != nil, let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.minX + 20, y: screen.maxY - 36))
        } else {
            panel.center()
        }
        panel.orderFrontRegardless()
        log("receiver=\(panel.frame)")
        withExtendedLifetime(panel) { app.run() }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let destination else {
            log("accepted without requesting a file")
            return true
        }
        guard let receivers = sender.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self]
        ) as? [NSFilePromiseReceiver], receivers.count == 1 else { return false }
        log("requesting file")
        receivers[0].receivePromisedFiles(atDestination: destination, options: [:], operationQueue: .main) { url, error in
            if let error { return log("FAIL \(error)") }
            log("received \(url.path)")
        }
        return true
    }
}
