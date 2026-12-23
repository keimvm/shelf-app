import AppKit
import Testing
@testable import Shelf

/// What AppKit tells a drop target. Counts how often the target asks for the pasteboard.
private final class FakeDrag: NSObject, NSDraggingInfo {
    private let board: NSPasteboard
    private(set) var pasteboardUses = 0

    init(_ board: NSPasteboard) {
        self.board = board
    }

    var draggingPasteboard: NSPasteboard {
        pasteboardUses += 1
        return board
    }

    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggingLocation = NSPoint.zero
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

/// From the shake to the drop, on a pasteboard that supplies its contents only when they are read.
@MainActor
final class ShakeToDropTests {
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private let provider = PasteProvider()
    private let controller: ShelfController

    init() {
        controller = ShelfController(storage: files.storage)
    }

    isolated deinit {
        controller.hide()
    }

    @Test(arguments: [NSPasteboard.PasteboardType.string, .URL, .fileURL])
    func contentsAreReadOnlyOnceDropped(type: NSPasteboard.PasteboardType) throws {
        provider.values = [.string: "text", .URL: "https://example.org",
                           .fileURL: try files.makeFile("a.txt").absoluteString]
        let board = clipboard.board
        let monitor = GlobalDragMonitor(sensitivity: { .standard }, dragChangeCount: { board.changeCount })
        monitor.onShake = { [controller] in controller.show(near: $0) }
        monitor.isOverShelf = { [controller] in controller.contains($0) }

        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let start = CGPoint(x: screen.minX, y: screen.midY)
        monitor.handle(.down, at: start, time: 0, inThisApp: false)
        board.clearContents()
        try #require(board.writeObjects([provider.item(type)]))
        for i in 1...10 {
            let point = CGPoint(x: start.x + (i.isMultiple(of: 2) ? 0 : 80), y: start.y)
            monitor.handle(.dragged, at: point, time: Double(i) * 0.05, inThisApp: false)
        }
        #expect(controller.isVisible)
        #expect(provider.requests.isEmpty)

        let view = try #require(controller.viewController?.view)
        let shelf = try #require(view.subviews.compactMap { $0 as? ShelfDropView }.first)
        let drag = FakeDrag(board)
        for _ in 0..<2 {
            #expect(shelf.draggingEntered(drag) == .copy)
            #expect(shelf.draggingUpdated(drag) == .copy)
            shelf.draggingExited(drag)
        }
        _ = shelf.draggingEntered(drag)
        // The shelf does not even look at the list of types. Listing them supplies no contents either.
        #expect(drag.pasteboardUses == 0)
        #expect(board.types?.contains(type) == true)
        #expect(provider.requests.isEmpty)

        #expect(shelf.performDragOperation(drag))
        #expect(drag.pasteboardUses == 1)
        #expect(provider.requests.contains(type))
        #expect(controller.shelf.items.count == 1)
        shelf.draggingEnded(drag)
        monitor.handle(.up, at: start, time: 1, inThisApp: false)
    }
}
