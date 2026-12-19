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
    private let transfers = ResultTransfers()
    private let controller: ShelfController
    private let pasteboard = NSPasteboard.withUniqueName()
    /// A point on the main screen, away from its edges.
    private let point: CGPoint

    init() {
        controller = ShelfController(storage: files.storage, transfers: transfers)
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

extension ShelfControllerTests {
    private var htmlOrigin: ShelfDragOriginView? {
        controller.viewController?.view.descendants.compactMap { $0 as? ShelfDragOriginView }.first {
            $0.accessibilityLabel() == "index.html をドラッグしてコピー"
        }
    }

    private func drag(_ origin: ShelfDragOriginView) throws -> (writer: Any, end: (NSDragOperation) -> Void) {
        let view = try #require(controller.viewController)
        let window = try #require(origin.window)
        var started: ([NSDraggingItem], ShelfDragSource)?
        let start = view.startDragging
        defer { view.startDragging = start }
        view.startDragging = { _, items, _, source in started = (items, source) }
        func event(_ type: NSEvent.EventType, dx: CGFloat) throws -> NSEvent {
            let point = origin.convert(NSPoint(x: origin.bounds.midX + dx, y: origin.bounds.midY), to: nil)
            return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                   clickCount: 1, pressure: 1))
        }
        origin.mouseDown(with: try event(.leftMouseDown, dx: 0))
        origin.mouseDragged(with: try event(.leftMouseDragged, dx: 4))
        let (items, source) = try #require(started)
        try #require(items.count == 1)
        #expect(source.operationMask(for: .outsideApplication) == .copy)
        #expect(source.operationMask(for: .withinApplication).isEmpty)
        return (items[0].item, source.end)
    }

    private func dragHTML() throws -> (provider: NSFilePromiseProvider, end: (NSDragOperation) -> Void) {
        let origin = try #require(htmlOrigin)
        let (writer, end) = try drag(origin)
        let provider = try #require(writer as? NSFilePromiseProvider)
        let delegate = try #require(provider.delegate)
        #expect(delegate.filePromiseProvider(provider, fileNameForType: provider.fileType) == "index.html")
        return (provider, end)
    }

    @Test func htmlControlsFitThePanelAndLetTheUserReturnOrClearSelection() throws {
        let input = try putText("page")
        let view = try #require(controller.viewController)
        let grid = try #require(try view.cell(0).view.enclosingScrollView)
        let gridSize = grid.frame.size
        try view.cell(0).onSelect?(input.id, false)
        view.view.layoutSubtreeIfNeeded()
        #expect(htmlOrigin == nil)
        for title in ["本文を確認", "HTML ファイルにする", "選択解除"] {
            let button = try #require(view.button(title))
            #expect(button.frame.width >= button.fittingSize.width)
            #expect(view.view.bounds.contains(button.convert(button.bounds, to: view.view)))
            #expect(button.acceptsFirstMouse(for: nil))
            #expect(!button.needsPanelToBecomeKey)
        }
        try view.press("HTML ファイルにする")
        let origin = try #require(htmlOrigin)
        let icon = try #require(origin.descendants.compactMap { $0 as? NSImageView }.first)
        let name = try #require(origin.descendants.compactMap { $0 as? NSTextField }.first { $0.stringValue == "index.html" })
        #expect(icon.image != nil)
        #expect(icon.registeredDraggedTypes.isEmpty)
        for part in [icon, name] {
            #expect(!part.visibleRect.isEmpty)
            let center = part.convert(NSPoint(x: part.bounds.midX, y: part.bounds.midY), to: origin.superview)
            #expect(origin.hitTest(center) === origin)
        }
        #expect(view.view.bounds.contains(origin.convert(origin.bounds, to: view.view)))
        #expect(grid.frame.size == gridSize)
        #expect(transfers.counts == (waiting: 0, writing: 0))
        try view.press("戻る")
        #expect(htmlOrigin == nil)
        #expect(view.selectedIDs == [input.id])
        try view.press("HTML ファイルにする")
        try view.press("選択解除")
        #expect(htmlOrigin == nil)
        #expect(view.selectedIDs.isEmpty)
    }

    @Test func htmlDragsReuseTheBytesFromTheButtonPress() throws {
        let body = String(repeating: "x", count: 1_000_000)
        let input = try putText("before selection\n" + body)
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(input.id, false)
        let bytes = Data(("\u{FEFF}<p>棚 🗂️</p>\r\n" + body + "\n末尾\r").utf8)
        try bytes.write(to: input.url)
        try view.press("HTML ファイルにする")
        let recipients = TestFiles()
        try Data("after generation".utf8).write(to: input.url)
        view.reload()
        for _ in 1...10 {
            let (provider, end) = try dragHTML()
            end(.copy)
            #expect(transfers.counts == (waiting: 1, writing: 0))
            let copy = try recipients.storage.makeFolder().appendingPathComponent("index.html")
            try provider.write(to: copy)
            #expect(try Data(contentsOf: copy) == bytes)
            #expect(transfers.counts == (waiting: 0, writing: 0))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.storage.root.path) == [input.name])
        #expect(controller.shelf.items == [input])
        #expect(view.selectedIDs == [input.id])
        #expect(htmlOrigin != nil)
        let all = try #require(view.view.subviews.compactMap { $0 as? ShelfDragOriginView }.first)
        #expect(all.accessibilityLabel() == "すべての項目をドラッグ（1件）")
        let direct = try drag(all)
        #expect(direct.writer as? URL == input.url)
        direct.end([])
    }

    @Test func onlyAnAcceptedDirectDragTakesTheMaterialOut() throws {
        let input = try putText("<p>日本語</p>\n")
        let view = try #require(controller.viewController)
        let takeOut = view.onTakeOut
        var taken: [[ShelfItem.ID]] = []
        view.onTakeOut = { ids in
            taken.append(ids)
            takeOut?(ids)
        }
        try view.cell(0).onSelect?(input.id, false)
        try view.press("HTML ファイルにする")
        let target = try files.storage.makeFolder().appendingPathComponent("index.html")
        let cancelled = try dragHTML()
        cancelled.end([])
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try cancelled.provider.write(to: target) }
        let failed = try dragHTML()
        try Data("keep".utf8).write(to: target)
        #expect(throws: POSIXError(.EEXIST)) { try failed.provider.write(to: target) }
        failed.end(.copy)
        #expect(try Data(contentsOf: target) == Data("keep".utf8))
        #expect(transfers.counts == (waiting: 0, writing: 0))
        let retry = try dragHTML()
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        try retry.provider.write(to: copy)
        retry.end(.copy)
        #expect(try Data(contentsOf: copy) == Data("<p>日本語</p>\n".utf8))
        let cell = try #require(try view.cell(0).view as? ShelfDragOriginView)
        try drag(cell).end([])
        #expect(taken.isEmpty)
        #expect(controller.shelf.items == [input])
        #expect(view.selectedIDs == [input.id])
        #expect(htmlOrigin != nil)
        let direct = try drag(cell)
        #expect(direct.writer as? URL == input.url)
        direct.end(.copy)
        #expect(taken == [[input.id]])
        #expect(controller.shelf.items.isEmpty)
        #expect(view.selectedIDs.isEmpty)
        #expect(htmlOrigin == nil)
    }

    @Test func delayedDragCompletionAndWritesKeepTheirOwnHTMLAfterASelectionChange() throws {
        let first = try putText("first")
        let second = try putText("second")
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(first.id, false)
        try view.press("HTML ファイルにする")
        let old = try dragHTML()
        try view.cell(1).onSelect?(second.id, false)
        #expect(htmlOrigin == nil)
        try view.press("HTML ファイルにする")
        old.end(.copy)
        #expect(controller.shelf.items == [first, second])
        #expect(view.selectedIDs == [second.id])
        let next = try dragHTML()
        next.end(.copy)
        controller.clear()
        #expect(htmlOrigin == nil)
        #expect(transfers.counts == (waiting: 2, writing: 0))
        for (provider, text) in [(next.provider, "second"), (old.provider, "first")] {
            let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
            try provider.write(to: copy)
            #expect(try Data(contentsOf: copy) == Data(text.utf8))
        }
        #expect(transfers.counts == (waiting: 0, writing: 0))
    }
}
