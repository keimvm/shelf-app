import AppKit
import Testing
@testable import Shelf

/// What other apps give to a cat, with its shelf open or not (F35).
@MainActor
final class CatDropTests: CatsFixture {
    @Test func crowdedCatsKeepSeparateDropTargets() throws {
        let cats = try ["広報", "イラスト", "写真"].map(makeCat)
        controller.use(hand)
        let area = CGRect(x: point.x - 58, y: point.y - 300, width: 390, height: 600)
        controller.screens = { [ScreenArea(frame: area, visibleFrame: area)] }
        controller.show(near: point)
        controller.spreadCompany()
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let a = controller.small(of: cats[0]), b = controller.small(of: cats[1])
        let before = [a.frame, b.frame]
        try #require(a.frame.intersects(b.frame))
        let center = try middle(of: a)
        let place = CGPoint(x: center.x + 17, y: center.y)
        controller.followDrag(at: place)
        #expect(!a.frame.intersects(b.frame))
        #expect(try middle(of: a) == center)
        #expect(a.magnification > b.magnification && a.layer!.zPosition > b.layer!.zPosition)
        #expect(controller.target(at: place) === a)
        controller.followDrag(at: nil)
        #expect([a.frame, b.frame] == before)
        #expect(a.layer!.zPosition == 0 && b.layer!.zPosition == 0)
    }

    /// AppKit can report the release before the drop. The top of the paper is above the original picture.
    @Test func theMagnifiedPaperCanReceiveADrop() throws {
        let cat = try makeCat("イラスト")
        controller.use(hand)
        controller.showForDrag(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let small = controller.small(of: cat)
        let panel = try #require(controller.pocketPanel)
        let top = CGPoint(x: try middle(of: small).x, y: panel.frame.minY + 130)
        #expect(row.view(at: top) == nil)
        controller.followDrag(at: top)
        let window = try #require(small.window)
        let location = window.convertPoint(fromScreen: top)
        #expect(small.bounds.contains(small.convert(location, from: nil)))
        #expect(row.view(at: top) === small.papers && controller.target(at: top) === small)
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("追加", forType: .string))
        let drag = TestDrag(clipboard.board, at: location)
        try #require(small.draggingEntered(drag) == .copy)
        controller.dragEnded(at: top)
        controller.followDrag(at: nil)
        #expect(drag.pasteboardUses == 0 && controller.isVisible)
        #expect(small.performDragOperation(drag))
        #expect(try cat.shelf.items.last?.generatedFile?.readText() == "追加")
        #expect(controller.current === hand && hand.shelf.items.isEmpty)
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
        let drag = TestDrag(clipboard.board, at: target.convert(target.bounds.center, to: nil))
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
        #expect(controller.move(hand.shelf.items, to: other))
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
        #expect(card.visibleRect.contains(card.bounds) && card.bounds.contains(shown.convert(shown.bounds, to: card)))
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
