import AppKit

/// Use the same probes and measurements with revisions before the cat owned these operations.
/// Only linked into comparison programs. Earlier revisions provide these entry points themselves.
extension ShelfController {
    convenience init(storage: TemporaryStorage) {
        self.init(storage: storage, clipboard: { NSPasteboard(name: .init(Bundle.main.bundleIdentifier!)) })
    }

    func clear() { current.clear() }
    func finishRemoval() { current.finishRemoval() }
    func remove(_ ids: [ShelfItem.ID]) { current.remove(ids) }
    func undoRemoval() { current.undoRemoval() }
}

extension ShelfViewController {
    var startDragging: (NSView, [NSDraggingItem], NSEvent, ShelfDragSource) -> Void {
        get { dragSession.startDragging }
        set { dragSession.startDragging = newValue }
    }

    var makeArchive: @Sendable ([ShelfItem]) throws -> ZIPArchive {
        get { cat.workbench.makeArchive }
        set { cat.workbench.makeArchive = newValue }
    }

    var zipTask: Task<Void, Never>? { cat.workbench.zipTask }
}
