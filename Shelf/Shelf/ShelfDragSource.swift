import AppKit

/// Source of one drag out of a shelf (F6). Only `.copy` is offered, so no destination can move an
/// original (N1, verification.md U3). Drops inside this app are not offered at all.
final class ShelfDragSource: NSObject, NSDraggingSource {
    /// Called when the session ends with the operation the destination performed (empty if none).
    private let onEnd: (ShelfDragSource, NSDragOperation) -> Void

    init(onEnd: @escaping (ShelfDragSource, NSDragOperation) -> Void) {
        self.onEnd = onEnd
    }

    func operationMask(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func end(_ operation: NSDragOperation) {
        onEnd(self, operation)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        operationMask(for: context)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        end(operation)
    }
}

/// A view that can start a drag out of the shelf.
///
/// Clicks on its subviews go to it, except on buttons. It takes the first click while another app is active
/// (verification.md K2), and starts a drag only from a press it received itself: during an external
/// drag a stray `mouseDragged` can arrive without one (verification.md K3).
final class ShelfDragOriginView: NSView {
    /// Called once per press when the mouse has moved far enough to start a drag.
    var onDragOut: ((NSEvent) -> Void)?
    var onClick: ((_ command: Bool) -> Void)?
    /// Makes the menu for a secondary click.
    var onMenu: (() -> NSMenu?)?
    private var pressLocation: NSPoint?
    var drawsPlate = false

    override func draw(_ dirtyRect: NSRect) {
        guard drawsPlate else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16)
        NSColor.shelfPlate.setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        shape.stroke()
    }

    func cancelPress() {
        pressLocation = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        if let button = super.hitTest(point) as? NSButton { return button }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pressLocation = event.locationInWindow
    }

    private func reachedDragThreshold(from start: NSPoint, to event: NSEvent) -> Bool {
        hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressLocation, reachedDragThreshold(from: start, to: event) else { return }
        cancelPress()
        onDragOut?(event)
    }

    override func mouseUp(with event: NSEvent) {
        defer { cancelPress() }
        guard let onClick, let start = pressLocation, !reachedDragThreshold(from: start, to: event),
              visibleRect.contains(convert(event.locationInWindow, from: nil)),
              let superview, hitTest(superview.convert(event.locationInWindow, from: nil)) === self else { return }
        onClick(event.modifierFlags.contains(.command))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        cancelPress()
        return onMenu?() ?? super.menu(for: event)
    }
}
