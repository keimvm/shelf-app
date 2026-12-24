import AppKit
import Testing
@testable import Shelf

/// Steps the animation by hand, so that the results do not depend on the speed of the Mac or its settings.
@Suite(.serialized)
@MainActor
final class ShelfMotionTests {
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private let controller: ShelfController
    private let area = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    private var time: CFTimeInterval = 100
    private static let frame = 1.0 / 120
    private var shelf: Shelf { controller.current.shelf }
    private var motion: PanelMotion { controller.motion }
    private var content: ShelfViewController { controller.viewController! }
    private var pocket: PocketView { content.pocket }
    private var cat: NSWindow { pocket.window! }
    private var panel: NSWindow { content.view.window! }

    init() {
        controller = ShelfController(testing: files.storage)
        motion.clock = { [unowned self] in time }
        motion.reducesMotion = { false }
    }

    isolated deinit {
        motion.clock = { 0 }
        controller.hide()
        motion.finish()
    }

    private func point(_ x: CGFloat, _ y: CGFloat = 0.5) -> CGPoint {
        CGPoint(x: (area.minX + area.width * x).rounded(), y: (area.minY + area.height * y).rounded())
    }

    private func advance(_ seconds: CFTimeInterval) {
        time += seconds
        motion.advance(to: time)
    }

    private func advanceHalfwayThroughClosing() {
        advance(PanelMotion.closingTime / 2)
        #expect(motion.isRunning)
    }

    /// Shows the cat and opens the shelf, both without any motion left.
    private func unfold(near point: CGPoint) {
        controller.unfold(near: point)
        advance(1)
    }

    private func dropText(_ count: Int) throws {
        for _ in 0..<count { _ = try clipboard.dropText("Note", into: shelf, using: controller.current.reader) }
    }

    /// What the animation shows: the share of the full size, and how opaque it is.
    private struct Look: Equatable {
        let scale: CGFloat
        let opacity: Float
    }

    private func look(of view: NSView) -> Look {
        Look(scale: view.layer!.affineTransform().a, opacity: view.layer!.opacity)
    }

    /// Where the view is shown on the screen.
    private func place(of view: NSView) -> CGRect {
        view.bounds.applying(view.layer!.affineTransform()).offsetBy(dx: view.window!.frame.minX, dy: view.window!.frame.minY)
    }

    /// Checks everything that an animation can leave behind.
    private func expectAtRest(visible: Bool, open: Bool = false, _ comment: Comment? = nil) {
        #expect(controller.isVisible == visible && controller.isOpen == open, comment)
        #expect(cat.isVisible == visible && panel.isVisible == open, comment)
        #expect(panel.parent === (open ? cat : nil) && !motion.isRunning, comment)
        #expect(pocket.isOpen == open && cat.frame.height == (open ? PocketView.openHeight : PocketView.size.height), comment)
        for view in [pocket, content.view] {
            #expect(look(of: view) == Look(scale: 1, opacity: 1), comment)
            #expect(view.subviews.allSatisfy { $0.layer?.opacity ?? 1 == 1 }, comment)
        }
        if open { #expect(!panel.ignoresMouseEvents, comment) }
    }

    @Test func theFirstDisplayShowsNeitherTheCatNorTheShelfInFull() {
        controller.show(near: point(0.15))
        advance(0.03)
        var before = look(of: pocket)
        #expect(before.scale < 1)
        // The display cycle does this once for every new window, at a time of its own.
        cat.displayIfNeeded()
        #expect(look(of: pocket) == before)
        advance(1)
        controller.open()
        advance(0.03)
        before = look(of: content.view)
        #expect(before.scale < 1)
        panel.displayIfNeeded()
        #expect(look(of: content.view) == before)
    }

    @Test func theCatAndShelfFinishOpeningAndClosingOnTime() {
        controller.unfold(near: point(0.3))
        advance(0.135 - Self.frame)
        #expect(look(of: pocket).scale < 1 && look(of: content.view).scale < 1)
        advance(2 * Self.frame)
        expectAtRest(visible: true, open: true)

        controller.hide()
        advance(0.09 - Self.frame)
        #expect(cat.isVisible && panel.isVisible)
        advance(2 * Self.frame)
        expectAtRest(visible: false)
    }

    @Test func hidingAfterOneFrameTakesOnlyTheMinimumTime() {
        controller.show(near: point(0.3))
        advance(Self.frame)
        controller.hide()
        advance(0.04 - Self.frame)
        #expect(cat.isVisible)
        advance(2 * Self.frame)
        expectAtRest(visible: false)
    }

    @Test(arguments: Array(stride(from: 5, to: 100, by: 5)), [false, true])
    func turningBackStartsFromWhatIsShown(percent: Int, opensShelf: Bool) {
        controller.show(near: point(0.3))
        if opensShelf {
            advance(1)
            controller.open()
        }
        let view = opensShelf ? content.view : pocket
        let window = opensShelf ? panel : cat
        let frame = window.frame
        advance(PanelMotion.openingTime * Double(percent) / 100)
        var last = look(of: view)
        opensShelf ? controller.fold() : controller.hide()
        #expect(look(of: view) == last)
        #expect(opensShelf ? !controller.isOpen && controller.isVisible : !controller.isVisible)
        advance(Self.frame * 2)
        #expect(window.isVisible && look(of: view).scale <= last.scale)
        last = look(of: view)
        opensShelf ? controller.open() : controller.show(near: point(0.3))
        #expect(look(of: view) == last)
        while motion.isRunning {
            advance(Self.frame)
            #expect(look(of: view).scale >= last.scale && look(of: view).opacity >= last.opacity)
            last = look(of: view)
        }
        expectAtRest(visible: true, open: opensShelf)
        #expect(window.frame == frame)
    }

    @Test func theShelfGrowsOutOfTheHeadOfTheCat() {
        // Near the edge of the screen the shelf is not in the middle above the cat.
        for x in [0.5, 0.02] {
            controller.show(near: point(x))
            advance(1)
            controller.open()
            advance(0.02)
            let small = place(of: content.view)
            #expect(small.width < panel.frame.width)
            #expect(small.minY == cat.frame.minY + PocketView.shelfLine)
            #expect(small.minX <= cat.frame.midX && cat.frame.midX <= small.maxX)
            advance(1)
            expectAtRest(visible: true, open: true)
            #expect(area.contains(panel.frame))
        }
    }

    @Test func hidingClosesTheOpenShelfAlongWithTheCat() {
        unfold(near: point(0.3))
        controller.hide()
        #expect(panel.isVisible && cat.isVisible && panel.ignoresMouseEvents && !controller.isVisible)
        advanceHalfwayThroughClosing()
        // Called back it is folded.
        controller.show(near: point(0.3))
        advance(1)
        expectAtRest(visible: true)
        controller.hide()
        advance(1)
        expectAtRest(visible: false)
    }

    @Test(arguments: [true, false], [true, false])
    func foldingEndsAPressEvenWhenTheShelfReopensBeforeMouseUp(whileClosing: Bool, hides: Bool) throws {
        unfold(near: point(0.3))
        try dropText(1)
        content.view.layoutSubtreeIfNeeded()
        let card = try content.cell(0).view
        panel.sendEvent(try event(.leftMouseDown, in: card, y: 70))
        hides ? controller.hide() : controller.fold()
        if whileClosing { advanceHalfwayThroughClosing() } else { advance(1) }
        unfold(near: point(0.3))
        panel.sendEvent(try event(.leftMouseUp, in: card, y: 70))
        #expect(content.selectedIDs.isEmpty)
        panel.sendEvent(try event(.leftMouseDown, in: card, y: 70))
        panel.sendEvent(try event(.leftMouseUp, in: card, y: 70))
        #expect(content.selectedIDs == shelf.items.map(\.id))
    }

    @Test func aPressOnThePapersEndsWithTheCat() throws {
        controller.show(near: point(0.3))
        advance(1)
        try dropText(1)
        var drags = 0
        pocket.papers.onDragOut = { _ in drags += 1 }
        pocket.papers.mouseDown(with: try event(.leftMouseDown, in: pocket.papers))
        controller.hide()
        advanceHalfwayThroughClosing()
        controller.show(near: point(0.3))
        advance(1)
        pocket.papers.mouseDragged(with: try event(.leftMouseDragged, in: pocket.papers, x: 60))
        #expect(drags == 0)
        pocket.papers.mouseDown(with: try event(.leftMouseDown, in: pocket.papers))
        pocket.papers.mouseDragged(with: try event(.leftMouseDragged, in: pocket.papers, x: 60))
        #expect(drags == 1)
    }

    @Test func aPressBeforeHidingCannotStartADragOfTheResult() throws {
        unfold(near: point(0.3))
        try dropText(1)
        try content.cell(0).onSelect?(shelf.items[0].id, true)
        try content.press("HTML ファイルにする")
        let result = try #require(content.htmlOrigin)
        var drags = 0
        result.onDragOut = { _ in drags += 1 }
        result.mouseDown(with: try event(.leftMouseDown, in: result))
        controller.hide()
        advanceHalfwayThroughClosing()
        unfold(near: point(0.3))
        #expect(content.htmlOrigin === result)
        result.mouseDragged(with: try event(.leftMouseDragged, in: result, x: 40))
        #expect(drags == 0)
    }

    @Test func reopeningWhileClosingDoesNotBringBackADropFailure() throws {
        controller.show(near: point(0.3))
        advance(1)
        clipboard.board.clearContents()
        clipboard.board.setString("Note", forType: .string)
        try Data().write(to: files.storage.root)
        try #require(pocket.onDrop?(clipboard.board) == false)
        // The cat has no room for the reason.
        #expect(controller.isOpen && !content.cat.status.isUnused && !panel.isKeyWindow)
        advance(1)
        controller.hide()
        advanceHalfwayThroughClosing()
        unfold(near: point(0.3))
        #expect(content.cat.status.isUnused)
    }

    @Test func callingTheCatElsewhereMovesItWithoutRestartingTheAnimation() {
        controller.show(near: point(0.3))
        advance(0.05)
        let before = look(of: pocket)
        let left = cat.frame.minX
        controller.show(near: point(0.3))
        #expect(look(of: pocket) == before)
        controller.show(near: point(0.02))
        #expect(look(of: pocket) == before && cat.frame.minX < left)
        advance(1)
        expectAtRest(visible: true)
    }

    @Test func newItemsAndSizesDoNotShowTheShelfInFullDuringTheAnimation() throws {
        controller.show(near: point(0.3))
        advance(1)
        controller.open()
        advance(0.05)
        let height = panel.frame.height, bottom = panel.frame.minY
        let before = look(of: content.view)
        try dropText(content.shelfLayout.columns + 1)
        #expect(panel.frame.height > height && panel.frame.minY == bottom)
        #expect(look(of: content.view) == before)
        controller.layout = ShelfLayout(columns: 2, cardSize: .tiny)
        #expect(panel.frame.width == ShelfLayout(columns: 2, cardSize: .tiny).size.width)
        #expect(look(of: content.view) == before)
        advance(1)
        expectAtRest(visible: true, open: true)
    }

    @Test func turningOnReduceMotionEndsTheAnimationInProgress() {
        controller.show(near: point(0.3))
        advance(1)
        controller.hide()
        advanceHalfwayThroughClosing()
        motion.reducesMotion = { true }
        controller.show(near: point(0.3))
        expectAtRest(visible: true)
        controller.open()
        expectAtRest(visible: true, open: true)
        motion.reducesMotion = { false }
        controller.fold()
        advanceHalfwayThroughClosing()
        motion.reducesMotion = { true }
        controller.hide()
        expectAtRest(visible: false)
    }

    /// Any order of calls, at any time, ends with the shelf where and how the last ones left it.
    @Test(arguments: 1...12, [false, true])
    func manyCallsInARowEndWithTheLastOnes(seed: UInt64, reduced: Bool) throws {
        motion.reducesMotion = { reduced }
        var random = Seeded(state: seed)
        var visible = false, open = false
        var steps: [String] = []

        func show(_ call: (CGPoint) -> Void, near point: CGPoint) {
            if !controller.contains(point) { open = false }
            call(point)
            visible = true
        }

        for _ in 0..<60 {
            let place = point([0.05, 0.2, 0.5].randomElement(using: &random)!)
            let step = Int.random(in: 0..<11, using: &random)
            switch step {
            case 0, 1:
                if visible { controller.toggle(near: place); (visible, open) = (false, false) } else { show(controller.toggle, near: place) }
            case 2: show(controller.show, near: place)
            case 3: controller.hide(); (visible, open) = (false, false)
            case 4:
                let kept = visible || !shelf.items.isEmpty
                show(controller.showForDrag, near: place)
                if Bool.random(using: &random) {
                    controller.dragEnded(at: CGPoint(x: area.maxX, y: area.minY))
                    visible = kept
                }
            case 5: if shelf.items.count < 8 { try dropText(1) }
            case 6: controller.layout = [ShelfLayout(), ShelfLayout(columns: 2, cardSize: .tiny)].randomElement(using: &random)!
            case 7, 8: controller.open(); open = visible
            case 9: controller.fold(); open = false
            default: advance(.random(in: 0...0.12, using: &random))
            }
            steps.append("\(step)")
            let comment = Comment(rawValue: "seed \(seed): \(steps.joined(separator: " "))")
            guard controller.viewController != nil else { continue }
            #expect(controller.isVisible == visible && controller.isOpen == open && pocket.isOpen == open, comment)
            #expect(area.contains(cat.frame), comment)
            if open {
                #expect(panel.parent === cat && !panel.ignoresMouseEvents && area.contains(panel.frame), comment)
                #expect(panel.frame.minY == cat.frame.minY + PocketView.shelfLine, comment)
                #expect(panel.frame.size == content.panelSize, comment)
            }
            #expect(!reduced || !motion.isRunning, comment)
        }
        advance(1)
        guard controller.viewController != nil else { return }
        expectAtRest(visible: visible, open: open, "seed \(seed): \(steps.joined(separator: " "))")
    }
}

/// SplitMix64, so that a failing sequence can be run again.
struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
