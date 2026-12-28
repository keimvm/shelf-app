import AppKit
import os

/// Added by run.py to a copy of the product. Lets it save, receive and hand out once with success and then with each
/// failure. Every name, text, link and error holds `mark`, and every coordinate ends in the same digits.
@MainActor
enum Trial {
    static let coordinate = CGVector(dx: 0.15625, dy: 0.28125)
    /// Stands in for the drag pasteboard, so that the drags of the user do not count.
    static var dragChanges = 0

    private static let environment = ProcessInfo.processInfo.environment
    private static let mark = environment["OKINEKO_MARK"]!
    private static let volume = URL(fileURLWithPath: environment["OKINEKO_VOLUME"]!, isDirectory: true)
    private static let files = FileManager.default
    private static let steps = Logger(subsystem: "OkinekoTrial", category: "step")

    static func start(_ controller: ShelfController, _ monitor: GlobalDragMonitor) {
        setlinebuf(stdout)
        Task {
            do {
                try await run(controller, monitor)
                print("done")
                _ = readLine()
                // The next launch finds a file in the place of its folder.
                let folder = files.temporaryDirectory.appendingPathComponent("Okineko")
                if files.fileExists(atPath: folder.path) {
                    try files.moveItem(at: folder, to: folder.appendingPathExtension("old"))
                    try Data().write(to: folder)
                }
            } catch {
                print("FAIL \(error)")
            }
            NSApp.terminate(nil)
        }
    }

    private static func run(_ controller: ShelfController, _ monitor: GlobalDragMonitor) async throws {
        await step("対照")
        let control = Logger(subsystem: "dev.keimvm.Shelf", category: "control")
        control.error("public \(word("public"), privacy: .public)")
        control.error("private \(word("private"))")

        await step("シェイク")
        let screen = NSScreen.screens[0].visibleFrame
        let point = CGPoint(x: screen.midX.rounded() + coordinate.dx, y: screen.midY.rounded() + coordinate.dy)
        monitor.handle(.down, at: point, time: 0, inThisApp: false)
        dragChanges += 1
        for turn in 1...8 {
            let x = point.x + (turn.isMultiple(of: 2) ? 0 : 80)
            monitor.handle(.dragged, at: CGPoint(x: x, y: point.y), time: Double(turn) * 0.05, inThisApp: false)
        }
        monitor.handle(.up, at: point, time: 0.5, inThisApp: false)

        await step("置く")
        let folder = volume.appendingPathComponent(word("folder"), isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        // None of these is what its extension says, so making a cover fails too.
        let originals = ["txt", "png", "pdf", "mp4"].map { folder.appendingPathComponent(word("original")).appendingPathExtension($0) }
        for url in originals { try Data(word("contents").utf8).write(to: url) }
        controller.show(near: point)
        try drop(on: controller) { $0.setString(text, forType: .string) }
        try drop(on: controller) { $0.writeObjects([link]) }
        try drop(on: controller) { $0.writeObjects(originals as [NSURL]) }
        let receiver = DeferredPromiseReceiver(names: [word("promise") + ".txt"])
        controller.current.reader.receivePromises([receiver]) { controller.current.shelf.append($0) }
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: controller.current.reader)

        await step("取り出す")
        var source: ShelfDragSource?
        controller.viewController!.startDragging = { source = $3 }
        controller.viewController!.pocket.papers.onDragOut!(NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        source!.end(.copy)

        await step("クイックルック")
        controller.show(near: point)
        controller.open()
        try drop(on: controller) { $0.writeObjects([originals[0] as NSURL]) }
        // The product opens it the same way, and then gives the shelf the keyboard.
        let preview = ShelfQuickLookPanel(item: controller.current.shelf.items.last!, near: controller.viewController!.view.window!)
        try await Task.sleep(for: .seconds(1))
        preview?.close()
        let page = folder.appendingPathComponent(word("page") + ".html")
        let html = #"<a href="https://example.invalid/\#(word("link"))">\#(word("body"))</a><img src="\#(word("picture")).png">"#
        try Data(html.utf8).write(to: page)
        let web = ShelfQuickLookPanel(item: .file(FileReference(url: page)), near: controller.viewController!.view.window!)
        try await Task.sleep(for: .seconds(2))
        web?.close()

        await step("原本がなくなる")
        try files.removeItem(at: originals[0])
        controller.current.shelf.refreshFiles()

        try await failToSave(near: point)
        try await failToHandOut(into: folder)
        await step("終わり")
    }

    private static func failToSave(near point: CGPoint) async throws {
        let parent = volume.appendingPathComponent(word("temporary"), isDirectory: true)
        let root = parent.appendingPathComponent("Items.noindex", isDirectory: true)
        let controller = ShelfController(storage: TemporaryStorage(root: root))
        let reader = controller.current.reader
        controller.show(near: point)
        /// Requests a file that the source has announced, and that goes into the shelf's folder.
        func request() -> DeferredPromiseReceiver {
            let receiver = DeferredPromiseReceiver(names: [word("promise") + ".txt"])
            reader.receivePromises([receiver]) { controller.current.shelf.append($0) }
            return receiver
        }

        await step("提供元のエラー")
        let cause = NSError(domain: word("cause"), code: 8, userInfo: [NSLocalizedDescriptionKey: word("description")])
        await request().deliver(to: reader, error: NSError(domain: word("domain"), code: 7, userInfo: [
            NSLocalizedDescriptionKey: word("description"), NSUnderlyingErrorKey: cause, word("key"): word("value"),
            NSURLErrorKey: URL(string: "https://\(word("host")).example/\(word("path"))")!]))

        await step("提供元の容量不足")
        var receiver = request()
        let part = receiver.folder!.appendingPathComponent(word("promise") + ".txt")
        files.createFile(atPath: part.path, contents: nil)
        let filler = try fill(leaving: 300_000)
        do {
            try FileHandle(forWritingTo: part).write(contentsOf: Data(count: 1_000_000))
        } catch {
            await receiver.deliver(to: reader, error: error)
        }

        await step("テキストの容量不足")
        try drop(on: controller, refused: true) { $0.setString(text + String(repeating: "x", count: 1_000_000), forType: .string) }
        try files.removeItem(at: filler)

        await step("ファイルが届かない")
        await request().deliver(to: reader)

        await step("受信先の外に届く")
        await request().deliver(volume.appendingPathComponent(word("elsewhere")), to: reader)

        await step("所有を記録できない")
        receiver = request()
        _ = try receiver.writeNextFile()
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        await receiver.deliver(to: reader)

        await step("保存先に書けない")
        try drop(on: controller, refused: true) { $0.setString(text, forType: .string) }
        try drop(on: controller, refused: true) { $0.writeObjects([link]) }
        _ = request()
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        controller.hide()

        await step("保存先を作れない")
        let blocked = volume.appendingPathComponent(word("blocked"))
        try Data().write(to: blocked)
        let other = ShelfController(storage: TemporaryStorage(root: blocked.appendingPathComponent("Items.noindex", isDirectory: true)))
        other.show(near: point)
        try drop(on: other, refused: true) { $0.setString(text, forType: .string) }
        other.hide()
    }

    private static func failToHandOut(into folder: URL) async throws {
        let transfers = ResultTransfers()
        let html = FileResult.html(text + String(repeating: "x", count: 1_000_000))
        func send(to url: URL) {
            let provider = transfers.offer(html).provider
            provider.delegate!.filePromiseProvider(provider, writePromiseTo: url) { _ in }
        }
        let target = folder.appendingPathComponent(html.name)
        await step("結果を渡す")
        send(to: target)
        await step("結果と同じ名前がある")
        send(to: target)
        try files.removeItem(at: target)
        await step("結果の渡し先に書けない")
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        send(to: target)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await step("結果の容量不足")
        let filler = try fill(leaving: 300_000)
        send(to: target)
        try files.removeItem(at: filler)
    }

    private static func word(_ place: String) -> String { "\(mark)-\(place)" }

    private static let text = "\(word("title"))\n\(word("body"))\n"

    private static var link: NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString("https://\(word("host")).example/\(word("path"))?\(word("query"))", forType: .URL)
        item.setString(word("page"), forType: InboundReader.urlNameType)
        return item
    }

    /// What is logged from here on belongs to `name`, once the threads of the step before are quiet.
    private static func step(_ name: String) async {
        try? await Task.sleep(for: .milliseconds(500))
        steps.error("\(name, privacy: .public)")
    }

    private struct Unexpected: Error {}

    private static func drop(on controller: ShelfController, refused: Bool = false, _ fill: (NSPasteboard) -> Void) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        fill(board)
        guard descendants(ShelfDropView.self, of: controller)[0].onDrop!(board) != refused else { throw Unexpected() }
    }

    private static func descendants<View: NSView>(_ type: View.Type, of controller: ShelfController) -> [View] {
        func search(_ view: NSView) -> [View] { [view as? View].compactMap { $0 } + view.subviews.flatMap(search) }
        return search(controller.viewController!.view)
    }

    /// Fills the volume up to `room` bytes. Deleting the returned file frees it again.
    private static func fill(leaving room: Int) throws -> URL {
        let size = try volume.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity!
        precondition(volume.path.hasPrefix("/Volumes/OkinekoLogs-") && size < 100_000_000, "Only a small test volume")
        let filler = volume.appendingPathComponent("filler")
        files.createFile(atPath: filler.path, contents: nil)
        let fd = open(filler.path, O_WRONLY)
        defer { close(fd) }
        var written = 0
        for length in [1 << 20, 1 << 12] {
            let block = [UInt8](repeating: 0xA5, count: length)
            while write(fd, block, length) == length { written += length }
        }
        ftruncate(fd, off_t(written - room))
        fsync(fd)
        return filler
    }
}
