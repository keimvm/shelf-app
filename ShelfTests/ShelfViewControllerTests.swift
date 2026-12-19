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
        try #require(Self.descendants(of: controller.view).compactMap { $0 as? ShelfDragOriginView }.first {
            $0.subviews.contains { ($0 as? NSTextField)?.stringValue == name }
        })
    }

    private func removeButton(in itemView: ShelfDragOriginView) throws -> NSButton {
        try #require(itemView.subviews.compactMap { $0 as? NSButton }.first)
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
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
