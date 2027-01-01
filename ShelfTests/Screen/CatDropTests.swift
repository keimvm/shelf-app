import AppKit
import Testing
@testable import Shelf

/// What other apps give to a cat, with its shelf open or not (F35).
@MainActor
final class CatDropTests: CatsFixture {
    private func crowdedRow() throws -> [Cat] {
        let cats = try ["広報", "イラスト", "写真"].map(makeCat)
        controller.use(hand)
        let area = CGRect(x: point.x - 58, y: point.y - 300, width: 390, height: 600)
        controller.screens = { [ScreenArea(frame: area, visibleFrame: area)] }
        controller.showForDrag(near: point)
        try #require(controller.row.step.rounded(.down) == 56)
        return cats
    }

    @Test(arguments: [CGFloat(17), 24], [false, true])
    func crowdedCatsKeepSeparateDropTargets(offset: CGFloat, hasPaper: Bool) throws {
        let cats = try crowdedRow()
        if !hasPaper { cats.forEach { $0.clear(); $0.finishRemoval() } }
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let a = controller.small(of: cats[0]), b = controller.small(of: cats[1])
        let before = [a.frame, b.frame]
        #expect(!a.frame.intersects(b.frame))
        let center = try middle(of: a)
        let place = CGPoint(x: center.x + offset, y: try #require(pocket.window).frame.minY + 60)
        let location = try #require(a.window).convertPoint(fromScreen: place)
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("追加", forType: .string))
        let drag = TestDrag(clipboard.board, at: location)
        controller.followDrag(at: place)
        #expect([a.frame, b.frame] == before)
        #expect(try middle(of: a) == center)
        #expect(a.magnification > b.magnification && a.layer!.zPosition > b.layer!.zPosition)
        #expect(controller.target(at: place) === a)
        try #require(a.draggingEntered(drag) == .copy && a.face.isTargeted)
        controller.dragEnded(at: place)
        controller.followDrag(at: nil)
        // AppKit still has to choose the registered view under the release point.
        time.advance(by: 0.5)
        #expect([a.frame, b.frame] == before && a.frame.contains(location) && !b.frame.contains(location))
        #expect(a.face.isTargeted && !b.face.isTargeted && drag.pasteboardUses == 0)
        #expect(a.performDragOperation(drag))
        a.draggingEnded(drag)
        time.advance(by: 0.2)
        #expect(try cats[0].shelf.items.last?.generatedFile?.readText() == "追加")
        #expect(cats.map { $0.shelf.items.count } == (hasPaper ? [2, 1, 1] : [1, 0, 0]))
        #expect(controller.current === hand && hand.shelf.items.isEmpty)
        #expect(!a.isTargeted && a.magnification == 1 && pocket.magnification == 1)
        #expect([a.frame, b.frame] == before)
        #expect(a.layer!.zPosition == 0 && b.layer!.zPosition == 0)
        a.layoutSubtreeIfNeeded()
        let message = try #require(a.descendants(of: BackedStack.self).first { !$0.isHiddenOrHasHiddenAncestor })
        #expect(abs(try middle(of: message).x - center.x) < 1)
    }

    @Test(arguments: CatDesign.allCases)
    func theLastCatsOuterCheekStillTakesClicksAndDrops(design: CatDesign) throws {
        controller.catDesign = design
        let cats = try crowdedRow()
        let last = controller.small(of: cats[2])
        let x = try #require(controller.spots[.cat(cats[2].id)]).x + 34
        let place = CGPoint(x: x, y: try #require(pocket.window).frame.minY + 60)
        let location = try #require(last.window).convertPoint(fromScreen: place)
        #expect(row.view(at: place) === last.face)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        controller.followDrag(at: place)
        #expect(row.view(at: place) === last.face && last.frame.contains(location))
        #expect(!last.frame.intersects(controller.small(of: cats[1]).frame))
        controller.resetDrag()
        controller.motion.reducesMotion = { true }
        try click(last.face, at: last.face.convert(location, from: nil))
        #expect(controller.current === cats[2] && controller.isOpen)
    }

    @Test(arguments: [false, true])
    func aClickOnAnOverlappingCheekOpensTheVisibleCat(hasPaper: Bool) throws {
        let cats = try crowdedRow()
        if !hasPaper { cats.forEach { $0.clear(); $0.finishRemoval() } }
        let front = controller.small(of: cats[1])
        let x = try #require(controller.spots[.cat(cats[1].id)]).x - 32
        let place = CGPoint(x: x, y: try #require(pocket.window).frame.minY + 60)
        let location = try #require(front.window).convertPoint(fromScreen: place)
        try #require(controller.small(of: cats[0]).frame.contains(location))
        #expect(row.view(at: place) === front.face)
        try click(front.face, at: front.face.convert(location, from: nil))
        #expect(controller.current === cats[1] && controller.isOpen)
    }

    @Test(arguments: [CGFloat(22), 30])
    func aVisiblePaperTakesTheClickEvenAcrossADropBoundary(offset: CGFloat) throws {
        let cats = try crowdedRow()
        let front = controller.small(of: cats[1])
        for n in 1...(offset == 22 ? 1 : 2) {
            let file = try cats[1].storage.write(Data("紙".utf8), named: "紙\(n).txt")
            cats[1].shelf.append([.generated(file, .text)])
        }
        let x = try #require(controller.spots[.cat(cats[1].id)]).x - offset
        let bottom = try #require(pocket.window).frame.minY
        let place = CGPoint(x: x, y: bottom + (offset == 22 ? 82 : 85))
        let location = try #require(front.window).convertPoint(fromScreen: place)
        if offset == 30 {
            #expect(row.view(at: CGPoint(x: x, y: bottom + 82)) === front.face)
            #expect(controller.small(of: cats[0]).frame.contains(location))
        }
        #expect(row.view(at: place) === front.papers)
        try click(front.papers, at: front.papers.convert(location, from: nil))
        #expect(controller.current === cats[1] && controller.isOpen)
    }

    @Test(arguments: CatDesign.allCases.filter { $0 != .classic })
    func theOutlineAndBoxLeaveTheLastCheekClickable(design: CatDesign) throws {
        let cats = try crowdedRow()
        // The wider cheeks reach into the column beside them at the narrowest spacing.
        controller.catDesign = design
        controller.open()
        let area = try #require(controller.area)
        #expect(controller.row.width <= area.width)
        let last = controller.small(of: cats[2])
        let rise: CGFloat = design == .matte ? 24 : 14
        let cheek = NSPoint(x: last.frame.minX + last.chinX + 37, y: last.frame.minY + last.floor + rise)
        try #require(last.picture(at: last.convert(cheek, from: row)) === last.face)
        try #require(row.box.frame.contains(cheek))
        let location = row.convert(cheek, to: nil)
        #expect(row.view(at: try #require(row.window).convertPoint(toScreen: location)) === last.face)
        try click(last.face, at: last.face.convert(location, from: nil))
        #expect(controller.current === cats[2] && content.cover == nil)
        // With the last cat enlarged, only the other end has room for the column.
        #expect(controller.row.width <= area.width && row.box.frame.maxX <= controller.small(of: hand).frame.minX)
    }

    @Test func aWithdrawnOfferOnAnOverlappingCheekCancelsOnTheHand() throws {
        let cats = try crowdedRow()
        let window = try #require(pocket.window)
        let cheek = CGPoint(x: window.frame.midX + 40, y: window.frame.minY + 60)
        let neighbor = controller.small(of: cats[0])
        try #require(row.dropTarget(at: cheek) === neighbor && row.view(at: cheek) != nil)
        let drag = TestDrag(clipboard.board, at: window.convertPoint(fromScreen: cheek))
        try #require(pocket.draggingEntered(drag) == .copy)
        drag.draggingSourceOperationMask = .link
        #expect(pocket.draggingUpdated(drag).isEmpty && !pocket.face.isTargeted)
        #expect(controller.target(at: cheek) === pocket)
        controller.dragEnded(at: cheek)
        pocket.draggingEnded(drag)
        #expect(!controller.isVisible && drag.pasteboardUses == 0)
    }

    @Test func anEntryAfterReleaseUsesTheDropAreaForCancellation() throws {
        let cats = try crowdedRow()
        let a = controller.small(of: cats[0])
        let x = try #require(controller.spots[.cat(cats[0].id)]).x + 24
        let place = CGPoint(x: x, y: try #require(pocket.window).frame.minY + 60)
        let location = try #require(a.window).convertPoint(fromScreen: place)
        try #require(a.frame.contains(location) && row.view(at: place) === controller.small(of: cats[1]).face)
        controller.dragEnded(at: place)
        let drag = TestDrag(clipboard.board, at: location)
        try #require(a.draggingEntered(drag) == .copy)
        a.draggingEnded(drag)
        #expect(!controller.isVisible && drag.pasteboardUses == 0)
    }

    @Test func anOutlinedCatCanReceiveBelowItsChin() throws {
        let cats = try crowdedRow()
        let cat = cats[2]
        cat.clear()
        cat.finishRemoval()
        let target = controller.small(of: cat)
        let x = try #require(controller.spots[.cat(cat.id)]).x
        let place = CGPoint(x: x, y: try #require(pocket.window).frame.minY + pocket.floor - 4)
        let location = try #require(target.window).convertPoint(fromScreen: place)
        try #require(!controller.contains(place) && target.frame.contains(location))
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("影", forType: .string))
        let drag = TestDrag(clipboard.board, at: location)
        try #require(target.draggingEntered(drag) == .copy && target.face.isTargeted)
        controller.dragEnded(at: place)
        #expect(controller.isVisible && target.face.isTargeted)
        #expect(target.performDragOperation(drag))
        #expect(try cat.shelf.items.first?.generatedFile?.readText() == "影")
    }

    @Test(arguments: [false, true], [false, true])
    func releasingOnANameAfterAShakeRespectsTheHideSetting(onHand: Bool, hides: Bool) throws {
        let cats = try crowdedRow()
        controller.hidesWhenEmpty = hides
        let tag = controller.tag(of: onHand ? hand : cats[0])
        let place = try middle(of: tag)
        try #require(controller.isForDrag && controller.contains(place))
        controller.dragEnded(at: place)
        time.advance(by: 2)
        #expect(controller.isVisible == !hides && controller.rowPanel?.isVisible == !hides)
        #expect(hand.shelf.items.isEmpty && cats.allSatisfy { $0.shelf.items.count == 1 })
    }

    @Test func aSmallCatLeavesItsNameOutsideTheDropTargets() throws {
        let cats = try crowdedRow()
        let tag = controller.tag(of: cats[0])
        let place = CGPoint(x: tag.frame.midX + 18, y: tag.frame.minY + 3)
        try #require(tag.frame.contains(place))
        let screen = try #require(tag.window).convertPoint(toScreen: place)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        controller.followDrag(at: screen)
        #expect(row.view(at: screen) === tag)
        for cat in cats {
            #expect(!controller.small(of: cat).frame.intersects(tag.frame))
        }
    }

    @Test(arguments: [(CatDesign.classic, CGPoint(x: 52, y: 70)), (.classic, CGPoint(x: 58, y: 110)),
                      (.wool, CGPoint(x: 52, y: 70)), (.wool, CGPoint(x: 40, y: 110)),
                      (.crayon, CGPoint(x: 52, y: 70)), (.crayon, CGPoint(x: 40, y: 110)),
                      (.matte, CGPoint(x: 52, y: 70)), (.matte, CGPoint(x: 40, y: 110))], [false, true])
    func theEdgeOfTheFaceAndTheEarStayUnderThePointer(sample: (CatDesign, CGPoint), monitored: Bool) throws {
        let (design, offset) = sample
        controller.catDesign = design
        let cat = try makeCat("隣")
        controller.use(hand)
        controller.showForDrag(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let panel = try #require(pocket.window)
        let location = CGPoint(x: panel.frame.width / 2 + offset.x, y: offset.y)
        let place = panel.convertPoint(toScreen: location)
        try #require(pocket.updateHover(at: place) === pocket.face)
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("手元へ", forType: .string))
        let drag = TestDrag(clipboard.board, at: location)
        if monitored { controller.followDrag(at: place) }
        try #require(pocket.draggingEntered(drag) == .copy)
        #expect(pocket.draggingUpdated(drag) == .copy)
        #expect(pocket.updateHover(at: place) === pocket.face && pocket.face.isTargeted)
        #expect(drag.pasteboardUses == 0)
        if monitored { controller.followDrag(at: nil) }
        #expect(pocket.performDragOperation(drag))
        #expect(try hand.shelf.items.first?.generatedFile?.readText() == "手元へ")
        #expect(cat.shelf.items.count == 1)
    }

    /// AppKit can report the release before the drop. The top of the paper is above the original picture.
    @Test(arguments: [false, true], CatDesign.allCases)
    func theMagnifiedPaperCanReceiveADrop(releaseBeforeEntry: Bool, design: CatDesign) throws {
        controller.catDesign = design
        let cat = try makeCat("イラスト")
        controller.use(hand)
        controller.showForDrag(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let small = controller.small(of: cat)
        let panel = try #require(controller.pocketPanel)
        let top = CGPoint(x: try middle(of: small).x, y: panel.frame.minY + 142)
        #expect(row.view(at: top) == nil)
        controller.followDrag(at: top)
        let window = try #require(small.window)
        let location = window.convertPoint(fromScreen: top)
        #expect(small.bounds.contains(small.convert(location, from: nil)))
        #expect(row.view(at: top) === small.papers && controller.target(at: top) === small)
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("追加", forType: .string))
        let drag = TestDrag(clipboard.board, at: location)
        if !releaseBeforeEntry { try #require(small.draggingEntered(drag) == .copy) }
        controller.dragEnded(at: top)
        controller.followDrag(at: nil)
        if releaseBeforeEntry {
            time.advance(by: 0.1)
            #expect(row.view(at: top) === small.papers && !small.face.isTargeted)
            try #require(small.draggingEntered(drag) == .copy)
        }
        time.advance(by: 0.5)
        #expect(row.view(at: top) === small.papers && small.face.isTargeted)
        #expect(drag.pasteboardUses == 0 && controller.isVisible)
        #expect(small.performDragOperation(drag))
        time.advance(by: 0.2)
        #expect(small.magnification == 1 && pocket.magnification == 1)
        #expect(try cat.shelf.items.last?.generatedFile?.readText() == "追加")
        #expect(controller.current === hand && hand.shelf.items.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func aFastCrossingOutlinesOnlyThePaperBeforeEntry(open: Bool, monitored: Bool) async throws {
        let cats = try ["会社案内", "イラスト", "写真"].map(makeCat)
        controller.use(hand)
        controller.show(near: point)
        if open { controller.open() } else { controller.spreadCompany() }
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        controller.pressedMouseButtons = { 1 }
        let pictures = cats.map(controller.small)
        let last = pictures[2]
        let window = try #require(last.window)
        let bottom = try #require(pocket.window).frame.minY
        let tip = CGPoint(x: try middle(of: last).x, y: bottom + (open ? 118 : 142))
        let location = window.convertPoint(fromScreen: tip)
        let start = try middle(of: pocket)
        if monitored { controller.followDrag(at: start) }
        let (_, drag) = try enter("紙の先", on: hand)
        try await waitUntil { NSWindow.windowNumber(at: tip, belowWindowWithWindowNumber: 0) == window.windowNumber }
        // An exit on the way to the paper can still be inside the hand's transparent margin.
        setPointer(CGPoint(x: start.x + 62.4, y: bottom + 90.8))
        pocket.draggingExited(drag)
        setPointer(tip)
        if monitored { controller.followDrag(at: tip) }
        time.advance(by: 0.12)
        #expect(!pocket.face.isTargeted && pictures.map { $0.face.isTargeted } == [false, false, true])
        #expect(!last.isTargeted && !row.hasDropTarget && drag.pasteboardUses == 0)
        controller.pressedMouseButtons = { 0 }
        if monitored { controller.followDrag(at: nil) }
        time.advance(by: 0.1)
        #expect(last.magnification > 1 && !last.face.isTargeted)
        let next = TestDrag(clipboard.board, at: location)
        try #require(last.draggingEntered(next) == .copy)
        #expect(last.face.isTargeted && next.pasteboardUses == 0)
        #expect(last.performDragOperation(next))
        last.draggingEnded(next)
        pocket.draggingEnded(drag)
        #expect(!last.face.isTargeted && hand.shelf.items.isEmpty)
        #expect(cats.map { $0.shelf.items.count } == [1, 1, 2])
        #expect(try cats[2].shelf.items.last?.generatedFile?.readText() == "紙の先")
    }

    @Test(arguments: [true, false], [CGFloat(0), 3])
    func escapeOnThePaperClearsTheOutlineBeforeRelease(monitored: Bool, movement: CGFloat) async throws {
        let cat = try makeCat("写真")
        controller.use(hand)
        controller.showForDrag(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        controller.pressedMouseButtons = { 1 }
        let small = controller.small(of: cat)
        let window = try #require(small.window)
        let tip = CGPoint(x: try middle(of: small).x, y: try #require(pocket.window).frame.minY + 142)
        setPointer(tip)
        if monitored { controller.followDrag(at: tip) }
        let drag = TestDrag(clipboard.board, at: window.convertPoint(fromScreen: tip))
        try #require(small.draggingEntered(drag) == .copy)
        try await waitUntil { NSWindow.windowNumber(at: tip, belowWindowWithWindowNumber: 0) == window.windowNumber }
        try #require(small.face.isTargeted && row.view(at: tip) === small.papers)
        let end = CGPoint(x: tip.x + movement, y: tip.y)
        setPointer(end)
        small.draggingExited(drag)
        if monitored { controller.followDrag(at: end) }
        time.advance(by: 0.12)
        #expect(!small.face.isTargeted && !row.hasPaperHint && drag.pasteboardUses == 0)
        small.draggingEnded(drag)
    }

    @Test(arguments: [true, false])
    func exitingOverAGrowingPaperStillAllowsAHintOnTheNextPaper(monitored: Bool) async throws {
        let cats = try ["イラスト", "写真"].map(makeCat)
        controller.use(hand)
        controller.showForDrag(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        controller.pressedMouseButtons = { 1 }
        let first = controller.small(of: cats[0]), next = controller.small(of: cats[1])
        let window = try #require(first.window)
        let y = try #require(pocket.window).frame.minY + 142
        let tip = CGPoint(x: try middle(of: first).x, y: y)
        let destination = CGPoint(x: try middle(of: next).x, y: y)
        let start = CGPoint(x: tip.x, y: y - 36)
        setPointer(start)
        if monitored { controller.followDrag(at: start) }
        let drag = TestDrag(clipboard.board, at: window.convertPoint(fromScreen: start))
        try #require(first.draggingEntered(drag) == .copy)

        // AppKit can report an exit while the enlarged paper still covers the pointer.
        setPointer(tip)
        if monitored { controller.followDrag(at: tip) }
        try await waitUntil { NSWindow.windowNumber(at: tip, belowWindowWithWindowNumber: 0) == window.windowNumber }
        try #require(row.view(at: tip) === first.papers && first.face.isTargeted)
        first.draggingExited(drag)
        try #require(row.paperTarget(at: tip) === first)
        if monitored { controller.followDrag(at: tip) }
        #expect(!first.face.isTargeted && !row.hasPaperHint)

        // No entry on the second paper yet. Only its outline should change.
        try await waitUntil { NSWindow.windowNumber(at: destination, belowWindowWithWindowNumber: 0) == window.windowNumber }
        setPointer(destination)
        if monitored { controller.followDrag(at: destination) }
        time.advance(by: 0.12)
        #expect(!first.face.isTargeted && next.face.isTargeted && row.hasPaperHint)
        #expect(!row.hasDropTarget && drag.pasteboardUses == 0)
        first.draggingEnded(drag)
        #expect(!next.face.isTargeted && !row.hasPaperHint)
    }

    @Test func aPaperHintRequiresAnAcceptedDragAndEndsWithIt() async throws {
        let cat = try makeCat("写真")
        controller.use(hand)
        controller.showForDrag(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let small = controller.small(of: cat)
        let tip = CGPoint(x: try middle(of: small).x, y: try #require(pocket.window).frame.minY + 142)
        let window = try #require(small.window)
        setPointer(tip)
        controller.followDrag(at: tip)
        try await waitUntil { NSWindow.windowNumber(at: tip, belowWindowWithWindowNumber: 0) == window.windowNumber }
        let drag = TestDrag(clipboard.board)
        drag.draggingSourceOperationMask = .move
        #expect(pocket.draggingEntered(drag).isEmpty)
        pocket.draggingExited(drag)
        controller.followDrag(at: tip)
        #expect(!small.face.isTargeted)

        drag.draggingSourceOperationMask = .copy
        #expect(pocket.draggingEntered(drag) == .copy)
        pocket.draggingExited(drag)
        controller.followDrag(at: tip)
        #expect(small.face.isTargeted)
        controller.followDrag(at: CGPoint(x: tip.x, y: tip.y + 12))
        #expect(!small.face.isTargeted)
        controller.followDrag(at: tip)
        #expect(small.face.isTargeted)
        pocket.draggingEnded(drag)
        controller.followDrag(at: tip)
        #expect(!small.face.isTargeted && drag.pasteboardUses == 0)
    }

    @Test(arguments: [false, true])
    func cancellationRestoresTheCrowdedRow(outside: Bool) throws {
        let cats = try crowdedRow()
        controller.hidesWhenEmpty = false
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let first = controller.small(of: cats[0])
        let place = try middle(of: first)
        controller.followDrag(at: place)
        let (target, drag) = try enter("中止", on: cats[0])
        try #require(first.magnification > 1 && pocket.magnification < 1)
        if outside {
            target.draggingExited(drag)
            controller.followDrag(at: .zero)
        }
        controller.dragEnded(at: outside ? .zero : place)
        controller.followDrag(at: nil)
        target.draggingEnded(drag)
        time.advance(by: 1)
        #expect(controller.isVisible && !target.isTargeted && drag.pasteboardUses == 0)
        #expect(first.magnification == 1 && pocket.magnification == 1 && first.layer?.zPosition == 0)
        #expect(cats.allSatisfy { $0.shelf.items.count == 1 } && hand.shelf.items.isEmpty)
    }

    @Test(arguments: [false, true])
    func aSlowCrossingWithoutShakeKeepsTheHandSmall(open: Bool) throws {
        let cats = try ["広報", "写真"].map(makeCat)
        controller.use(hand)
        controller.show(near: point)
        if open { controller.open() } else { controller.spreadCompany() }
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        controller.pressedMouseButtons = { 1 }
        let (a, drag) = try enter("仕分け", on: cats[0])
        let b = controller.small(of: cats[1])
        let x = try (middle(of: a).x + middle(of: b).x) / 2
        setPointer(CGPoint(x: x, y: try #require(pocket.window).frame.minY + 60))
        a.draggingExited(drag)
        time.advance(by: 1)
        #expect(!a.isTargeted && !b.isTargeted && pocket.magnification < 1)
        #expect(a.magnification > 1 && b.magnification > 1)
        let next = TestDrag(clipboard.board, at: b.convert(b.bounds.center, to: nil))
        try #require(b.draggingEntered(next) == .copy)
        time.advance(by: 1)
        #expect(b.isTargeted && b.magnification > a.magnification && pocket.magnification < 1)
        controller.pressedMouseButtons = { 0 }
        #expect(b.performDragOperation(next))
        time.advance(by: 1)
        #expect(pocket.magnification == 1 && b.magnification == 1 && drag.pasteboardUses == 0)
        #expect(try cats[1].shelf.items.last?.generatedFile?.readText() == "仕分け")
    }

    @Test(arguments: [false, true])
    func aDragCanEndBetweenCatsOrLeaveTheRow(released: Bool) throws {
        let cats = try ["広報", "写真"].map(makeCat)
        controller.use(hand)
        controller.unfold(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        controller.pressedMouseButtons = { 1 }
        let (a, drag) = try enter("中止", on: cats[0])
        let b = controller.small(of: cats[1])
        let gap = CGPoint(x: try (middle(of: a).x + middle(of: b).x) / 2, y: try middle(of: a).y)
        setPointer(gap)
        a.draggingExited(drag)
        time.advance(by: 0.5)
        try #require(pocket.magnification < 1)
        if released { controller.pressedMouseButtons = { 0 } } else { setPointer(.zero) }
        time.advance(by: 0.3)
        #expect(pocket.magnification == 1 && a.magnification == 1 && b.magnification == 1)
        #expect(controller.endMagnification == nil && drag.pasteboardUses == 0)
        #expect(cats.allSatisfy { $0.shelf.items.count == 1 } && hand.shelf.items.isEmpty)
    }

    /// With shake detection off, only the destination knows the position of an incoming file.
    @Test(arguments: [false, true])
    func aCatTracksTheDragUntilItLeavesOrDrops(reduced: Bool) throws {
        let cat = try #require(controller.register())
        controller.use(hand)
        controller.show(near: point)
        controller.spreadCompany()
        controller.motion.reducesMotion = { reduced }
        defer { controller.motion.reducesMotion = { true } }
        controller.pressedMouseButtons = { 1 }
        let small = controller.small(of: cat)
        let (target, drag) = try enter("受け取り", on: cat)
        let scale = small.magnification
        #expect(target.face.isTargeted && (scale > 1) == !reduced)
        #expect((pocket.magnification < 1) == !reduced)
        let edge = TestDrag(clipboard.board, at: drag.draggingLocation.applying(.init(translationX: -24, y: 0)))
        #expect(target.draggingUpdated(edge) == .copy)
        let smaller = small.magnification
        #expect(reduced ? smaller == 1 : smaller > 1 && smaller < scale)
        target.draggingExited(edge)
        #expect(!target.face.isTargeted)
        time.advance(by: 0.05)
        #expect(small.magnification == smaller)
        #expect(target.draggingEntered(drag) == .copy)
        time.advance(by: 0.2)
        #expect(target.face.isTargeted && small.magnification == scale)
        target.draggingExited(drag)
        controller.pressedMouseButtons = { 0 }
        time.advance(by: 0.2)
        #expect(!target.face.isTargeted && small.magnification == 1 && pocket.magnification == 1)
        #expect(drag.pasteboardUses == 0 && edge.pasteboardUses == 0)

        #expect(target.draggingEntered(drag) == .copy)
        #expect(target.performDragOperation(drag))
        time.advance(by: 0.2)
        #expect(small.magnification == 1 && pocket.magnification == 1)
        #expect(try cat.shelf.items.first?.generatedFile?.readText() == "受け取り")
        #expect(controller.current === hand && hand.shelf.items.isEmpty && !controller.isOpen)
    }

    @Test func aDropGoesToTheCatUnderIt() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        controller.use(cats[1])
        controller.hide()
        controller.showForDrag(near: point)
        #expect(seats == ["見積", "手元", "会社案内"])
        // While the drag goes on, nobody leaves.
        setPointer(CGPoint(x: point.x, y: point.y + 600))
        time.advance(by: 100)
        #expect(seats.count == 3)
        recordAnnouncements()
        try drop("追加", on: cats[0])
        #expect(announcements == ["1件追加しました"])
        #expect(cats[0].shelf.items.count == 2 && cats[1].shelf.items.count == 1 && hand.shelf.items.isEmpty)
        #expect(controller.small(of: cats[0]).texts.contains("1件追加"))
        #expect(controller.current === cats[1] && controller.isVisible && !controller.isOpen)
        // They go when it has been seen where the text went.
        time.advance(by: 1.5)
        #expect(controller.isVisible)
        time.advance(by: 0.2)
        #expect(!controller.isVisible)
    }

    @Test(arguments: [false, true], DropTiming.allCases)
    func aDropOnTheBigWorkspaceAlsoEndsTheShake(hidesWhenEmpty: Bool, timing: DropTiming) throws {
        let cat = try makeCat("first")
        controller.hidesWhenEmpty = hidesWhenEmpty
        controller.showForDrag(near: point)
        try checkDrop("note", on: cat, at: timing, accepted: true)
        #expect(cat.shelf.items.count == 2 && pocket.texts.contains("1件追加しました"))
        time.advance(by: 1.5)
        #expect(controller.isVisible && pocket.texts.contains("1件追加しました"))
        time.advance(by: 0.2)
        #expect(!controller.isVisible && controller.rowPanel?.isVisible == false)
    }

    private func enterShakenRow(over cat: Cat, using big: Cat, near location: CGPoint? = nil) throws -> (PocketView, TestDrag) {
        controller.use(big)
        controller.showForDrag(near: location ?? point)
        controller.motion.finish()
        try #require(controller.current === big)
        return try enter("追加", on: cat)
    }

    private func enter(_ text: String, on cat: Cat) throws -> (PocketView, TestDrag) {
        let target = cat === controller.current ? pocket : controller.small(of: cat)
        let place = try middle(of: target)
        try #require(controller.target(at: place) === target)
        clipboard.board.clearContents()
        try #require(clipboard.board.setString(text, forType: .string))
        let drag = TestDrag(clipboard.board, at: try #require(target.window).convertPoint(fromScreen: place))
        try #require(target.draggingEntered(drag) == .copy)
        return (target, drag)
    }

    /// The release and the end can both arrive before AppKit tells the cat about the drop.
    private func endShakenDrag(_ drag: TestDrag, over target: PocketView) throws {
        controller.dragEnded(at: try middle(of: target))
        target.draggingEnded(drag)
        try #require(!controller.isVisible && drag.pasteboardUses == 0)
    }

    enum DropTiming: CaseIterable { case beforeRelease, afterRelease, afterEnd }

    private func refuse(_ text: String, on cat: Cat, at timing: DropTiming) throws {
        try checkDrop(text, on: cat, at: timing, accepted: false)
    }

    private func checkDrop(_ text: String, on cat: Cat, at timing: DropTiming, accepted: Bool) throws {
        let (target, drag) = try enter(text, on: cat)
        let place = try middle(of: target)
        func drop() {
            #expect(drag.pasteboardUses == 0)
            #expect(target.performDragOperation(drag) == accepted)
            #expect(drag.pasteboardUses == 1)
        }
        switch timing {
        case .beforeRelease:
            drop()
            target.draggingEnded(drag)
            controller.dragEnded(at: place)
        case .afterRelease:
            controller.dragEnded(at: place)
            #expect(controller.isVisible)
            drop()
            target.draggingEnded(drag)
        case .afterEnd:
            controller.dragEnded(at: place)
            target.draggingEnded(drag)
            time.advance(by: 0.25)
            drop()
        }
    }

    @Test(arguments: [false, true], DropTiming.allCases)
    func anEmptyDropEndsTheShakeWithoutChangingTheWorkspace(isSmall: Bool, timing: DropTiming) throws {
        let cat = try #require(controller.register())
        controller.use(isSmall ? hand : cat)
        recordAnnouncements()
        for items in [[], [try original("kept.txt")]] {
            cat.shelf.append(items)
            controller.showForDrag(near: point)
            var visibility: [Bool] = []
            controller.onChange = { [unowned controller] in visibility.append(controller.isVisible) }
            try refuse("", on: cat, at: timing)
            #expect(!controller.isVisible)
            time.advance(by: 10)
            controller.onChange = nil
            #expect(cat.shelf.items == items && hand.shelf.items.isEmpty)
            #expect(announcements.isEmpty && !cat.status.hasProblem)
            #expect(visibility == [false])
            #expect(!controller.isVisible && controller.rowPanel?.isVisible == false)
        }
    }

    @Test(arguments: DropTiming.allCases)
    func anEmptyDropRespectsAManualCallAndTheHideSetting(timing: DropTiming) throws {
        let cat = try #require(controller.register())
        controller.show(near: point)
        try refuse("", on: cat, at: timing)
        time.advance(by: 10)
        #expect(controller.isVisible && controller.current === cat)

        controller.hide()
        controller.hidesWhenEmpty = false
        controller.showForDrag(near: point)
        try refuse("", on: cat, at: timing)
        time.advance(by: 10)
        #expect(controller.isVisible && cat.shelf.items.isEmpty)
    }

    @Test(arguments: DropTiming.allCases)
    func anEmptyDropKeepsTheFilledHandInView(timing: DropTiming) throws {
        let cat = try #require(controller.register())
        controller.use(hand)
        let file = try original("kept.txt")
        hand.shelf.append([file])
        controller.showForDrag(near: point)
        try refuse("", on: cat, at: timing)
        time.advance(by: 10)
        #expect(controller.isVisible && controller.current === hand)
        #expect(hand.shelf.items == [file] && cat.shelf.items.isEmpty)
    }

    @Test func aLateEmptyDropShowsWhatArrivedInTheHandAfterTheDragEnded() throws {
        let cat = try #require(controller.register())
        controller.use(hand)
        controller.showForDrag(near: point)
        let (target, drag) = try enter("", on: cat)
        try endShakenDrag(drag, over: target)
        hand.shelf.append([try original("new.txt")])
        #expect(!target.performDragOperation(drag))
        time.advance(by: 10)
        #expect(controller.isVisible && !pocket.papers.isHidden && cat.shelf.items.isEmpty)
    }

    @Test func anEmptyDropLetsAnotherCatFinishShowingItsResult() throws {
        let cat = try #require(controller.register())
        controller.showForDrag(near: point)
        try drop("追加", on: cat)
        time.advance(by: 0.5)
        try refuse("", on: hand, at: .beforeRelease)
        #expect(controller.isVisible && pocket.texts.contains("1件追加しました"))
        time.advance(by: 1.2)
        #expect(!controller.isVisible)
    }

    @Test(arguments: [false, true], DropTiming.allCases)
    func anEmptyDropKeepsTheCatsWhileAFileIsOnItsWay(isSmall: Bool, timing: DropTiming) async throws {
        let cat = try #require(controller.register())
        controller.use(isSmall ? hand : cat)
        let pending = try cat.reader.receive(["late.txt"], into: cat.shelf)
        controller.showForDrag(near: point)
        try refuse("", on: cat, at: timing)
        time.advance(by: 10)
        #expect(controller.isVisible && cat.shelf.items.isEmpty)
        let target = isSmall ? controller.small(of: cat) : pocket
        #expect(target.texts.contains(isSmall ? "1件" : "受信待ち 1件"))
        let url = try pending.writeNextFile()
        await pending.deliver(to: cat.reader)
        #expect(controller.isVisible && cat.shelf.items.map(\.url) == [url])
    }

    @Test func aShakenRowWaitsToShowTheResultOfTheLastPromisedFile() async throws {
        let cat = try #require(controller.register())
        let receiver = DeferredPromiseReceiver(names: ["first.txt", "last.txt"])
        controller.showForDrag(near: point)
        try withPromisedFiles([receiver], on: clipboard.board) {
            try checkDrop("label", on: cat, at: .beforeRelease, accepted: true)
        }
        let first = try receiver.writeNextFile()
        await receiver.deliver(to: cat.reader)
        time.advance(by: 10)
        #expect(controller.isVisible && cat.reader.pendingFileCount == 1)
        let last = try receiver.writeNextFile()
        await receiver.deliver(to: cat.reader)
        #expect(cat.shelf.items.map(\.url) == [first, last])
        time.advance(by: 1.5)
        #expect(controller.isVisible)
        time.advance(by: 0.4)
        #expect(!controller.isVisible)
    }

    @Test func anEarlierReceptionDoesNotKeepAnotherCatsResultOnScreen() async throws {
        let other = try #require(controller.register())
        let cat = try #require(controller.register())
        let pending = try other.reader.receive(["late.txt"], into: other.shelf)
        controller.showForDrag(near: point)
        try drop("追加", on: cat)
        time.advance(by: 2)
        #expect(!controller.isVisible)

        await pending.deliver(to: other.reader, error: CocoaError(.userCancelled))
        try #require(other.status.hasProblem)
        controller.showForDrag(near: point)
        controller.dragEnded(at: .zero)
        #expect(!controller.isVisible)
    }

    @Test(arguments: [false, true], [false, true])
    func aLateDropBringsBackTheShakenRow(reduced: Bool, whileClosing: Bool) throws {
        let cat = try #require(controller.register())
        try checkLateDrop(on: cat, using: hand, reduced: reduced, whileClosing: whileClosing)
    }

    @Test(arguments: [false, true], [false, true])
    func aLateDropOnTheBigWorkspaceAlsoEndsTheShake(reduced: Bool, whileClosing: Bool) throws {
        let cat = try #require(controller.register())
        try checkLateDrop(on: cat, using: cat, reduced: reduced, whileClosing: whileClosing)
    }

    private func checkLateDrop(on cat: Cat, using big: Cat, reduced: Bool, whileClosing: Bool) throws {
        let motion = controller.motion
        motion.clock = { [time] in time.now }
        motion.reducesMotion = { reduced }
        defer {
            motion.finish()
            motion.reducesMotion = { true }
        }
        let (target, drag) = try enterShakenRow(over: cat, using: big)
        let small = controller.small(of: big === cat ? hand : cat)
        let bigPlace = try middle(of: pocket)
        let smallPlace = try middle(of: small)
        try endShakenDrag(drag, over: target)
        time.advance(by: whileClosing ? PanelMotion.closingTime / 2 : 1)
        motion.advance(to: time.now)
        #expect(pocket.window?.isVisible == (whileClosing && !reduced))
        #expect(small.window?.isVisible == (whileClosing && !reduced))

        #expect(target.performDragOperation(drag))
        motion.finish()
        #expect(try cat.shelf.items.map { try $0.generatedFile?.readText() } == ["追加"])
        #expect(hand.shelf.items.isEmpty && drag.pasteboardUses == 1)
        if big === hand { #expect(controller.views[cat.id]?.content == nil) }
        #expect(controller.current === big && controller.isVisible && !controller.isOpen)
        #expect(small.window?.isVisible == true && controller.target(at: smallPlace) === small)
        #expect(try middle(of: pocket) == bigPlace)
        #expect(try middle(of: small) == smallPlace)
        let message = big === cat ? "1件追加しました" : "1件追加"
        #expect(target.texts.contains(message))
        setPointer(.zero)
        time.advance(by: 1.5)
        #expect(controller.isVisible && small.window?.isVisible == true && target.texts.contains(message))
        time.advance(by: 0.2)
        motion.finish()
        #expect(!controller.isVisible && small.window?.isVisible == false)
    }

    /// AppKit can tell the cat the drag ended before the monitor reports the release.
    @Test(arguments: [false, true])
    func aLateDropKeepsTheFilledHandInViewOnlyWhenItIsTheBigCat(usingHand: Bool) throws {
        let cat = try #require(controller.register())
        let right = CGPoint(x: testScreen.maxX - 20, y: point.y)
        let (target, drag) = try enterShakenRow(over: cat, using: usingHand ? hand : cat, near: right)
        let place = try middle(of: target)
        target.draggingEnded(drag)
        controller.dragEnded(at: place)
        try #require(!controller.isVisible && drag.pasteboardUses == 0)
        #expect(target.performDragOperation(drag))
        #expect(controller.rowPanel?.isVisible == true && controller.target(at: place) === target)
        #expect(target.texts.contains(usingHand ? "1件追加" : "1件追加しました"))
        hand.shelf.append([try original("note.txt")])
        time.advance(by: 2)
        #expect(controller.isVisible == usingHand && target.texts.isEmpty)
        if usingHand { #expect(!pocket.papers.isHidden) }
    }

    @Test func aLateDropOnTheBigHandLeavesItsItemInView() throws {
        let cat = try #require(controller.register())
        let (target, drag) = try enterShakenRow(over: hand, using: hand)
        try endShakenDrag(drag, over: target)
        #expect(target.performDragOperation(drag))
        #expect(controller.rowPanel?.isVisible == true && !controller.small(of: cat).isBehind)
        #expect(try hand.shelf.items.map { try $0.generatedFile?.readText() } == ["追加"])
        #expect(cat.shelf.items.isEmpty && target.texts.contains("1件追加しました"))
        time.advance(by: 2)
        #expect(controller.isVisible && !pocket.papers.isHidden && target.texts.isEmpty)
    }

    @Test(arguments: [false, true])
    func aCancelledDragLeavesNoCatsAndTheNextDragDoesNotBringBackTheRow(isSmall: Bool) throws {
        let cat = try #require(controller.register())
        let (target, drag) = try enterShakenRow(over: cat, using: isSmall ? hand : cat)
        try endShakenDrag(drag, over: target)
        time.advance(by: 2)
        #expect(!controller.isVisible && controller.rowPanel?.isVisible == false && cat.shelf.items.isEmpty)
        #expect(drag.pasteboardUses == 0)

        let other = TestDrag(clipboard.board, at: drag.draggingLocation, sequence: 2)
        #expect(target.performDragOperation(other))
        #expect(controller.rowPanel?.isVisible == false)
        time.advance(by: 2)
        #expect(controller.isVisible)
    }

    @Test(arguments: [false, true], [false, true])
    func aLateDropDoesNotBringBackARowHiddenByHand(beforeEnd: Bool, isSmall: Bool) throws {
        let cat = try #require(controller.register())
        let (target, drag) = try enterShakenRow(over: cat, using: isSmall ? hand : cat)
        controller.dragEnded(at: try middle(of: target))
        if beforeEnd { controller.hide() }
        target.draggingEnded(drag)
        if !beforeEnd { controller.hide() }
        try #require(!controller.isVisible && drag.pasteboardUses == 0)

        #expect(target.performDragOperation(drag))
        #expect(try cat.shelf.items.map { try $0.generatedFile?.readText() } == ["追加"])
        #expect(controller.rowPanel?.isVisible == false && !controller.cameForDrag && controller.delivery == nil)
    }

    @Test(arguments: [false, true])
    func aLateDropDoesNotMoveOrHideCatsCalledBackByHand(isSmall: Bool) throws {
        let cat = try #require(controller.register())
        let (target, drag) = try enterShakenRow(over: cat, using: isSmall ? hand : cat)
        try endShakenDrag(drag, over: target)
        controller.show(near: testScreen.center)
        let small = controller.small(of: isSmall ? cat : hand)
        let place = try middle(of: small)
        #expect(target.performDragOperation(drag))
        time.advance(by: 2)
        #expect(controller.isVisible && small.isBehind && small.window?.isVisible == true)
        #expect(try middle(of: small) == place)
    }

    @Test func theCatsStayWhenTheyWereCalledByHand() throws {
        let cat = try makeCat("会社案内")
        controller.use(hand, opening: false)
        controller.show(near: point)
        try drop("追加", on: cat)
        time.advance(by: 100)
        #expect(controller.isVisible && cat.shelf.items.count == 2)
    }

    @Test(arguments: [false, true], [false, true])
    func releasingOutsideTheRowRespectsTheHideSetting(hidesWhenEmpty: Bool, usingHand: Bool) throws {
        let cat = try #require(controller.register())
        let big = usingHand ? hand : cat
        controller.use(big)
        controller.hidesWhenEmpty = hidesWhenEmpty
        let outside = CGPoint(x: testScreen.minX + 5, y: testScreen.minY + 5)
        setPointer(outside)
        for items in [[], [try original("kept.txt")]] {
            cat.shelf.append(items)
            controller.showForDrag(near: point)
            try #require(controller.current === big && controller.rowPanel?.isVisible == true)
            try #require(controller.isVisible && !controller.contains(outside))
            controller.dragEnded(at: outside)
            #expect(controller.isVisible == !hidesWhenEmpty)
            time.advance(by: 10)
            #expect(controller.isVisible == !hidesWhenEmpty && controller.rowPanel?.isVisible == !hidesWhenEmpty)
            #expect(cat.shelf.items == items && hand.shelf.items.isEmpty)
            controller.hide()
        }
    }

    @Test func releasingOutsideTheRowKeepsTheFilledHandInView() throws {
        try makeCat("会社案内")
        controller.use(hand)
        hand.shelf.append([try original("a.txt")])
        controller.showForDrag(near: point)
        controller.dragEnded(at: CGPoint(x: point.x, y: point.y + 600))
        #expect(controller.isVisible)
    }

    @Test func anotherCatCanReceiveWithoutEverOpeningItsShelf() throws {
        let cat = try makeCat("作業")
        controller.use(hand)
        restart()
        controller.showForDrag(near: point)
        let other = try #require(controller.cats.first { $0.id == cat.id })
        try #require(controller.views[other.id]?.content == nil)
        recordAnnouncements()
        try drop("追加", on: other)
        #expect(controller.views[other.id]?.content == nil)
        #expect(try other.shelf.items.last?.generatedFile?.readText() == "追加")
        let small = controller.small(of: other)
        #expect(small.texts.contains("1件追加"))
        let drag = try content.drag(small.papers)
        #expect(drag.source.ids == other.shelf.items.map(\.id))
        #expect(small.texts.isEmpty)
        drag.end(.copy)
        hand.shelf.append([try original("later.txt")])
        #expect(controller.transfer(.move(hand.shelf.items), from: hand, to: other))
        #expect(hand.shelf.items.isEmpty && other.shelf.items.count == 3)
        #expect(controller.views[other.id]?.content == nil)
        #expect(controller.current === hand && !controller.isOpen)
        #expect(announcements == ["1件追加しました", "1件移動しました"])
    }

    /// The next operation on the same cat ends the success, whichever size it has.
    @Test(arguments: [false, true])
    func aDragRightAfterADropEndsItsSuccess(isSmall: Bool) throws {
        let cat = try makeCat("作業")
        controller.use(isSmall ? hand : cat, opening: false)
        controller.showForDrag(near: point)
        try drop("追加", on: cat)
        let picture = isSmall ? controller.small(of: cat) : pocket
        #expect(picture.texts == [isSmall ? "1件追加" : "1件追加しました"])
        let drag = try content.drag(picture.papers)
        #expect(picture.texts.isEmpty)
        drag.end([])
        #expect(picture.texts.isEmpty && cat.shelf.items.count == 2)
    }

    @Test func aShelfMadeInTimeShowsTheResultUntilItEnds() throws {
        let id = try makeCat("作業").id
        controller.use(hand)
        restart()
        let cat = try #require(controller.cats.first { $0.id == id })
        controller.showForDrag(near: point)
        recordAnnouncements()
        try drop("追加", on: cat)
        time.advance(by: 1)
        try #require(controller.views[id]?.content == nil)
        controller.use(cat)
        #expect(content.view.texts.contains("1件追加しました"))
        // Drawing it anew does not make it last longer.
        content.reload()
        controller.layout = ShelfLayout(columns: 3)
        time.advance(by: 0.5)
        #expect(content.view.texts.contains("1件追加しました"))
        time.advance(by: 0.1)
        #expect(!content.view.texts.contains("1件追加しました"))
        #expect(announcements == ["1件追加しました"])
    }

    @Test func aShelfMadeInTimeShowsTheCardThatWasThereAlready() throws {
        let made = try makeCat("作業")
        let urls = try (1...9).map { try files.makeFile("\($0).txt") }
        made.shelf.append(urls.map { .file(FileReference(url: $0)) })
        controller.use(hand)
        controller.workspaces.finish()
        controller = start()
        let cat = try #require(controller.cats.first { $0.id == made.id })
        controller.showForDrag(near: point)
        recordAnnouncements()
        clipboard.board.clearContents()
        try #require(clipboard.board.writeObjects([urls[0] as NSURL]))
        #expect(controller.small(of: cat).onDrop?(clipboard.board) == true)
        #expect(controller.small(of: cat).texts.contains("追加済み"))
        try #require(controller.views[cat.id]?.content == nil && cat.shelf.items.count == 10)
        controller.use(cat)
        var badge: NSTextField? {
            content.view.descendants(of: NSTextField.self).first { $0.stringValue == "追加済み" }
        }
        let card = try content.cell(1).view
        let shown = try #require(badge)
        let badgeFrame = shown.convert(shown.bounds, to: card)
        #expect(card.visibleRect.contains(card.bounds))
        #expect(card.bounds.contains(badgeFrame))
        // The user can go on looking at other cards.
        content.strip.reveal(at: 9)
        content.reload()
        #expect(content.strip.isInView(9) && badge != nil)
        time.advance(by: MainClock.confirmation)
        #expect(badge == nil && announcements == ["追加済み"])
    }

    /// The cards are placed for the chosen size, and again for the room on the screen when the shelf opens.
    @Test(arguments: [false, true])
    func theCardThatWasThereAlreadyStaysInViewWhereTheShelfHasToBeSmaller(isSmall: Bool) throws {
        let bounds = CGRect(x: 0, y: 0, width: 1024, height: 900)
        let made = try makeCat("作業")
        let urls = try (1...9).map { try files.makeFile("\($0).txt") }
        made.shelf.append(urls.map { .file(FileReference(url: $0)) })
        controller.use(isSmall ? hand : made, opening: false)
        controller.workspaces.finish()
        controller = start()
        controller.screens = { [ScreenArea(frame: bounds, visibleFrame: bounds)] }
        controller.layout = ShelfLayout(columns: 6, cardSize: .large)
        controller.showForDrag(near: CGPoint(x: 300, y: 300))
        let cat = try #require(controller.cats.first { $0.id == made.id })
        try #require((controller.current === cat) != isSmall && !controller.isOpen)
        clipboard.board.clearContents()
        try #require(clipboard.board.writeObjects([urls[3] as NSURL]))
        #expect((isSmall ? controller.small(of: cat) : pocket).onDrop?(clipboard.board) == true)
        if isSmall { controller.use(cat) } else { controller.open() }
        try #require(cat.shelf.items.count == 10 && content.shelfLayout.columns < 6)
        #expect(content.strip.isInView(4))
        // Once the user has gone on to other cards, a new size does not bring it back.
        content.strip.reveal(at: 9)
        try #require(!content.strip.isInView(4))
        content.shelfLayout = ShelfLayout(columns: 4, cardSize: .large)
        #expect(!content.strip.isInView(4))
    }

    /// Using another cat is not an operation on this one.
    @Test func aSuccessOutlastsAChangeOfTheCatInUse() throws {
        let cat = try makeCat("作業")
        controller.use(hand)
        controller.unfold(near: point)
        clipboard.board.clearContents()
        clipboard.board.setString("追加", forType: .string)
        #expect(controller.small(of: cat).onDrop?(clipboard.board) == true)
        time.advance(by: 0.5)
        controller.use(cat)
        #expect(content.view.texts.contains("1件追加しました"))
        controller.use(hand)
        #expect(controller.small(of: cat).texts.contains("1件追加"))
        time.advance(by: 1.1)
        #expect(controller.small(of: cat).texts.isEmpty)
    }

    @Test func hidingTheFoldedCatEndsItsSuccess() throws {
        let cat = try makeCat("作業")
        controller.show(near: point)
        try #require(controller.current === cat && !controller.isOpen)
        try drop("追加", on: cat)
        try #require(pocket.texts == ["1件追加しました"])
        controller.hide()
        controller.show(near: point)
        #expect(pocket.texts.isEmpty)
    }

    enum FailureTarget: CaseIterable { case big, small, unopenedSmall }

    @Test(arguments: FailureTarget.allCases, DropTiming.allCases)
    func aFailedDropOpensTheShelfAndExplainsTheProblemOnce(target: FailureTarget, timing: DropTiming) throws {
        let cat = try #require(controller.register())
        if target == .small { controller.unfold(near: point) }
        if target != .big { controller.use(hand) }
        controller.hide()
        controller.showForDrag(near: point)
        try #require((controller.views[cat.id]?.content == nil) == (target == .unopenedSmall))
        recordAnnouncements()
        // No temporary folder can be made at the path occupied by this file.
        try FileManager.default.createDirectory(at: cat.storage.root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: cat.storage.root.path, isDirectory: false))
        try refuse("追加", on: cat, at: timing)
        time.advance(by: 10)
        #expect(cat.shelf.items.isEmpty && cat.status.hasProblem)
        try #require(controller.current === cat && controller.isOpen)
        #expect(content.view.texts.contains { $0.contains("追加できませんでした") })
        let failure = try #require(cat.failure)
        #expect(announcements == [failure.message])
    }
}
