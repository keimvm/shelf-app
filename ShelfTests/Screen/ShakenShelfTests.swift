import AppKit
import Testing
@testable import Shelf

/// A shelf that a shake brought up goes away with its drag, unless there is a reason to keep it (F7).
@MainActor
final class ShakenShelfTests: AppFixture {
    private let elsewhere = CGPoint(x: testScreen.minX + 5, y: testScreen.minY + 5)

    /// The shelf is there before the drop, and until then it does not even look at the list of types (N2).
    @Test(arguments: [NSPasteboard.PasteboardType.string, .URL, .fileURL])
    func contentsAreReadOnlyOnceDropped(type: NSPasteboard.PasteboardType) throws {
        let provider = PasteProvider()
        provider.values = [.string: "text", .URL: "https://example.org",
                           .fileURL: try files.makeFile("a.txt").absoluteString]
        beginDrag(of: provider.item(type))
        #expect(controller.isVisible && provider.requests.isEmpty)
        let drag = drag(over: overShelf)
        for _ in 0..<2 {
            #expect(pocket.draggingEntered(drag) == .copy)
            #expect(pocket.draggingUpdated(drag) == .copy)
            pocket.draggingExited(drag)
        }
        _ = pocket.draggingEntered(drag)
        #expect(drag.pasteboardUses == 0)
        // Listing the types supplies no contents either.
        #expect(clipboard.board.types?.contains(type) == true && provider.requests.isEmpty)

        #expect(pocket.performDragOperation(drag))
        #expect(drag.pasteboardUses == 1 && provider.requests.contains(type))
        pocket.draggingEnded(drag)
        release(at: overShelf)
        #expect(shelf.items.count == 1)
    }

    @Test func goesAwayWhenTheDragEndsElsewhere() {
        var visibility: [Bool] = []
        controller.onChange = { [unowned self] in visibility.append(controller.isVisible) }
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
        _ = pocket.draggingEntered(drag)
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
        _ = try clipboard.dropText("Note", into: shelf, using: controller.current.reader)
        beginDrag()
        release(at: elsewhere)
        #expect(controller.isVisible)
    }

    @Test func staysWhileAFileIsArrivingAndToTellThatItDidNot() async throws {
        let receiver = try controller.current.reader.receive(["late.txt"], into: shelf)
        beginDrag()
        release(at: elsewhere)
        #expect(controller.isVisible)
        controller.hide()
        await receiver.deliver(to: controller.current.reader, error: CocoaError(.userCancelled))
        beginDrag()
        release(at: elsewhere)
        #expect(controller.isVisible)
    }

    @Test func staysToTellWhyADropWasRefused() throws {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = pocket.draggingEntered(drag)
        // A file in place of the folder that a drop is saved to.
        try Data().write(to: files.storage.root)
        #expect(!pocket.performDragOperation(drag))
        pocket.draggingEnded(drag)
        release(at: overShelf)
        #expect(controller.isVisible && shelf.items.isEmpty)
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
            #expect(pocket.draggingEntered(drag) == .copy)
            for event in events {
                switch event {
                case .release: release(at: overShelf)
                case .exit: pocket.draggingExited(drag)
                case .drop: #expect(pocket.performDragOperation(drag))
                case .end: pocket.draggingEnded(drag)
                }
            }
            #expect(controller.isVisible)
            #expect(try shelf.items.map { try String(contentsOf: $0.url, encoding: .utf8) } == ["Dropped"])
            #expect(pocket.window?.isVisible == true)
            controller.current.clear()
            controller.current.finishRemoval()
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
        _ = pocket.draggingEntered(earlier)
        pocket.draggingExited(earlier)
        release(at: elsewhere)
        beginDrag()
        release(at: overShelf)
        #expect(controller.isVisible)
    }

    @Test(arguments: [true, false])
    func aWithdrawnOfferStillEndsTheShakenDrag(exits: Bool) {
        beginDrag()
        let drag = drag(over: overShelf)
        #expect(pocket.draggingEntered(drag) == .copy)
        drag.draggingSourceOperationMask = .link
        #expect(pocket.draggingUpdated(drag).isEmpty && !pocket.isTargeted)
        release(at: overShelf)
        if exits { pocket.draggingExited(drag) }
        pocket.draggingEnded(drag)
        #expect(!controller.isVisible && drag.pasteboardUses == 0)
    }

    @Test(arguments: [true, false])
    func goesAwayWhenTheDragWasCancelledOverIt(exits: Bool) {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = pocket.draggingEntered(drag)
        // Esc. The button is still down.
        if exits { pocket.draggingExited(drag) }
        pocket.draggingEnded(drag)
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
        _ = pocket.draggingEntered(drag)
        release(at: overShelf)
        #expect(controller.isVisible)
        pocket.draggingExited(drag)
        pocket.draggingEnded(drag)
        #expect(!controller.isVisible)
    }

    @Test(arguments: [true, false])
    func releaseCanArriveBeforeTheDragEntersTheShelf(cancelled: Bool) {
        beginDrag()
        let drag = drag(over: overShelf)
        release(at: overShelf)
        #expect(controller.isVisible)
        #expect(pocket.draggingEntered(drag) == .copy)
        if cancelled {
            pocket.draggingExited(drag)
        } else {
            #expect(pocket.performDragOperation(drag))
        }
        pocket.draggingEnded(drag)
        #expect(controller.isVisible == !cancelled)
        #expect(shelf.items.isEmpty == cancelled)
    }

    @Test func aLaterUnshakenDragCannotCancelAnUnconfirmedDrop() {
        beginDrag()
        release(at: overShelf)
        beginDrag(shaking: false)
        let later = drag(over: overShelf, sequence: 2)
        _ = pocket.draggingEntered(later)
        pocket.draggingEnded(later)
        release(at: overShelf)
        #expect(controller.isVisible)
    }

    @Test func aLateCancellationDoesNotHideARecalledShelf() {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = pocket.draggingEntered(drag)
        release(at: overShelf)
        controller.show(near: overShelf)
        pocket.draggingExited(drag)
        pocket.draggingEnded(drag)
        #expect(controller.isVisible)
    }

    @Test func aLateCancellationDoesNotHideAPendingFile() async throws {
        beginDrag()
        let drag = drag(over: overShelf)
        _ = pocket.draggingEntered(drag)
        release(at: overShelf)
        let receiver = try controller.current.reader.receive(["late.txt"], into: shelf)
        pocket.draggingExited(drag)
        pocket.draggingEnded(drag)
        #expect(controller.isVisible)
        await receiver.deliver(to: controller.current.reader, error: CocoaError(.userCancelled))
        #expect(controller.isVisible)
    }

    @Test func aLateCancellationDoesNotEndAnotherDrag() {
        beginDrag()
        let earlier = drag(over: overShelf)
        _ = pocket.draggingEntered(earlier)
        release(at: overShelf)
        controller.hide()
        beginDrag()
        let current = drag(over: overShelf, sequence: 2)
        _ = pocket.draggingEntered(current)
        pocket.draggingExited(earlier)
        pocket.draggingEnded(earlier)
        release(at: overShelf)
        #expect(controller.isVisible)
        pocket.draggingEnded(current)
        #expect(!controller.isVisible)
    }

    @Test func comingBackAfterLeavingIsNotACancelledDrag() {
        beginDrag()
        _ = pocket.draggingEntered(drag(over: overShelf))
        pocket.draggingExited(drag(over: point))
        release(at: overShelf)
        #expect(controller.isVisible)
        controller.hide()
        beginDrag()
        let drag = drag(over: overShelf)
        _ = pocket.draggingEntered(drag)
        pocket.draggingExited(drag)
        _ = pocket.draggingEntered(drag)
        release(at: overShelf)
        #expect(controller.isVisible)
    }

    @Test func staysWhenTheEndOfTheDragIsNotReported() {
        beginDrag()
        session.dragMonitor.stop()
        release(at: elsewhere)
        #expect(controller.isVisible)
        // The next drag does not stand in for the lost one.
        beginDrag(shaking: false)
        release(at: elsewhere)
        #expect(controller.isVisible)
    }
}
