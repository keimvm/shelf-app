import AppKit
import CryptoKit
import os

/// Drives the shelf inside the app that run.py builds, and prints one JSON object per line.
///
/// Every action goes through the same callbacks and events as the user's, except that the pasteboard is
/// a private one and a drag stops where AppKit would start its session. Results are checked outside the
/// measured time.
@MainActor
final class Measurement {
    private struct Sample: Decodable {
        let name, sha256: String
    }

    private let controller: ShelfController
    private let prefix: String
    private let samples: [String: [Sample]]
    private let point: CGPoint
    private let archives = Archives()
    private var shelf: Shelf { controller.current.shelf }
    private var viewController: ShelfViewController { controller.viewController! }
    private var view: NSView { viewController.view }
    private var window: NSWindow { view.window! }
    private var strip: CardStrip { descendants(CardStrip.self)[0] }
    private var cat: PocketView { viewController.pocket }
    /// prepare.py rewrites the path for older revisions.
    private var zipTask: Task<Void, Never>? { viewController.cat.workbench.task }

    /// Called by the app once the shelf exists. Timing can cover the usual operations or just the large sets.
    static func start(_ mode: String, _ controller: ShelfController) {
        setlinebuf(stdout)
        let measurement = Measurement(controller)
        after(2) { measurement.run(mode.split(separator: " ").map(String.init)) }
    }

    private static func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        // From a timer, nested run loops still serve the main queue. A block on that queue would hold it.
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
    }

    private init(_ controller: ShelfController) {
        self.controller = controller
        let environment = ProcessInfo.processInfo.environment
        prefix = environment["OKINEKO_BOARDS"]!
        samples = try! JSONDecoder().decode([String: [Sample]].self, from: Data(environment["OKINEKO_SAMPLES"]!.utf8))
        let screen = NSScreen.main!.visibleFrame
        point = CGPoint(x: screen.minX + 40, y: screen.midY)
    }

    private func run(_ mode: [String]) {
        controller.hidesWhenEmpty = false
        let screen = NSScreen.main!
        emit("screen", ["hz": Double(screen.maximumFramesPerSecond), "scale": screen.backingScaleFactor,
                        "width": screen.frame.width, "height": screen.frame.height,
                        "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0])
        switch mode[0] {
        case "timing", "many":
            let many = mode[0] == "many"
            if many {
                // These two measurements end in the app and never wait for the display link.
                controller.motion.reducesMotion = { true }
                show()
            }
            for run in 0...Int(mode[1])! {
                autoreleasepool { measureOnce(run, many: many) }
                if !many { emit("hidden", memory().merging(["run": Double(run)]) { $1 }) }
            }
            NSApp.terminate(nil)
        case "idle":
            show()
            drop("files100")
            wait(seconds: 2)
            if mode[1] == "hidden" { controller.hide() }
            wait(seconds: 2)
            emit("ready", memory())
        case "soak":
            soak(until: Date(timeIntervalSinceNow: Double(mode[1])!), pause: Double(mode[2])!)
        default: fatalError("Unknown mode")
        }
    }

    // MARK: Timing

    /// Run 0 is the first time in this process.
    private func measureOnce(_ run: Int, many: Bool) {
        let run = ["run": Double(run)]
        // AppKit empties the autorelease pool after every event. Here all of them happen in one.
        func record(_ name: String, _ work: @autoclosure () -> [String: Double]) {
            let values = autoreleasepool(invoking: work)
            wait(seconds: 0.1)
            emit(name, run.merging(values) { $1 }.merging(memory()) { $1 })
        }

        if many {
            for count in [100, 300] {
                let names = (0..<count).map { "\($0).txt" }
                record("receive \(count)", receive(names))
                clear()
                controller.finishRemoval()
                record("hover \(count)", hover(names))
            }
            return
        }

        // record() waits 100 ms. Keep the first display link running through the animation.
        let showing = showByShaking()
        let shown = showing.log.measure(for: PanelMotion.openingTime)
        record("show", showing.timing)
        record("show frames", shown)
        wait(seconds: 0.3)
        controller.open()
        record("open frames", FrameLog(window).measure(for: PanelMotion.openingTime))
        wait(seconds: 0.3)

        record("add 1", drop("files1"))
        let again = board("files1")
        record("add 1 to 1 (duplicate)", ["ms": time { precondition(dropView.onDrop!(again)); commit() }])
        precondition(shelf.items.count == 1)
        clear()
        record("add 10", drop("files10"))
        clear()
        record("add 100", drop("files100"))
        record("scroll 100", scroll())
        record("take 1 of 100", take(from: card(0), expecting: 0..<1))
        controller.fold()
        wait(seconds: 0.3)
        record("take 100 of 100", take(from: cat.papers, expecting: 0..<100))
        controller.open()
        wait(seconds: 0.4)
        record("add 1 to 100", drop("files1"))
        record("remove 101", removeAll())
        precondition(shelf.items.isEmpty)

        record("add long text", drop("text"))
        toggle(0)
        record("preview long text", ["ms": time { press("テキストにする"); wait { self.zipTask == nil }; commit() }])
        let text = descendants(NSTextView.self)[0].string
        precondition(hash(Data(text.utf8)) == samples["text"]![0].sha256)
        press("キャンセル")
        clear()

        record("cover movie", cover("movie", red: 1, blue: 0))
        clear()
        record("cover pdf", cover("pdf", red: 0, blue: 1))
        clear()

        _ = pictures { drop("photos") }
        let photo = board("photo")
        record("add 1 to 20 photos", pictures { precondition(dropView.onDrop!(photo)) })
        check(shelf.items, samples["photos"]! + samples["photo"]!)
        controller.remove([shelf.items[20].id])
        _ = pictures {}
        record("undo 1 of 21 photos", pictures { controller.undoRemoval() })
        precondition(shelf.items.count == 21)
        clear()

        for (name, board) in [("zip 100", "files100"), ("zip 60 MiB", "large")] {
            drop(board)
            press("全選択")
            record(name, makeZIP(board))
            press("戻る")
            if board == "large" { record("cancel zip", cancelZIP()) }
            clear()
        }
        drop("movie")
        record("remove while loading", ["ms": time { controller.clear(); commit() }])
        wait(seconds: 0.2)
        precondition(shelf.items.isEmpty)

        controller.hide()
        record("close frames", FrameLog(window).measure(for: PanelMotion.closingTime))
        wait(seconds: 0.3)
        precondition(!controller.isVisible && !window.isVisible)
    }

    /// Separate the synchronous change (including the collection reload) from the final display flush.
    private func removeAll() -> [String: Double] {
        let start = CACurrentMediaTime()
        controller.clear()
        let cleared = CACurrentMediaTime()
        commit()
        let end = CACurrentMediaTime()
        return ["ms": (end - start) * 1000, "clear": (cleared - start) * 1000, "display": (end - cleared) * 1000]
    }

    /// From the sample that completes the shake until the first animated frame is due on the display.
    private func showByShaking() -> (timing: [String: Double], log: FrameLog) {
        var changes = 0
        let monitor = GlobalDragMonitor(sensitivity: { .standard }, dragChangeCount: { changes })
        monitor.isOverShelf = { [controller] in controller.contains($0) }
        monitor.onShake = { [controller] in controller.show(near: $0) }
        monitor.handle(.down, at: point, time: 0, inThisApp: false)
        changes += 1
        for step in 0..<5 {
            monitor.handle(.dragged, at: CGPoint(x: point.x + CGFloat(step % 2) * 60, y: point.y),
                           time: Double(step) * 0.05, inThisApp: false)
        }
        precondition(!controller.isVisible)
        let start = CACurrentMediaTime()
        monitor.handle(.dragged, at: CGPoint(x: point.x + 60, y: point.y), time: 0.25, inThisApp: false)
        commit()
        let returned = CACurrentMediaTime()
        precondition(controller.isVisible && cat.window!.isVisible)
        let log = FrameLog(cat.window!)
        wait { !log.frames.isEmpty }
        return (["ms": (log.frames[0].target - start) * 1000, "call": (returned - start) * 1000], log)
    }

    private func show() {
        controller.show(near: point)
        controller.open()
        wait(seconds: 0.6)
    }

    private var dropView: ShelfDropView { descendants(ShelfDropView.self)[0] }

    /// Every drag fills its pasteboard anew. AppKit starts access to a file only once for the same contents (verification.md §64).
    private func board(_ name: String) -> NSPasteboard {
        let board = NSPasteboard(name: .init(prefix + name))
        board.clearContents()
        wait { board.pasteboardItems?.count == self.samples[name]!.count }
        return board
    }

    /// From the drop until the new cards are committed to the display.
    @discardableResult
    private func drop(_ name: String) -> [String: Double] {
        let before = shelf.items.count
        let board = board(name)
        let ms = autoreleasepool {
            time {
                precondition(dropView.onDrop!(board))
                commit()
            }
        }
        check(Array(shelf.items[before...]), samples[name]!)
        return ["ms": ms]
    }

    private func check(_ items: [ShelfItem], _ expected: [Sample]) {
        precondition(items.count == expected.count)
        for (item, sample) in zip(items, expected) {
            if case .file = item { precondition(item.name == sample.name) }
            autoreleasepool { precondition(hash(try! Data(contentsOf: item.url)) == sample.sha256) }
        }
    }

    private func receive(_ names: [String]) -> [String: Double] {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let receivers = names.map { DeferredPromiseReceiver(names: [$0]) }
        let reader = controller.current.reader
        let request = withPromisedFiles(receivers, on: board) {
            time { precondition(dropView.onDrop!(board)) }
        }
        precondition(reader.pendingFileCount == names.count)

        // Keep the sender's writing time out of both builds. All deliveries are ready in one turn.
        let urls = zip(receivers, names).map { receiver, name in
            let url = receiver.folder!.appendingPathComponent(name)
            try! Data(name.utf8).write(to: url)
            return url
        }
        var changes = 0
        let previous = shelf.onChange
        shelf.onChange = { changes += 1; previous?() }
        defer { shelf.onChange = previous }
        // Deliver in reverse so that request order cannot be mistaken for arrival order.
        let delivery = throughLayout({ receivers.reversed().forEach { $0.deliverNext() } },
                                     until: { reader.pendingFileCount == 0 })
        precondition(strip.count == names.count && shelf.items.map(\.url).elementsEqual(urls.reversed()))
        precondition(!strip.cards.visibleItems().isEmpty)
        for item in shelf.items { precondition(try! Data(contentsOf: item.url) == Data(item.name.utf8)) }
        return ["ms": request + delivery.ms, "request": request, "changes": Double(changes),
                "stall": max(request, delivery.stall), "loopStall": delivery.loopStall]
    }

    /// Include both the synchronous part of an operation and any later work that applies its results.
    private func throughLayout(_ action: () -> Void, until done: () -> Bool) -> (ms: Double, stall: Double, loopStall: Double) {
        let start = CACurrentMediaTime()
        let call = time(action)
        let synchronous = done()
        let loopStall = wait(until: done)
        let layout = time { view.layoutSubtreeIfNeeded() }
        let ms = (CACurrentMediaTime() - start) * 1000
        return (ms, synchronous ? ms : max(call, loopStall, layout), loopStall)
    }

    private func enterEvent(_ number: Int) -> NSEvent {
        NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                               windowNumber: number, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    }

    /// Measure one pass with no changes. Check a rename separately so the redraw never enters that time.
    private func hover(_ names: [String]) -> [String: Double] {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try! FileManager.default.removeItem(at: folder) }
        let urls = names.map { folder.appendingPathComponent($0) }
        for url in urls { try! Data(url.lastPathComponent.utf8).write(to: url) }
        shelf.append(urls.map { .file(FileReference(unchecked: $0)) })
        wait { shelf.items.allSatisfy(\.isAvailable) }
        commit()
        wait(seconds: 0.1)
        precondition(strip.count == names.count)
        let event = enterEvent(window.windowNumber)
        let last = shelf.items.last!
        let ms = time { viewController.mouseEntered(with: event) }
        // A lookup on the same disk runs after the first pass, including when it was asynchronous.
        precondition(shelf.refreshedItem(id: last.id)?.isAvailable == true)
        wait(seconds: 0.01)
        let renamed = folder.appendingPathComponent("renamed.txt")
        try! FileManager.default.moveItem(at: urls.last!, to: renamed)
        let update = throughLayout({ viewController.mouseEntered(with: event) },
                                   until: { shelf.items.last?.name == renamed.lastPathComponent })
        let card = strip.cards.item(at: IndexPath(item: names.count - 1, section: 0))
        precondition(card?.textField?.stringValue.replacingOccurrences(of: "\n", with: "") == renamed.lastPathComponent)
        precondition(shelf.items.last?.id == last.id && shelf.items.allSatisfy(\.isAvailable))
        precondition(try! Data(contentsOf: shelf.items.last!.url) == Data(names.last!.utf8))
        clear()
        controller.finishRemoval()
        return ["ms": ms, "rename": update.ms, "stall": update.stall, "loopStall": update.loopStall]
    }

    /// From the pointer entering the shelf until AppKit would start the drag. The drag is then cancelled.
    private func take(from origin: ShelfDragOriginView, expecting range: Range<Int>) -> [String: Double] {
        var started: (time: CFTimeInterval, items: [NSDraggingItem], source: ShelfDragSource)?
        viewController.startDragging = { _, items, _, source in started = (CACurrentMediaTime(), items, source) }
        let ids = shelf.items.map(\.id)
        let number = origin.window!.windowNumber
        let enter = enterEvent(number)
        let center = origin.convert(NSPoint(x: origin.bounds.midX, y: origin.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, dx: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: center.x + dx, y: center.y), modifierFlags: [], timestamp: 0,
                               windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let down = mouse(.leftMouseDown, dx: 0), dragged = mouse(.leftMouseDragged, dx: 4)
        let start = CACurrentMediaTime()
        viewController.mouseEntered(with: enter)
        origin.mouseDown(with: down)
        origin.mouseDragged(with: dragged)
        let drag = started!
        precondition(drag.items.count == range.count)
        for (item, sample) in zip(drag.items, samples["files100"]![range]) {
            let url = item.item as! URL
            precondition(url.lastPathComponent == sample.name && hash(try! Data(contentsOf: url)) == sample.sha256)
        }
        drag.source.end([])
        precondition(shelf.items.map(\.id) == ids)
        return ["ms": (drag.time - start) * 1000]
    }

    /// From the drop until the card shows a frame of the movie or the first page.
    private func cover(_ name: String, red: CGFloat, blue: CGFloat) -> [String: Double] {
        let start = CACurrentMediaTime()
        let ms = drop(name)["ms"]!
        let cell = strip.cards.item(at: IndexPath(item: 0, section: 0)) as! ShelfItemView
        let stall = wait { cell.paper.picture != nil }
        commit()
        let end = CACurrentMediaTime()
        let image = NSBitmapImageRep(cgImage: cell.paper.picture!)
        let color = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        precondition(abs(color.redComponent - red) < 0.15 && abs(color.blueComponent - blue) < 0.15 && color.greenComponent < 0.2)
        return ["ms": (end - start) * 1000, "stall": max(ms, stall)]
    }

    /// From a change until all the cards and the papers of the cat show their pictures.
    private func pictures(after change: () -> Void) -> [String: Double] {
        let start = CACurrentMediaTime()
        autoreleasepool {
            change()
            commit()
        }
        let changed = CACurrentMediaTime()
        let stall = wait {
            let cards = strip.cards.visibleItems().compactMap { ($0 as? ShelfItemView)?.paper }
            let papers = cat.papers.subviews.compactMap { ($0 as? ShelfCardPreview)?.paper }
            return (cards + papers).allSatisfy { $0.picture != nil }
        }
        commit()
        return ["ms": (CACurrentMediaTime() - start) * 1000, "stall": max((changed - start) * 1000, stall)]
    }

    /// From pressing the button until the result is shown.
    private func makeZIP(_ name: String) -> [String: Double] {
        archives.reset()
        viewController.makeArchive = { [archives] in try archives.make($0) }
        let start = CACurrentMediaTime()
        press("ZIP にまとめる")
        let action = CACurrentMediaTime()
        commit()
        let pressed = CACurrentMediaTime()
        let stall = wait { self.zipTask == nil }
        let completed = CACurrentMediaTime()
        commit()
        let end = CACurrentMediaTime()
        precondition(buttons.contains { $0.title == "中身" })
        guard case .success(let archive)? = archives.result else { fatalError("No archive") }
        check(archive, samples[name]!)
        return ["ms": (end - start) * 1000, "stall": max((pressed - start) * 1000, stall),
                "action": (action - start) * 1000, "progressDisplay": (pressed - action) * 1000,
                "wait": (completed - pressed) * 1000, "loopStall": stall, "resultDisplay": (end - completed) * 1000]
    }

    private func check(_ archive: ZIPArchive, _ expected: [Sample]) {
        precondition(archive.names == expected.map(\.name))
        let folder = FileManager.default.temporaryDirectory.appending(path: "Measurement-" + UUID().uuidString)
        defer { try! FileManager.default.removeItem(at: folder) }
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! archive.data.write(to: folder.appending(path: "a.zip"))
        let ditto = try! Process.run(URL(filePath: "/usr/bin/ditto"),
                                     arguments: ["-xk", folder.path + "/a.zip", folder.path + "/a"])
        ditto.waitUntilExit()
        precondition(ditto.terminationStatus == 0)
        for sample in expected {
            precondition(hash(try! Data(contentsOf: folder.appending(path: "a/" + sample.name))) == sample.sha256)
        }
    }

    /// `ms` is until the tools are usable again, `stop` until the work behind them ends.
    private func cancelZIP() -> [String: Double] {
        archives.reset()
        // An archive can be finished before the button is pressed, so another one follows until the cancel.
        viewController.makeArchive = { [archives] in try archives.make($0, untilCancelled: true) }
        let ids = viewController.selectedIDs
        press("ZIP にまとめる")
        commit()
        wait { self.archives.isRunning }
        let start = CACurrentMediaTime()
        press("キャンセル")
        commit()
        let ms = (CACurrentMediaTime() - start) * 1000
        wait { self.archives.result != nil }
        let stop = (CACurrentMediaTime() - start) * 1000
        guard case .failure(let error)? = archives.result, error is CancellationError else { fatalError("Not cancelled") }
        precondition(viewController.selectedIDs == ids && shelf.items.count == ids.count && zipTask == nil)
        precondition(buttons.contains { $0.title == "ZIP にまとめる" } && !buttons.contains { $0.title == "中身" })
        return ["ms": ms, "stop": stop]
    }

    // MARK: Frames

    /// Moves across the cards at 4,000 pt a second, about twenty new cards each second.
    private func scroll() -> [String: Double] {
        let clip = strip.contentView
        let end = strip.cards.bounds.width - clip.bounds.width
        clip.scroll(to: .zero)
        commit()
        wait(seconds: 0.3)
        let start = CACurrentMediaTime()
        let log = FrameLog(window) { [strip] in
            clip.scroll(to: NSPoint(x: min(end, (CACurrentMediaTime() - start) * 4000), y: 0))
            strip.reflectScrolledClipView(clip)
        }
        let result = log.measure(for: 3)
        clip.scroll(to: .zero)
        strip.reflectScrolledClipView(clip)
        commit()
        wait(seconds: 0.3)
        return result
    }

    // MARK: Soak

    /// Repeats an ordinary session: collect, look, make a ZIP, hand out, empty and hide.
    private func soak(until end: Date, pause: TimeInterval, completed: Int = 0) {
        guard Date() < end else {
            Self.after(35) { // Past the time to undo the last removal.
                self.emit("end", self.memory().merging(["cycle": Double(completed)]) { $1 })
                NSApp.terminate(nil)
            }
            return
        }
        let milliseconds = autoreleasepool {
            let start = CACurrentMediaTime()
            showByShaking().log.stop()
            wait(seconds: 0.5)
            controller.open()
            wait(seconds: 0.4)
            drop("files10")
            scrollToEnds()
            drop("text")
            toggle(shelf.items.count - 1)
            press("テキストにする")
            wait { self.zipTask == nil }
            commit()
            press("キャンセル")
            clear()
            _ = cover("movie", red: 1, blue: 0)
            clear()
            _ = cover("pdf", red: 0, blue: 1)
            drop("files10")
            press("全選択")
            press("ZIP にまとめる")
            wait { self.zipTask == nil }
            commit()
            press("戻る")
            var source: ShelfDragSource?
            viewController.startDragging = { source = $3 }
            cat.papers.onDragOut!(NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: cat.window!.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: 1)!)
            source!.end(.copy)
            precondition(shelf.items.isEmpty)
            controller.hide()
            wait(seconds: 0.5)
            return (CACurrentMediaTime() - start) * 1000
        }
        let cycle = completed + 1
        emit("cycle", memory().merging(["cycle": Double(cycle), "ms": milliseconds]) { $1 })
        // Let AppKit drain window events between cycles. Nested run loops alone leave them queued.
        Self.after(max(0.01, pause)) {
            self.soak(until: end, pause: pause, completed: cycle)
        }
    }

    private func scrollToEnds() {
        let clip = strip.contentView
        for x in [0, strip.cards.bounds.width - clip.bounds.width] {
            clip.scroll(to: NSPoint(x: x, y: 0))
            strip.reflectScrolledClipView(clip)
            commit()
            wait(seconds: 0.1)
        }
    }

    // MARK: Helpers

    private func clear() {
        autoreleasepool {
            controller.clear()
            commit()
        }
        wait(seconds: 0.1)
    }

    private func card(_ index: Int) -> ShelfDragOriginView {
        strip.cards.item(at: IndexPath(item: index, section: 0))!.view as! ShelfDragOriginView
    }

    /// Adds to the selection as ⌘-click does. A plain click would take keyboard input from the user's app.
    private func toggle(_ index: Int) { card(index).onClick!(.toggle) }

    private var buttons: [NSButton] { descendants(NSButton.self) }

    private func press(_ title: String) {
        let button = (buttons.first { $0.title == title }
                      ?? buttons.first { title == "テキストにする" && $0.title == "本文を確認" })!
        precondition(button.isEnabled)
        // performClick(_:) would add the time for which it shows the button pressed.
        autoreleasepool { precondition(button.sendAction(button.action, to: button.target)) }
    }

    private func descendants<View: NSView>(_ type: View.Type) -> [View] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(view).compactMap { $0 as? View }
    }

    private func commit() {
        window.displayIfNeeded()
        CATransaction.flush()
    }

    private func time(_ work: () -> Void) -> Double {
        let start = CACurrentMediaTime()
        work()
        return (CACurrentMediaTime() - start) * 1000
    }

    private func wait(seconds: TimeInterval) {
        autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
    }

    /// Returns the longest time in milliseconds for which the main thread did not come back to its run loop.
    @discardableResult
    private func wait(until condition: () -> Bool) -> Double {
        let deadline = CACurrentMediaTime() + 30
        var stall = 0.0
        while !condition() {
            precondition(CACurrentMediaTime() < deadline, "Timed out")
            autoreleasepool {
                stall = max(stall, time { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001)) } - 1)
            }
        }
        return stall
    }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// In MiB. `footprint` is what Activity Monitor shows. It still counts what was freed until the system
    /// takes it back, so only `heap`, the part in use, tells whether something was kept.
    private func memory() -> [String: Double] {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        var heap = malloc_statistics_t()
        malloc_zone_statistics(nil, &heap)
        return ["footprint": Double(info.phys_footprint) / 1_048_576, "heap": Double(heap.size_in_use) / 1_048_576]
    }

    private func emit(_ name: String, _ values: [String: Double]) {
        let fields = values.sorted { $0.key < $1.key }.map { "\"\($0.key)\": \($0.value)" }
        print("{" + (["\"op\": \"\(name)\""] + fields).joined(separator: ", ") + "}")
    }
}

/// Records what each callback of the display link was for.
@MainActor
private final class FrameLog: NSObject {
    private(set) var frames: [(target: CFTimeInterval, work: CFTimeInterval)] = []
    private var link: CADisplayLink?
    private let step: () -> Void

    init(_ window: NSWindow, step: @escaping () -> Void = {}) {
        self.step = step
        super.init()
        link = window.displayLink(target: self, selector: #selector(tick))
        link!.add(to: .main, forMode: .common)
    }

    func stop() { link?.invalidate() }

    func measure(for duration: TimeInterval) -> [String: Double] {
        let end = Date(timeIntervalSinceNow: duration)
        autoreleasepool { RunLoop.main.run(until: end) }
        stop()
        precondition(frames.count >= 2, "Too few display updates to measure the frame rate")
        let gaps = zip(frames.dropFirst(), frames).map { ($0.target - $1.target) * 1000 }
        let total = gaps.reduce(0, +)
        return ["fps": Double(gaps.count) / total * 1000, "ms": gaps.max()!, "frames": Double(gaps.count),
                "late": Double(gaps.count { $0 > 1000 / 60 * 1.1 }), "work": frames.map(\.work).max()! * 1000]
    }

    @objc private func tick(_ link: CADisplayLink) {
        let start = CACurrentMediaTime()
        step()
        frames.append((link.targetTimestamp, CACurrentMediaTime() - start))
    }
}

/// Keeps the last archive, or why it was not made, from the background task.
private final class Archives: Sendable {
    private let state = OSAllocatedUnfairLock<(running: Bool, result: Result<ZIPArchive, Error>?)>(initialState: (false, nil))
    var isRunning: Bool { state.withLock { $0.running } }
    var result: Result<ZIPArchive, Error>? { state.withLock { $0.result } }

    func reset() { state.withLock { $0 = (false, nil) } }

    func make(_ items: [ShelfItem], untilCancelled: Bool = false) throws -> ZIPArchive {
        state.withLock { $0.running = true }
        let result = Result {
            while untilCancelled { _ = try ZIPArchive.make(items) }
            return try ZIPArchive.make(items)
        }
        state.withLock { $0.result = result }
        return try result.get()
    }
}

extension CardPaper {
    /// What the card shows of an image, a movie or a PDF.
    var picture: CGImage? {
        switch cover {
        case .image(let image), .video(let image), .pdf(let image): image
        default: nil
        }
    }
}
