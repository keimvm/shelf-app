import AppKit
import Testing
@testable import Shelf

/// Cats with workspaces that are kept on the disk (F33–F37).
@MainActor
class CatsFixture: ShelfControllerFixture {
    private let workspaces = TestFiles()
    var folder: URL { workspaces.storage.root }
    private(set) var announcements: [String] = []
    var hand: Cat { controller.hand }
    var row: CatRowView { controller.rowPanel!.row }

    init() { super.init(store: WorkspaceStore(folder: workspaces.storage.root)) }

    func recordAnnouncements() {
        controller.announce = { [weak self] in self?.announcements.append($0) }
    }

    /// What the app finds on the disk when it is opened.
    func start() -> ShelfController {
        let next = ShelfController(testing: files.storage, transfers: transfers, store: WorkspaceStore(folder: folder),
                                   clock: time.clock, clipboard: clipboard)
        next.motion.reducesMotion = { true }
        next.pointer = controller.pointer
        return next
    }

    /// Quits the app and opens it again.
    func restart() {
        controller.hide()
        controller.workspaces.finish()
        controller.cats.forEach { $0.shelf.releaseAccess() }
        files.storage.removeAll()
        controller = start()
    }

    func original(_ name: String) throws -> ShelfItem { .file(FileReference(url: try files.makeFile(name))) }

    /// Makes a workspace with one text in it, and folds its shelf.
    @discardableResult
    func makeCat(_ name: String) throws -> Cat {
        if !controller.isVisible { controller.show(near: point) }
        controller.use(hand)
        let cat = try #require(controller.register())
        controller.finishNaming()
        cat.rename(name)
        cat.shelf.append([.generated(try cat.storage.write(Data(name.utf8), named: "\(name).txt"), .text)])
        controller.hide()
        return cat
    }

    /// The cats from left to right, with the outline and box from top to bottom.
    var seats: [String] {
        controller.spots.sorted { ($0.value.x, -$0.value.elevation) < ($1.value.x, -$1.value.elevation) }.map { member, _ in
            switch member {
            case .cat(let id): controller.cats.first { $0.id == id }?.name ?? "?"
            case .newcomer: "+"
            case .box: "箱"
            }
        }
    }

    /// A fixed point on the face, independent of magnification and the room reserved for papers.
    func middle(of pocket: PocketView) throws -> CGPoint {
        let window = try #require(pocket.window)
        let place = NSPoint(x: pocket.frame.minX + pocket.chinX, y: pocket.frame.minY + pocket.face.frame.midY)
        return window.convertPoint(toScreen: try #require(pocket.superview).convert(place, to: nil))
    }

    func middle(of view: NSView) throws -> CGPoint {
        let window = try #require(view.window)
        return window.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
    }

    /// Drops a text from another app on the cat at that place.
    func drop(_ text: String, on cat: Cat) throws {
        clipboard.board.clearContents()
        clipboard.board.setString(text, forType: .string)
        let picture = cat === controller.current ? pocket : controller.small(of: cat)
        let place = try middle(of: picture)
        let target = try #require(controller.target(at: place))
        #expect(target === picture)
        let drag = TestDrag(clipboard.board, at: try #require(picture.window).convertPoint(fromScreen: place))
        #expect(target.draggingEntered(drag) == .copy)
        #expect(target.performDragOperation(drag))
        target.draggingEnded(drag)
        controller.dragEnded(at: place)
    }

    /// Drops what `source` carries on `target`, as AppKit does it. Returns whether it was taken.
    func drop(_ source: ShelfDragSource, on target: DropTargetView) -> Bool {
        clipboard.board.clearContents()
        let drag = TestDrag(clipboard.board, sequence: 7)
        drag.draggingSource = source
        guard target.draggingEntered(drag) == .private, target.isTargeted, target.draggingUpdated(drag) == .private else {
            #expect(!target.isTargeted)
            source.end([])
            return false
        }
        let taken = target.performDragOperation(drag)
        target.draggingEnded(drag)
        #expect(!target.isTargeted)
        source.end(taken ? .private : [])
        return taken
    }
}
