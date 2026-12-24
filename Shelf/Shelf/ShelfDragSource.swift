import AppKit

/// Source of one drag out of a shelf (F6). Other apps are only offered `.copy`, so none can move an
/// original (N1, verification.md U3). Inside this app only another cat can take the items (F37).
final class ShelfDragSource: NSObject, NSDraggingSource {
    let announcement: String
    /// The items of the shelf that the drag carries. The result of a tool has none.
    let items: [ShelfItem]
    let ids: [ShelfItem.ID]
    /// Another cat has taken the items, so nothing has left the app.
    var wentToCat = false
    /// Called when the session ends with the operation the destination performed (empty if none).
    private let onEnd: (ShelfDragSource, NSDragOperation) -> Void

    init(announcement: String, items: [ShelfItem] = [], onEnd: @escaping (ShelfDragSource, NSDragOperation) -> Void) {
        self.announcement = announcement
        self.items = items
        ids = items.map(\.id)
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
        context == .outsideApplication ? .copy : items.isEmpty ? [] : .private
    }

    func end(_ operation: NSDragOperation) {
        onEnd(self, wentToCat ? [] : operation)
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
final class ShelfDragOriginView: NSView, PointedView {
    enum CardAction {
        case select, toggle, open
    }

    /// Called once per press when the mouse has moved far enough to start a drag.
    var onDragOut: ((NSEvent) -> Void)?
    var onClick: ((CardAction) -> Void)?
    var onQuickLook: (() -> Void)?
    /// Makes the menu for a secondary click.
    var onMenu: (() -> NSMenu?)?
    private var press: NSEvent? { didSet { if drawsPlate { needsDisplay = true } } }
    private var firstClickTime: TimeInterval?
    var awaitsSecondClick: Bool { firstClickTime != nil }
    var drawsPlate = false
    var isPointed = false { didSet { if drawsPlate, isPointed != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        if drawsPlate { ShelfFace(isPointed: isPointed, isPressed: press != nil).draw(in: bounds, radius: 16) }
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelPress()
    }

    func cancelPress() {
        dropPress()
        firstClickTime = nil
    }

    /// Forgets the press, but not the click before it.
    func dropPress() { press = nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        if let button = super.hitTest(point) as? NSButton { return button }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        guard !isHiddenOrHasHiddenAncestor, let onClick else { return false }
        cancelPress()
        onClick(.select)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if press != nil { cancelPress() }
        press = event
    }

    private func reachedDragThreshold(from start: NSPoint, to event: NSEvent) -> Bool {
        hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, reachedDragThreshold(from: press.locationInWindow, to: event) else { return }
        cancelPress()
        onDragOut?(event)
    }

    override func mouseUp(with event: NSEvent) {
        let down = press
        let previous = firstClickTime
        cancelPress()
        guard let onClick, let down, !reachedDragThreshold(from: down.locationInWindow, to: event),
              visibleRect.contains(convert(event.locationInWindow, from: nil)),
              let superview, hitTest(superview.convert(event.locationInWindow, from: nil)) === self else { return }
        let modifiers = down.modifierFlags.union(event.modifierFlags)
        if modifiers.isDisjoint(with: [.command, .control, .option, .shift, .function]), down.clickCount == event.clickCount {
            if event.clickCount == 1 {
                firstClickTime = event.timestamp
            } else if event.clickCount == 2, let previous, down.timestamp - previous <= NSEvent.doubleClickInterval {
                onClick(.open)
                return
            }
        }
        onClick(event.modifierFlags.contains(.command) ? .toggle : .select)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        cancelPress()
        return onMenu?() ?? super.menu(for: event)
    }

    override func quickLook(with event: NSEvent) {
        guard let onQuickLook else { return super.quickLook(with: event) }
        cancelPress()
        onQuickLook()
    }
}
