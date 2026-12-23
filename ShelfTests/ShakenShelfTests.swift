import AppKit
import Testing
@testable import Shelf

/// A shelf that a shake brought up goes away with its drag, unless there is a reason to keep it (F7).
@Suite(.serialized)
@MainActor
final class ShakenShelfTests {
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private let controller: ShelfController
    private var changes = 0
    private lazy var monitor = GlobalDragMonitor(sensitivity: { .standard }, dragChangeCount: { [unowned self] in changes })
    /// Where the shake happens.
    private let point: CGPoint
    private let elsewhere: CGPoint

    init() {
        controller = ShelfController(storage: files.storage)
        controller.motion.reducesMotion = { true }
        let area = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        point = CGPoint(x: area.minX + 80, y: area.midY)
        elsewhere = CGPoint(x: area.minX + 5, y: area.minY + 5)
        monitor.onShake = { [controller] in controller.showForDrag(near: $0) }
        monitor.onShakenDragEnd = { [controller] in controller.dragEnded(at: $0) }
        monitor.onReset = { [controller] in controller.resetDrag() }
        monitor.isOverShelf = { [controller] in controller.contains($0) }
    }

    isolated deinit {
        controller.hide()
    }

    private var overShelf: CGPoint { CGPoint(x: point.x + ShelfController.gap + 60, y: point.y) }
    private var dropView: ShelfDropView {
        controller.viewController!.view.subviews.compactMap { $0 as? ShelfDropView }.first!
    }

    /// Presses the button in another app and starts a drag there. The shake ends at `point`.
    private func beginDrag(shaking: Bool = true) {
        monitor.handle(.down, at: point, time: 0, inThisApp: false)
        changes += 1
        for step in 1...(shaking ? 6 : 1) {
            monitor.handle(.dragged, at: CGPoint(x: point.x - CGFloat(step % 2) * 60, y: point.y), time: Double(step) * 0.05, inThisApp: false)
        }
    }

    private func release(at point: CGPoint) {
        monitor.handle(.up, at: point, time: 1, inThisApp: false)
    }

    private func drag(over point: CGPoint, sequence: Int = 1) -> FakeDrag {
        clipboard.board.clearContents()
        clipboard.board.setString("Dropped", forType: .string)
        return FakeDrag(clipboard.board, at: controller.viewController!.view.window!.convertPoint(fromScreen: point), sequence: sequence)
    }

    @Test func goesAwayWhenTheDragEndsElsewhere() {
        var visibility: [Bool] = []
        controller.onChange = { [unowned controller] in visibility.append(controller.isVisible) }
        for _ in 1...2 {
            beginDrag()
            #expect(controller.isVisible)
            release(at: elsewhere)
            #expect(!controller.isVisible)
        }
        #expect(visibility == [true, false, true, false])
    }

    @Test func passingOverTheShelfOnTheWayDoesNotKeepIt() {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = dropView.draggingEntered(drag)
        // The drop view can hear only later that the drag has left.
        release(at: elsewhere)
        #expect(!controller.isVisible)
    }

    @Test func staysWhenTurnedOffInTheSettings() {
        controller.hidesWhenEmpty = false
        beginDrag()
        release(at: elsewhere)
        #expect(controller.isVisible)
    }

    @Test func staysWhenOpenedByHandAndOnlyMovedByTheShake() {
        for drags in 1...2 {
            controller.show(near: elsewhere)
            beginDrag()
            #expect(controller.contains(overShelf))
            release(at: elsewhere)
            #expect(controller.isVisible, "\(drags)")
        }
        beginDrag(shaking: false)
        release(at: elsewhere)
        #expect(controller.isVisible)
    }

    @Test(arguments: [false, true])
    func staysWhenCalledAgainDuringTheDrag(hidingFirst: Bool) {
        beginDrag()
        if hidingFirst {
            controller.toggle(near: point)
            controller.toggle(near: point)
        } else {
            // Reopening the app, or a menu command, over the shelf leaves it where it is.
            controller.show(near: overShelf)
        }
        release(at: elsewhere)
        #expect(controller.isVisible)
    }

    @Test func staysWithItemsFromBefore() throws {
        _ = try clipboard.dropText("Note", into: controller.shelf, using: controller.reader)
        beginDrag()
        release(at: elsewhere)
        #expect(controller.isVisible)
    }

    @Test func staysWhileAFileIsArrivingAndToTellThatItDidNot() async throws {
        let receiver = try controller.reader.receive(["late.txt"], into: controller.shelf)
        beginDrag()
        release(at: elsewhere)
        #expect(controller.isVisible)
        controller.hide()
        await receiver.deliver(to: controller.reader, error: CocoaError(.userCancelled))
        beginDrag()
        release(at: elsewhere)
        #expect(controller.isVisible)
    }

    @Test func staysToTellWhyADropWasRefused() throws {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = dropView.draggingEntered(drag)
        // A file in place of the folder that a drop is saved to.
        try Data().write(to: files.storage.root)
        #expect(!dropView.performDragOperation(drag))
        dropView.draggingEnded(drag)
        release(at: overShelf)
        #expect(controller.isVisible && controller.shelf.items.isEmpty)
    }

    enum Event: CaseIterable { case release, exit, drop, end }

    /// The order in which the release and the drop are reported is not documented.
    @Test(arguments: [
        [Event.release, .drop, .end], [.drop, .release, .end], [.drop, .end, .release], [.release, .end, .drop],
        [.end, .release, .drop], [.end, .drop, .release], [.exit, .release, .drop], [.exit, .drop, .release],
        [.release, .exit, .end, .drop],
    ])
    func aDropStaysOnAVisibleShelfInAnyOrder(events: [Event]) throws {
        for reduced in [true, false] {
            controller.motion.reducesMotion = { reduced }
            beginDrag()
            let drag = drag(over: overShelf)
            #expect(dropView.draggingEntered(drag) == .copy)
            for event in events {
                switch event {
                case .release: release(at: overShelf)
                case .exit: dropView.draggingExited(drag)
                case .drop: #expect(dropView.performDragOperation(drag))
                case .end: dropView.draggingEnded(drag)
                }
            }
            #expect(controller.isVisible)
            #expect(try controller.shelf.items.map { try String(contentsOf: $0.url, encoding: .utf8) } == ["Dropped"])
            #expect(controller.viewController?.view.window?.ignoresMouseEvents == false)
            controller.clear()
            controller.finishRemoval()
            controller.hide()
            controller.motion.finish()
        }
    }

    /// Without word from the drop view, a release over the shelf can be a drop that is still on its way.
    @Test func staysAfterAReleaseOverItWithoutADrop() {
        beginDrag()
        release(at: overShelf)
        #expect(controller.isVisible)
        controller.hide()
        // What the view heard about an earlier drag does not count.
        beginDrag()
        let earlier = drag(over: overShelf)
        _ = dropView.draggingEntered(earlier)
        dropView.draggingExited(earlier)
        release(at: elsewhere)
        beginDrag()
        release(at: overShelf)
        #expect(controller.isVisible)
    }

    @Test(arguments: [true, false])
    func goesAwayWhenTheDragWasCancelledOverIt(exits: Bool) {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = dropView.draggingEntered(drag)
        // Esc. The button is still down.
        if exits { dropView.draggingExited(drag) }
        dropView.draggingEnded(drag)
        #expect(controller.isVisible)
        release(at: overShelf)
        #expect(!controller.isVisible)
    }

    // Esc over the shelf sent the mouse-up before draggingExited and draggingEnded (verification.md §50).
    @Test(arguments: [true, false])
    func goesAwayWhenCancellationArrivesAfterRelease(reduced: Bool) {
        controller.motion.reducesMotion = { reduced }
        beginDrag()
        let drag = drag(over: overShelf)
        _ = dropView.draggingEntered(drag)
        release(at: overShelf)
        #expect(controller.isVisible)
        dropView.draggingExited(drag)
        dropView.draggingEnded(drag)
        #expect(!controller.isVisible)
    }

    @Test(arguments: [true, false])
    func releaseCanArriveBeforeTheDragEntersTheShelf(cancelled: Bool) {
        beginDrag()
        let drag = drag(over: overShelf)
        release(at: overShelf)
        #expect(controller.isVisible)
        #expect(dropView.draggingEntered(drag) == .copy)
        if cancelled {
            dropView.draggingExited(drag)
        } else {
            #expect(dropView.performDragOperation(drag))
        }
        dropView.draggingEnded(drag)
        #expect(controller.isVisible == !cancelled)
        #expect(controller.shelf.items.isEmpty == cancelled)
    }

    @Test func aLaterUnshakenDragCannotCancelAnUnconfirmedDrop() {
        beginDrag()
        release(at: overShelf)
        beginDrag(shaking: false)
        let later = drag(over: overShelf, sequence: 2)
        _ = dropView.draggingEntered(later)
        dropView.draggingEnded(later)
        release(at: overShelf)
        #expect(controller.isVisible)
    }

    @Test func aLateCancellationDoesNotHideARecalledShelf() {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = dropView.draggingEntered(drag)
        release(at: overShelf)
        controller.show(near: overShelf)
        dropView.draggingExited(drag)
        dropView.draggingEnded(drag)
        #expect(controller.isVisible)
    }

    @Test func aLateCancellationDoesNotHideAPendingFile() async throws {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = dropView.draggingEntered(drag)
        release(at: overShelf)
        let receiver = try controller.reader.receive(["late.txt"], into: controller.shelf)
        dropView.draggingExited(drag)
        dropView.draggingEnded(drag)
        #expect(controller.isVisible)
        await receiver.deliver(to: controller.reader, error: CocoaError(.userCancelled))
        #expect(controller.isVisible)
    }

    @Test func aLateCancellationDoesNotEndAnotherDrag() {
        beginDrag()
        let earlier = drag(over: overShelf)
        _ = dropView.draggingEntered(earlier)
        release(at: overShelf)
        controller.hide()
        beginDrag()
        let current = drag(over: overShelf, sequence: 2)
        _ = dropView.draggingEntered(current)
        dropView.draggingExited(earlier)
        dropView.draggingEnded(earlier)
        release(at: overShelf)
        #expect(controller.isVisible)
        dropView.draggingEnded(current)
        #expect(!controller.isVisible)
    }

    @Test func comingBackAfterLeavingIsNotACancelledDrag() {
        beginDrag()
        _ = dropView.draggingEntered(drag(over: overShelf))
        dropView.draggingExited(drag(over: point))
        release(at: overShelf)
        #expect(controller.isVisible)
        controller.hide()
        beginDrag()
        let drag = drag(over: overShelf)
        _ = dropView.draggingEntered(drag)
        dropView.draggingExited(drag)
        _ = dropView.draggingEntered(drag)
        release(at: overShelf)
        #expect(controller.isVisible)
    }

    @Test func staysWhenTheEndOfTheDragIsNotReported() {
        beginDrag()
        monitor.stop()
        release(at: elsewhere)
        #expect(controller.isVisible)
        // The next drag does not stand in for the lost one.
        beginDrag(shaking: false)
        release(at: elsewhere)
        #expect(controller.isVisible)
    }
}

/// A drag from another app.
@MainActor
private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation = .copy
    var draggedImageLocation: NSPoint { draggingLocation }
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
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
