import AppKit
import Testing
@testable import Shelf

/// The cat and its shelf on the screen, as the app shows them. The suites about the windows inherit this.
@MainActor
class ShelfControllerFixture {
    let files = TestFiles()
    let clipboard = TestClipboard()
    let time = TestClock()
    let transfers = ResultTransfers()
    var controller: ShelfController
    /// Where the pointer calls for the shelf, with room for it on the right.
    private(set) var point: CGPoint
    var shelf: Shelf { controller.current.shelf }
    var content: ShelfViewController { controller.viewController! }
    var pocket: PocketView { content.pocket }

    init(store: WorkspaceStore? = nil) {
        controller = ShelfController(testing: files.storage, transfers: transfers, store: store, clock: time.clock, clipboard: clipboard)
        controller.motion.reducesMotion = { true }
        point = CGPoint(x: testScreen.minX + testScreen.width * 0.2, y: testScreen.midY)
        setPointer(point)
    }

    isolated deinit {
        controller.hide()
        controller.cats.forEach { $0.shelf.releaseAccess() }
    }

    func setPointer(_ position: CGPoint) {
        controller.pointer = { position }
    }

    /// Calls from a screen with room beside the pointer. A small one would move the shelf under it,
    /// where it stays instead of hiding.
    func moveToRoomyScreen() {
        let bounds = controller.useRoomyScreen()
        point = CGPoint(x: bounds.minX + bounds.width * 0.2, y: bounds.midY)
        setPointer(point)
    }

    /// A point just inside the shelf shown beside `cursor`.
    func beside(_ cursor: CGPoint) -> CGPoint {
        CGPoint(x: cursor.x + ShelfController.gap + 1, y: cursor.y)
    }

    /// Drops a text on the open shelf.
    func putText(_ text: String) throws -> ShelfItem {
        if !controller.isOpen { controller.unfold(near: point) }
        return try clipboard.dropText(text, into: shelf, using: controller.current.reader)
    }

    @discardableResult
    func addFile(_ name: String, contents: String = "x") throws -> FileReference {
        let file = FileReference(url: try files.makeFile(name, contents: contents))
        shelf.append([.file(file)])
        return file
    }
}

extension ShelfController {
    convenience init(testing storage: TemporaryStorage, transfers: ResultTransfers = ResultTransfers(), store: WorkspaceStore? = nil,
                     clock: MainClock = MainClock(), clipboard: TestClipboard = TestClipboard()) {
        self.init(storage: storage, transfers: transfers, store: store, clock: clock, clipboard: { clipboard })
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
