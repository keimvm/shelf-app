import AppKit
import Testing
@testable import Shelf

/// Copying the name of a file or the address of a link.
@MainActor
final class NameCopyTests: ShelfViewFixture {
    @Test(arguments: ["A.PNG", "A.JpG", "A.HEIC", "A.TXT", "A.HTML", "A.pdf", ".env"])
    func copyingFromTheMenuDoesNotChangeTheSelection(name: String) throws {
        let file = try addFile(name)
        try addText()
        try select(1)
        let menu = try #require(controller.menu(for: file.id))
        let index = menu.indexOfItem(withTitle: "ファイル名をコピー")
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        #expect(clipboard.board.string(forType: .string) == name)
        #expect(controller.selectedIDs == [shelf.items[1].id])
        #expect(clipboard.metadataReads == 0)
    }

    @Test func copyingTheLatestNameDropsOnlyTheLastExtensionAndRejectsReplacements() throws {
        controller.toolSettings.includesExtension = false
        let original = try addFile("old.txt")
        try controller.cell(0).onSelect?(original.id, false)
        let moved = files.storage.root.appendingPathComponent("new.name.txt")
        try FileManager.default.moveItem(at: original.url, to: moved)
        _ = try files.makeFile("old.txt")
        controller.copyName(original.id)
        #expect(clipboard.board.string(forType: .string) == "new.name")
        let count = clipboard.board.changeCount
        try FileManager.default.removeItem(at: moved)
        _ = try files.makeFile("new.name.txt")
        controller.copyName(original.id)
        #expect(clipboard.board.changeCount == count)
        #expect(controller.button("ファイル名をコピー") == nil)
        #expect(messages.contains("コピーできませんでした"))
        #expect(controller.selectedIDs == [original.id])
    }

    @Test func foldersPromisesAndFinderLinksDoNotBecomeGeneratedLinks() throws {
        let folder = FileReference(url: try files.storage.makeFolder())
        let promise = try files.storage.write(Data(), named: "promised.webloc")
        let file = FileReference(url: try files.makeFile("finder.webloc"))
        shelf.append([.file(folder), .generated(promise, .promise), .file(file)])
        for (index, item) in shelf.items.enumerated() {
            controller.pickOnly(item.id)
            #expect(try controller.cell(index).showsSelection)
            #expect(controller.button("リンクをコピー") == nil)
            #expect((controller.menu(for: item.id)?.item(withTitle: "ファイル名をコピー") != nil) == (item.id == file.id))
        }
    }

    @Test func onlyAnExplicitCopyWritesTheVerifiedWebURL() async throws {
        let link = "https://example.org/path?q=%20#section"
        clipboard.board.setString(link, forType: .URL)
        try controller.press("ペースト")
        let item = try #require(shelf.items.first)
        let count = clipboard.board.changeCount
        let reads = clipboard.metadataReads
        try controller.cell(0).onSelect?(item.id, false)
        #expect(controller.button("リンクをコピー") == nil)
        #expect(clipboard.board.changeCount == count)
        clipboard.refusesWrites = true
        try await controller.showText()
        try controller.press("コピー")
        #expect(messages.contains("コピーできませんでした"))
        clipboard.refusesWrites = false
        try await controller.showText()
        try controller.press("コピー")
        #expect(clipboard.board.string(forType: .string) == link)
        #expect(!messages.contains("コピーできませんでした"))
        let copied = clipboard.board.changeCount
        let bytes = try Data(contentsOf: item.url)
        let invalid = try PropertyListSerialization.data(fromPropertyList: ["URL": "file:///tmp"], format: .xml, options: 0)
        try invalid.write(to: item.url)
        try await controller.showText()
        #expect(messages.contains("Web リンクとして読めません"))
        try bytes.write(to: item.url, options: .atomic)
        try await controller.showText()
        #expect(controller.button("リンクをコピー") == nil)
        #expect(clipboard.board.changeCount == copied)
        #expect(clipboard.metadataReads == reads)
        #expect(controller.selectedIDs == [item.id])
    }
}
