import AppKit
import Testing
@testable import Shelf

/// Copying the name of a file or the address of a link.
@MainActor
final class NameCopyTests: ShelfViewFixture {
    @Test(arguments: [
        ("A.PNG", ToolInput.png), ("A.JpG", .jpeg), ("A.JPEG", .jpeg), ("A.HEIC", .heic),
        ("A.TXT", .txt), ("A.htm", .html), ("A.HTML", .html), ("A.pdf", .other), (".env", .other),
    ])
    func fileNameRequiresOptInForTheMatchingFormat(name: String, input: ToolInput) throws {
        let file = try addFile(name)
        let count = clipboard.board.changeCount
        try controller.cell(0).onSelect?(file.id, false)
        #expect(controller.button("ファイル名をコピー") == nil)
        controller.toolSettings.setVisible(true, tool: .copyName, for: input)
        controller.view.layoutSubtreeIfNeeded()
        let button = try #require(controller.button("ファイル名をコピー"))
        #expect(button.frame.width >= button.fittingSize.width)
        #expect(controller.view.bounds.contains(button.convert(button.bounds, to: controller.view)))
        controller.toolSettings.reset(input)
        button.performClick(nil)
        #expect(clipboard.board.changeCount == count)
        controller.toolSettings.setVisible(true, tool: .copyName, for: input)
        try controller.press("ファイル名をコピー")
        #expect(clipboard.board.string(forType: .string) == name)
        #expect(controller.selectedIDs == [file.id])
        #expect(clipboard.metadataReads == 0)
    }

    @Test func copyingTheLatestNameDropsOnlyTheLastExtensionAndRejectsReplacements() throws {
        controller.toolSettings.setVisible(true, tool: .copyName, for: .txt)
        controller.toolSettings.includesExtension = false
        let original = try addFile("old.txt")
        try controller.cell(0).onSelect?(original.id, false)
        let moved = files.storage.root.appendingPathComponent("new.name.txt")
        try FileManager.default.moveItem(at: original.url, to: moved)
        _ = try files.makeFile("old.txt")
        try controller.press("ファイル名をコピー")
        #expect(clipboard.board.string(forType: .string) == "new.name")
        let count = clipboard.board.changeCount
        try FileManager.default.removeItem(at: moved)
        _ = try files.makeFile("new.name.txt")
        try controller.press("ファイル名をコピー")
        #expect(clipboard.board.changeCount == count)
        #expect(controller.button("ファイル名をコピー") == nil)
        #expect(messages.contains(ItemProblem.unverified.advice))
        #expect(controller.selectedIDs == [original.id])
    }

    @Test func foldersPromisesAndFinderLinksDoNotBecomeGeneratedLinks() throws {
        controller.toolSettings.setVisible(true, tool: .copyName, for: .other)
        controller.toolSettings.setVisible(true, tool: .copyLink, for: .web)
        let folder = FileReference(url: try files.storage.makeFolder())
        let promise = try files.storage.write(Data(), named: "promised.webloc")
        let file = FileReference(url: try files.makeFile("finder.webloc"))
        shelf.append([.file(folder), .generated(promise, .promise), .file(file)])
        for (index, item) in shelf.items.enumerated() {
            controller.pickOnly(item.id)
            #expect(try controller.cell(index).showsSelection)
            #expect(controller.button("リンクをコピー") == nil)
            #expect((controller.button("ファイル名をコピー") != nil) == (item.id == file.id))
        }
    }

    @Test func onlyAnExplicitCopyWritesTheVerifiedWebURL() throws {
        let link = "https://example.org/path?q=%20#section"
        clipboard.board.setString(link, forType: .URL)
        try controller.press("ペースト")
        let item = try #require(shelf.items.first)
        let count = clipboard.board.changeCount
        let reads = clipboard.metadataReads
        try controller.cell(0).onSelect?(item.id, false)
        #expect(controller.button("リンクをコピー") == nil)
        controller.toolSettings.setVisible(true, tool: .copyLink, for: .web)
        #expect(clipboard.board.changeCount == count)
        clipboard.refusesWrites = true
        try controller.press("リンクをコピー")
        #expect(messages.contains("コピーできませんでした"))
        clipboard.refusesWrites = false
        try controller.press("リンクをコピー")
        #expect(clipboard.board.string(forType: .string) == link)
        #expect(!messages.contains("コピーできませんでした"))
        let copied = clipboard.board.changeCount
        let bytes = try Data(contentsOf: item.url)
        let invalid = try PropertyListSerialization.data(fromPropertyList: ["URL": "file:///tmp"], format: .xml, options: 0)
        try invalid.write(to: item.url)
        try controller.press("リンクをコピー")
        #expect(messages.contains("リンクを読み込めません"))
        try bytes.write(to: item.url, options: .atomic)
        try controller.press("リンクをコピー")
        #expect(controller.button("リンクをコピー") == nil)
        #expect(clipboard.board.changeCount == copied)
        #expect(clipboard.metadataReads == reads)
        #expect(controller.selectedIDs == [item.id])
    }
}
