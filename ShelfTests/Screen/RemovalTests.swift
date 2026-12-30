import AppKit
import Testing
@testable import Shelf

/// Items that leave the shelf: what stays on it, what can come back and when temporary files are deleted (F7, F9, F14).
@MainActor
final class RemovalTests: ShelfControllerFixture {
    private func exists(_ item: ShelfItem) -> Bool { FileManager.default.fileExists(atPath: item.url.path) }

    // MARK: What stays on the shelf

    @Test func takingOutAnotherItemKeepsSelectionUntilRemovalOrClear() async throws {
        let first = try putText("selected")
        try content.cell(0).onSelect?(first.id, false)
        try await content.showText()
        let other = try putText("other")
        let dragAll = try #require(content.dragAllOrigin)
        #expect(dragAll.accessibilityLabel() == "ドラッグで渡せる全2件をコピー")
        controller.current.takeOut([other.id])
        #expect(shelf.items == [first])
        #expect(content.selectedIDs == [first.id])
        #expect(content.button("コピー") != nil)
        #expect(dragAll.accessibilityLabel() == "ドラッグで渡せる全1件をコピー")
        let next = try putText("next")
        let selected = try content.cell(0)
        selected.isHovered = true
        try #require(selected.view.subviews.compactMap { $0 as? NSButton }.first).performClick(nil)
        #expect(content.selectedIDs.isEmpty && content.toolsHeight > 0)
        #expect(shelf.items == [next])
        try content.cell(0).onSelect?(next.id, false)
        controller.current.clear()
        #expect(content.selectedIDs.isEmpty && content.toolsHeight == 0)
    }

    @Test func dragAllSkipsMissingOriginalsAndKeepsItemsAddedDuringTheDrag() throws {
        let first = try putText("first")
        let missing = try addFile("report.txt", contents: "original")
        let second = try putText("second")
        try FileManager.default.removeItem(at: missing.url)
        try Data("replacement".utf8).write(to: missing.url)

        let drag = try content.drag(#require(content.dragAllOrigin))
        #expect(drag.writers as? [URL] == [first.url, second.url])
        let late = try putText("late")
        drag.end(.copy)

        #expect(shelf.items.map(\.id) == [missing.id, late.id])
        #expect(shelf.items.map(\.isAvailable) == [false, true])
        #expect(try String(contentsOf: missing.url, encoding: .utf8) == "replacement")
    }

    // MARK: When an empty shelf goes

    @Test func takingOutTheLastItemHidesTheShelf() throws {
        let item = try putText("hello")
        controller.current.takeOut([item.id])
        #expect(shelf.items.isEmpty)
        #expect(!controller.isVisible)
        #expect(controller.current.undoCount == 0)
    }

    @Test func disablingAutoHideKeepsAnEmptiedShelfOpenUntilTheNextEnabledRemoval() throws {
        controller.hidesWhenEmpty = false
        let item = try putText("first")
        controller.current.takeOut([item.id])
        #expect(controller.isVisible)
        _ = try putText("second")
        controller.current.clear()
        #expect(controller.isVisible)
        controller.hidesWhenEmpty = true
        controller.current.finishRemoval()
        #expect(controller.isVisible)
        _ = try putText("last")
        controller.current.clear()
        controller.current.finishRemoval()
        #expect(!controller.isVisible)
    }

    @Test func anEmptiedShelfOffersTheUndoAndHidesOnceThePointerLeaves() throws {
        moveToRoomyScreen()
        // An original is still where it was, so there is no hurry to offer it.
        controller.show(near: point)
        try addFile("original.txt")
        controller.current.clear()
        #expect(!controller.isVisible && controller.current.undoCount == 1)

        _ = try putText("note")
        controller.current.clear()
        time.advance(by: 4.9)
        #expect(controller.isVisible)
        time.advance(by: 0.1)
        #expect(!controller.isVisible && controller.current.undoCount == 1)

        controller.current.undoRemoval()
        controller.show(near: point)
        setPointer(beside(point))
        controller.current.clear()
        time.advance(by: 15)
        #expect(controller.isVisible)
        setPointer(point)
        time.advance(by: 5)
        #expect(!controller.isVisible && controller.current.undoCount == 1)

        // Called again by hand, it is there to stay.
        controller.current.undoRemoval()
        controller.show(near: point)
        controller.current.clear()
        controller.show(near: point)
        time.advance(by: 20)
        #expect(controller.isVisible)
    }

    // MARK: What can come back

    @Test func undoButtonRestoresAClearedShelfAlongWithLaterItems() throws {
        let note = try putText("note")
        let original = ShelfItem.file(try addFile("original.txt"))
        #expect(content.button("2件を元に戻す") == nil)
        controller.current.clear()
        #expect(controller.isVisible)
        let undo = try #require(content.button("2件を元に戻す"))
        #expect(!undo.isHiddenOrHasHiddenAncestor && undo.accessibilityLabel() == "外した2件を元に戻す")
        #expect(undo.acceptsFirstMouse(for: nil) && !undo.needsPanelToBecomeKey)
        let late = try putText("late")

        try content.press("2件を元に戻す")
        #expect(shelf.items == [note, original, late])
        #expect(controller.current.undoCount == 0)
        #expect(undo.isHiddenOrHasHiddenAncestor)
        #expect(try String(contentsOf: note.url, encoding: .utf8) == "note")
        #expect(content.view.texts.contains("2件を戻しました"))
        // The end of the time for it must not delete what is on the shelf again.
        time.advance(by: 60)
        #expect(exists(note) && controller.isVisible)
        #expect(!content.view.texts.contains("2件を戻しました"))
    }

    /// The menu bar goes on until the 30 seconds are over (F1).
    @Test func theButtonIsShownForFiveSecondsFromTheLastRemoval() throws {
        controller.hidesWhenEmpty = false
        let items = try ["first", "second"].map(putText)
        var isShown: Bool { !(controller.isOpen ? content.footer.undoButton : pocket.undoButton).isHidden }
        controller.current.remove([items[0].id])
        time.advance(by: 4)
        controller.current.remove([items[1].id])
        // The time of the earlier one does not end this one.
        time.advance(by: 4.9)
        #expect(isShown)
        controller.fold()
        #expect(isShown && !pocket.face.showsBell)
        time.advance(by: 0.1)
        #expect(!isShown && pocket.face.showsBell)
        controller.open()
        #expect(!isShown)

        time.advance(by: 24.9)
        #expect(controller.current.undoCount == 1 && exists(items[1]))
        controller.current.undoRemoval()
        #expect(shelf.items == [items[1]] && content.view.texts.contains("1件を戻しました"))
        // One that was undone leaves no button behind.
        time.advance(by: MainClock.confirmation)
        #expect(!isShown)
    }

    @Test func onlyTheLastRemovalCanBeUndone() throws {
        let items = try ["first", "second", "third"].map(putText)
        controller.current.remove([items[0].id])
        controller.current.remove([items[0].id, UUID()])
        #expect(controller.current.undoCount == 1)
        time.advance(by: 20)
        controller.current.remove([items[2].id])
        #expect(!exists(items[0]) && exists(items[2]))
        // The time of the earlier one does not end this one.
        time.advance(by: 20)
        #expect(controller.current.undoCount == 1)
        controller.current.takeOut([items[1].id])
        #expect(!controller.isVisible)
        controller.current.undoRemoval()
        #expect(shelf.items == [items[2]])
        #expect(!controller.isVisible)
        controller.current.clear()
        controller.current.clear()
        #expect(controller.current.undoCount == 1)
        files.storage.removeAll()
        #expect(!exists(items[2]))
        controller.current.undoRemoval()
        #expect(shelf.items.map(\.isAvailable) == [false])
    }

    // MARK: When temporary files are deleted

    @Test func expiredUndoDeletesOnlyTheGeneratedFiles() throws {
        setPointer(beside(point))
        let note = try putText("note")
        let original = ShelfItem.file(try addFile("original.txt", contents: "original"))
        controller.current.clear()
        time.advance(by: 29)
        #expect(controller.isVisible && controller.current.undoCount == 2 && exists(note))
        time.advance(by: 1)
        #expect(!controller.isVisible && controller.current.undoCount == 0)
        #expect(!exists(note))
        #expect(try String(contentsOf: original.url, encoding: .utf8) == "original")
        controller.current.undoRemoval()
        #expect(shelf.items.isEmpty)
    }

    @Test func removedFileIsDeletedOnceItCannotComeBack() throws {
        let removed = try putText("first")
        let kept = try putText("second")
        controller.current.remove([removed.id])
        #expect(exists(removed))
        controller.current.finishRemoval()
        #expect(!exists(removed) && exists(kept))
        #expect(controller.isVisible)
    }

    @Test func staleRemovalDoesNotDiscardAReplacement() throws {
        let old = try putText("Note\nfirst")
        controller.current.remove([old.id])
        controller.current.finishRemoval()
        let new = try putText("Note\nsecond")
        #expect(new.url == old.url)

        controller.current.remove([old.id])
        #expect(shelf.items == [new])
        #expect(controller.current.undoCount == 0)
        #expect(try String(contentsOf: new.url, encoding: .utf8) == "Note\nsecond")
        #expect(controller.isVisible)
    }

    /// A web form can read the same URL for a preview and again on submission (F9).
    @Test func takenOutFileCanBeReopenedAfterAPreview() throws {
        let item = try putText("hello")
        let drag = try content.drag(#require(content.dragAllOrigin))
        let url = try #require(drag.writers.first as? URL)
        drag.end(.copy)
        #expect(shelf.items.isEmpty)
        time.advance(by: 5)
        #expect(try String(contentsOf: url, encoding: .utf8) == "hello")
        time.advance(by: 115)
        #expect(try String(contentsOf: url, encoding: .utf8) == "hello")
        files.storage.removeAll()
        #expect(!exists(item))
    }

    enum LocalUse: CaseIterable { case none, preview, archive, previewThenDeliverAgain }

    /// A receiver can wait to open the URL until after the user has worked with the same item and removed it.
    @Test(arguments: LocalUse.allCases)
    func aKeptFileSurvivesLocalReadsAndRemoval(use: LocalUse) async throws {
        let item = try putText("note")
        controller.current.keepsItems = true
        let drag = try content.drag(#require(content.dragAllOrigin))
        let url = try #require(drag.writers.first as? URL)
        drag.end(.copy)
        try #require(shelf.items == [item] && controller.isVisible)
        content.select(item.id, command: true)
        switch use {
        case .none: break
        case .preview, .previewThenDeliverAgain:
            content.perform(.tool(.text))
            await controller.current.workbench.task?.value
            try #require(content.textPreview?.string == "note")
        case .archive:
            let other = try putText("other")
            content.select(other.id, command: true)
            content.perform(.tool(.zip))
            await (try #require(controller.current.workbench.task)).value
            try #require(content.resultOrigin(named: "Okineko.zip") != nil)
        }
        if use == .previewThenDeliverAgain {
            controller.current.keepsItems = false
            let again = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
            again.end(.copy)
            #expect(try String(contentsOf: #require(again.writers.first as? URL), encoding: .utf8) == "note")
        } else {
            controller.current.clear()
        }
        try #require(shelf.items.isEmpty)
        time.advance(by: 3600)
        #expect(controller.current.undoCount == 0)
        #expect(try String(contentsOf: url, encoding: .utf8) == "note")
        files.storage.removeAll()
        #expect(!exists(item))
    }
}
