import AppKit
import Testing
@testable import Shelf

/// What other apps give to a cat and take from it, with its shelf open or not (F35).
@MainActor
final class CatDropTests: CatsFixture {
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

    @Test func aDropOnTheBigWorkspaceAlsoEndsTheShake() throws {
        let cat = try makeCat("first")
        controller.showForDrag(near: point)
        try drop("note", on: cat)
        #expect(cat.shelf.items.count == 2 && controller.isVisible)
        time.advance(by: 2)
        #expect(!controller.isVisible)
    }

    @Test func theCatsStayWhenTheyWereCalledByHand() throws {
        let cat = try makeCat("会社案内")
        controller.use(hand, opening: false)
        controller.show(near: point)
        try drop("追加", on: cat)
        time.advance(by: 100)
        #expect(controller.isVisible && cat.shelf.items.count == 2)
    }

    @Test func aShakeThatBringsNothingLeavesNothing() throws {
        try makeCat("会社案内")
        controller.showForDrag(near: point)
        #expect(controller.isVisible)
        controller.dragEnded(at: CGPoint(x: point.x, y: point.y + 600))
        #expect(!controller.isVisible)
        // What is at hand stays in view, as before.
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
        drag.end(.copy)
        hand.shelf.append([try original("later.txt")])
        #expect(controller.move(hand.shelf.items, to: other))
        #expect(hand.shelf.items.isEmpty && other.shelf.items.count == 3)
        #expect(controller.views[other.id]?.content == nil)
        #expect(controller.current === hand && !controller.isOpen)
        #expect(announcements == ["1件追加しました", "1件移動しました"])
    }

    @Test(arguments: [false, true])
    func aFailedDropOpensTheShelfAndExplainsTheProblemOnce(openedBefore: Bool) throws {
        let cat = try #require(controller.register())
        if openedBefore { controller.unfold(near: point) }
        controller.use(hand)
        controller.hide()
        controller.showForDrag(near: point)
        let target = controller.small(of: cat)
        try #require((controller.views[cat.id]?.content != nil) == openedBefore)
        recordAnnouncements()
        // No temporary folder can be made at the path occupied by this file.
        try FileManager.default.createDirectory(at: cat.storage.root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: cat.storage.root.path, isDirectory: false))
        clipboard.board.clearContents()
        clipboard.board.setString("追加", forType: .string)
        let drag = TestDrag(clipboard.board, at: target.face.center)
        try #require(target.draggingEntered(drag) == .copy)
        #expect(!target.performDragOperation(drag))
        target.draggingEnded(drag)
        #expect(cat.shelf.items.isEmpty && cat.status.hasProblem)
        try #require(controller.current === cat && controller.isOpen)
        #expect(content.view.texts.contains { $0.contains("追加できませんでした") })
        let failure = try #require(cat.failure)
        #expect(announcements == [failure.message])
    }

    @Test func aWorkspaceKeepsWhatItHandsOver() throws {
        let cat = try makeCat("会社案内")
        cat.shelf.append([try original("a.txt")])
        controller.show(near: point)
        for _ in 1...2 {
            let drag = try content.drag(pocket.papers)
            #expect(drag.writers.count == 2)
            drag.end(.copy)
            #expect(cat.shelf.items.count == 2 && cat.shelf.items.allSatisfy { $0.isAvailable } && controller.isVisible)
        }
        // A small cat gives what it has, too, and does not have to be opened for that.
        controller.use(hand, opening: false)
        controller.hide()
        controller.show(near: point)
        let drag = try content.drag(controller.small(of: cat).papers)
        #expect(drag.writers.count == 2)
        drag.end(.copy)
        #expect(cat.shelf.items.count == 2 && controller.current === hand)
    }

    @Test func aReceiverCanReadAfterTheCatHasSleptAndTheCardIsGone() throws {
        let cat = try makeCat("first")
        controller.show(near: point)
        let drag = try content.drag(pocket.papers)
        let url = try #require((drag.writers.first as? NSURL) as URL?)
        drag.end(.copy)
        controller.rest(cat)
        controller.wake(cat.id)
        try #require(controller.current.id == cat.id)
        try #require(controller.current.shelf.items.first?.url == url)
        try #require(FileManager.default.fileExists(atPath: url.path))
        controller.current.clear()
        controller.current.finishRemoval()
        #expect(try String(contentsOf: url, encoding: .utf8) == "first")
        controller.workspaces.finish()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func switchingKeepsTheResultAndRestingReleasesItWithoutCancellingDelivery() throws {
        let cat = try makeCat("本文")
        controller.unfold(near: point)
        let id = try #require(cat.shelf.items.first?.id)
        content.select(id, command: true)
        try content.press("HTML ファイルにする")
        let drag = try content.dragResult()
        drag.end(.copy)
        controller.use(hand)
        controller.use(cat)
        #expect(content.selectedIDs == [id] && content.htmlOrigin != nil)
        controller.rest(cat)
        controller.wake(cat.id)
        #expect(content.selectedIDs.isEmpty && content.htmlOrigin == nil)
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        try drag.provider.write(to: copy)
        #expect(try Data(contentsOf: copy) == Data("本文".utf8))
    }
}
