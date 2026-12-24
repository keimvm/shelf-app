import AppKit
import Testing
@testable import Shelf

final class TestFiles {
    let storage = makeStorage()

    static func makeStorage() -> TemporaryStorage {
        // Match Items.noindex. An indexer reading a test file can otherwise count as a receiver (F9).
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfTests-\(UUID().uuidString).noindex", isDirectory: true)
        return TemporaryStorage(root: root)
    }

    func makeFile(_ name: String, contents: String = "x") throws -> URL {
        let url = try storage.directory().appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    deinit {
        try? FileManager.default.removeItem(at: storage.root)
    }
}

final class TestDefaults {
    private let name = "ShelfTests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: name)!
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}

@MainActor
final class TestClipboard: ShelfClipboard {
    let board = NSPasteboard.withUniqueName()
    var unavailable = false
    var refusesWrites = false
    var reportedTypes: [NSPasteboard.PasteboardType]?
    private(set) var metadataReads = 0

    isolated deinit {
        board.releaseGlobally()
    }

    func dropText(_ text: String, into shelf: Shelf, using reader: InboundReader) throws -> ShelfItem {
        board.clearContents()
        try #require(board.setString(text, forType: .string))
        let count = shelf.items.count
        let accepted = reader.read(board) { shelf.append($0) }
        try #require(accepted)
        try #require(shelf.items.count == count + 1)
        return try #require(shelf.items.last)
    }

    var pasteboardItems: [NSPasteboardItem]? {
        metadataReads += 1
        return unavailable ? nil : board.pasteboardItems
    }

    var types: [NSPasteboard.PasteboardType]? {
        metadataReads += 1
        return reportedTypes ?? board.types
    }

    func clearContents() -> Int { board.clearContents() }
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        !refusesWrites && board.setString(string, forType: type)
    }
}

/// A drag from another app, unless it has a source.
@MainActor
final class TestDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation = .copy
    var draggedImageLocation: NSPoint { draggingLocation }
    let draggedImage: NSImage? = nil
    var draggingSource: Any?
    let draggingSequenceNumber: Int
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(_ pasteboard: NSPasteboard, at location: NSPoint, sequence: Int) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingSequenceNumber = sequence
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

extension ShelfController {
    convenience init(testing storage: TemporaryStorage, transfers: ResultTransfers = ResultTransfers(), waits: Waits = Waits(),
                     store: WorkspaceStore? = nil) {
        let clipboard = TestClipboard()
        self.init(storage: storage, transfers: transfers, waits: waits, store: store, clipboard: { clipboard })
    }

    /// Leaves room on every side of the shelf. On the real screen, a small one could move it or shrink its cards (F4).
    func useRoomyScreen() -> CGRect {
        let bounds = CGRect(x: -10000, y: -10000, width: 1440, height: 900)
        screens = { [ScreenArea(frame: bounds, visibleFrame: bounds)] }
        return bounds
    }

    /// Shows the cat and opens the shelf on it, unless it already is.
    func unfold(near point: CGPoint) {
        show(near: point)
        open()
    }
}

extension InboundReader {
    func receive(_ names: [String], into shelf: Shelf) throws -> DeferredPromiseReceiver {
        let receiver = DeferredPromiseReceiver(names: names)
        let accepted = receivePromises([receiver]) { shelf.append($0) }
        try #require(accepted)
        return receiver
    }
}

/// Runs what a finished transfer left for the main run loop.
@MainActor
func runMainLoopOnce(in mode: RunLoop.Mode = .default) {
    RunLoop.main.run(mode: mode, before: Date())
}
