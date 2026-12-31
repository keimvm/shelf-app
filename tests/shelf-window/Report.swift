import AppKit

/// Added to the test build of the product. Writes one JSON object per line to standard output, with the time since
/// startup that every process on the Mac shares, and takes commands from the driver.
@MainActor
enum Report {
    /// The next movement of a drag counts as the end of a shake, so that the pointer need not be shaken.
    nonisolated(unsafe) static var shakesNext = false
    private static var controller: ShelfController!
    private static var monitor: GlobalDragMonitor!
    /// Where the commands show the shelf.
    private static var point = CGPoint.zero
    private static var last: [String: Double] = [:]
    private static var observer: CFRunLoopObserver?
    private static var tracing = false

    nonisolated static func takeShake() -> Bool {
        defer { shakesNext = false }
        return shakesNext
    }

    static func start(_ shelf: ShelfController, _ dragMonitor: GlobalDragMonitor) {
        controller = shelf
        monitor = dragMonitor
        controller.motion.reducesMotion = { false }
        // Core Animation commits at the end of a run loop pass. This looks right before, so it sees each committed state.
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_999_999) { _, _ in
            MainActor.assumeIsolated { look() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            writeEvent("key", ["characters": $0.characters ?? ""])
            return $0
        }
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            writeEvent("active")
        }
        // Also receive commands when the source is active.
        DistributedNotificationCenter.default().addObserver(
            Commands.shared, selector: #selector(Commands.take), name: .init(Bundle.main.bundleIdentifier! + ".command"),
            object: nil, suspensionBehavior: .deliverImmediately)
        writeEvent("ready", ["reducedBySystem": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                             "hz": NSScreen.main?.maximumFramesPerSecond ?? 0])
    }

    private static func shows(_ text: String, in view: NSView) -> Bool {
        guard !view.isHidden else { return false }
        if let label = view as? NSTextField { return label.stringValue == text && !label.visibleRect.isEmpty }
        return view.subviews.contains { shows(text, in: $0) }
    }

    private static func look() {
        guard let view = controller.viewController?.pocket, let panel = view.window as? PocketPanel, let layer = view.layer else { return }
        let transform = layer.affineTransform()
        let top = NSScreen.screens[0].frame.maxY
        var state: [String: Double] = [
            "visible": panel.isVisible ? 1 : 0, "x": panel.frame.minX, "y": top - panel.frame.maxY,
            "width": panel.frame.width, "height": panel.frame.height,
            "scaleX": transform.a, "scaleY": transform.d, "opacity": Double(layer.opacity),
            "closing": controller.motion.isClosing(panel) ? 1 : 0, "ignoresMouse": panel.ignoresMouseEvents ? 1 : 0,
            "children": Double(panel.childWindows?.count ?? 0),
            "handScale": view.magnification,
        ]
        if controller.cats.count > 1 {
            for (index, cat) in controller.cats.enumerated() {
                let picture = cat === controller.current ? view : controller.views[cat.id]?.small
                state["target\(index)"] = picture?.face.isTargeted == true ? 1 : 0
                if let picture, let drop = picture.catDrop ?? picture.shelfDrop, shows(drop.rawValue, in: picture) {
                    state["\(drop)\(index)"] = 1
                }
                if picture?.shelfDrop != nil { state["shelf\(index)"] = 1 }
            }
        }
        if !panel.isVisible { state = ["visible": 0, "ignoresMouse": state["ignoresMouse"]!, "children": state["children"]!] }
        guard state != last else { return }
        last = state
        writeEvent("frame", state)
    }

    static func drag(_ callback: String, _ info: NSDraggingInfo?, _ view: NSView) {
        let inside = info.map { view.bounds.contains(view.convert($0.draggingLocation, from: nil)) }
        writeEvent("drag", ["callback": callback, "inside": inside.map(String.init) ?? "nil"])
    }

    /// Log only the driver's drags. The driver's coordinates start at the top of the main screen.
    static func pointer(_ event: String, _ point: CGPoint, _ timestamp: TimeInterval, inThisApp: Bool? = nil) {
        guard tracing else { return }
        var values: [String: Any] = ["timestamp": timestamp, "x": point.x, "y": NSScreen.screens[0].frame.maxY - point.y,
                                     "armed": shakesNext, "overShelf": controller.contains(point)]
        values["inThisApp"] = inThisApp
        writeEvent(event, values)
        if event == "release" { tracing = false }
    }

    private static func state() {
        let shelf = controller.current.shelf
        var card: [Double] = []
        if controller.isOpen, let view = controller.viewController, let window = view.view.window,
           let cell = view.collectionView.item(at: IndexPath(item: 0, section: 0))?.view {
            let place = window.convertToScreen(cell.convert(cell.bounds, to: nil))
            card = [place.midX, NSScreen.screens[0].frame.maxY - place.midY]
        }
        var state: [String: Any] = [
            "card": card,
            "visible": controller.isVisible, "items": shelf.items.map { (try? Data(contentsOf: $0.url))?.base64EncodedString() ?? "" },
            "pending": controller.current.reader.pendingFileCount, "key": NSApp.keyWindow != nil,
            "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil",
            "resting": controller.workspaces.resting.map(\.workspace.name),
        ]
        if let origin = controller.viewController?.tools.resultOrigin, let window = origin.window,
           let result = controller.current.workbench.selection?.body.result {
            let frame = window.convertToScreen(origin.convert(origin.bounds, to: nil))
            state["result"] = [frame.midX, NSScreen.screens[0].frame.maxY - frame.midY]
            state["data"] = result.data.base64EncodedString()
        }
        if controller.cats.count > 1, controller.isVisible, let panel = controller.pocketPanel {
            let cats = controller.cats
            let views = cats.compactMap { $0 === controller.current ? panel.pocket : controller.views[$0.id]?.small }
            state["accessory"] = NSApp.activationPolicy() == .accessory
            state["x"] = cats.compactMap { controller.spots[.cat($0.id)]?.x }
            state["bottom"] = NSScreen.screens[0].frame.maxY - panel.frame.minY
            state["targets"] = views.map { $0.face.isTargeted }
            state["scales"] = views.map(\.magnification)
            state["names"] = cats.map(\.name)
            state["contents"] = cats.map { cat in
                cat.shelf.items.map { (try? Data(contentsOf: $0.url))?.base64EncodedString() ?? "" }
            }
            if let left = cats[0].shelf.items.first?.original, let right = cats[1].shelf.items.first?.original {
                state["sameOriginal"] = left.id != right.id && left.url == right.url && left.identity == right.identity
            }
            let tag = controller.tag(of: cats[1])
            if let window = tag.window {
                state["tagBottom"] = NSScreen.screens[0].frame.maxY - window.convertToScreen(tag.frame).minY
            }
            if let box = controller.rowPanel?.row.box, let window = box.window {
                let frame = window.convertToScreen(box.convert(box.bounds, to: nil))
                state["box"] = [frame.minX, NSScreen.screens[0].frame.maxY - frame.maxY, frame.width, frame.height]
            }
        }
        writeEvent("state", state)
    }

    /// One hand and three workspaces, with either ordinary spacing or the 390 pt area from #171.
    private static func row(monitoring: Bool, crowded: Bool, filled: Bool) {
        monitoring ? monitor.start() : monitor.stop()
        if controller.cats.count == 1 {
            for name in ["会社案内", "イラスト", "写真"] { controller.register()!.rename(name) }
        }
        for entry in controller.workspaces.resting { controller.wake(entry.workspace.id) }
        controller.use(controller.hand, opening: false)
        for cat in controller.cats.dropFirst() {
            cat.clear()
            cat.finishRemoval()
            if filled {
                let file = try! cat.storage.write(Data(cat.name.utf8), named: "Kept.txt")
                cat.shelf.append([.generated(file, .text)])
            }
        }
        let area = CGRect(x: point.x - 58, y: point.y - 300, width: 390, height: 600)
        controller.screens = { crowded ? [ScreenArea(frame: area, visibleFrame: area)] : ScreenArea.current }
        controller.show(near: point)
        controller.spreadCompany()
        controller.motion.finish()
    }

    fileprivate static func run(_ command: String) {
        let words = command.split(separator: " ").map(String.init)
        writeEvent("command", ["command": command])
        switch words[0] {
        case "at": point = CGPoint(x: Double(words[1])!, y: NSScreen.screens[0].frame.maxY - Double(words[2])!)
        case "trace": tracing = true
        case "design": controller.catDesign = CatDesign(rawValue: words[1])!
        case "row": row(monitoring: words[1] == "on", crowded: words[2] == "narrow", filled: words[3] == "filled")
        case "shake": shakesNext = true
        case "toggle":
            // Offsets in milliseconds, so that the calls come close together whatever the driver does.
            for word in words.dropFirst() {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(word)!), qos: .userInteractive, flags: .enforceQoS) {
                    // The animation can have moved on in this pass already. That is not what the call does.
                    look()
                    controller.toggle(near: point)
                    writeEvent("toggled", ["visible": controller.isVisible])
                }
            }
        case "open":
            controller.open()
            controller.motion.finish()
        case "add":
            let file = try! controller.current.storage.write(Data("Kept".utf8), named: "Kept.txt")
            controller.current.shelf.append([.generated(file, .text)])
        case "pdf":
            let work = controller.current.workbench
            work.select(work.availableIDs)
            work.make(.pdf)
            Task {
                await work.task?.value
                controller.viewController?.view.layoutSubtreeIfNeeded()
                state()
            }
            return
        case "reset":
            controller.hidesWhenEmpty = true
            controller.current.keepsItems = false
            tracing = false
            shakesNext = false
            controller.current.clear()
            controller.current.finishRemoval()
            controller.hide()
            controller.motion.finish()
        case "keepEmpty": controller.hidesWhenEmpty = false
        case "keepItems": controller.current.keepsItems = words[1] == "on"
        case "reduceMotion": controller.motion.reducesMotion = { words[1] == "on" }
        default: break
        }
        state()
    }

    @MainActor private final class Commands: NSObject {
        static let shared = Commands()

        @objc func take(_ note: Notification) {
            if let command = note.object as? String { Report.run(command) }
        }
    }
}
