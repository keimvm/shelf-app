import AppKit
import Testing
@testable import Shelf

/// External drags are negotiated without asking their source for any data (F5, N2).
@MainActor
struct DropTargetTests {
    private let clipboard = TestClipboard()
    private let target = DropTargetView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

    private nonisolated static let offers: [(NSDragOperation, NSDragOperation)] = [
        (.copy, .copy),
        ([.copy, .generic, .move], .copy),
        (.generic, .generic), // Finder
        ([.generic, .link], .generic),
        (.move, []), (.link, []), (.private, []), ([], []),
    ]

    @Test(arguments: offers)
    func onlyCopyOrGenericCanReachTheDrop(offered: NSDragOperation, expected: NSDragOperation) {
        let drag = TestDrag(clipboard.board)
        drag.draggingSourceOperationMask = offered
        var drops = 0
        target.onDrop = { board in
            #expect(board === clipboard.board)
            drops += 1
            return true
        }

        #expect(target.draggingEntered(drag) == expected)
        #expect(target.draggingUpdated(drag) == expected)
        #expect(target.isTargeted == !expected.isEmpty)
        #expect(drag.pasteboardUses == 0 && drops == 0)
        if !expected.isEmpty {
            #expect(target.performDragOperation(drag))
            #expect(drag.pasteboardUses == 1 && drops == 1)
        }
        #expect(!target.isTargeted)
    }

    @Test func aChangedOfferRemovesAndRestoresTheOutlineWithoutReadingAnything() {
        let drag = TestDrag(clipboard.board)
        #expect(target.draggingEntered(drag) == .copy)
        drag.draggingSourceOperationMask = .move
        #expect(target.draggingUpdated(drag).isEmpty && !target.isTargeted)
        drag.draggingSourceOperationMask = .generic
        #expect(target.draggingUpdated(drag) == .generic && target.isTargeted)
        target.draggingExited(drag)
        #expect(!target.isTargeted && drag.pasteboardUses == 0)
    }

    @Test func aLateExitCannotCancelANewerDrag() {
        let first = TestDrag(clipboard.board, sequence: 1)
        let next = TestDrag(clipboard.board, sequence: 2)
        var cancelled = false
        #expect(target.draggingEntered(first) == .copy)
        target.ifDragCancelled { cancelled = true; return nil }
        #expect(target.draggingEntered(next) == .copy)
        target.draggingExited(first)
        target.draggingEnded(first)
        #expect(target.isTargeted)
        target.draggingEnded(next)
        #expect(!target.isTargeted && !cancelled)
        #expect(first.pasteboardUses == 0 && next.pasteboardUses == 0)
    }
}
