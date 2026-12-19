import AppKit

final class AcceptOnly: NSView {
    static func run() {
        let app = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 320, height: 100)
        let panel = ShelfPanel(contentRect: frame)
        let view = AcceptOnly(frame: frame)
        let label = NSTextField(labelWithString: "ここにドロップ（書き込み要求なし）")
        label.setFrameOrigin(NSPoint(x: 30, y: 42))
        view.addSubview(label)
        view.registerForDraggedTypes(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        panel.contentView = view
        panel.center()
        panel.orderFrontRegardless()
        log("receiver=\(panel.frame)")
        withExtendedLifetime(panel) { app.run() }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        log("accepted without requesting a file")
        return true
    }
}
