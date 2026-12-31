import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// Cats at rest in the box, and those done away with (F36).
@MainActor
final class CatBoxTests: CatsFixture {
    @Test(arguments: CatDesign.allCases.filter { $0 != .classic })
    func changingDesignRepaintsTheWholeRowAndTheOpenBox(design: CatDesign) throws {
        let resting = try makeCat("見積")
        try makeCat("印刷")
        controller.unfold(near: point)
        controller.rest(resting)
        controller.toggleBox()
        let sleeper = try #require(content.cover?.descendants(of: CatFaceView.self).first)
        let pictures: [NSView] = [pocket.face, controller.small(of: hand).face, row.newcomer, row.box, sleeper]
        let before = try pictures.map(pixels)
        controller.catDesign = design
        for (view, original) in zip(pictures, before) {
            #expect(try pixels(view) != original)
        }
        #expect(row.box.isOpen && sleeper.window != nil)
        controller.wake(resting.id)
        #expect(pocket.face.design == design && controller.current === resting)
        #expect(try shelf.items.first?.generatedFile?.readText() == "見積")
    }

    @Test func aCatSleepsInTheBoxUntilItIsPressed() async throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        controller.unfold(near: point)
        #expect(controller.current === cats[1])
        let source = CatDragSource(id: cats[0].id) {}
        clipboard.board.clearContents()
        let drag = TestDrag(clipboard.board)
        #expect(row.box.draggingEntered(drag) == [])
        // AppKit passes the drag through what is clear, so the corners are not while a cat is on its way.
        func corner() throws -> CGFloat? { try bitmap(row.box).colorAt(x: 1, y: 1)?.alphaComponent }
        #expect(try corner() == 0)
        controller.carrying = source
        #expect(try #require(try corner()) > 0)
        let idle = try pixels(row.box)
        drag.draggingSource = source
        #expect(row.box.draggingEntered(drag) == .move)
        #expect(try pixels(row.box) != idle)
        row.box.draggingExited(drag)
        #expect(try pixels(row.box) == idle)
        row.box.draggingEnded(drag)
        await drainMainQueue()
        #expect(controller.workspaces.resting.isEmpty && drag.pasteboardUses == 0)
        #expect(row.box.draggingEntered(drag) == .move && row.box.performDragOperation(drag))
        // The drop highlight clears before the cat is put to sleep on the next turn.
        #expect(try pixels(row.box) == idle)
        controller.carrying = nil
        #expect(try corner() == 0)
        await drainMainQueue()
        #expect(seats == ["手元", "見積", "+", "箱"] && controller.workspaces.resting.map(\.workspace.name) == ["会社案内"])
        #expect(row.box.accessibilityLabel() == "箱、1匹" && controller.isOpen)

        // The one in use can go, too. The cat before it follows.
        controller.rest(cats[1])
        #expect(controller.current === hand && controller.isOpen && row.box.sleepers.count == 2)
        #expect(row.box.accessibilityPerformPress())
        #expect(content.cover != nil && row.box.isOpen)
        #expect(try #require(content.cover).texts.filter { $0 == "今日まで" }.count == 2)
        restart()
        controller.unfold(near: point)
        controller.toggleBox()
        let sleeper = try #require(content.cover?.descendants.first { $0.accessibilityLabel()?.hasPrefix("会社案内") == true })
        #expect(sleeper.accessibilityRole() == .button && sleeper.accessibilityPerformPress())
        #expect(controller.current.id == cats[0].id && controller.isOpen && content.cover == nil)
        #expect(seats == ["手元", "会社案内", "+", "箱"] && controller.workspaces.resting.map(\.workspace.name) == ["見積"])
        #expect(try controller.current.shelf.items.first?.generatedFile?.readText() == "会社案内")
    }

    @Test func theOpenBoxShowsAnotherCatAsSoonAsItArrives() async throws {
        let first = try makeCat("first")
        try makeCat("second")
        controller.unfold(near: point)
        controller.toggleBox()
        try #require(content.cover != nil)
        let drag = TestDrag(clipboard.board)
        drag.draggingSource = CatDragSource(id: first.id) {}
        try #require(row.box.draggingEntered(drag) == .move && row.box.performDragOperation(drag))
        await drainMainQueue()
        try #require(controller.workspaces.resting.first?.workspace.id == first.id)
        let cover = try #require(content.cover)
        #expect(cover.descendants.contains { $0.accessibilityLabel()?.hasPrefix("first、") == true })
        #expect(!cover.texts.contains("箱は空です"))
    }

    @Test func aSleeperWakesOnlyWhenTheMouseIsReleasedOnIt() throws {
        let cat = try makeCat("会社案内")
        controller.unfold(near: point)
        controller.rest(cat)
        controller.toggleBox()
        let box = try #require(content.cover)
        box.layoutSubtreeIfNeeded()
        let sleeper = try #require(box.descendants.first { $0.accessibilityLabel()?.hasPrefix("会社案内、") == true })
        sleeper.mouseDown(with: try event(.leftMouseDown, in: sleeper))
        sleeper.mouseUp(with: try event(.leftMouseUp, in: sleeper, x: -1))
        #expect(content.cover === box && controller.current === hand)
        try click(sleeper)
        #expect(controller.current.id == cat.id && content.cover == nil)

        controller.toggleBox()
        let empty = try #require(content.cover)
        #expect(empty.texts.contains("箱は空です"))
        let close = try #require(empty.button("箱を閉じる"))
        close.performClick(nil)
        #expect(content.cover == nil && controller.current.id == cat.id && controller.isOpen)
    }

    @Test func escapeClosesTheBoxBeforeItFoldsTheShelf() throws {
        try makeCat("会社案内")
        controller.toggleKeyboard(near: point)
        controller.toggleBox()
        try #require(content.cover != nil && controller.rowPanel?.isVisible == true)
        try press(kVK_Escape)
        #expect(content.cover == nil && !row.box.isOpen && controller.isOpen)
        try press(kVK_Escape)
        #expect(controller.isVisible && !controller.isOpen && controller.row.isStacked && NSApp.keyWindow == nil)
    }

    @Test func aCatWaitsForItsFilesBeforeItSleeps() async throws {
        let cat = try makeCat("会社案内")
        let pending = try cat.reader.receive(["late.txt"], into: cat.shelf)
        controller.unfold(near: point)
        #expect(!row.box.accepts(cat.id) && !row.box.accepts(hand.id))
        #expect(!row.newcomer.isEnabled && controller.register() == nil)
        controller.rest(cat)
        controller.delete(cat)
        #expect(controller.cats.count == 2)
        _ = try pending.writeNextFile()
        await pending.deliver(to: cat.reader)
        #expect(row.box.accepts(cat.id) && row.newcomer.isEnabled && cat.shelf.items.count == 2)
    }

    @Test func puttingTheCatInTheBoxKeepsTheUndo() throws {
        let cat = try makeCat("restoreLater")
        controller.unfold(near: point)
        let url = try #require(cat.shelf.items.first?.url)
        controller.current.clear()
        try #require(controller.current.undoCount == 1)
        controller.rest(cat)
        controller.wake(cat.id)
        #expect(controller.current.undoCount == 1)
        controller.current.undoRemoval()
        #expect(controller.current.shelf.items.first?.url == url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        controller.current.clear()
        controller.rest(cat)
        time.advance(by: 4.9)
        controller.wake(cat.id)
        #expect(!content.footer.undoButton.isHidden && FileManager.default.fileExists(atPath: url.path))
        controller.rest(cat)
        time.advance(by: 0.1)
        controller.wake(cat.id)
        #expect(content.footer.undoButton.isHidden)
        #expect(controller.current.undoCount == 0 && !FileManager.default.fileExists(atPath: url.path))
    }

    /// The menu bar is about what is at hand, so nothing could bring it back after the button. A file on its way does not
    /// take the place of the button.
    @Test(arguments: [false, true])
    func aRemovalFromAWorkspaceIsFinalOnceTheButtonGoes(folded: Bool) async throws {
        let cat = try makeCat("会社案内")
        folded ? controller.show(near: point) : controller.unfold(near: point)
        let url = try #require(cat.shelf.items.first?.url)
        let pending = try cat.reader.receive(["late.txt"], into: cat.shelf)
        cat.clear()
        let button = folded ? pocket.undoButton : content.footer.undoButton
        time.advance(by: 4.9)
        #expect(!button.isHiddenOrHasHiddenAncestor && FileManager.default.fileExists(atPath: url.path))
        time.advance(by: 0.1)
        #expect(button.isHidden && cat.undoCount == 0 && !FileManager.default.fileExists(atPath: url.path))
        #expect(!folded || pocket.texts == ["受信待ち 1件"])
        _ = try pending.writeNextFile()
        await pending.deliver(to: cat.reader)
        #expect(cat.shelf.items.count == 1)
    }

    @Test func restingClearsTheCardsBeforeTheOldShelfLaysOutAgain() throws {
        let cat = try makeCat("書類")
        cat.shelf.append(try (0..<12).map { try original("item\($0).txt") })
        controller.unfold(near: point)
        let old = content
        let ids = cat.shelf.items.map(\.id)
        try #require(old.strip.count == ids.count)
        old.strip.reveal(at: 0)
        old.collectionView.collectionViewLayout?.invalidateLayout()
        controller.rest(cat)
        try #require(old.strip.count == 0)
        old.view.layoutSubtreeIfNeeded()
        #expect(old.collectionView.numberOfItems(inSection: 0) == 0)
        controller.wake(cat.id)
        #expect(content.cat.shelf.items.map(\.id) == ids)
    }

    @Test func droppingOnASleepingCatDoesNotMoveItemsToTheShelfBehindIt() throws {
        let resting = try makeCat("sleeping")
        let source = try makeCat("source")
        controller.rest(resting)
        controller.use(hand)
        controller.unfold(near: point)
        controller.toggleBox()
        let box = try #require(content.cover)
        content.view.layoutSubtreeIfNeeded()
        let sleeper = try #require(box.descendants.first { $0.accessibilityLabel()?.hasPrefix("sleeping、") == true })
        let p = sleeper.convert(NSPoint(x: sleeper.bounds.midX, y: sleeper.bounds.midY), to: nil)
        let anchor = try #require(content.view.superview)
        let hit = try #require(content.view.hitTest(anchor.convert(p, from: nil)))
        try #require(hit === sleeper)
        var target: NSView? = hit
        while let view = target, view.registeredDraggedTypes.isEmpty { target = view.superview }
        try #require(target === box)
        try #require(!controller.small(of: source).papers.isHiddenOrHasHiddenAncestor)
        let papers = try content.drag(controller.small(of: source).papers)
        #expect(!drop(papers.source, on: box))
        #expect(source.shelf.items.count == 1)
        #expect(hand.shelf.items.isEmpty)
        #expect(content.cover != nil)
        // A drop from another app still closes the box and adds to the current shelf.
        clipboard.board.setString("external", forType: .string)
        let external = TestDrag(clipboard.board, at: p, sequence: 8)
        try #require(box.draggingEntered(external) == .copy)
        #expect(box.performDragOperation(external))
        box.draggingEnded(external)
        #expect(content.cover == nil)
        #expect(try hand.shelf.items.first?.generatedFile?.readText() == "external")
        restart()
        #expect(controller.cats[1].shelf.items.count == 1)
    }

    @Test func onlyAnEmptyWorkspaceCanBeDoneAwayWith() throws {
        let cat = try makeCat("会社案内")
        controller.unfold(near: point)
        let item = try #require(controller.menuItems(for: cat).last as? ActionMenuItem)
        #expect(item.title == "作業場をなくす" && !item.validateMenuItem(item))
        controller.delete(cat)
        #expect(controller.cats.count == 2)
        controller.current.clear()
        #expect(controller.isVisible && item.validateMenuItem(item) && cat.undoCount == 1)
        controller.delete(cat)
        #expect(controller.cats.count == 1 && controller.current === hand && seats == ["手元", "+"])
        restart()
        #expect(controller.cats.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Workspaces.noindex").path).isEmpty)
    }
}
