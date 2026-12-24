import AppKit
import Testing
@testable import Shelf

/// The shelf folded into the cat (F31).
@Suite(.serialized)
@MainActor
final class PocketTests {
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private let controller: ShelfController
    private let point: CGPoint
    private var shelf: Shelf { controller.shelf }
    private var content: ShelfViewController { controller.viewController! }
    private var pocket: PocketView { content.pocket }

    init() {
        controller = ShelfController(storage: files.storage)
        controller.motion.reducesMotion = { true }
        let area = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        point = CGPoint(x: area.midX, y: area.midY)
    }

    isolated deinit {
        controller.hide()
    }

    private func add(_ names: String...) throws -> [ShelfItem] {
        let items = try names.map { ShelfItem.file(FileReference(url: try files.makeFile($0))) }
        shelf.append(items)
        return items
    }

    private func click(_ view: NSView, at point: NSPoint, dragging: CGFloat = 0) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            pocket.window?.sendEvent(try event(type, in: view, x: point.x + (type == .leftMouseUp ? dragging : 0), y: point.y))
        }
    }

    /// Between the eyes.
    private var nose: NSPoint { NSPoint(x: pocket.face.center.x, y: pocket.face.center.y - 10) }

    private var shownTexts: [String] {
        pocket.descendants.compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    @Test func theFaceOpensAndFoldsTheShelfWithoutTakingTheKeyboard() throws {
        _ = try add("1.txt")
        controller.show(near: point)
        #expect(controller.isVisible && !controller.isOpen)
        #expect(pocket.window?.canBecomeKey == false && pocket.face.acceptsFirstMouse(for: nil))
        let front = NSWorkspace.shared.frontmostApplication
        try click(pocket.face, at: nose)
        #expect(controller.isOpen && content.view.window?.isKeyWindow == false)
        #expect(pocket.papers.isHidden)
        try click(pocket.face, at: nose)
        #expect(!controller.isOpen && controller.isVisible && !pocket.papers.isHidden)
        #expect(NSWorkspace.shared.frontmostApplication == front)
        #expect(pocket.face.accessibilityPerformPress() && controller.isOpen)
    }

    @Test func theCornersBesideTheHeadBelongToWhatIsBehind() {
        controller.show(near: point)
        for corner in [NSPoint(x: 1, y: 1), NSPoint(x: 147, y: 1), NSPoint(x: 74, y: 125), NSPoint(x: 2, y: 170)] {
            #expect(pocket.hitTest(corner) == nil, "\(corner)")
        }
        #expect(pocket.hitTest(nose) === pocket.face)
    }

    @Test func aDragFromThePapersTakesEverythingLeftWhateverIsSelected() throws {
        let items = try add("1.txt", "2.txt", "3.txt", "4.txt", "5.txt")
        controller.unfold(near: point)
        content.select(items[1].id, command: true)
        controller.fold()
        #expect(content.selectedIDs == [items[1].id])
        #expect(pocket.papers.subviews.count == 4)
        let drag = try content.drag(pocket.papers)
        #expect(drag.writers as? [URL] == items.map(\.url))
        #expect(drag.image.accessibilityDescription == "全5件をコピー、1.txt")
        drag.end([])
        #expect(shelf.items.count == 5)
        drag.end(.copy)
        #expect(shelf.items.isEmpty && !controller.isVisible)
    }

    @Test func aBundleTakenFromTheOpenShelfFoldsItAndTheRestStaysInTheCat() throws {
        let items = try add("1.txt", "2.txt", "3.txt")
        controller.unfold(near: point)
        content.select(items[2].id, command: true)
        content.select(items[0].id, command: true)
        let origin = try #require(try content.cell(0).view as? ShelfDragOriginView)
        let cancelled = try content.drag(origin)
        cancelled.end([])
        #expect(controller.isOpen)
        let drag = try content.drag(origin)
        #expect(drag.writers as? [URL] == [items[2].url, items[0].url])
        drag.end(.copy)
        #expect(!controller.isOpen && controller.isVisible)
        #expect(shelf.items == [items[1]])
        #expect(pocket.face.count == 1 && pocket.sheet(for: items[1].id) != nil)
    }

    @Test func theShelfStaysOpenWhileTheKeysAreInUse() throws {
        let items = try add("1.txt", "2.txt")
        controller.unfold(near: point)
        content.startKeyboard()
        try #require(content.focus.isShown)
        controller.takeOut([items[0].id])
        #expect(controller.isOpen)
    }

    @Test func aFailureOpensTheShelfToTellWhatToDo() throws {
        let items = try add("1.txt", "2.txt")
        controller.show(near: point)
        let drag = try content.drag(pocket.papers)
        try FileManager.default.removeItem(at: items[0].url)
        drag.end(.copy)
        #expect(controller.isOpen && pocket.face.hasProblem)
        #expect(content.view.descendants.contains { ($0 as? NSTextField)?.stringValue.contains("渡せたか未確認") == true })
        controller.fold()
        #expect(!pocket.face.hasProblem)
    }

    @Test func aFileThatDidNotArriveMarksTheCatWithoutOpeningIt() async throws {
        controller.show(near: point)
        let receiver = try controller.reader.receive(["late.txt"], into: shelf)
        #expect(shownTexts == ["受信待ち 1件"] && !pocket.face.showsBell)
        await receiver.deliver(to: controller.reader, error: CocoaError(.fileWriteUnknown))
        #expect(!controller.isOpen && pocket.face.hasProblem && pocket.face.showsBell && shownTexts.isEmpty)
        #expect(pocket.face.accessibilityHelp()?.contains("確認が必要") == true)
    }

    @Test func dropsOnTheCatAreConfirmedThereAndCanBeUndone() throws {
        controller.hidesWhenEmpty = false
        controller.show(near: point)
        clipboard.board.clearContents()
        clipboard.board.setString("メモ", forType: .string)
        #expect(pocket.onDrop?(clipboard.board) == true)
        #expect(shelf.items.count == 1 && pocket.face.count == 1 && !controller.isOpen)
        #expect(shownTexts == ["1件追加しました"])
        controller.clear()
        #expect(pocket.papers.isHidden && !pocket.undoButton.isHidden)
        #expect(pocket.undoButton.accessibilityLabel() == "外した1件を元に戻す")
        pocket.undoButton.performClick(nil)
        #expect(shelf.items.count == 1 && pocket.undoButton.isHidden)
    }

    @Test func theMenuOfTheCatHasWhatTheFoldedShelfHasNoButtonsFor() throws {
        controller.show(near: point)
        let menu = try #require(pocket.menu)
        #expect(menu.items.map(\.title) == ["ペースト", "隠す", "", "シェルフを空にする"])
        #expect(pocket.face.menu === menu && pocket.papers.onMenu?() === menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items.map(\.isEnabled) == [true, true, false, false])
        _ = try add("1.txt")
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items[3].isEnabled)
        menu.performActionForItem(at: 1)
        #expect(!controller.isVisible && shelf.items.count == 1)
    }

    @Test func toolsOpenAboveTheCardsWithoutMovingThem() throws {
        let items = try add("1.html", "2.html")
        controller.unfold(near: point)
        let panel = try #require(content.view.window)
        let card = try content.cell(0).view
        func place() -> CGRect {
            content.view.layoutSubtreeIfNeeded()
            return panel.convertToScreen(card.convert(card.bounds, to: nil))
        }
        let before = place()
        let height = panel.frame.height
        content.select(items[0].id, command: true)
        #expect(panel.frame.height > height && place() == before)
        content.select(items[1].id, command: true)
        #expect(place() == before)
        try content.press("選択解除")
        #expect(panel.frame.height == height && place() == before)
    }

    @Test func aDoubleClickOpensTheOriginalAndLeavesTheSelectionAsItWas() throws {
        let items = try add("1.txt", "2.txt")
        controller.unfold(near: point)
        var opened: [URL] = []
        content.openFile = { opened.append($0); return true }
        content.select(items[1].id, command: true)
        for index in [0, 1] {
            try content.cell(index).onSelect?(items[index].id, false)
            try content.cell(index).onOpen?(items[index].id)
            #expect(content.selectedIDs == [items[1].id])
        }
        #expect(opened == items.map(\.url))
    }
}
