import Foundation
import Testing
@testable import Shelf

struct ShelfModelTests {
    private func file(_ path: String) -> ShelfItem {
        .file(FileReference(url: URL(fileURLWithPath: path)))
    }

    @Test func appendKeepsOrder() {
        let shelf = Shelf()
        let text = ShelfItem.generated(GeneratedFile(url: URL(fileURLWithPath: "/tmp/x/a.txt")), .text)
        shelf.append([file("/tmp/one"), text, file("/tmp/two")])
        #expect(shelf.items.map(\.name) == ["one", "a.txt", "two"])
    }

    @Test func sameFileIsNotAddedTwice() {
        let shelf = Shelf()
        shelf.append([file("/tmp/one")])
        shelf.append([file("/tmp/./one"), file("/tmp/two")])
        #expect(shelf.items.map(\.name) == ["one", "two"])
    }

    @Test func batchKeepsFirstOccurrenceOfEachOriginalAndAllGeneratedItems() {
        let shelf = Shelf()
        let first = file("/tmp/one")
        let second = file("/tmp/two")
        let text = ShelfItem.generated(GeneratedFile(url: first.url), .text)
        let anotherText = ShelfItem.generated(GeneratedFile(url: first.url), .text)
        var changes = 0
        shelf.onChange = { changes += 1 }

        shelf.append([text, first, second, file("/tmp/./one"), anotherText, second])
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
        let shelf = Shelf()
        var changes = 0
        shelf.onChange = { changes += 1 }
        shelf.append([file("/tmp/one")])
        shelf.append([file("/tmp/one")])
        shelf.append([])
        #expect(changes == 1)
    }

    @Test func removeTakesOffOnlySelectedItemsInShelfOrder() {
        let shelf = Shelf()
        let first = file("/tmp/one")
        let text = ShelfItem.generated(GeneratedFile(url: URL(fileURLWithPath: "/tmp/x/a.txt")), .text)
        shelf.append([first, text, file("/tmp/two")])
        var changes = 0
        shelf.onChange = { changes += 1 }

        let removed = shelf.remove([text.id, first.id])
        #expect(removed.map(\.name) == ["one", "a.txt"])
        #expect(shelf.items.map(\.name) == ["two"])
        #expect(shelf.remove([UUID()]).isEmpty)
        #expect(changes == 1)
    }

    @Test func removingAStaleListKeepsNewItemsUntilCleared() {
        let shelf = Shelf()
        let first = file("/tmp/one")
        let text = ShelfItem.generated(GeneratedFile(url: URL(fileURLWithPath: "/tmp/note.txt")), .text)
        let last = file("/tmp/two")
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
        let storage = TestFiles.makeStorage()
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let directory = try storage.directory()
        let kept = directory.appendingPathComponent("kept.txt")
        let deleted = directory.appendingPathComponent("deleted.txt")
        try Data("x".utf8).write(to: kept)
        try Data("x".utf8).write(to: deleted)

        let shelf = Shelf()
        defer { shelf.releaseAccess() }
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
        let storage = TestFiles.makeStorage()
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let directory = try storage.directory()
        let original = directory.appendingPathComponent("report.txt")
        let moved = directory.appendingPathComponent("moved.txt")
        try Data("ORIGINAL".utf8).write(to: original)
        let shelf = Shelf()
        defer { shelf.releaseAccess() }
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
        let storage = TestFiles.makeStorage()
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let directory = try storage.directory()
        let original = directory.appendingPathComponent("file.txt")
        let renamed = directory.appendingPathComponent("File.txt")
        let trash = directory.appendingPathComponent(".Trash", isDirectory: true)
        let trashed = trash.appendingPathComponent("File.txt")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: original)

        let shelf = Shelf()
        defer { shelf.releaseAccess() }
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
        #expect(shelf.items.map(\.isAvailable) == [true])
        #expect(try String(contentsOf: shelf.items[0].url, encoding: .utf8) == "original")
        shelf.refreshFiles()
        #expect(changes == 3)
    }

    @Test func takingOutAnotherItemAtTheOldPathKeepsTheDeletedOriginal() throws {
        let storage = TestFiles.makeStorage()
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let directory = try storage.directory()
        let original = directory.appendingPathComponent("report.txt")
        let other = directory.appendingPathComponent("other.txt")
        try Data("ORIGINAL".utf8).write(to: original)
        try Data("OTHER".utf8).write(to: other)
        let shelf = Shelf()
        defer { shelf.releaseAccess() }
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
        let storage = TestFiles.makeStorage()
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let directory = try storage.directory()
        let original = directory.appendingPathComponent("report.txt")
        let other = directory.appendingPathComponent("other.txt")
        let trash = directory.appendingPathComponent(".Trash", isDirectory: true)
        let trashed = trash.appendingPathComponent("report.txt")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data("ORIGINAL".utf8).write(to: original)
        try Data("OTHER".utf8).write(to: other)
        let shelf = Shelf()
        defer { shelf.releaseAccess() }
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
