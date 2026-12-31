import AppKit
import Testing
@testable import Shelf

/// Items that go from one cat to another (F37).
@MainActor
final class CatMoveTests: CatsFixture {
    @Test func cancellingAPaperDragRestoresBothCats() throws {
        let cat = try makeCat("写真")
        controller.show(near: point)
        let papers = try content.drag(pocket.papers)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let other = controller.small(of: hand)
        papers.source.onMove?(try middle(of: other))
        #expect(other.magnification > 1 && pocket.magnification < 1)
        papers.end([])
        #expect(other.magnification == 1 && pocket.magnification == 1)
        #expect(controller.current === cat && cat.shelf.items.count == 1 && hand.shelf.items.isEmpty)
    }

    private func moves(_ id: ShelfItem.ID) throws -> NSMenuItem {
        try #require(content.menu(for: id)?.items.first { $0.title.hasSuffix("別の作業場に移す") })
    }

    @Test func theFinishedPDFCanGoToAnotherCatWithoutStartingThePromise() async throws {
        let target = try makeCat("精算書")
        let note = try original("領収書.txt")
        hand.shelf.append([note])
        controller.use(hand)
        controller.unfold(near: point)
        content.pickOnly(note.id)
        try content.press("PDF にする")
        await hand.workbench.task?.value
        content.view.layoutSubtreeIfNeeded()
        let pdf = try #require(hand.workbench.selection?.body.result)
        let origin = try #require(content.resultOrigin(named: pdf.name))
        let back = try content.drag(origin)
        #expect(!drop(back.source, on: pocket))
        #expect(hand.shelf.items == [note] && transfers.counts == (waiting: 0, writing: 0))
        let drag = try content.drag(origin)
        let provider = try #require(drag.writers.first as? NSFilePromiseProvider)
        #expect(transfers.counts == (waiting: 1, writing: 0))
        let picture = controller.small(of: target)
        let info = TestDrag(clipboard.board)
        info.draggingSource = drag.source
        #expect(picture.draggingEntered(info) == .private && picture.isTargeted)
        #expect(picture.texts.contains("PDFを追加"))
        #expect(picture.performDragOperation(info))
        picture.draggingEnded(info)
        drag.end(.private)
        #expect(info.pasteboardUses == 0 && !picture.isTargeted)
        #expect(transfers.counts == (waiting: 0, writing: 0))
        let cancelled = files.storage.root.appendingPathComponent("cancelled.pdf")
        #expect(throws: CocoaError(.userCancelled)) { try provider.write(to: cancelled) }
        #expect(!FileManager.default.fileExists(atPath: cancelled.path))
        #expect(controller.current === hand && controller.isOpen && hand.shelf.items == [note])
        #expect(content.selectedIDs == [note.id] && hand.workbench.selection?.body.result?.id == pdf.id)
        #expect(picture.texts.contains("1件追加"))
        let saved = try #require(target.shelf.items.last)
        #expect(saved.name == pdf.name && saved.generatedFile != nil)
        #expect(try Data(contentsOf: saved.url) == pdf.data)
        let outside = try content.dragResult(named: pdf.name)
        outside.end(.copy)
        try outside.provider.write(to: cancelled)
        #expect(try Data(contentsOf: cancelled) == pdf.data)
        controller.use(target)
        #expect(try content.cell(1).view.accessibilityLabel()?.contains("一時PDF") == true)
    }

    @Test func thePDFOnlySuggestsAnotherCatWhileOneIsAvailable() async throws {
        let target = try makeCat("資料")
        controller.use(hand)
        let note = try original("報告.txt")
        hand.shelf.append([note])
        controller.unfold(near: point)
        content.pickOnly(note.id)
        try content.press("PDF にする")
        await hand.workbench.task?.value
        let pdf = try #require(hand.workbench.selection?.body.result)

        func check(available: Bool) throws {
            let origin = try #require(content.resultOrigin(named: pdf.name))
            #expect((origin.onMenu?() != nil) == available)
            #expect((origin.toolTip?.contains("別の猫") == true) == available)
            #expect((origin.accessibilityHelp()?.contains("別の猫") == true) == available)
        }
        try check(available: true)
        controller.rest(target)
        try check(available: false)
        controller.wake(target.id)
        controller.use(hand)
        try check(available: true)
    }

    @Test func thePDFMenuAddsSnapshotsToTheHandWithoutOverwritingOrChangingTheWorkspace() async throws {
        let cat = try makeCat("資料")
        controller.unfold(near: point)
        let note = try #require(cat.shelf.items.first)
        content.pickOnly(note.id)
        try content.press("PDF にする")
        await cat.workbench.task?.value
        let pdf = try #require(cat.workbench.selection?.body.result)
        let origin = try #require(content.resultOrigin(named: pdf.name))
        let menu = try #require(origin.onMenu?()?.items.first?.submenu)
        #expect(menu.items.map(\.title) == ["手元"])
        let other = try files.makeFile(pdf.name, contents: "そのまま")
        menu.performActionForItem(at: 0)
        let saved = try #require(hand.shelf.items.first)
        #expect(saved.name == "資料 2.pdf" && controller.current === cat)
        #expect(try String(contentsOf: other, encoding: .utf8) == "そのまま")
        #expect(try Data(contentsOf: saved.url) == pdf.data)
        #expect(cat.shelf.items == [note] && cat.workbench.selection?.body.result?.id == pdf.id)
        restart()
        #expect(hand.shelf.items.isEmpty && !FileManager.default.fileExists(atPath: saved.url.path))
        #expect(try String(contentsOf: other, encoding: .utf8) == "そのまま")
    }

    @Test func optionKeepsTheCardsTheirSelectionAndTheirResult() async throws {
        let other = try makeCat("別の猫")
        controller.use(hand)
        let a = try original("a.txt"), b = try original("b.txt")
        hand.shelf.append([a, b])
        controller.unfold(near: point)
        hand.workbench.select([b.id, a.id])
        try content.press("PDF にする")
        await hand.workbench.task?.value
        let pdf = try #require(hand.workbench.selection?.body.result)
        let card = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        let target = controller.small(of: other)
        target.optionIsDown = { true }
        #expect(drop(card.source, on: target))
        #expect(hand.shelf.items == [a, b] && content.selectedIDs == [b.id, a.id])
        #expect(hand.workbench.selection?.body.result?.id == pdf.id && controller.isOpen)
        #expect(other.shelf.items.dropFirst().map(\.url) == [b.url, a.url])
        #expect(target.texts.contains("2件追加"))
        let added = other.shelf.items
        let menu = try #require(content.menu(for: a.id)?.items.first { $0.title == "選択分2件を別の作業場にも置く" }?.submenu)
        menu.performActionForItem(at: 0)
        #expect(target.texts.contains("追加済み"))
        #expect(hand.shelf.items == [a, b] && other.shelf.items == added)
        #expect(hand.workbench.selection?.body.result?.id == pdf.id)
    }

    @Test func optionCanChangeWhileHoldingThePapersOverAnotherCat() throws {
        let cat = try makeCat("共通")
        cat.shelf.append([try original("ロゴ.png")])
        controller.show(near: point)
        let papers = try content.drag(pocket.papers)
        let target = controller.small(of: hand)
        let info = TestDrag(clipboard.board)
        info.draggingSource = papers.source
        target.optionIsDown = { false }
        #expect(target.draggingEntered(info) == .private && target.texts.contains("移動"))
        target.optionIsDown = { true }
        #expect(target.draggingUpdated(info) == .private && target.texts.contains("両方に置く"))
        #expect(hand.shelf.items.isEmpty && info.pasteboardUses == 0)
        target.draggingExited(info)
        #expect(target.catDrop == nil && hand.shelf.items.isEmpty)
        #expect(target.draggingEntered(info) == .private && target.texts.contains("両方に置く"))
        // Option comes up after the mouse button but before the drop is delivered.
        target.optionIsDown = { false }
        #expect(target.performDragOperation(info))
        target.draggingEnded(info)
        papers.end(.private)
        #expect(target.catDrop == nil && target.texts.contains("2件追加"))
        #expect(hand.shelf.items.count == 2 && cat.shelf.items.count == 2)
        #expect(hand.shelf.items.last?.url == cat.shelf.items.last?.url)
        #expect(hand.shelf.items.first?.url != cat.shelf.items.first?.url)
        #expect(try hand.shelf.items.first?.generatedFile?.readText() == "共通")
    }

    @Test(arguments: [false, true])
    func theOpenCatShowsWhatWillHappenToTheSmallCatsPapers(onHead: Bool) throws {
        let cat = try makeCat("共通")
        controller.use(hand)
        controller.unfold(near: point)
        let papers = try content.drag(controller.small(of: cat).papers)
        let background = try #require(content.dropTargets.first { $0 is ShelfDropView })
        let target = onHead ? pocket : background
        let info = TestDrag(clipboard.board)
        info.draggingSource = papers.source
        target.optionIsDown = { false }
        #expect(target.draggingEntered(info) == .private)
        #expect(pocket.texts.contains("移動"))
        target.optionIsDown = { true }
        #expect(target.draggingUpdated(info) == .private)
        #expect(pocket.texts.contains("両方に置く"))
        target.draggingExited(info)
        #expect(!pocket.texts.contains("両方に置く") && hand.shelf.items.isEmpty)
        #expect(target.draggingEntered(info) == .private)
        #expect(pocket.texts.contains("両方に置く"))
        #expect(target.performDragOperation(info))
        target.draggingEnded(info)
        papers.end(.private)
        #expect(!pocket.texts.contains("両方に置く") && info.pasteboardUses == 0)
        #expect(controller.isOpen && controller.current === hand)
        #expect(cat.shelf.items.count == 1 && hand.shelf.items.count == 1)
        #expect(try hand.shelf.items.first?.generatedFile?.readText() == "共通")
    }

    @Test func aCardMovesToTheCatThatItIsDroppedOn() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        let page = try original("a.txt")
        cats[0].shelf.append([page])
        controller.use(cats[0])
        controller.unfold(near: point)
        let text = try #require(cats[0].shelf.items.first?.generatedFile)
        let card = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        #expect(card.source.ids == [text.id])
        #expect(drop(card.source, on: controller.small(of: cats[1])))
        #expect(cats[0].shelf.items == [page] && cats[1].shelf.items.count == 2 && cats[1].shelf.items.last?.id == text.id)
        #expect(controller.small(of: cats[1]).texts.contains("1件移動") && content.cat.failure == nil)
        #expect(controller.current === cats[0] && controller.isOpen)
        // The text went along into the folder of the other workspace.
        let copy = try #require(cats[1].shelf.items.last?.generatedFile)
        #expect(try copy.readText() == "会社案内" && copy.url.path.hasPrefix(cats[1].storage.root.path))
        #expect(!FileManager.default.fileExists(atPath: text.url.path))

        let last = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        #expect(drop(last.source, on: controller.small(of: cats[1])))
        // The workspace stays when it is empty, and the original is where it was.
        #expect(cats[0].shelf.items.isEmpty && controller.isOpen && FileManager.default.fileExists(atPath: page.url.path))
        restart()
        #expect(controller.cats.map(\.shelf.items.count) == [0, 0, 3])
        let moved = controller.cats[2].shelf
        #expect(moved.items.map(\.id).suffix(2) == [text.id, page.id])
        #expect(moved.refreshedItems(moved.items.map(\.id)).allSatisfy { $0.isAvailable })
        #expect(try moved.items[1].generatedFile?.readText() == "会社案内")
    }

    @Test func aLocalDragDoesNotHandOutTheOriginalWhenTheOtherCatGoesAway() throws {
        let other = try makeCat("見積")
        let page = try original("明細.txt")
        hand.shelf.append([page])
        controller.use(hand)
        controller.show(near: point)
        let papers = try content.drag(pocket.papers)
        let target = controller.small(of: other)
        let info = TestDrag(clipboard.board)
        info.draggingSource = papers.source
        #expect(target.draggingEntered(info) == .private)
        controller.rest(other)
        #expect(!target.performDragOperation(info) && info.pasteboardUses == 0)
        papers.end(.private)
        #expect(hand.shelf.items == [page])
        #expect(FileManager.default.fileExists(atPath: page.url.path))
    }

    /// Everything moves from the folded cat to one that has just come out from behind it, and the other way round.
    @Test func thePapersMoveBetweenFoldedCats() throws {
        let cat = try makeCat("会社案内")
        cat.shelf.append([try original("a.txt")])
        controller.show(near: point)
        let papers = try content.drag(pocket.papers)
        #expect(!drop(papers.source, on: pocket) && cat.shelf.items.count == 2)
        #expect(drop(papers.source, on: controller.small(of: hand)))
        #expect(hand.shelf.items.count == 2 && cat.shelf.items.isEmpty && controller.isVisible)
        let back = try content.drag(controller.small(of: hand).papers)
        #expect(!drop(back.source, on: controller.small(of: hand)))
        #expect(drop(back.source, on: pocket))
        #expect(hand.shelf.items.isEmpty && cat.shelf.items.count == 2)
        #expect(try cat.shelf.items.first?.generatedFile?.readText() == "会社案内")
    }

    @Test func aShelfEmptiedByAMoveStaysToShowIt() throws {
        moveToRoomyScreen()
        let cat = try makeCat("会社案内")
        controller.use(hand)
        controller.unfold(near: point)
        hand.shelf.append([try original("a.txt")])
        content.cat.keepsItems = true
        #expect(controller.transfer(.move(hand.shelf.items), from: hand, to: cat))
        #expect(hand.shelf.items.isEmpty && cat.shelf.items.count == 2 && controller.isOpen)
        time.advance(by: 9.9)
        #expect(controller.isVisible)
        time.advance(by: 0.1)
        #expect(!controller.isVisible)
    }

    /// The other cat gets a copy, so nothing leads to the old file any more.
    @Test(arguments: [false, true])
    func theCoverOfAReceivedFileDoesNotStayBehind(registering: Bool) async throws {
        let cat = try makeCat("会社案内")
        controller.use(hand)
        controller.unfold(near: point)
        hand.shelf.append([.generated(GeneratedFile(url: try files.makeFile("a.txt")), .promise)])
        let received = try #require(hand.shelf.items.first)
        let covers = CardCover.Store.shared
        content.view.layoutSubtreeIfNeeded()
        try await waitUntil { covers.cover(of: received) != nil }
        if registering {
            try #require(controller.register() != nil)
        } else {
            #expect(controller.transfer(.move([received]), from: hand, to: cat))
        }
        try #require(hand.shelf.items.isEmpty)
        #expect(covers.cover(of: received) == nil)
    }

    @Test func theMenuMovesTheSelectionInItsOrder() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        controller.use(cats[0])
        controller.unfold(near: point)
        cats[0].shelf.append([try original("a.txt"), try original("b.txt")])
        let ids = cats[0].shelf.items.map(\.id)
        #expect(try moves(ids[0]).title == "別の作業場に移す" && moves(ids[0]).isEnabled)
        content.select(ids[2], command: true)
        content.select(ids[0], command: true)
        #expect(try moves(ids[1]).title == "別の作業場に移す")
        let menu = try #require(try moves(ids[0]).submenu)
        #expect(try moves(ids[0]).title == "選択分2件を別の作業場に移す" && menu.items.map(\.title) == ["手元", "見積"])
        menu.performActionForItem(at: 1)
        #expect(cats[0].shelf.items.map(\.id) == [ids[1]] && content.selectedIDs.isEmpty)
        #expect(cats[1].shelf.items.map(\.id).suffix(2) == [ids[2], ids[0]])
        // Without another cat there is nowhere to go.
        controller.rest(cats[1])
        controller.rest(cats[0])
        hand.shelf.append([try original("c.txt")])
        #expect(try content.menu(for: #require(hand.shelf.items.first).id)?.items.contains { $0.submenu != nil } == false)
    }

    @Test func theMenuAndDragSkipTheSameMissingOriginal() throws {
        let cat = try makeCat("test")
        let first = try original("valid.txt")
        let second = try original("missing.txt")
        hand.shelf.append([first, second])
        controller.use(hand)
        controller.unfold(near: point)
        content.select(first.id, command: true)
        content.select(second.id, command: true)
        try FileManager.default.removeItem(at: second.url)
        let card = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        try #require(card.source.ids == [first.id])
        card.end([])
        let move = try moves(first.id)
        #expect(move.isEnabled && move.title == "別の作業場に移す")
        let menu = try #require(move.submenu)
        menu.performActionForItem(at: 0)
        #expect(cat.shelf.items.dropFirst().map(\.id) == card.source.ids)
        #expect(hand.shelf.items.map(\.id) == [second.id])
        #expect(content.selectedIDs == [second.id])
        #expect(try !moves(second.id).isEnabled)
    }

    @Test func theMenuDistinguishesTheHandAndWorkspacesWithTheSameName() throws {
        let cats = try ["手元", "見積", "見積", "会社案内"].map(makeCat)
        controller.unfold(near: point)
        let id = try #require(cats[3].shelf.items.first?.id)
        let menu = try #require(try moves(id).submenu)
        #expect(menu.items.map(\.title) == ["手元", "作業場1「手元」", "作業場2「見積」", "作業場3「見積」"])
        menu.performActionForItem(at: 1)
        #expect(hand.shelf.items.isEmpty && cats[0].shelf.items.last?.id == id)
    }

    @Test(arguments: [false, true])
    func aReplacementDuringTheDragStaysOnTheSourceShelf(copying: Bool) throws {
        let cat = try makeCat("test")
        controller.use(hand)
        let note = try original("during.txt")
        hand.shelf.append([note])
        controller.unfold(near: point)
        content.select(note.id, command: true)
        let card = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        try FileManager.default.removeItem(at: note.url)
        try Data("new".utf8).write(to: note.url)
        let target = controller.small(of: cat)
        target.optionIsDown = { copying }
        let took = drop(card.source, on: target)
        #expect(!took)
        #expect(hand.shelf.items.map(\.id) == [note.id])
        #expect(content.selectedIDs == [note.id])
        #expect(cat.shelf.items.count == 1)
    }

    @Test func aSaveWhileTheMenuIsOpenKeepsTheNewVersionAtTheSource() throws {
        let source = try makeCat("会社案内")
        let page = try original("page.txt")
        source.shelf.append([page])
        controller.unfold(near: point)
        let menu = try #require(try moves(page.id).submenu)
        let draft = try files.makeFile("draft.txt", contents: "saved")
        _ = try FileManager.default.replaceItemAt(page.url, withItemAt: draft)
        menu.performActionForItem(at: 0)
        #expect(hand.shelf.items.isEmpty)
        let saved = try #require(source.shelf.refreshedItem(id: page.id))
        #expect(saved.isAvailable && saved.identity != page.identity)
    }

    @Test func anEarlierUndoExpiringDoesNotHideTheConfirmationOfAMove() throws {
        let cat = try makeCat("later")
        controller.use(hand)
        controller.unfold(near: point)
        let first = try original("valid.txt")
        let second = try original("other.txt")
        hand.shelf.append([first, second])
        let pointer = try middle(of: controller.small(of: cat).face)
        setPointer(pointer)
        controller.current.remove([second.id])
        try #require(controller.transfer(.move([first]), from: hand, to: cat))
        try #require(controller.isVisible)
        try #require(controller.contains(pointer))
        try #require(controller.current.undoCount == 1)
        hand.finishRemoval()
        try #require(controller.current.undoCount == 0)
        #expect(controller.isVisible)
    }

    @Test func anOriginalThatIsThereAlreadyStaysOneItem() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        let url = try files.makeFile("a.txt")
        for cat in cats { cat.shelf.append([.file(FileReference(url: url))]) }
        controller.use(cats[0])
        controller.unfold(near: point)
        let there = cats[1].shelf.items.map(\.id)
        recordAnnouncements()
        #expect(controller.transfer(.move([cats[0].shelf.items[1]]), from: cats[0], to: cats[1]))
        #expect(cats[0].shelf.items.count == 1 && cats[1].shelf.items.map(\.id) == there)
        #expect(controller.small(of: cats[1]).texts.contains("追加済み"))
        #expect(announcements == ["追加済み"])
    }

    @Test func aMoveThatFailsLeavesEverything() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        cats[0].shelf.append([try original("a.txt")])
        controller.use(cats[0])
        controller.unfold(near: point)
        let items = cats[0].shelf.items, there = cats[1].shelf.items
        let root = cats[1].storage.root
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        #expect(!controller.transfer(.move(items), from: cats[0], to: cats[1]))
        #expect(cats[0].shelf.items == items && cats[1].shelf.items == there)
        #expect(try items[0].generatedFile?.readText() == "会社案内")
        #expect(content.view.texts.contains { $0.contains("移せず") })
    }

    /// The undo is about what was taken off before, wherever the others have gone since.
    @Test func aMoveKeepsTheUndoAndWhatAReceiverIsReading() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        let page = try original("a.txt")
        cats[0].shelf.append([page])
        controller.use(cats[0])
        controller.show(near: point)
        let drag = try content.drag(pocket.papers)
        let url = try #require((drag.writers.first as? NSURL) as URL?)
        drag.end(.copy)
        controller.current.remove([page.id])
        #expect(controller.transfer(.move(cats[0].shelf.items), from: cats[0], to: cats[1]))
        #expect(try String(contentsOf: url, encoding: .utf8) == "会社案内")
        #expect(controller.current.undoCount == 1)
        controller.current.undoRemoval()
        #expect(cats[0].shelf.items.map(\.id) == [page.id] && cats[1].shelf.items.count == 2)
        controller.workspaces.finish()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try cats[1].shelf.items.last?.generatedFile?.readText() == "会社案内")
    }
}
