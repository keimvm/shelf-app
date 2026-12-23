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
    private var shelf: Shelf { controller.shelf }
    private var motion: CatPunchPanel { controller.motion }
    private var view: NSView { controller.viewController!.view }
    private var panel: NSWindow { view.window! }

    init() {
        controller = ShelfController(storage: files.storage)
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

    private func dropText(_ count: Int) throws {
        for _ in 0..<count { _ = try clipboard.dropText("Note", into: shelf, using: controller.reader) }
    }

    /// What the animation shows: where the shelf is on the screen, its share of the full size, and how opaque it is.
    private struct Look: Equatable {
        let left, top, width, height: CGFloat
        let opacity: Float
        /// Unknown until AppKit has made the layer.
        let content: Float?

        /// The same share of the full size, wherever and however large that is. The room that the paw takes above
        /// the shelf is the same for any height.
        func isAsOpen(as other: Look) -> Bool {
            abs(width - other.width) < 0.001 && abs(height - other.height) < 0.01 && opacity == other.opacity
                && (content == nil || other.content == nil || content == other.content)
        }
    }

    private var look: Look {
        let transform = view.layer!.affineTransform()
        let shown = view.bounds.applying(transform).offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
        return Look(left: shown.minX, top: shown.maxY, width: transform.a, height: transform.d, opacity: view.layer!.opacity,
                    content: view.subviews.first { $0 is ShelfDropView }!.layer?.opacity)
    }

    /// How far the top edge has moved in one frame, in points. What can hardly be seen counts for less.
    private func climb(from last: Look) -> CGFloat {
        abs(look.top - last.top) * CGFloat(max(look.opacity, last.opacity))
    }

    /// Checks everything that an animation can leave behind.
    private func expectAtRest(visible: Bool, _ comment: Comment? = nil) {
        #expect(controller.isVisible == visible, comment)
        #expect(panel.isVisible == visible, comment)
        #expect(panel.childWindows?.isEmpty != false && !motion.isVisible, comment)
        #expect(!panel.ignoresMouseEvents && motion.lift == 0, comment)
        #expect(view.layer!.affineTransform().isIdentity, comment)
        #expect(view.layer!.opacity == 1 && view.subviews.allSatisfy { $0.layer?.opacity ?? 1 == 1 }, comment)
    }

    @Test func theFirstDisplayDoesNotShowTheShelfInFull() {
        controller.show(near: point(0.15))
        advance(0.03)
        let before = look
        // The display cycle does this once for every new window, at a time of its own.
        panel.displayIfNeeded()
        #expect(look == before)
    }

    @Test(arguments: Array(stride(from: 0.01, to: 0.32, by: 0.02)))
    func hidingAShelfThatIsStillOpeningClosesItFromThere(seconds: Double) {
        controller.show(near: point(0.15))
        advance(seconds)
        var last = look
        controller.hide()
        #expect(look == last)
        #expect(!controller.isVisible && panel.ignoresMouseEvents && panel.childWindows == [motion])
        while panel.isVisible {
            advance(Self.frame)
            guard panel.isVisible else { break }
            // The paw hits the bar once more, which can widen the shelf a little.
            #expect(look.width < last.width + 0.026)
            #expect(climb(from: last) < 7)
            last = look
        }
        expectAtRest(visible: false)
    }

    @Test(arguments: Array(stride(from: 0.01, to: 0.25, by: 0.02)))
    func showingAShelfThatIsStillClosingOpensItFromThere(seconds: Double) {
        controller.show(near: point(0.15))
        advance(1)
        let place = panel.frame
        controller.hide()
        advance(seconds)
        var last = look
        controller.show(near: point(0.15))
        #expect(look == last)
        #expect(controller.isVisible && panel.isVisible && !panel.ignoresMouseEvents && panel.childWindows == [motion])
        for _ in 0..<40 {
            advance(Self.frame)
            #expect(look.width > last.width - 0.026)
            #expect(climb(from: last) < 7)
            #expect(look.opacity >= last.opacity)
            last = look
        }
        expectAtRest(visible: true)
        #expect(panel.frame == place)
    }

    @Test(arguments: [0.1, 0.4], [true, false])
    func hidingEndsAPressEvenWhenTheShelfReopensBeforeMouseUp(delay: Double, onCard: Bool) throws {
        controller.show(near: point(0.15))
        advance(1)
        try dropText(1)
        view.layoutSubtreeIfNeeded()
        let content = try #require(controller.viewController)
        let origin: NSView = onCard ? try content.cell(0).view : try #require(content.dragAllOrigin)
        panel.sendEvent(try event(.leftMouseDown, in: origin))
        controller.hide()
        advance(delay)
        controller.show(near: point(0.15))
        advance(1)
        panel.sendEvent(try event(.leftMouseUp, in: origin))
        #expect(content.selectedIDs.isEmpty)
        panel.sendEvent(try event(.leftMouseDown, in: origin))
        panel.sendEvent(try event(.leftMouseUp, in: origin))
        #expect(content.selectedIDs == shelf.items.map(\.id))
    }

    @Test func aPressBeforeHidingCannotStartADragOfTheResult() throws {
        controller.show(near: point(0.15))
        advance(1)
        try dropText(1)
        let content = try #require(controller.viewController)
        try content.cell(0).onSelect?(shelf.items[0].id, true)
        try content.press("HTML ファイルにする")
        let result = try #require(content.htmlOrigin)
        var drags = 0
        result.onDragOut = { _ in drags += 1 }
        result.mouseDown(with: try event(.leftMouseDown, in: result))
        controller.hide()
        advance(0.1)
        controller.show(near: point(0.15))
        advance(1)
        #expect(content.htmlOrigin === result)
        result.mouseDragged(with: try event(.leftMouseDragged, in: result, x: 40))
        #expect(drags == 0)
    }

    @Test func reopeningWhileClosingDoesNotBringBackADropFailure() throws {
        controller.show(near: point(0.15))
        advance(1)
        let content = try #require(controller.viewController)
        let drop = try #require(view.subviews.compactMap { $0 as? ShelfDropView }.first)
        clipboard.board.clearContents()
        clipboard.board.setString("Note", forType: .string)
        try Data().write(to: files.storage.root)
        try #require(drop.onDrop?(clipboard.board) == false)
        try #require(!content.isUnused && !panel.isKeyWindow)
        controller.hide()
        advance(0.1)
        controller.show(near: point(0.15))
        advance(1)
        #expect(content.isUnused)
    }

    @Test func callingTheShelfElsewhereMovesItWithoutRestartingTheAnimation() {
        controller.show(near: point(0.15))
        advance(0.05)
        let before = look
        controller.show(near: point(0.15))
        #expect(look == before)
        controller.show(near: point(0.02))
        #expect(look.isAsOpen(as: before) && look.left < before.left)
        advance(1)
        expectAtRest(visible: true)

        controller.hide()
        advance(0.14)
        let closing = look
        // The shelf is lifted by now. At the top of the screen there is no room for that.
        controller.show(near: point(0.02, 0.99))
        #expect(look.isAsOpen(as: closing))
        advance(1)
        expectAtRest(visible: true)
        #expect(panel.frame.maxY == area.maxY)
    }

    @Test(arguments: [false, true])
    func newItemsAndSizesDoNotShowTheShelfInFullDuringTheAnimation(closing: Bool) throws {
        controller.show(near: point(0.15))
        if closing {
            advance(1)
            controller.hide()
            advance(0.14)
        } else {
            advance(0.05)
        }
        let height = panel.frame.height
        let before = look
        try dropText(controller.viewController!.shelfLayout.columns + 1)
        #expect(panel.frame.height > height)
        #expect(look.isAsOpen(as: before) && abs(look.top - before.top) < 1)
        if !closing {
            let width = panel.frame.width
            controller.layout = ShelfLayout(columns: 2, cardSize: .tiny)
            #expect(panel.frame.width < width)
            #expect(look.isAsOpen(as: before) && abs(look.top - before.top) < 1)
        }
        advance(1)
        expectAtRest(visible: !closing)
        #expect(shelf.items.count > 2)
    }

    @Test func turningOnReduceMotionEndsTheAnimationInProgress() {
        controller.show(near: point(0.15))
        let place = panel.frame
        advance(1)
        controller.hide()
        advance(0.14)
        motion.reducesMotion = { true }
        controller.show(near: point(0.15))
        expectAtRest(visible: true)
        #expect(panel.frame == place)
        motion.reducesMotion = { false }
        controller.hide()
        controller.show(near: point(0.15))
        motion.reducesMotion = { true }
        controller.hide()
        expectAtRest(visible: false)
    }

    /// Any order of calls, at any time, ends with the shelf where and how the last ones left it.
    @Test(arguments: 1...12, [false, true])
    func manyCallsInARowEndWithTheLastOnes(seed: UInt64, reduced: Bool) throws {
        motion.reducesMotion = { reduced }
        var random = Seeded(state: seed)
        var visible = false
        var corner = CGPoint.zero
        var steps: [String] = []

        func show(_ call: (CGPoint) -> Void, near point: CGPoint) {
            let covered = controller.contains(point)
            call(point)
            if !covered {
                let size = controller.viewController!.panelSize
                let place = ShelfController.frame(for: size, beside: point, gap: ShelfController.gap, in: area)
                corner = CGPoint(x: place.minX, y: place.maxY)
            }
            visible = true
        }

        for _ in 0..<60 {
            let place = point([0.05, 0.2, 0.5].randomElement(using: &random)!)
            let wasVisible = visible
            let shown = controller.viewController != nil && panel.isVisible ? look : nil
            let step = Int.random(in: 0..<9, using: &random)
            switch step {
            case 0, 1: if visible { controller.toggle(near: place); visible = false } else { show(controller.toggle, near: place) }
            case 2: show(controller.show, near: place)
            case 3: controller.hide(); visible = false
            case 4:
                show(controller.showForDrag, near: place)
                if Bool.random(using: &random) {
                    let kept = wasVisible || !shelf.items.isEmpty
                    controller.dragEnded(at: CGPoint(x: area.maxX, y: area.minY))
                    visible = kept
                }
            case 5: if shelf.items.count < 8 { try dropText(1) }
            case 6:
                controller.layout = [ShelfLayout(), ShelfLayout(columns: 2, cardSize: .tiny)].randomElement(using: &random)!
                if visible { corner.x = min(corner.x, area.maxX - controller.viewController!.panelSize.width) }
            default: advance(.random(in: 0...0.12, using: &random))
            }
            steps.append("\(step)")
            let comment = Comment(rawValue: "seed \(seed): \(steps.joined(separator: " "))")
            guard controller.viewController != nil else { continue }
            #expect(controller.isVisible == visible, comment)
            #expect(panel.isVisible == (visible || motion.isClosing), comment)
            #expect(panel.ignoresMouseEvents == motion.isClosing, comment)
            #expect((panel.childWindows ?? []) == (motion.isVisible ? [motion] : []), comment)
            #expect(!reduced || !motion.isVisible, comment)
            // Only time changes what a shelf on screen looks like.
            if let shown, step < 7, panel.isVisible { #expect(look.isAsOpen(as: shown), comment) }
        }
        advance(1)
        guard controller.viewController != nil else { return }
        expectAtRest(visible: visible, "seed \(seed): \(steps.joined(separator: " "))")
        if visible { #expect(CGPoint(x: panel.frame.minX, y: panel.frame.maxY) == corner) }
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
