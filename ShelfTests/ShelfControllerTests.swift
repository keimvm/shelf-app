import AppKit
import Testing
@testable import Shelf

struct ShelfPlacementTests {
    private let size = CGSize(width: 260, height: 200)
    private let gap: CGFloat = 32
    private let screen = CGRect(x: 0, y: 0, width: 1800, height: 1144)

    @Test func besideCursorOnTheRightWhenItFits() {
        let frame = ShelfController.frame(for: size, beside: CGPoint(x: 900, y: 500), gap: gap, in: screen)
        #expect(frame == CGRect(x: 932, y: 400, width: 260, height: 200))
    }

    @Test func onTheLeftWhenTheRightHasNoRoom() {
        let frame = ShelfController.frame(for: size, beside: CGPoint(x: 1700, y: 500), gap: gap, in: screen)
        #expect(frame == CGRect(x: 1408, y: 400, width: 260, height: 200))
    }

    @Test(arguments: [
        CGPoint(x: 5, y: 5),
        CGPoint(x: 1795, y: 1140),
        CGPoint(x: 5, y: 1140),
        CGPoint(x: 1795, y: 5),
    ])
    func keptInsideScreenNearEdges(cursor: CGPoint) {
        let frame = ShelfController.frame(for: size, beside: cursor, gap: gap, in: screen)
        #expect(screen.contains(frame))
        #expect(frame.size == size)
        #expect(!frame.contains(cursor))
    }

    @Test func respectsScreenOrigin() {
        // A second display to the left of the main one, below the menu bar.
        let secondary = CGRect(x: -1440, y: 0, width: 1440, height: 875)
        let frame = ShelfController.frame(for: size, beside: CGPoint(x: -1430, y: 870), gap: gap, in: secondary)
        #expect(frame.origin == CGPoint(x: -1398, y: 675))
    }
}

@MainActor
final class ShelfControllerTests {
    private let files = TestFiles()
    private let controller: ShelfController
    private let pasteboard = NSPasteboard.withUniqueName()
    /// A point on the main screen, away from its edges.
    private let point: CGPoint

    init() {
        controller = ShelfController(storage: files.storage)
        let frame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        point = CGPoint(x: frame.midX, y: frame.midY)
    }

    isolated deinit {
        controller.hide()
        pasteboard.releaseGlobally()
    }

    /// A point just inside the shelf shown beside `cursor`, which has room on its right.
    private func beside(_ cursor: CGPoint) -> CGPoint {
        CGPoint(x: cursor.x + ShelfController.gap + 1, y: cursor.y)
    }

    private func putText(_ text: String) throws -> ShelfItem {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        controller.show(near: point)
        let accepted = controller.reader.read(pasteboard) { [controller] items in controller.shelf.append(items) }
        #expect(accepted)
        return try #require(controller.shelf.items.last)
    }

    @Test func toggleShowsAndHides() {
        #expect(!controller.isVisible)
        controller.toggle(near: point)
        #expect(controller.isVisible)
        #expect(controller.contains(beside(point)))
        #expect(!controller.contains(point))
        controller.toggle(near: point)
        #expect(!controller.isVisible)
        #expect(!controller.contains(beside(point)))
    }

    @Test func showingAgainBringsTheShelfOver() {
        controller.show(near: point)
        let elsewhere = CGPoint(x: point.x - ShelfController.size.width * 2, y: point.y)
        controller.show(near: elsewhere)
        #expect(controller.contains(beside(elsewhere)))
        #expect(!controller.contains(beside(point)))
    }

    @Test func hidingKeepsTheItems() throws {
        _ = try putText("keep me")
        #expect(controller.isVisible)
        controller.hide()
        #expect(controller.shelf.items.map(\.name) == ["keep me.txt"])
    }

    @Test func previewKeepsTheGridAndControlsOnScreenAcrossHideAndShow() throws {
        let item = try putText("first\nsecond")
        let view = try #require(controller.viewController)
        let panel = try #require(view.view.window as? ShelfPanel)
        let screen = try #require(panel.screen?.visibleFrame)
        let bottom = CGPoint(x: screen.midX, y: screen.minY)
        controller.show(near: bottom)
        let cell = try view.cell(0)
        let grid = try #require(cell.view.enclosingScrollView)
        let original = grid.frame.size
        #expect(panel.becomesKeyOnlyIfNeeded)
        cell.onSelect?(item.id, false)
        view.view.layoutSubtreeIfNeeded()
        #expect(grid.frame.size == original)
        #expect(screen.contains(panel.frame))
        let selectedSize = panel.frame.size
        #expect(selectedSize.height > ShelfController.size.height)

        try view.press("本文を確認")
        let previewSize = panel.frame.size
        #expect(previewSize.height > selectedSize.height)
        #expect(screen.contains(panel.frame))
        #expect(grid.frame.size == original)
        #expect(!panel.isKeyWindow)
        let body = try #require(view.view.descendants.compactMap { $0 as? NSTextView }.first)
        #expect(!body.needsPanelToBecomeKey)
        #expect(body.registeredDraggedTypes.isEmpty)
        for title in ["キャンセル", "コピー", "選択解除"] {
            let button = try #require(view.button(title))
            let frame = button.convert(button.bounds, to: view.view)
            #expect(view.view.bounds.contains(frame))
            #expect(button.acceptsFirstMouse(for: nil))
            #expect(!button.needsPanelToBecomeKey)
        }
        controller.hide()
        controller.show(near: CGPoint(x: screen.minX, y: screen.maxY))
        #expect(panel.frame.size == previewSize)
        #expect(screen.contains(panel.frame))
        #expect(view.selectedIDs == [item.id])
        try view.press("キャンセル")
        #expect(panel.frame.size == selectedSize)
        try view.press("選択解除")
        #expect(panel.frame.size == ShelfController.size)
        #expect(grid.frame.size == original)
    }

    @Test func reorderingAcrossScrollAndRemovalKeepsShelfOrder() throws {
        let items = try (1...15).map { try putText("文章 \($0)") }
        let view = try #require(controller.viewController)
        let grid = try #require(view.view.descendants.compactMap { $0 as? NSCollectionView }.first)
        view.view.layoutSubtreeIfNeeded()
        let size = grid.enclosingScrollView?.frame.size
        func scroll(to index: Int) throws {
            let frame = try #require(grid.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame)
            grid.scrollToVisible(frame)
            view.view.layoutSubtreeIfNeeded()
        }
        for index in items.indices {
            try scroll(to: index)
            try view.cell(index).onSelect?(items[index].id, true)
        }
        view.view.layoutSubtreeIfNeeded()
        let last = try #require(view.view.descendants.compactMap { $0 as? NSButton }.first { $0.title == "↑" && $0.tag == 14 })
        let list = try #require(last.enclosingScrollView)
        let document = try #require(list.documentView)
        #expect(document.frame.height > list.contentSize.height)
        #expect(!last.visibleRect.intersects(last.bounds))
        last.scrollToVisible(last.bounds)
        #expect(last.visibleRect.intersects(last.bounds))
        #expect(!last.needsPanelToBecomeKey)
        #expect(last.acceptsFirstMouse(for: nil))
        last.performClick(nil)
        last.performClick(nil)
        var reordered = items.map(\.id)
        reordered.swapAt(13, 14)
        #expect(view.selectedIDs == reordered)
        #expect(controller.shelf.items == items)
        #expect(try view.cell(14).selectionNumber == 14)
        let moved = try #require(view.view.descendants.compactMap { $0 as? NSTextField }.first { $0.stringValue == "14. 文章 15.txt" })
        #expect(moved.visibleRect.contains(moved.bounds))
        try scroll(to: 0)
        #expect(try view.cell(0).selectionNumber == 1)
        #expect(grid.enclosingScrollView?.frame.size == size)
        view.onTakeOut?([items[0].id])
        #expect(view.selectedIDs == Array(reordered.dropFirst()))
        #expect(try view.cell(0).selectionNumber == 1)
        view.onRemove?(Array(reordered.dropFirst(2)))
        #expect(view.selectedIDs == [items[1].id])
        #expect(view.button("本文を確認") != nil)
        controller.clear()
        #expect(view.selectedIDs.isEmpty)
        #expect(view.toolsHeight == 0)
    }

    @Test func takingOutAnotherItemKeepsSelectionUntilRemovalOrClear() throws {
        let first = try putText("selected")
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(first.id, false)
        try view.press("本文を確認")
        let other = try putText("other")
        let dragAll = try #require(view.view.subviews.compactMap { $0 as? ShelfDragOriginView }.first)
        #expect(dragAll.accessibilityLabel() == "すべての項目をドラッグ（2件）")
        view.onTakeOut?([other.id])
        #expect(controller.shelf.items == [first])
        #expect(view.selectedIDs == [first.id])
        #expect(view.button("コピー") != nil)
        #expect(dragAll.accessibilityLabel() == "すべての項目をドラッグ（1件）")
        let next = try putText("next")
        let selected = try view.cell(0)
        selected.isHovered = true
        let remove = try #require(selected.view.subviews.compactMap { $0 as? NSButton }.first)
        remove.performClick(nil)
        #expect(view.selectedIDs.isEmpty)
        #expect(view.toolsHeight == 0)
        #expect(controller.shelf.items == [next])
        try view.cell(0).onSelect?(next.id, false)
        controller.clear()
        #expect(view.selectedIDs.isEmpty)
        #expect(view.toolsHeight == 0)
        #expect(!controller.isVisible)
    }

    @Test func takingOutTheLastItemHidesTheShelf() throws {
        let item = try putText("hello")
        controller.remove([item.id], keepingFilesFor: 0)
        #expect(controller.shelf.items.isEmpty)
        #expect(!controller.isVisible)
    }

    @Test func takenOutFileOutlivesItsItemForAWhile() throws {
        let item = try putText("hello")
        controller.remove([item.id], keepingFilesFor: ShelfController.temporaryFilesGrace)
        #expect(FileManager.default.fileExists(atPath: item.url.path))
    }

    @Test func removedFileIsDeletedRightAway() throws {
        let removed = try putText("first")
        let kept = try putText("second")
        controller.remove([removed.id], keepingFilesFor: 0)
        #expect(!FileManager.default.fileExists(atPath: removed.url.path))
        #expect(FileManager.default.fileExists(atPath: kept.url.path))
        #expect(controller.isVisible)
    }

    @Test func staleRemovalDoesNotDiscardAReplacement() throws {
        let old = try putText("Note\nfirst")
        controller.remove([old.id], keepingFilesFor: 0)
        let new = try putText("Note\nsecond")
        #expect(new.url == old.url)

        controller.remove([old.id], keepingFilesFor: 0)
        #expect(controller.shelf.items == [new])
        #expect(try String(contentsOf: new.url, encoding: .utf8) == "Note\nsecond")
        #expect(controller.isVisible)
    }

    @Test func clearRemovesEverythingButTheOriginals() throws {
        let original = try files.storage.makeFolder().appendingPathComponent("original.txt")
        try Data("x".utf8).write(to: original)
        let generated = try putText("note")
        controller.shelf.append([.file(FileReference(url: original))])

        controller.clear()
        #expect(controller.shelf.items.isEmpty)
        #expect(!controller.isVisible)
        #expect(!FileManager.default.fileExists(atPath: generated.url.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func onChangeReportsItemsAndVisibility() throws {
        var changes = 0
        controller.onChange = { changes += 1 }
        controller.show(near: point)
        #expect(changes == 1)
        _ = try putText("hello")
        #expect(changes == 2)
        controller.hide()
        #expect(changes == 3)
    }
}
