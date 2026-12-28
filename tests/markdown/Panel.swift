import AppKit
import os

extension FileHandle {
    private func recordRead() {
        var info = stat()
        precondition(fstat(fileDescriptor, &info) == 0)
        Panel.log.withLock { [number = info.st_ino] in $0.append(number) }
    }

    func tracedRead(upToCount count: Int) throws -> Data? {
        recordRead()
        return try read(upToCount: count)
    }

    func tracedReadToEnd() throws -> Data? {
        recordRead()
        return try readToEnd()
    }
}

@main @MainActor
enum Panel {
    /// The shelf reads originals off the main thread and waits for them.
    nonisolated static let log = OSAllocatedUnfairLock(initialState: [ino_t]())
    static var reads: [ino_t] {
        get { log.withLock { $0 } }
        set { log.withLock { $0 = newValue } }
    }

    static func main() throws {
        setlinebuf(stdout) // Keeps the finished checks in the log if a later one traps.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let id = Bundle.main.bundleIdentifier!
        precondition(id.hasPrefix("dev.keimvm.MarkdownSpike.") && NSHomeDirectory().contains("/Containers/\(id)/Data"))
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let fm = FileManager.default
        let token = UUID(uuidString: CommandLine.arguments[2])!.uuidString
        let root = fm.temporaryDirectory.appendingPathComponent("Markdown-" + token)
        let board = NSPasteboard(name: .init("Markdown." + token))
        let code = "<pre>\n```\n</pre>\n"
        let files = (0..<98).map { root.appendingPathComponent("sample\($0).html") }
        if CommandLine.arguments[1] == "seed" {
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            for (index, file) in files.enumerated() {
                try Data((index == 0 ? code : "UNSELECTED").utf8).write(to: file)
            }
            board.clearContents()
            precondition(board.writeObjects(files as [NSURL]))
            return
        }
        defer { board.releaseGlobally() }
        let controller = ShelfController(storage: TemporaryStorage(root: root.appendingPathComponent("generated")), clipboard: { board })
        let shelf = controller.current.shelf
        controller.show(near: CGPoint(x: 160, y: 460))
        controller.open()
        let panel = controller.viewController!
        let view = panel.view
        let drop = view.subviews.compactMap { $0 as? ShelfDropView }.first!

        let quote = "行頭から引用\r\n\r\n末尾に絵文字 🐈\n"
        let source = "https://example.org/source?a=1&b=2"
        precondition(drop.onDrop!(board) && shelf.items.map(\.name) == files.map(\.lastPathComponent))
        for (value, type) in [(quote, NSPasteboard.PasteboardType.string), (source, .URL)] {
            board.clearContents()
            precondition(board.setString(value, forType: type) && drop.onDrop!(board))
        }
        view.layoutSubtreeIfNeeded()
        precondition(controller.isVisible && shelf.items.count == 100 && reads.isEmpty)
        let indices = [98, 99, 0]
        let ids = indices.map { shelf.items[$0].id }
        func check(_ name: String) -> (body: String, reads: [ino_t]) {
            reads.removeAll()
            let preview = try! TextProduct.make(shelf.refreshedInOrder(ids))
            precondition(preview.count == ids.count && preview.omitted.isEmpty)
            let expected = indices.map { index in
                var info = stat()
                precondition(lstat(shelf.items[index].url.path, &info) == 0)
                return info.st_ino
            }
            let outside = reads.filter { !expected.contains($0) }
            print("items=\(shelf.items.count) selected=\(ids.count) reads=\(reads.count) outside=\(outside.count) name=\(name)")
            precondition(Set(expected).count == ids.count && reads == expected)
            let body = preview.body(.markdown)
            guard let q = body.range(of: quote), let s = body.range(of: source),
                  let f = body.range(of: name), let c = body.range(of: code) else {
                fatalError("Missing material")
            }
            precondition(q.upperBound <= s.lowerBound && s.upperBound <= f.lowerBound && f.upperBound <= c.lowerBound)
            precondition(!body.contains("UNSELECTED") && !body.contains("REPLACEMENT"))
            print(body)
            return (body, expected)
        }
        _ = check("sample0.html")
        let moved = root.appendingPathComponent("renamed.html")
        try fm.moveItem(at: files[0], to: moved)
        try Data("REPLACEMENT".utf8).write(to: files[0])
        let expected = check("renamed.html")
        checkSelection(in: panel, ids: ids, expected: expected)
        // An async main would exit with status 0 here if an event stopped the main run loop.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        precondition(controller.isVisible && view.window?.isKeyWindow == false)
        precondition(front != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        controller.current.clear()
        let original = try Data(contentsOf: moved)
        let replacement = try Data(contentsOf: files[0])
        precondition(original == Data(code.utf8) && replacement == Data("REPLACEMENT".utf8))
        try fm.removeItem(at: root)
        print("PASS originals unchanged, non-key panel, same frontmost app")
    }

    static func checkSelection(in panel: ShelfViewController, ids: [ShelfItem.ID], expected: (body: String, reads: [ino_t])) {
        let view = panel.view
        reads.removeAll()
        let grid = descendants(view).compactMap { $0 as? NSCollectionView }.first!
        // An ordinary click starts keyboard input. Command-click keeps it in the frontmost app (P2).
        precondition(view.window?.isKeyWindow == false)
        // Picking the first file again puts it at the end.
        for index in [98, 0, 99, 0, 0] {
            let path = IndexPath(item: index, section: 0)
            grid.scrollToItems(at: [path], scrollPosition: .centeredHorizontally)
            view.layoutSubtreeIfNeeded()
            let cell = grid.item(at: path)!.view
            let location = cell.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil)
            func click(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: location, modifierFlags: .command,
                                  timestamp: 0, windowNumber: view.window!.windowNumber, context: nil,
                                  eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            cell.mouseDown(with: click(.leftMouseDown))
            cell.mouseUp(with: click(.leftMouseUp))
            precondition(view.window?.isKeyWindow == false)
        }
        precondition(panel.selectedIDs == ids && reads.isEmpty, "Selecting should not read the files")
        let generate = descendants(view).compactMap { $0 as? NSButton }.first { $0.title == "テキストにする" }!
        generate.performClick(nil)
        let limit = Date(timeIntervalSinceNow: 5)
        while panel.cat.workbench.task != nil && Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        descendants(view).compactMap { $0 as? NSButton }.first { $0.title == "Markdown" }!.performClick(nil)
        let preview = descendants(view).compactMap { $0 as? NSTextView }.first!
        precondition(preview.string.utf8.elementsEqual(expected.body.utf8) && reads == expected.reads)
        print("PASS selection reads=0, preview reads=\(reads.count) in selection order")
    }

    static func descendants(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants($0) }
    }
}
