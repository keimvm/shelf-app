import AppKit
import PDFKit

/// Added to the test build of the product. Writes one JSON object per line to standard output and takes commands from the
/// driver. What a key does is up to the product: the commands only prepare a step and tell where things are.
@MainActor
enum Report {
    /// Ends the work with the keys without giving them back, to see that the driver notices.
    static var keepsKeyboard = false
    private static var controller: ShelfController!
    /// The file whose URL went to the clipboard.
    private static var offered: URL?
    private static weak var menu: NSMenu?
    private static var highlighted: String?
    private static var watch: Timer?

    static func line(_ event: String, _ values: [String: Any] = [:]) {
        var values = values
        values["event"] = event
        values["time"] = CACurrentMediaTime()
        let data = try! JSONSerialization.data(withJSONObject: values, options: .sortedKeys)
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    static func start(_ shelf: ShelfController, _ hotKeys: [GlobalHotKey]) {
        controller = shelf
        for (index, hotKey) in hotKeys.enumerated() {
            let press = hotKey.onPress
            hotKey.onPress = {
                line("hotKey", ["index": index])
                press?()
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            line("key", isSent($0) ? ["code": Int($0.keyCode)] : [:])
            return $0
        }
        let center = NotificationCenter.default
        center.addObserver(Observer.shared, selector: #selector(Observer.menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(Observer.shared, selector: #selector(Observer.menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
        // The app is never active, and would get the commands only then.
        DistributedNotificationCenter.default().addObserver(
            Observer.shared, selector: #selector(Observer.take), name: .init(Bundle.main.bundleIdentifier! + ".command"),
            object: nil, suspensionBehavior: .deliverImmediately)
        line("ready", ["hotKeys": hotKeys.map { $0.hotKey != nil }])
    }

    /// Whether the event is one of the driver's. What the user types is not written down.
    private static func isSent(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x4F4B_4944
    }

    static func open(_ urls: [URL]) {
        controller.current.shelf.append(urls.map { .file(FileReference(url: $0)) })
        state()
    }

    private static func state() {
        let shelf = controller.current.shelf, view = controller.viewController
        var values: [String: Any] = [
            "visible": controller.isVisible, "open": controller.isOpen, "key": NSApp.keyWindow is ShelfPanel, "names": shelf.items.map(\.name),
            "offered": offered.map { (try? Data(contentsOf: $0)) != nil } ?? false,
            "selected": view?.selectedIDs.map { id in shelf.items.firstIndex { $0.id == id } ?? -1 } ?? [],
            "mark": view?.markedCard.flatMap { id in shelf.items.firstIndex { $0.id == id } } ?? -1,
            "focused": view?.focusedButton.map(name) ?? "", "quickLook": view?.quickLookPanel != nil,
        ]
        switch view?.selection?.body {
        case .text(_, let format): values["body"] = format == .plain ? "text" : "markdown"
        case .pdf(let product):
            values["body"] = "pdf"
            if let document = PDFDocument(data: product.file.data) {
                values["pages"] = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
            }
        case .making(let form): values["body"] = form == .zip ? "creatingZIP" : "making"
        case .zip(let archive, _):
            values["body"] = "zip"
            values["entries"] = archive.names
            values["zip"] = archive.data.base64EncodedString()
        case .html: values["body"] = "html"
        case .failed(let message, _, _): values["body"] = "failed: " + message
        case .idle, nil: values["body"] = "idle"
        }
        if controller.isVisible, let view {
            values["face"] = center(view.pocket.face)
            view.view.layoutSubtreeIfNeeded()
            let cards = view.collectionView.visibleItems().compactMap { $0 as? ShelfItemView }
                .sorted { $0.view.frame.minX < $1.view.frame.minX }
            values["cards"] = cards.map { center($0.view) }
            values["buttons"] = Dictionary(buttons(in: view.view).map { (name($0), center($0)) }) { first, _ in first }
        }
        line("state", values)
    }

    /// The menu does not tell when another item is highlighted.
    private static func watch(_ menu: NSMenu) {
        line("menu", ["titles": menu.items.filter { !$0.isSeparatorItem }.map(\.title)])
        highlighted = nil
        self.menu = menu
        let timer = Timer(timeInterval: 0.03, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let title = self.menu?.highlightedItem?.title, title != highlighted else { return }
                highlighted = title
                line("highlight", ["title": title])
            }
        }
        watch = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func name(_ button: ShelfButton) -> String { button.accessibilityLabel() ?? button.title }

    private static func buttons(in view: NSView) -> [ShelfButton] {
        ((view as? ShelfButton).map { [$0] } ?? []).filter(\.canBePressed) + view.subviews.flatMap(buttons)
    }

    /// In the coordinates of a CGEvent.
    private static func center(_ view: NSView) -> [Double] {
        let rect = view.window!.convertToScreen(view.convert(view.bounds, to: nil))
        return [rect.midX, NSScreen.screens[0].frame.maxY - rect.midY]
    }

    fileprivate static func run(_ command: String) {
        let words = command.split(separator: " ", maxSplits: 1).map(String.init)
        switch words[0] {
        case "text":
            let file = try! controller.current.storage.write(Data(words[1].utf8), named: words[1] + ".txt")
            controller.current.shelf.append([.generated(file, .text)])
        case "reset":
            keepsKeyboard = false
            controller.hidesWhenEmpty = true
            controller.current.clear()
            controller.current.finishRemoval()
            controller.hide()
            controller.motion.finish()
        case "open": controller.open()
        case "keep": keepsKeyboard = words[1] == "on"
        case "offer":
            // What ⌘C on a card would do. The product does not have it (verification.md §53).
            let url = controller.current.shelf.items[Int(words[1])!].url
            offered = url
            NSPasteboard.general.clearContents()
            line("offered", ["written": NSPasteboard.general.writeObjects([url as NSURL]), "path": url.path])
        case "settings":
            (NSApp.delegate as? AppDelegate)?.session?.menu.showSettings()
            // Clear of the other windows.
            let window = NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) }
            window?.setFrameTopLeftPoint(NSPoint(x: 40, y: NSScreen.screens[0].frame.maxY - 480))
            line("settings", ["shown": window != nil])
        case "closeSettings":
            NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.forEach { $0.close() }
        default: break
        }
        state()
    }

    @MainActor private final class Observer: NSObject {
        static let shared = Observer()

        @objc func take(_ note: Notification) {
            if let command = note.object as? String { Report.run(command) }
        }

        @objc func menuOpened(_ note: Notification) {
            guard let menu = note.object as? NSMenu else { return }
            Report.watch(menu)
        }

        @objc func menuClosed(_ note: Notification) {
            Report.watch?.invalidate()
            Report.line("menuClosed")
        }
    }
}

extension AppDelegate {
    func application(_ application: NSApplication, open urls: [URL]) { Report.open(urls) }
}
