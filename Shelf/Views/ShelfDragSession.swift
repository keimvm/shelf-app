import AppKit

/// AppKit holds the drag source weakly. The same session serves cards, both sizes of the cat and tool results.
@MainActor
final class ShelfDragSession {
    private let log = DiagnosticLog("shelf")
    private var dragSource: ShelfDragSource?
    /// Spread the other cats only for a drag they can take.
    var onTakeOut: (() -> Void)?
    var onDragLocation: ((CGPoint?) -> Void)?
    var startDragging: (NSView, [NSDraggingItem], NSEvent, ShelfDragSource) -> Void = { view, items, event, source in
        view.beginDraggingSession(with: items, event: event, source: source)
    }

    /// Takes items out of a cat, from a card or from the papers of either size (F6). Nothing begins without one that
    /// can be handed over.
    func takeOut(_ ids: [ShelfItem.ID], of cat: Cat, scope: ShelfDragPreview.Scope, from source: NSView, event: NSEvent,
                 paper: (ShelfItem) -> CardPaper?) {
        guard let handover = Handover(ids, from: cat) else { return }
        cat.beginOperation()
        let available = handover.items
        let papers = available.prefix(3).map { paper($0) ?? CardPaper(icon: $0.icon) }
        let preview = ShelfDragPreview(title: scope.title(count: available.count), detail: available[0].name.singleLineFilename, papers: papers)
        let items = available.map { NSDraggingItem(pasteboardWriter: $0.draggingURL) }
        begin(items, carrying: (cat, .move(available)), preview: preview, from: source, event: event) { operation in
            handover.finish(accepted: !operation.isEmpty)
        }
        log.info("Drag out began", available.map(\.logName))
    }

    func begin(_ items: [NSDraggingItem], carrying: ShelfDragSource.LocalDrop? = nil, preview: ShelfDragPreview,
               from sourceView: NSView, event: NSEvent, onEnd: @escaping (NSDragOperation) -> Void) {
        let image = preview.image()
        let point = sourceView.convert(event.locationInWindow, from: nil)
        let grip = ShelfDragPreview.grip(in: image.size)
        let frame = NSRect(origin: NSPoint(x: point.x - grip.x, y: point.y - grip.y), size: image.size)
        for (index, item) in items.enumerated() {
            item.setDraggingFrame(frame, contents: index == 0 ? image : nil)
        }
        let source = ShelfDragSource(announcement: preview.announcement, local: carrying) { [weak self] source, operation in
            if self?.dragSource === source {
                self?.dragSource = nil
                if source.local != nil { self?.onDragLocation?(nil) }
            }
            self?.log.info("Drag out ended with operation", operation.rawValue)
            onEnd(operation)
        }
        if carrying != nil { source.onMove = onDragLocation }
        dragSource = source
        startDragging(sourceView, items, event, source)
        if carrying != nil { onTakeOut?() }
    }
}

/// Source of one drag out of a shelf (F6). Other apps are only offered `.copy`, so none can move an
/// original (N1, verification.md U3). Inside this app only another cat can take the items (F37).
final class ShelfDragSource: NSObject, NSDraggingSource {
    let announcement: String
    /// Local destinations use the snapshot directly. No pasteboard or File Promise is read.
    typealias LocalDrop = (source: Cat, transfer: CatTransfer)
    let local: LocalDrop?
    /// Another cat has taken the items, so nothing has left the app.
    var wentToCat = false
    var onMove: ((CGPoint) -> Void)?
    /// Called when the session ends with the operation the destination performed (empty if none).
    private let onEnd: (ShelfDragSource, NSDragOperation) -> Void

    init(announcement: String, local: LocalDrop? = nil, onEnd: @escaping (ShelfDragSource, NSDragOperation) -> Void) {
        self.announcement = announcement
        self.local = local
        self.onEnd = onEnd
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        session.draggingLeaderIndex = 0
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: announcement, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    func operationMask(for context: NSDraggingContext) -> NSDragOperation {
        // Text fields of this app take files, but not with an operation that they do not know.
        context == .outsideApplication ? .copy : local == nil ? [] : .private
    }

    func end(_ operation: NSDragOperation) {
        // A local operation is never a delivery to another app, even if the receiving cat declined the drop.
        onEnd(self, wentToCat || operation == .private ? [] : operation)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        operationMask(for: context)
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        // Use the pointer, independent of where the drag image is held.
        onMove?(NSEvent.mouseLocation)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        end(operation)
    }
}
