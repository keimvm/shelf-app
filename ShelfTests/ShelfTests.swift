import Foundation
import Testing
@testable import Shelf

final class ShelfModelTests {
    private let files = TestFiles()
    private let shelf = Shelf()

    deinit {
        shelf.releaseAccess()
    }

    private func file(_ path: String) -> ShelfItem {
        .file(FileReference(url: files.storage.root.appendingPathComponent(path)))
    }

    @Test func appendKeepsOrder() {
        let text = ShelfItem.generated(GeneratedFile(url: files.storage.root.appendingPathComponent("x/a.txt")), .text)
        shelf.append([file("one"), text, file("two")])
        #expect(shelf.items.map(\.name) == ["one", "a.txt", "two"])
    }

    @Test func sameFileIsNotAddedTwice() {
        shelf.append([file("one")])
        shelf.append([file("./one"), file("two")])
        #expect(shelf.items.map(\.name) == ["one", "two"])
    }

    @Test func droppingARenamedOriginalUpdatesItsNameWithoutAddingItAgain() throws {
        let original = FileReference(url: try files.makeFile("a.txt"))
        shelf.append([.file(original)])
        let renamed = files.storage.root.appendingPathComponent("b.txt")
        try FileManager.default.moveItem(at: original.url, to: renamed)
        var changes = 0
        shelf.onChange = { changes += 1 }
        shelf.append([file("b.txt")])
        #expect(shelf.items.map(\.name) == ["b.txt"])
        #expect(shelf.items.map(\.id) == [original.id])
        #expect(changes == 1)
    }

    @Test(arguments: [false, true])
    func droppingAReplacementKeepsTheDeletedOriginal(refreshBeforeDrop: Bool) throws {
        let original = FileReference(url: try files.makeFile("a.txt", contents: "ORIGINAL"))
        shelf.append([.file(original)])
        try FileManager.default.removeItem(at: original.url)
        try Data("OTHER".utf8).write(to: original.url)
        if refreshBeforeDrop { shelf.refreshFiles() }
        let replacement = FileReference(url: original.url)
        shelf.append([.file(replacement), file("./a.txt")])
        #expect(shelf.items.map(\.id) == [original.id, replacement.id])
        #expect(shelf.items.map(\.isAvailable) == [false, true])
        shelf.refreshFiles()
        let taken = try shelf.items.filter(\.isAvailable).map { try String(contentsOf: $0.url, encoding: .utf8) }
        #expect(taken == ["OTHER"])
    }

    @Test func separateNamesOfAHardLinkAreDistinctOriginals() throws {
        let original = try files.makeFile("a.txt")
        try FileManager.default.linkItem(at: original, to: files.storage.root.appendingPathComponent("b.txt"))
        shelf.append([file("a.txt")])
        shelf.append([file("b.txt")])
        #expect(shelf.items.map(\.name) == ["a.txt", "b.txt"])
    }

    @Test func batchKeepsFirstOccurrenceOfEachOriginalAndAllGeneratedItems() {
        let first = file("one")
        let second = file("two")
        let text = ShelfItem.generated(GeneratedFile(url: first.url), .text)
        let anotherText = ShelfItem.generated(GeneratedFile(url: first.url), .text)
        var changes = 0
        shelf.onChange = { changes += 1 }

        shelf.append([text, first, second, file("./one"), anotherText, second])
        #expect(shelf.items == [text, first, second, anotherText])
        #expect(changes == 1)

        #expect(shelf.remove([text.id]) == [text])
        #expect(shelf.items == [first, second, anotherText])
        #expect(shelf.remove([first.id]) == [first])
        #expect(shelf.items == [second, anotherText])
        shelf.append([first, second])
        #expect(shelf.items == [second, anotherText, first])
        #expect(changes == 4)
    }

    @Test func onChangeOnlyWhenSomethingWasAdded() {
        var changes = 0
        shelf.onChange = { changes += 1 }
        shelf.append([file("one")])
        shelf.append([file("one")])
        shelf.append([])
        #expect(changes == 1)
    }

    @Test func removeTakesOffOnlySelectedItemsInShelfOrder() {
        let first = file("one")
        let text = ShelfItem.generated(GeneratedFile(url: files.storage.root.appendingPathComponent("x/a.txt")), .text)
        shelf.append([first, text, file("two")])
        var changes = 0
        shelf.onChange = { changes += 1 }

        let removed = shelf.remove([text.id, first.id])
        #expect(removed.map(\.name) == ["one", "a.txt"])
        #expect(shelf.items.map(\.name) == ["two"])
        #expect(shelf.remove([UUID()]).isEmpty)
        #expect(changes == 1)
    }

    @Test func removingAStaleListKeepsNewItemsUntilCleared() {
        let first = file("one")
        let text = ShelfItem.generated(GeneratedFile(url: files.storage.root.appendingPathComponent("note.txt")), .text)
        let last = file("two")
        shelf.append([first, text, last])
        var changes = 0
        shelf.onChange = { changes += 1 }

        let stale = [first.id, first.id, UUID()]
        #expect(shelf.remove(stale) == [first])
        #expect(shelf.items == [text, last])
        #expect(changes == 1)

        #expect(shelf.remove([text.id, last.id]) == [text, last])
        #expect(shelf.items.isEmpty)
        #expect(shelf.remove([]).isEmpty)
        #expect(changes == 2)
    }

    @Test func refreshMarksDeletedFilesMissing() throws {
        let kept = try files.makeFile("kept.txt")
        let deleted = try files.makeFile("deleted.txt")

        shelf.append([
            .file(FileReference(url: kept)),
            .file(FileReference(url: deleted)),
            .generated(GeneratedFile(url: kept), .text),
        ])
        var changes = 0
        shelf.onChange = { changes += 1 }

        shelf.refreshFiles()
        #expect(changes == 0)
        try FileManager.default.removeItem(at: deleted)
        shelf.refreshFiles()
        #expect(shelf.items.map(\.isAvailable) == [true, false, true])
        #expect(changes == 1)
    }

    @Test(arguments: [false, true])
    func refreshFollowsOriginalWhenRenamed(reuseOldPath: Bool) throws {
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        let reference = FileReference(url: original)
        shelf.append([.file(reference)])

        try FileManager.default.moveItem(at: original, to: moved)
        if reuseOldPath { try Data("OTHER".utf8).write(to: original) }
        shelf.refreshFiles()

        let item = try #require(shelf.items.first)
        #expect(item.id == reference.id)
        #expect(item.isAvailable)
        let contents = try String(contentsOf: item.url, encoding: .utf8)
        #expect(contents == "ORIGINAL")
        #expect(item.name == "moved.txt")
    }

    @Test(arguments: [false, true])
    func refreshFollowsRenameAndRestorationFromTrash(reuseOldPath: Bool) throws {
        let directory = try files.storage.directory()
        let renamed = directory.appendingPathComponent("File.txt")
        let trash = directory.appendingPathComponent(".Trash", isDirectory: true)
        let trashed = trash.appendingPathComponent("File.txt")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let original = try files.makeFile("file.txt", contents: "original")

        shelf.append([.file(FileReference(url: original))])
        var changes = 0
        shelf.onChange = { changes += 1 }

        try FileManager.default.moveItem(at: original, to: renamed)
        shelf.refreshFiles()
        #expect(shelf.items.map(\.name) == ["File.txt"])
        #expect(shelf.items.map(\.isAvailable) == [true])

        try FileManager.default.moveItem(at: renamed, to: trashed)
        if reuseOldPath { try Data("other".utf8).write(to: renamed) }
        shelf.refreshFiles()
        #expect(shelf.items.map(\.isAvailable) == [false])

        if reuseOldPath { try FileManager.default.removeItem(at: renamed) }
        try FileManager.default.moveItem(at: trashed, to: renamed)
        shelf.refreshFiles()
        try #require(shelf.items.map(\.isAvailable) == [true])
        #expect(try String(contentsOf: shelf.items[0].url, encoding: .utf8) == "original")
        shelf.refreshFiles()
        #expect(changes == 3)
    }

    @Test func takingOutAnotherItemAtTheOldPathKeepsTheDeletedOriginal() throws {
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        let other = try files.makeFile("other.txt", contents: "OTHER")
        shelf.append([.file(FileReference(url: original)), .file(FileReference(url: other))])

        try FileManager.default.removeItem(at: original)
        try FileManager.default.moveItem(at: other, to: original)
        shelf.refreshFiles()
        #expect(shelf.items.map(\.url) == [original, original])
        #expect(shelf.items.map(\.isAvailable) == [false, true])

        shelf.remove(shelf.items.filter(\.isAvailable).map(\.id))
        #expect(shelf.items.map(\.isAvailable) == [false])
        #expect(try String(contentsOf: original, encoding: .utf8) == "OTHER")
    }

    @Test func takingOutAnotherItemAtTheOldPathKeepsTheTrashedOriginal() throws {
        let directory = try files.storage.directory()
        let trash = directory.appendingPathComponent(".Trash", isDirectory: true)
        let trashed = trash.appendingPathComponent("report.txt")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        let other = try files.makeFile("other.txt", contents: "OTHER")
        shelf.append([.file(FileReference(url: original)), .file(FileReference(url: other))])

        try FileManager.default.moveItem(at: original, to: trashed)
        try FileManager.default.moveItem(at: other, to: original)
        shelf.refreshFiles()
        #expect(shelf.items.map(\.isAvailable) == [false, true])
        shelf.remove(shelf.items.filter(\.isAvailable).map(\.id))
        #expect(shelf.items.map(\.isAvailable) == [false])

        try FileManager.default.moveItem(at: trashed, to: other)
        shelf.refreshFiles()
        let restored = try #require(shelf.items.first)
        #expect(restored.isAvailable)
        #expect(try String(contentsOf: restored.url, encoding: .utf8) == "ORIGINAL")
    }
}
