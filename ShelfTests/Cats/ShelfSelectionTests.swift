import Foundation
import Testing
@testable import Shelf

@MainActor
struct ShelfSelectionTests {
    private let files = TestFiles()

    private func generated(_ name: String, _ kind: ShelfItem.Kind = .text) throws -> ShelfItem {
        .generated(try files.storage.write(Data(name.utf8), named: name), kind)
    }

    @Test func keepsThePickedOrderAndDropsRemovedItems() throws {
        let items = try ["a.txt", "b.txt", "c.txt"].map { try generated($0) }
        let removed = try generated("removed.txt")
        let selection = try #require(ShelfSelection([items[2].id, removed.id, items[0].id], in: items))
        #expect(selection.ids == [items[2].id, items[0].id])
        #expect(selection.items == [items[2], items[0]])
        #expect(ShelfForm.text.offer(for: selection.items).detail == "2件の文字を1つに")
        #expect(ShelfSelection([removed.id], in: items) == nil)
        #expect(ShelfSelection([], in: items) == nil)
    }

    @Test func aSingleItemUsesItsOwnTools() throws {
        let link = try generated("Link.webloc", .webURL)
        let selection = try #require(ShelfSelection([link.id], in: [link]))
        #expect(ShelfForm.text.offer(for: selection.items).detail == "URL をコピー")
    }

    @Test func countsOnlyAvailableItemsAndReportsUnreadableText() throws {
        let shelf = Shelf()
        let text = try generated("text.txt"), other = try generated("other.txt")
        shelf.append([text, other])
        try FileManager.default.removeItem(at: text.url)
        let items = shelf.refreshedItems([text.id, other.id])
        let both = try #require(ShelfSelection([text.id, other.id], in: items))
        #expect(both.availableCount == 1)
        guard case .idle = both.body else { Issue.record("Two items can still be combined"); return }
        let single = try #require(ShelfSelection([text.id], in: items))
        #expect(!ShelfForm.text.offer(for: single.items).isUsable)
    }
}
