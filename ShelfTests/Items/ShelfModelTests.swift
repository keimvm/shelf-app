import Foundation
import Testing
@testable import Shelf

@MainActor
final class ShelfModelTests: ShelfFixture {
    private func file(_ path: String) -> ShelfItem {
        .file(FileReference(url: files.storage.root.appendingPathComponent(path)))
    }

    @Test func onlyNewFilesChangeTheShelfAcrossBatches() {
        var changes = 0
        shelf.onChange = { changes += 1 }
        let first = file("one")
        shelf.append([first])
        let duplicate = shelf.append([file("one")])
        #expect(duplicate.addedCount == 0 && duplicate.firstDuplicateID == first.id)
        shelf.append([])
        #expect(changes == 1 && shelf.items == [first])

        let second = file("two")
        let mixed = shelf.append([file("./one"), second])
        #expect(mixed.addedCount == 1 && mixed.firstDuplicateID == first.id)
        #expect(changes == 2 && shelf.items == [first, second])
    }

    @Test func aFolderDroppedWithoutATrailingSlashStillMatchesTheSameFolder() throws {
        let root = try files.storage.directory()
        try #require(mkdir(root.path + "/グループ", 0o700) == 0)
        let folder = root.appendingPathComponent("グループ", isDirectory: true)
        let withoutSlash = try #require(URL(string: String(folder.absoluteString.dropLast())))
        let first = FileReference(unchecked: withoutSlash)
        shelf.append([.file(first)])
        let result = shelf.append([.file(FileReference(unchecked: folder))])
        #expect(result.firstDuplicateID == first.id)
        #expect(shelf.items.map(\.id) == [first.id])
    }

    @Test func droppingARenamedOriginalUpdatesItsNameWithoutAddingItAgain() throws {
        let original = FileReference(url: try files.makeFile("a.txt"))
        shelf.append([.file(original)])
        let renamed = files.storage.root.appendingPathComponent("b.txt")
        try FileManager.default.moveItem(at: original.url, to: renamed)
        var changes = 0
        shelf.onChange = { changes += 1 }
        let result = shelf.append([file("b.txt")])
        #expect(result.addedCount == 0)
        #expect(result.firstDuplicateID == original.id)
        #expect(shelf.items.map(\.name) == ["b.txt"])
        #expect(shelf.items.map(\.id) == [original.id])
        #expect(changes == 1)
    }

    @Test(arguments: [false, true])
    func droppingAReplacementKeepsTheDeletedOriginal(refreshBeforeDrop: Bool) async throws {
        let original = FileReference(url: try files.makeFile("a.txt", contents: "ORIGINAL"))
        shelf.append([.file(original)])
        try FileManager.default.removeItem(at: original.url)
        try Data("OTHER".utf8).write(to: original.url)
        if refreshBeforeDrop { try await shelf.refreshFilesAndWait() }
        let replacement = FileReference(url: original.url)
        let result = shelf.append([.file(replacement), file("./a.txt")])
        #expect(result.addedCount == 1)
        #expect(result.firstDuplicateID == replacement.id)
        #expect(shelf.items.map(\.id) == [original.id, replacement.id])
        #expect(shelf.items.map(\.isAvailable) == [false, true])
        try await shelf.refreshFilesAndWait()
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

        let result = shelf.append([text, first, second, file("./one"), anotherText, second])
        #expect(result.addedCount == 4)
        #expect(result.firstDuplicateID == first.id)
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

    @Test(arguments: [false, true])
    func removalPreservesShelfOrderAndIgnoresStaleOrRepeatedIDs(includeText: Bool) {
        let first = file("one")
        let text = ShelfItem.generated(GeneratedFile(url: files.storage.root.appendingPathComponent("x/a.txt")), .text)
        let last = file("two")
        shelf.append([first, text, last])
        #expect(shelf.items.map(\.name) == ["one", "a.txt", "two"])
        var changes = 0
        shelf.onChange = { changes += 1 }

        let requested = includeText ? [text.id, first.id] : [first.id, first.id, UUID()]
        let remaining = includeText ? [last] : [text, last]
        #expect(shelf.remove(requested) == (includeText ? [first, text] : [first]))
        #expect(shelf.items == remaining)
        #expect(shelf.remove(requested).isEmpty)
        #expect(shelf.remove([UUID()]).isEmpty)
        #expect(changes == 1)

        #expect(shelf.remove(remaining.map(\.id)) == remaining)
        #expect(shelf.items.isEmpty)
        #expect(shelf.remove([]).isEmpty)
        #expect(changes == 2)
    }

    @Test func restoringKeepsTheOldOrderBeforeItemsAddedSince() throws {
        let note = try files.storage.write(Data("note".utf8), named: "note.txt")
        let items = [file("one"), .generated(note, .text), file("two"), file("three")]
        shelf.append(items)
        let removal = try #require(shelf.removeForUndo([items[3].id, items[1].id, items[0].id]))
        #expect(removal.items == [items[0], items[1], items[3]])
        #expect(shelf.items == [items[2]])
        let late = file("late")
        shelf.append([late])
        var changes = 0
        shelf.onChange = { changes += 1 }

        #expect(shelf.restore(removal) == 0)
        #expect(shelf.items == items + [late])
        #expect(changes == 1)
        #expect(shelf.removeForUndo([UUID()]) == nil)
    }

    @Test func restoringAfterTheOthersWereTakenOutPutsBackOnlyTheRemoved() throws {
        let items = [file("one"), file("two"), file("three")]
        shelf.append(items)
        let removal = try #require(shelf.removeForUndo([items[1].id]))
        shelf.remove([items[0].id])
        #expect(shelf.restore(removal) == 0)
        #expect(shelf.items == [items[1], items[2]])
    }

    @Test func anOriginalAddedAgainTakesItsOldPlaceWithoutADuplicate() throws {
        let original = try files.makeFile("a.txt")
        let first = file("one")
        let old = ShelfItem.file(FileReference(url: original))
        let last = file("two")
        shelf.append([first, old, last])
        let removal = try #require(shelf.removeForUndo([first.id, old.id]))
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: original, to: moved)
        let again = ShelfItem.file(FileReference(url: moved))
        shelf.append([file("late"), again])

        shelf.restore(removal)
        #expect(shelf.items.map(\.name) == ["one", "moved.txt", "two", "late"])
        #expect(shelf.items.map(\.id)[0...2] == [first.id, again.id, last.id])
    }

    @Test func undoDoesNotTrustAnotherFileAtTheOldPlace() throws {
        let original = try files.makeFile("a.txt", contents: "ORIGINAL")
        shelf.append([.file(FileReference(url: original))])
        let removal = try #require(shelf.removeForUndo(shelf.items.map(\.id)))
        try FileManager.default.removeItem(at: original)
        _ = try files.makeFile("a.txt", contents: "OTHER")

        shelf.restore(removal)
        #expect(shelf.items.map(\.problem) == [.unverified])
    }

    @Test func aRestoredOriginalIsFollowedAndObservedAgain() throws {
        let opened = FileReference(url: try files.makeFile("opened.txt"))
        let other = FileReference(url: try files.makeFile("other.txt"))
        shelf.append([.file(opened), .file(other)])
        shelf.observeSaves(of: opened)
        let removal = try #require(shelf.removeForUndo(shelf.items.map(\.id)))
        #expect(presenterCount(at: opened.url) == 0)
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: other.url, to: moved)

        shelf.restore(removal)
        #expect(presenterCount(at: opened.url) == 1)
        #expect(shelf.items.map(\.name) == ["opened.txt", "moved.txt"])
        #expect(shelf.items.map(\.isAvailable) == [true, true])
        shelf.remove(shelf.items.map(\.id))
        #expect(presenterCount(at: opened.url) == 0)
    }
}
