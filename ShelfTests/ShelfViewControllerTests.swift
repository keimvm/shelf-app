import AppKit
import Testing
@testable import Shelf

/// The × of each item and the menus that take items off or empty the shelf (F14).
@MainActor
final class ShelfViewControllerTests {
    private let files = TestFiles()
    private let shelf = Shelf()
    private let controller: ShelfViewController
    private let window: NSWindow
    private let first = GeneratedFile(url: URL(fileURLWithPath: "/nonexistent/first.txt"))
    private let second = GeneratedFile(url: URL(fileURLWithPath: "/nonexistent/second.txt"))

    init() {
        shelf.append([.generated(first, .text), .generated(second, .text)])
        controller = ShelfViewController(shelf: shelf, reader: InboundReader(storage: files.storage))
        window = NSWindow(contentViewController: controller)
        window.setContentSize(ShelfController.size)
        controller.view.layoutSubtreeIfNeeded()
    }

    isolated deinit {
        window.close()
    }

    /// The view of the item named `name`.
    private func itemView(named name: String) throws -> ShelfDragOriginView {
        try #require(controller.view.descendants.compactMap { $0 as? ShelfDragOriginView }.first {
            $0.subviews.contains { ($0 as? NSTextField)?.stringValue == name }
        })
    }

    private func removeButton(in itemView: ShelfDragOriginView) throws -> NSButton {
        try #require(itemView.subviews.compactMap { $0 as? NSButton }.first)
    }

    private func event(_ type: NSEvent.EventType, in view: NSView, x: CGFloat = 20, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let point = view.convert(NSPoint(x: x, y: 20), to: nil)
        return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                               clickCount: 1, pressure: 1))
    }

    @Test func itemIconsLeaveFileDropsToTheShelf() throws {
        let icon = try #require(try controller.cell(0).imageView)
        let dropView = try #require(controller.view.descendants.compactMap { $0 as? ShelfDropView }.first)
        #expect(icon.isDescendant(of: dropView))
        #expect(dropView.registeredDraggedTypes.contains(.fileURL))
        #expect(icon.registeredDraggedTypes.isEmpty)
    }

    @Test func onlyReleasingInsideTheSameItemBelowTheDragThresholdSelectsIt() throws {
        let origin = try itemView(named: "first.txt")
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

        let other = try itemView(named: "second.txt")
        other.mouseDown(with: try event(.leftMouseDown, in: other))
        other.mouseUp(with: try event(.leftMouseUp, in: other))
        controller.reload()
        #expect(controller.selectedIDs == [second.id])
        #expect(try !controller.cell(0).showsSelection)
        #expect(try controller.cell(1).showsSelection)
    }

    @Test func commandClickTogglesInClickOrderAndPlainClickReplacesIt() throws {
        window.setContentSize(CGSize(width: ShelfController.size.width, height: 400))
        func click(_ index: Int, _ flags: NSEvent.ModifierFlags = []) throws {
            let origin = try controller.cell(index).view
            origin.mouseDown(with: try event(.leftMouseDown, in: origin, flags: flags))
            origin.mouseUp(with: try event(.leftMouseUp, in: origin, flags: flags))
        }
        try click(1)
        try click(0, .command)
        controller.reload()
        #expect(controller.selectedIDs == [second.id, first.id])
        let cell = try controller.cell(0)
        #expect(cell.selectionNumber == 2)
        #expect(try controller.cell(1).selectionNumber == 1)
        cell.isHovered = true
        let badge = try #require(cell.view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "2" })
        #expect(!badge.isHidden)
        #expect(try !badge.frame.intersects(removeButton(in: itemView(named: "first.txt")).frame))
        try click(1, .command)
        #expect(controller.selectedIDs == [first.id])
        #expect(try controller.cell(0).selectionNumber == 1)
        try click(1, .command)
        #expect(controller.selectedIDs == [first.id, second.id])
        try click(1)
        #expect(controller.selectedIDs == [second.id])
        try click(1, .command)
        #expect(controller.selectedIDs.isEmpty)
        #expect(controller.toolsHeight == 0)
    }

    @Test func draggingOrOpeningAMenuCancelsTheClick() throws {
        let origin = try itemView(named: "first.txt")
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
        let cell = try controller.cell(0)
        let origin = try itemView(named: "first.txt")
        var drags = 0
        cell.onDragOut = { _, _ in drags += 1 }
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        if reuse { cell.prepareForReuse() } else { cell.item = .generated(second, .text) }
        origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 24))
        #expect(drags == 0)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        if reuse { cell.prepareForReuse() } else { cell.item = .generated(first, .text) }
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test func removeButtonTakesOnlyItsItemOff() throws {
        var removed: [ShelfItem.ID] = []
        controller.onRemove = { removed = $0 }
        try removeButton(in: itemView(named: "second.txt")).performClick(nil)
        #expect(removed == [second.id])
    }

    @Test func removeButtonGetsClicksOnlyWhileShown() throws {
        let itemView = try itemView(named: "first.txt")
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

    @Test func finderIsDisabledWhenAnotherFileReplacesTheOriginal() throws {
        let original = try files.storage.directory().appendingPathComponent("report.txt")
        try Data("ORIGINAL".utf8).write(to: original)
        shelf.append([.file(FileReference(url: original))])
        controller.reload()
        let view = try itemView(named: "report.txt")
        try FileManager.default.removeItem(at: original)
        try Data("OTHER".utf8).write(to: original)

        let menu = try #require(view.onMenu?())
        let reveal = try #require(menu.item(withTitle: "Finder に表示"))
        #expect(!reveal.isEnabled)
    }

    @Test func oldMenuLeavesANewItemAtTheSamePathOnTheShelf() throws {
        shelf.remove([first.id, second.id])
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let reader = InboundReader(storage: files.storage)
        func putNote(_ body: String) throws -> ShelfItem {
            pasteboard.clearContents()
            pasteboard.setString("Note\n\(body)", forType: .string)
            let accepted = reader.read(pasteboard) { [shelf] in shelf.append($0) }
            #expect(accepted)
            controller.reload()
            return try #require(shelf.items.last)
        }

        controller.onRemove = { [shelf] in shelf.remove($0) }
        let old = try putNote("first")
        let menu = try #require(try itemView(named: "Note.txt").onMenu?())
        let remove = try #require(menu.item(withTitle: "シェルフから外す"))
        try FileManager.default.moveItem(at: old.url, to: files.storage.root.appendingPathComponent("moved.txt"))
        let new = try putNote("second")
        #expect(old.url == new.url)

        menu.performActionForItem(at: menu.index(of: remove))
        #expect(shelf.items == [new])
        menu.performActionForItem(at: menu.index(of: remove))
        #expect(shelf.items == [new])
    }

    @Test func itemMenuEmptiesTheShelf() throws {
        var cleared = false
        controller.onClear = { cleared = true }
        let menu = try #require(try itemView(named: "first.txt").onMenu?())
        #expect(menu.items.map(\.title) == ["Finder に表示", "シェルフから外す", "", "シェルフを空にする"])
        let clear = try #require(menu.items.last)
        #expect(clear.isEnabled)
        menu.performActionForItem(at: menu.index(of: clear))
        #expect(cleared)
    }

    @Test func shelfMenuEmptiesTheShelfWhenItHoldsItems() throws {
        var cleared = false
        controller.onClear = { cleared = true }
        let menu = try #require(controller.view.menu)
        #expect(menu.items.map(\.title) == ["シェルフを空にする"])

        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items[0].isEnabled)
        menu.performActionForItem(at: 0)
        #expect(cleared)

        shelf.remove([first.id, second.id])
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(!menu.items[0].isEnabled)
    }
}

extension NSView {
    var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) }
}

extension ShelfViewController {
    func cell(_ index: Int) throws -> ShelfItemView {
        view.layoutSubtreeIfNeeded()
        let grid = try #require(view.descendants.compactMap { $0 as? NSCollectionView }.first)
        return try #require(grid.item(at: IndexPath(item: index, section: 0)) as? ShelfItemView)
    }

    func button(_ title: String) -> NSButton? {
        view.descendants.compactMap { $0 as? NSButton }.first { $0.title == title }
    }

    func press(_ title: String) throws {
        let button = try #require(button(title))
        button.performClick(nil)
        view.layoutSubtreeIfNeeded()
    }
}
