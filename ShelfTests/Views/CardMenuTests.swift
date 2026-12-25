import AppKit
import Testing
@testable import Shelf

/// The menus of a card and of the shelf, and the preview of a card.
@MainActor
final class CardMenuTests: ShelfViewFixture {
    @Test func quickLookFromAnOldMenuFollowsRenamesAndRejectsAReplacement() throws {
        let file = try addFile("before.txt")
        window.orderFrontRegardless()
        let menu = try #require(try controller.card(named: "before.txt").onMenu?())
        let preview = try #require(menu.item(withTitle: "クイックルック"))
        let moved = files.storage.root.appendingPathComponent("after.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        _ = try files.makeFile("before.txt", contents: "OTHER")
        menu.performActionForItem(at: menu.index(of: preview))
        let panel = try #require(controller.quickLookPanel)
        #expect(panel.item.url == moved)
        panel.performClose(nil)
        #expect(controller.quickLookPanel == nil)
        try FileManager.default.removeItem(at: moved)
        _ = try files.makeFile("after.txt", contents: "OTHER")
        menu.performActionForItem(at: menu.index(of: preview))
        #expect(controller.quickLookPanel == nil)
        #expect(controller.selectedIDs.isEmpty && opened.isEmpty)
        #expect(clipboard.metadataReads == 0)
    }

    @Test func openInTheMenuFollowsRenamesAndLeavesTheSelection() throws {
        let file = FileReference(url: try files.makeFile("before.txt"))
        let other = FileReference(url: try files.makeFile("other.txt"))
        let received = try files.storage.write(Data("x".utf8), named: "received.txt")
        shelf.append([.file(file), .file(other), .generated(received, .promise)])
        try controller.cell(1).onSelect?(other.id, true)
        let menu = try #require(try controller.card(named: "before.txt").onMenu?())
        #expect(menu.items.prefix(3).map(\.title) == ["開く", "クイックルック", "Finder に表示"])
        let moved = files.storage.root.appendingPathComponent("after.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        _ = try files.makeFile("before.txt", contents: "OTHER")
        menu.performActionForItem(at: 0)
        #expect(opened == [moved] && controller.selectedIDs == [other.id])
        try FileManager.default.removeItem(at: moved)
        _ = try files.makeFile("after.txt", contents: "OTHER")
        menu.performActionForItem(at: 0)
        #expect(opened == [moved])
        #expect(controller.menu(for: received.id)?.item(withTitle: "開く") == nil)
    }

    @Test func theOpenButtonNamesTheApp() {
        #expect(ShelfQuickLookPanel.openTitle(for: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")) == "Finder で開く")
        #expect(ShelfQuickLookPanel.openTitle(for: nil) == "開く")
    }

    @Test func quickLookGestureCancelsThePressAndReuseClearsTheAction() throws {
        let file = try addFile("sample.txt")
        let cell = try controller.cell(0)
        let origin = try controller.card(named: "sample.txt")
        var requests: [ShelfItem.ID] = []
        cell.onQuickLook = { requests.append($0) }
        let down = try event(.leftMouseDown, in: origin)
        origin.mouseDown(with: down)
        origin.quickLook(with: down)
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(requests == [file.id])
        #expect(controller.selectedIDs.isEmpty)
        cell.prepareForReuse()
        #expect(origin.onQuickLook == nil)
        cell.show(.generated(try files.storage.write(Data(), named: "other.txt"), .text))
        #expect(origin.onQuickLook == nil)
        #expect(!origin.subviews.contains { $0.toolTip == "クイックルック" })
    }

    @Test func finderAndQuickLookAreDisabledWhenAnotherFileReplacesTheOriginal() throws {
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        shelf.append([.file(FileReference(url: original))])
        controller.reload()
        let view = try controller.card(named: "report.txt")
        try FileManager.default.removeItem(at: original)
        try Data("OTHER".utf8).write(to: original)

        let menu = try #require(view.onMenu?())
        let reveal = try #require(menu.item(withTitle: "Finder に表示"))
        #expect(!reveal.isEnabled)
        let preview = try #require(menu.item(withTitle: "クイックルック"))
        #expect(!preview.isEnabled)
        #expect(menu.item(withTitle: "開く")?.isEnabled == false)
    }

    @Test func oldMenuLeavesANewItemAtTheSamePathOnTheShelf() throws {
        let old = try clipboard.dropText("Note\nfirst", into: shelf, using: reader)
        let menu = try #require(try controller.card(named: "Note.txt").onMenu?())
        let remove = try #require(menu.item(withTitle: "シェルフから外す"))
        try FileManager.default.moveItem(at: old.url, to: files.storage.root.appendingPathComponent("moved.txt"))
        let new = try clipboard.dropText("Note\nsecond", into: shelf, using: reader)
        #expect(old.url == new.url)

        menu.performActionForItem(at: menu.index(of: remove))
        #expect(shelf.items == [new])
        menu.performActionForItem(at: menu.index(of: remove))
        #expect(shelf.items == [new])
    }

    @Test func itemMenuEmptiesTheShelf() throws {
        try addText(named: "first.txt")
        try addText(named: "second.txt")
        let menu = try #require(try controller.card(named: "first.txt").onMenu?())
        #expect(menu.items.map(\.title) == ["Finder に表示", "シェルフから外す", "", "渡しても残す", "シェルフを空にする"])
        let clear = try #require(menu.items.last)
        #expect(clear.isEnabled)
        menu.performActionForItem(at: menu.index(of: clear))
        #expect(shelf.items.isEmpty && controller.cat.undoCount == 2)
    }

    @Test func shelfMenuEmptiesTheShelfWhenItHoldsItems() throws {
        try addText(named: "first.txt")
        try addText(named: "second.txt")
        let menu = try #require(controller.view.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items.map(\.title) == ["渡しても残す", "シェルフを空にする"])
        #expect(menu.items[1].isEnabled)
        menu.performActionForItem(at: 1)
        #expect(shelf.items.isEmpty && controller.cat.undoCount == 2)

        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(!menu.items[1].isEnabled)
        // What comes next can be meant for several places as well.
        #expect(menu.items[0].isEnabled)
    }

    @Test func itemsAfterTheLastOneOfAMenuKeepTheirOwnState() throws {
        for menu in [try #require(controller.view.menu), try #require(controller.pocket.menu)] {
            shelf.remove(shelf.items.map(\.id))
            menu.addItem(ActionMenuItem(title: "いつでも") {})
            menu.addItem(ActionMenuItem(title: "空のとき", isAvailable: { [shelf] in shelf.items.isEmpty }) {})
            func enabled() -> [Bool] {
                menu.delegate?.menuNeedsUpdate?(menu)
                return menu.items.suffix(3).map(\.isEnabled)
            }
            #expect(enabled() == [false, true, true])
            try addText()
            #expect(enabled() == [true, true, false])
        }
    }
}
