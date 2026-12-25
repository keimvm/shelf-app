import AppKit

/// Runs the product's shelf in its own sandbox and works its cards with mouse events. Commands come from run.py.
@main @MainActor
enum Probe {
    static var controller: ShelfController!
    static var outgoing: NSPasteboard!
    static var source: ShelfDragSource?
    static var opened: [String] = []
    /// Closed while run.py changes the files between the press of the ZIP button and the reading.
    nonisolated static let gate = Gate()

    static var viewController: ShelfViewController { controller.viewController! }
    static var shelf: Shelf { controller.current.shelf }

    static func main() {
        setlinebuf(stdout)
        let id = Bundle.main.bundleIdentifier!
        precondition(id.hasPrefix("dev.keimvm.OriginalsTrial.") && NSHomeDirectory().contains("/Containers/\(id)/Data"))
        // A shell can turn off downloads from iCloud for its children. An app opened from Finder has them on.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_ON)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        outgoing = NSPasteboard(name: .init(id + ".out"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        controller = ShelfController(storage: TemporaryStorage(root: root))
        controller.hidesWhenEmpty = false
        controller.layout = ShelfLayout(columns: 6, cardSize: .tiny)
        // Keep the shelf out of the way of whoever is using this Mac, on a screen that does not exist.
        let area = CGRect(x: -20_000, y: -20_000, width: 1920, height: 1080)
        controller.screens = { [ScreenArea(frame: area, visibleFrame: area)] }
        controller.motion.reducesMotion = { true }
        controller.show(near: area.center)
        controller.open()
        record(&viewController.openFile)
        viewController.startDragging = { _, items, _, source in
            self.source = source
            outgoing.clearContents()
            precondition(outgoing.writeObjects(items.map { $0.item as! NSPasteboardWriting }))
        }
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("last.zip")
        viewController.makeArchive = { items in
            gate.wait()
            let made = try ZIPArchive.make(items)
            try made.data.write(to: archive)
            return made
        }
        let watch = MainThreadWatch()
        Thread.detachNewThread {
            while let line = readLine() {
                DispatchQueue.main.async { run(line.components(separatedBy: "\t"), watch) }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        app.run()
    }

    /// Only the files of the `network` trial reach an app. Until §66 the shelf waited for the answer of `openFile`.
    static func record(_ openFile: inout (URL) -> Bool) {
        let open = openFile
        openFile = { opened.append($0.path); return $0.pathExtension == openedType ? open($0) : true }
    }

    static func record(_ openFile: inout (URL, @escaping @MainActor (Bool) -> Void) -> Void) {
        let open = openFile
        openFile = { url, finish in
            opened.append(url.path)
            if url.pathExtension == openedType { open(url, finish) } else { finish(true) }
        }
    }

    /// The type that run.py made for Opener.
    static let openedType = Bundle.main.object(forInfoDictionaryKey: "OpenedType") as! String

    static func run(_ words: [String], _ watch: MainThreadWatch) {
        let between = watch.longestStall()
        let start = ContinuousClock.now
        var reply: [String: Any] = [:]
        // An older shelf can have let go of a card that run.py still asks for.
        let onCard = ["click", "add", "open", "menu", "drag", "quicklook"].contains(words[0])
        switch onCard && cell(words[1]) == nil ? "state" : words[0] {
        case "drop":
            reply["accepted"] = drop.onDrop!(NSPasteboard(name: .init(words[1])))
        case "hover":
            viewController.mouseEntered(with: event(.mouseMoved, at: .zero))
        case "click", "add":
            // A click adds to the selection as well. Here it stands for picking this card alone.
            if words[0] == "click" { viewController.selectedIDs.forEach { viewController.select($0, command: true) } }
            let point = center(of: cell(words[1])!)
            let flags: NSEvent.ModifierFlags = words[0] == "add" ? .command : []
            cell(words[1])!.view.mouseDown(with: event(.leftMouseDown, at: point, flags))
            cell(words[1])!.view.mouseUp(with: event(.leftMouseUp, at: point, flags))
        case "open":
            opened = []
            cell(words[1])!.onOpen!(shelf.items[index(words[1])].id)
            reply["opened"] = opened
        case "menu":
            let menu = cell(words[1])!.view.menu(for: event(.rightMouseDown, at: center(of: cell(words[1])!)))
            reply["menu"] = menu!.items.map { ($0.isEnabled ? "" : "× ") + $0.title }
        case "drag", "dragall":
            source = nil
            outgoing.clearContents()
            let view = words[0] == "drag" ? cell(words[1])!.view : viewController.pocket.papers
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            // The papers belong to the folded shelf.
            if words[0] == "dragall" { controller.fold() }
            view.mouseDown(with: event(.leftMouseDown, at: point))
            view.mouseDragged(with: event(.leftMouseDragged, at: NSPoint(x: point.x + 9, y: point.y)))
            view.mouseUp(with: event(.leftMouseUp, at: point))
            if words[0] == "dragall" { controller.open() }
            reply["title"] = source?.announcement ?? ""
        case "end":
            source?.end(words[1] == "copy" ? .copy : [])
            source = nil
            // A delivery folds the shelf. Keep inspecting the cards after the drag.
            controller.open()
        case "press":
            let button = descendants(viewController.view).compactMap { $0 as? NSButton }.first {
                !$0.isHiddenOrHasHiddenAncestor && ($0.title.hasPrefix(words[1]) || $0.accessibilityLabel()?.hasPrefix(words[1]) == true)
            }
            button?.performClick(nil)
            reply["found"] = button != nil
        case "gate":
            gate.set(open: words[1] == "open")
        case "home":
            reply["home"] = FileManager.default.temporaryDirectory.path
        case "quicklook":
            cell(words[1])!.onQuickLook!(shelf.items[index(words[1])].id)
        case "clear":
            controller.clear()
        case "place":
            // On the screen, for a drag that macOS carries. The point counts from the top left, as the pointer does.
            controller.hide()
            controller.screens = { ScreenArea.current }
            controller.show(near: NSScreen.screens[0].visibleFrame.center)
            controller.open()
            let point = drop.window!.convertPoint(toScreen: drop.convert(NSPoint(x: drop.bounds.midX, y: drop.bounds.midY), to: nil))
            reply["point"] = [point.x, NSScreen.screens[0].frame.height - point.y]
        case "undo":
            controller.current.undoRemoval()
        case "contents":
            reply["contents"] = shelf.items.map { (try? String(contentsOf: $0.url, encoding: .utf8)) ?? "" }
        case "state":
            break
        default:
            fatalError(words.joined(separator: " "))
        }
        viewController.view.layoutSubtreeIfNeeded()
        viewController.view.window!.displayIfNeeded()
        let elapsed = ContinuousClock.now - start
        reply["ms"] = Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
        reply["between"] = between
        reply["cards"] = shelf.items.indices.map { index -> [String: Any] in
            let item = shelf.items[index]
            let known: [String: Any] = ["name": item.name, "available": item.isAvailable, "problem": item.problem?.title ?? "",
                                        "folder": item.url.deletingLastPathComponent().lastPathComponent]
            guard let cell = cell("\(index)") else { return known }
            let labels = descendants(cell.view).compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
            return known.merging(["labels": labels, "thumbnail": cell.paper.picture != nil,
                                  "spoken": cell.view.accessibilityLabel() ?? "", "help": cell.view.accessibilityHelp() ?? ""]) { $1 }
        }
        reply["pane"] = descendants(viewController.view).filter { !$0.isHiddenOrHasHiddenAncestor && !($0.isDescendant(of: grid)) }.compactMap {
            ($0 as? NSTextField)?.stringValue ?? ($0 as? NSTextView)?.string ?? ($0 as? NSButton)?.title
        }.filter { !$0.isEmpty }
        reply["preview"] = viewController.quickLookPanel?.item.name ?? ""
        reply["read"] = NSPasteboard(name: .init(Bundle.main.bundleIdentifier! + ".Opener")).string(forType: .string) ?? ""
        // How many originals the shelf follows the saves of.
        reply["following"] = NSFileCoordinator.filePresenters.count
        watch.reset()
        print(String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self))
    }

    static var drop: ShelfDropView { descendants(viewController.view).compactMap { $0 as? ShelfDropView }.first! }
    static var grid: NSCollectionView { descendants(viewController.view).compactMap { $0 as? NSCollectionView }.first! }

    static func index(_ word: String) -> Int { Int(word)! }
    static func cell(_ word: String) -> ShelfItemView? {
        grid.item(at: IndexPath(item: index(word), section: 0)) as? ShelfItemView
    }

    static func center(of cell: ShelfItemView) -> NSPoint {
        cell.view.convert(NSPoint(x: cell.view.bounds.midX, y: cell.view.bounds.midY), to: nil)
    }

    static func event(_ type: NSEvent.EventType, at point: NSPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: viewController.view.window!.windowNumber, context: nil, eventNumber: 0,
                           clickCount: 1, pressure: 1)!
    }

    static func descendants(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants($0) }
    }
}

final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = true

    func set(open: Bool) { condition.withLock { isOpen = open; condition.broadcast() } }
    func wait() { condition.withLock { while !isOpen { condition.wait() } } }
}

/// Finds how long the main thread left a request waiting, for work that starts after a command has returned.
final class MainThreadWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var longest = 0.0
    private var commands = 0

    init() {
        Thread.detachNewThread { [self] in
            while true {
                let start = ContinuousClock.now
                let before = lock.withLock { commands }
                let answered = DispatchSemaphore(value: 0)
                // The next command can be right behind this in the queue, so the main thread notes the time itself.
                DispatchQueue.main.async { [self] in
                    let waited = ContinuousClock.now - start
                    let ms = Double(waited.components.attoseconds) / 1e15 + Double(waited.components.seconds) * 1000
                    // A request that waited for a command says nothing about the time after it.
                    lock.withLock { if commands == before { longest = max(longest, ms) } }
                    answered.signal()
                }
                answered.wait()
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    func longestStall() -> Double { lock.withLock { longest } }
    func reset() { lock.withLock { longest = 0; commands += 1 } }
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
