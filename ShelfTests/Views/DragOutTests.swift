import AppKit
import Testing
@testable import Shelf

/// What a drag from a card or from the papers of the cat takes, and what stays afterwards (F6).
@MainActor
final class DragOutTests: ShelfViewFixture {
    private func selectThirdThenFirst() throws -> (ShelfItem, ShelfItem, ShelfItem) {
        let (a, b, c) = try (ShelfItem.file(addFile("a.txt", contents: "A")), ShelfItem.file(addFile("b.txt", contents: "B")),
                             ShelfItem.file(addFile("c.txt", contents: "C")))
        try click(2)
        try click(0, .command)
        try #require(controller.selectedIDs == [c.id, a.id])
        return (a, b, c)
    }

    @Test func dragUsesTheSelectionOnlyWhenStartingOnASelectedCard() throws {
        let (a, b, c) = try selectThirdThenFirst()
        let origin = try controller.card(named: a.name)
        let selected = try controller.drag(origin)
        #expect(selected.writers as? [URL] == [c.url, a.url])
        #expect(selected.image.accessibilityDescription == "選択分2件をコピー、c.txt")
        selected.end([])
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(controller.selectedIDs == [c.id, a.id])
        #expect(shelf.items == [a, b, c])
        #expect(opened.isEmpty)

        let all = try controller.drag(#require(controller.dragAllOrigin))
        #expect(all.writers as? [URL] == [a.url, b.url, c.url])
        #expect(all.image.accessibilityDescription == "全3件をコピー、a.txt")
        all.end([])
        let single = try controller.drag(controller.card(named: b.name))
        #expect(single.writers as? [URL] == [b.url])
        #expect(single.image.accessibilityDescription == "この1件をコピー、b.txt")
        single.end(.copy)
        #expect(shelf.items == [a, c])
        #expect(controller.selectedIDs == [c.id, a.id])

        try click(0)
        #expect(controller.selectedIDs == [c.id])
        #expect(opened.isEmpty)
        try click(0, count: 2)
        #expect(opened == [a.url])
        // In the order from before the first click.
        #expect(controller.selectedIDs == [c.id, a.id])
        #expect(shelf.items == [a, c])
    }

    @Test func keptItemsCanBeDraggedAgainWithTheirSelection() throws {
        let (a, b, c) = try selectThirdThenFirst()
        controller.cat.keepsItems = true
        let origin = try controller.card(named: a.name)
        try controller.drag(origin).end([])
        #expect(shelf.items == [a, b, c] && controller.selectedIDs == [c.id, a.id])
        for destination in ["first", "second"] {
            let folder = try files.storage.directory().appendingPathComponent(destination)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let drag = try controller.drag(origin)
            let urls = try #require(drag.writers as? [URL])
            #expect(urls == [c.url, a.url])
            for url in urls { try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent)) }
            drag.end(.copy)
            #expect(try String(contentsOf: folder.appendingPathComponent("c.txt"), encoding: .utf8) == "C")
            #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "A")
            #expect(shelf.items == [a, b, c] && controller.selectedIDs == [c.id, a.id])
        }

        // The choice at the start of the drag counts.
        let staying = try controller.drag(origin)
        controller.cat.keepsItems = false
        staying.end(.copy)
        #expect(shelf.items == [a, b, c])
        let leaving = try controller.drag(origin)
        controller.cat.keepsItems = true
        leaving.end(.copy)
        #expect(shelf.items == [b])
    }

    @Test func aKeptOriginalReplacedDuringTheDragIsStillReported() throws {
        let (a, b, c) = try selectThirdThenFirst()
        controller.cat.keepsItems = true
        let drag = try controller.drag(controller.card(named: b.name))
        try FileManager.default.removeItem(at: b.url)
        try Data("OTHER".utf8).write(to: b.url)
        drag.end(.copy)
        #expect(shelf.items.map(\.id) == [a.id, b.id, c.id])
        #expect(messages.contains { $0.contains("1件は渡せたか未確認です") })
    }

    @Test func draggingAfterReorderingTakesOutJustTheTwoSelectedFiles() throws {
        let (a, b, c) = try selectThirdThenFirst()
        try controller.press("選択順")
        let up = try #require(controller.view.descendants(of: NSButton.self).first { $0.title == "↑" && $0.tag == 1 })
        up.performClick(nil)

        let drag = try controller.drag(controller.card(named: c.name))
        let urls = try #require(drag.writers as? [URL])
        #expect(urls == [a.url, c.url])
        #expect(drag.image.accessibilityDescription == "選択分2件をコピー、a.txt")
        #expect(try urls.map { try String(contentsOf: $0, encoding: .utf8) } == ["A", "C"])
        drag.end(.copy)
        #expect(shelf.items == [b])
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test func selectedDragKeepsItsIDsAcrossRefreshAndCompletion() throws {
        let (a, b, c) = try selectThirdThenFirst()
        let renamed = files.storage.root.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: c.url, to: renamed)
        let reload = shelf.onChange
        shelf.onChange = { [weak shelf, weak controller] in
            shelf?.onChange = reload
            reload?()
            controller?.pickOnly(b.id)
        }

        let drag = try controller.drag(controller.card(named: a.name))
        #expect(drag.writers as? [URL] == [renamed, a.url])
        #expect(controller.selectedIDs == [b.id])
        shelf.remove([a.id])
        try FileManager.default.removeItem(at: a.url)
        let replacement = ShelfItem.file(FileReference(url: try files.makeFile(a.name, contents: "NEW")))
        let late = try clipboard.dropText("late", into: shelf, using: reader)
        shelf.append([replacement])
        #expect(drag.image.accessibilityDescription == "選択分2件をコピー、renamed.txt")
        drag.end(.copy)
        #expect(shelf.items == [b, late, replacement])
        #expect(controller.selectedIDs == [b.id])
        #expect(try String(contentsOf: a.url, encoding: .utf8) == "NEW")
        #expect(try String(contentsOf: renamed, encoding: .utf8) == "C")
    }

    @Test(arguments: [false, true])
    func draggingAMissingSelectedCardOnlyOffersAvailableSelection(allMissing: Bool) throws {
        let (a, b, c) = try selectThirdThenFirst()
        try FileManager.default.removeItem(at: a.url)
        _ = try files.makeFile(a.name, contents: "NEW")
        let origin = try controller.card(named: a.name)
        if allMissing {
            try FileManager.default.removeItem(at: c.url)
            controller.dragSession.startDragging = { _, _, _, _ in Issue.record("No selected file is available") }
            origin.mouseDown(with: try event(.leftMouseDown, in: origin))
            origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 24))
            #expect(shelf.items.map(\.id) == [a.id, b.id, c.id])
            #expect(controller.selectedIDs == [c.id, a.id])
        } else {
            let drag = try controller.drag(origin)
            #expect(drag.writers as? [URL] == [c.url])
            #expect(drag.image.accessibilityDescription == "選択分1件をコピー、c.txt")
            drag.end(.copy)
            #expect(shelf.items.map(\.id) == [a.id, b.id])
            #expect(controller.selectedIDs == [a.id])
        }
    }

    @Test func dragPreviewSkipsTheMissingLeaderAndStaysFixedWhenMoreItemsArrive() throws {
        let (a, b, c) = try selectThirdThenFirst()
        try FileManager.default.removeItem(at: c.url)
        let selected = try controller.drag(controller.card(named: a.name))
        #expect(selected.writers as? [URL] == [a.url])
        #expect(selected.image.accessibilityDescription == "選択分1件をコピー、a.txt")
        #expect(try controller.cell(2).view.accessibilityHelp()
                == ItemProblem.missing.advice + " ドラッグで選択分1件をコピー")
        selected.end([])
        let all = try #require(controller.dragAllOrigin)
        let drag = try controller.drag(all)
        let late = try clipboard.dropText("late", into: shelf, using: reader)
        #expect(all.accessibilityLabel() == "ドラッグで渡せる全3件をコピー")
        #expect(drag.writers as? [URL] == [a.url, b.url])
        #expect(drag.image.accessibilityDescription == "全2件をコピー、a.txt")
        drag.end(.copy)
        #expect(shelf.items.map(\.id) == [c.id, late.id])
    }

    @Test func dragAllExcludesAnArrivalDuringTheFileRefresh() throws {
        let (a, b, c) = try selectThirdThenFirst()
        try FileManager.default.removeItem(at: a.url)
        let late = ShelfItem.file(FileReference(url: try files.makeFile("late.txt")))
        let reload = shelf.onChange
        shelf.onChange = { [weak shelf] in
            shelf?.onChange = reload
            shelf?.append([late])
        }
        let drag = try controller.drag(#require(controller.dragAllOrigin))
        #expect(drag.writers as? [URL] == [b.url, c.url])
        #expect(drag.image.accessibilityDescription == "全2件をコピー、b.txt")
        drag.end(.copy)
        #expect(shelf.items.map(\.id) == [a.id, late.id])
    }

    @Test(arguments: [false, true], [false, true])
    func dragFollowsTheOriginalIfItMovesAgainDuringReload(bulk: Bool, delete: Bool) throws {
        let original = try addFile("a.txt", contents: "ORIGINAL")
        let other = try addFile("kept.txt", contents: "KEPT")
        let origin = if bulk { try #require(controller.dragAllOrigin) } else { try controller.card(named: "a.txt") }
        let second = files.storage.root.appendingPathComponent("b.txt")
        let third = files.storage.root.appendingPathComponent("c.txt")
        try FileManager.default.moveItem(at: original.url, to: second)
        let reload = shelf.onChange
        shelf.onChange = { [weak shelf] in
            shelf?.onChange = reload
            reload?()
            do {
                if delete {
                    try FileManager.default.removeItem(at: second)
                } else {
                    try FileManager.default.moveItem(at: second, to: third)
                }
                try Data("OTHER".utf8).write(to: second)
            } catch {
                Issue.record(error)
            }
        }

        if delete && !bulk {
            controller.dragSession.startDragging = { _, _, _, _ in Issue.record("The original was deleted") }
            origin.mouseDown(with: try event(.leftMouseDown, in: origin))
            origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 24))
        } else {
            let drag = try controller.drag(origin)
            let urls = try #require(drag.writers as? [URL])
            let contents = try urls.map { try String(contentsOf: $0, encoding: .utf8) }
            #expect(contents == (delete ? [] : ["ORIGINAL"]) + (bulk ? ["KEPT"] : []))
            drag.end(.copy)
        }
        #expect(shelf.items.map(\.id) == (delete ? [original.id] : []) + (bulk ? [] : [other.id]))
        #expect(try String(contentsOf: second, encoding: .utf8) == "OTHER")
    }

    @Test(arguments: [false, true])
    func anOriginalReplacedDuringTheDragStaysOnTheShelf(bulk: Bool) throws {
        let original = try addFile("a.txt", contents: "ORIGINAL")
        let other = try addFile("kept.txt", contents: "KEPT")
        let origin = if bulk { try #require(controller.dragAllOrigin) } else { try controller.card(named: "a.txt") }
        let drag = try controller.drag(origin)
        try #require(clipboard.board.clearContents() != 0 && clipboard.board.writeObjects(drag.writers as! [NSURL]))
        try FileManager.default.removeItem(at: original.url)
        _ = try files.makeFile("a.txt", contents: "OTHER")

        let received = try #require(clipboard.board.readObjects(forClasses: [NSURL.self]) as? [NSURL])
        let contents = try received.compactMap(\.filePathURL).map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(contents == (bulk ? ["KEPT"] : []))
        drag.end(.copy)
        #expect(shelf.items.map(\.id) == (bulk ? [original.id] : [original.id, other.id]))
        #expect(messages.contains("1件は渡せたか未確認です。渡し先の内容を確かめてから、もう一度ドラッグしてください"))
        #expect(shelf.items.map(\.problem) == (bulk ? [.unverified] : [.unverified, nil]))
    }

    @Test func draggingAfterEditingOpensAndDeliversTheSameOriginal() throws {
        let file = try addFile("edit.txt", contents: "Before")
        try click(0, .capsLock)
        try click(0, .capsLock, count: 2)
        let openedURL = try #require(opened.first)
        #expect(openedURL == file.url)
        try Data("After".utf8).write(to: openedURL)
        let drag = try controller.drag(controller.card(named: "edit.txt"))
        let source = try #require(drag.writers.first as? URL)
        #expect(try Data(contentsOf: source) == Data("After".utf8))
        drag.end([])
        #expect(shelf.items.map(\.id) == [file.id])
    }

    @Test func draggingOnTheSecondPressOnlyDeliversACopy() throws {
        let file = try addFile("a.txt")
        try click(0)
        let origin = try controller.card(named: "a.txt")
        let drag = try controller.drag(origin, count: 2)
        #expect(drag.writers as? [URL] == [file.url])
        #expect(shelf.items.map(\.id) == [file.id] && controller.selectedIDs == [file.id])
        drag.end(.copy)
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, count: 2))
        #expect(shelf.items.isEmpty && controller.selectedIDs.isEmpty)
        #expect(opened.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.url.path))
    }
}
