import AppKit
import Testing
@testable import Shelf

/// Presses on a card: they pick it, open it or do nothing.
@MainActor
final class CardClickTests: ShelfViewFixture {
    private func addTwo() throws -> (first: GeneratedFile, second: GeneratedFile) {
        (try addText(named: "first.txt"), try addText(named: "second.txt"))
    }

    private func removeButton(in itemView: ShelfDragOriginView) throws -> NSButton {
        try #require(itemView.subviews.compactMap { $0 as? NSButton }.first)
    }

    @Test func onlyReleasingInsideTheSameItemBelowTheDragThresholdSelectsIt() throws {
        let (first, second) = try addTwo()
        let origin = try controller.card(named: "first.txt")
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        origin.mouseDown(with: try event(.leftMouseDown, in: origin, x: 1))
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, x: -1))
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, x: 23))
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 22.9))
        #expect(controller.selectedIDs.isEmpty)
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, x: 22.9))
        #expect(controller.selectedIDs == [first.id])
        #expect(try controller.cell(0).showsSelection)

        let other = try controller.card(named: "second.txt")
        other.mouseDown(with: try event(.leftMouseDown, in: other))
        other.mouseUp(with: try event(.leftMouseUp, in: other))
        controller.reload()
        #expect(controller.selectedIDs == [first.id, second.id])
        #expect(try controller.cell(0).selectionNumber == 1 && controller.cell(1).selectionNumber == 2)
    }

    @Test func clicksToggleInClickOrderWithAndWithoutCommand() throws {
        let (first, second) = try addTwo()
        try click(1)
        try click(0, .command)
        controller.reload()
        #expect(controller.selectedIDs == [second.id, first.id])
        let cell = try controller.cell(0)
        #expect(cell.selectionNumber == 2)
        #expect(try controller.cell(1).selectionNumber == 1)
        cell.isHovered = true
        let badge = try #require(cell.view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "2" })
        #expect(!badge.isHidden)
        #expect(try !badge.frame.intersects(removeButton(in: controller.card(named: "first.txt")).frame))
        try click(1, .command)
        #expect(controller.selectedIDs == [first.id])
        #expect(try controller.cell(0).selectionNumber == 1)
        try click(1, .command)
        #expect(controller.selectedIDs == [first.id, second.id])
        try click(0)
        #expect(controller.selectedIDs == [second.id])
        try click(1, .command)
        #expect(controller.selectedIDs.isEmpty)
        #expect(controller.toolsHeight == 0)
    }

    @Test func theButtonSelectsAvailableItemsInShelfOrderAndClearsAnyOrder() throws {
        let first = try addText(named: "first.txt")
        let a = try addText(named: "a.txt")
        let b = try addText(named: "b.txt")
        try FileManager.default.removeItem(at: first.url)
        shelf.refreshFiles()
        func clickAll() throws { controller.selectAllButton.performClick(nil) }

        try controller.cell(2).onSelect?(b.id, false)
        try clickAll()
        #expect(controller.selectedIDs == [a.id, b.id])
        #expect(try controller.cell(1).selectionNumber == 1)
        #expect(try controller.cell(2).selectionNumber == 2)
        try clickAll()
        #expect(controller.selectedIDs.isEmpty)
        #expect(controller.toolsHeight == 0)

        try controller.cell(2).onSelect?(b.id, false)
        try controller.cell(1).onSelect?(a.id, true)
        try controller.cell(0).onSelect?(first.id, true)
        #expect(controller.selectedIDs == [b.id, a.id, first.id])
        try clickAll()
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test func draggingOrOpeningAMenuCancelsTheClick() throws {
        try addText(named: "first.txt")
        let origin = try controller.card(named: "first.txt")
        var drags = 0
        origin.onDragOut = { _ in drags += 1 }
        let drag = try event(.leftMouseDragged, in: origin, x: 23)
        origin.mouseDragged(with: drag)
        #expect(drags == 0)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        origin.mouseDragged(with: drag)
        origin.mouseDragged(with: drag)
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(drags == 1)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        _ = origin.menu(for: try event(.rightMouseDown, in: origin))
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test(arguments: [true, false])
    func reuseOrAnIDChangeDiscardsThePress(reuse: Bool) throws {
        let (first, second) = try addTwo()
        let cell = try controller.cell(0)
        let origin = try controller.card(named: "first.txt")
        var drags = 0
        cell.onDragOut = { _, _ in drags += 1 }
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        if reuse { cell.prepareForReuse() } else { cell.show(.generated(second, .text)) }
        origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 24))
        #expect(drags == 0)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        if reuse { cell.prepareForReuse() } else { cell.show(.generated(first, .text)) }
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test func removeButtonTakesOnlyItsItemOff() throws {
        let (first, second) = try addTwo()
        try removeButton(in: controller.card(named: "second.txt")).performClick(nil)
        #expect(shelf.items.map(\.id) == [first.id] && controller.cat.undoCount == 1)
        controller.cat.undoRemoval()
        #expect(shelf.items.map(\.id) == [first.id, second.id])
    }

    @Test func removeButtonGetsClicksOnlyWhileShown() throws {
        try addText(named: "first.txt")
        let itemView = try controller.card(named: "first.txt")
        let button = try removeButton(in: itemView)
        let center = itemView.convert(NSPoint(x: button.frame.midX, y: button.frame.midY), to: itemView.superview)
        #expect(button.isHidden)
        #expect(itemView.hitTest(center) === itemView)

        button.isHidden = false
        #expect(itemView.hitTest(center) === button)
        // Elsewhere on the item a press still starts a drag.
        let label = itemView.convert(NSPoint(x: itemView.bounds.midX, y: 10), to: itemView.superview)
        #expect(itemView.hitTest(label) === itemView)
    }

    @Test func doubleClickOpensTheCurrentOriginalOnceOnReleaseAndRestoresTheSelection() throws {
        let original = try addFile("old.txt", contents: "ORIGINAL")
        try click(0)
        #expect(controller.selectedIDs == [original.id])
        let origin = try controller.cell(0).view
        origin.mouseDown(with: try event(.leftMouseDown, in: origin, count: 2))
        #expect(opened.isEmpty)
        let moved = files.storage.root.appendingPathComponent("new.txt")
        try FileManager.default.moveItem(at: original.url, to: moved)
        _ = try files.makeFile("old.txt", contents: "REPLACEMENT")
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, count: 2))
        #expect(opened == [moved])
        // The first click was only the beginning of the second.
        #expect(controller.selectedIDs.isEmpty)
        #expect(shelf.items.map(\.id) == [original.id])
        try click(0)
        try click(0, count: 2)
        try click(0, count: 3)
        #expect(opened == [moved, moved])
        #expect(try String(contentsOf: moved, encoding: .utf8) == "ORIGINAL")
    }

    @Test func failedFolderOpenShowsFeedbackAndLeavesTheCardOnTheShelf() throws {
        let folder = FileReference(url: try files.storage.makeFolder())
        shelf.append([.file(folder)])
        controller.openFile = { url in
            #expect(url == folder.url)
            return false
        }
        try click(0)
        try click(0, count: 2)
        #expect(messages.contains("開けませんでした。右クリックで Finder に表示し、そこから開いてください"))
        #expect(controller.selectedIDs.isEmpty)
        #expect(shelf.items.map(\.id) == [folder.id])
    }

    @Test func doubleClickLeavesGeneratedItemsAsTheyWere() throws {
        shelf.append([
            .generated(try files.storage.write(Data(), named: "a.txt"), .text),
            .generated(try files.storage.write(Data(), named: "b.webloc"), .webURL),
            .generated(try files.storage.write(Data(), named: "c.txt"), .promise),
        ])
        for (index, item) in shelf.items.enumerated() {
            try click(index)
            #expect(controller.selectedIDs == [item.id])
            try click(index, count: 2)
            #expect(controller.selectedIDs.isEmpty)
        }
        #expect(opened.isEmpty)
    }

    @Test(arguments: [true, false])
    func doubleClickSkipsDeletedAndTrashedOriginalsEvenWithAReplacement(trashed: Bool) throws {
        let file = try addFile("old.txt")
        try click(0)
        if trashed {
            let trash = files.storage.root.appendingPathComponent(".Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: file.url, to: trash.appendingPathComponent("old.txt"))
        } else {
            try FileManager.default.removeItem(at: file.url)
        }
        _ = try files.makeFile("old.txt")
        try click(0, count: 2)
        #expect(opened.isEmpty)
        #expect(messages.contains(trashed ? "ゴミ箱の中" : "置き直しが必要"))
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test func openingStopsIfRefreshingTheFileChangesTheSelection() throws {
        let original = try addFile("old.txt")
        let other = try addFile("other.txt")
        try click(0)
        try FileManager.default.moveItem(at: original.url, to: files.storage.root.appendingPathComponent("new.txt"))
        let reload = shelf.onChange
        shelf.onChange = { [weak controller] in
            reload?()
            do {
                try controller?.cell(1).onSelect?(other.id, false)
            } catch {
                Issue.record(error)
            }
        }
        try click(0, count: 2)
        #expect(controller.selectedIDs == [other.id])
        #expect(opened.isEmpty)
    }

    @Test func openingRequiresTwoPlainClicksOnTheSameCard() throws {
        let a = try addFile("a.txt")
        let b = try addFile("b.txt")
        // A second click that does not complete a double click picks the card or leaves it out like any other.
        try click(0)
        try click(1, count: 2)
        #expect(controller.selectedIDs == [a.id, b.id])
        try click(0)
        #expect(controller.selectedIDs == [b.id])
        for flag: NSEvent.ModifierFlags in [.shift, .option, .control, .command] {
            try click(1, flag)
            try click(1, count: 2)
            #expect(controller.selectedIDs == [b.id])
            try click(1)
            try click(1, flag, count: 2)
            #expect(controller.selectedIDs == [b.id])
        }
        #expect(opened.isEmpty)
        try click(1)
        #expect(controller.selectedIDs.isEmpty)
        try click(1, count: 2)
        #expect(opened == [b.url])
        #expect(controller.selectedIDs == [b.id])
    }

    @Test func interruptedClicksCannotOpenEvenAnAlreadySelectedCard() throws {
        let file = try addFile("a.txt")
        let cell = try controller.cell(0)
        let origin = try controller.card(named: "a.txt")
        try click(0)
        _ = origin.menu(for: try event(.rightMouseDown, in: origin))
        try click(0, count: 2)
        try click(0)
        cell.prepareForReuse()
        try click(0, count: 2)
        try click(0)
        cell.show(.generated(try files.storage.write(Data(), named: "other.txt"), .text))
        cell.show(.file(file))
        try click(0, count: 2)
        try click(0)
        try removeButton(in: origin).performClick(nil)
        #expect(shelf.items.isEmpty)
        controller.cat.undoRemoval()
        try click(0, count: 2)
        try click(0)
        let restored = try controller.card(named: "a.txt")
        restored.mouseDown(with: try event(.leftMouseDown, in: restored, count: 2))
        restored.mouseUp(with: try event(.leftMouseUp, in: restored, x: 23, count: 2))
        #expect(opened.isEmpty)
        #expect(shelf.items.map(\.id) == [file.id])
        try click(0)
        try click(0, count: 2)
        #expect(opened == [file.url])
    }
}
