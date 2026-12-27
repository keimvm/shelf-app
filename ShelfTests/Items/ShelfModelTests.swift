import Foundation
import Testing
@testable import Shelf

@MainActor final class ShelfModelTests {
    private let files = TestFiles()
    private let shelf = Shelf()

    isolated deinit {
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

    @MainActor @Test func restoringKeepsTheOldOrderBeforeItemsAddedSince() throws {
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

    @MainActor @Test func restoringAfterTheOthersWereTakenOutPutsBackOnlyTheRemoved() throws {
        let items = [file("one"), file("two"), file("three")]
        shelf.append(items)
        let removal = try #require(shelf.removeForUndo([items[1].id]))
        shelf.remove([items[0].id])
        #expect(shelf.restore(removal) == 0)
        #expect(shelf.items == [items[1], items[2]])
    }

    @MainActor @Test func anOriginalAddedAgainTakesItsOldPlaceWithoutADuplicate() throws {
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

    @MainActor @Test func aRestoredOriginalIsFollowedAndObservedAgain() throws {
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

    @Test func refreshMarksDeletedFilesMissing() async throws {
        let kept = try files.makeFile("kept.txt")
        let deleted = try files.makeFile("deleted.txt")

        shelf.append([
            .file(FileReference(url: kept)),
            .file(FileReference(url: deleted)),
            .generated(GeneratedFile(url: kept), .text),
        ])
        var changes = 0
        shelf.onChange = { changes += 1 }

        try await shelf.refreshFilesAndWait()
        #expect(changes == 0)
        try FileManager.default.removeItem(at: deleted)
        try await shelf.refreshFilesAndWait()
        #expect(shelf.items.map(\.isAvailable) == [true, false, true])
        #expect(changes == 1)
    }

    /// It stays the same item, so nothing but its card has to follow.
    @Test func refreshTellsOfAWriteOnce() async throws {
        let received = GeneratedFile(url: try files.makeFile("received.txt"))
        shelf.append([.file(FileReference(url: try files.makeFile("a.txt"))), .file(FileReference(url: try files.makeFile("b.txt"))),
                      .generated(received, .promise)])
        let before = shelf.items
        var changes = 0
        var rewritten: [String] = []
        shelf.onChange = { changes += 1 }
        shelf.onRewrite = { rewritten += $0.map(\.name) }
        for item in [before[0], before[2]] {
            let handle = try FileHandle(forWritingTo: item.url)
            try handle.write(contentsOf: Data("y".utf8))
            try handle.close()
        }

        try await shelf.refreshFilesAndWait()
        #expect(rewritten == ["a.txt", "received.txt"] && changes == 0)
        #expect(shelf.items == before && zip(shelf.items, before).map { $0.looksLike($1) } == [false, true, false])
        try await shelf.refreshFilesAndWait()
        #expect(rewritten.count == 2)
    }

    @Test(arguments: [false, true])
    func refreshFollowsOriginalWhenRenamed(reuseOldPath: Bool) async throws {
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        let reference = FileReference(url: original)
        shelf.append([.file(reference)])

        try FileManager.default.moveItem(at: original, to: moved)
        if reuseOldPath { try Data("OTHER".utf8).write(to: original) }
        try await shelf.refreshFilesAndWait()

        let item = try #require(shelf.items.first)
        #expect(item.id == reference.id)
        #expect(item.isAvailable)
        let contents = try String(contentsOf: item.url, encoding: .utf8)
        #expect(contents == "ORIGINAL")
        #expect(item.name == "moved.txt")
    }

    @Test func refreshReturnsTheCurrentPlaceOfAnOriginalThatMovesOnEveryChange() async throws {
        shelf.append([.file(FileReference(url: try files.makeFile("0.txt", contents: "ORIGINAL")))])
        var moves = 0
        func move() {
            do {
                let old = files.storage.root.appendingPathComponent("\(moves).txt")
                moves += 1
                try FileManager.default.moveItem(at: old, to: files.storage.root.appendingPathComponent("\(moves).txt"))
                try Data("OTHER".utf8).write(to: old)
            } catch {
                Issue.record(error)
            }
        }
        move()
        shelf.onChange = move

        let item = try #require(shelf.refreshedItems(shelf.items.map(\.id)).first)
        #expect(item.name == "3.txt")
        #expect(try String(contentsOf: item.url, encoding: .utf8) == "ORIGINAL")
        #expect(moves == 3)
        shelf.onChange = nil
        try await shelf.refreshFilesAndWait()
        #expect(shelf.items.map(\.name) == ["3.txt"])
    }

    @Test(arguments: [false, true])
    func refreshFollowsRenameAndRestorationFromTrash(reuseOldPath: Bool) async throws {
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
        try await shelf.refreshFilesAndWait()
        #expect(shelf.items.map(\.name) == ["File.txt"])
        #expect(shelf.items.map(\.isAvailable) == [true])

        try FileManager.default.moveItem(at: renamed, to: trashed)
        if reuseOldPath { try Data("other".utf8).write(to: renamed) }
        try await shelf.refreshFilesAndWait()
        #expect(shelf.items.map(\.isAvailable) == [false])

        if reuseOldPath { try FileManager.default.removeItem(at: renamed) }
        try FileManager.default.moveItem(at: trashed, to: renamed)
        try await shelf.refreshFilesAndWait()
        try #require(shelf.items.map(\.isAvailable) == [true])
        #expect(try String(contentsOf: shelf.items[0].url, encoding: .utf8) == "original")
        try await shelf.refreshFilesAndWait()
        #expect(changes == 3)
    }

    @Test func takingOutAnotherItemAtTheOldPathKeepsTheDeletedOriginal() async throws {
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        let other = try files.makeFile("other.txt", contents: "OTHER")
        shelf.append([.file(FileReference(url: original)), .file(FileReference(url: other))])

        try FileManager.default.removeItem(at: original)
        try FileManager.default.moveItem(at: other, to: original)
        try await shelf.refreshFilesAndWait()
        #expect(shelf.items.map(\.url) == [original, original])
        #expect(shelf.items.map(\.isAvailable) == [false, true])

        shelf.remove(shelf.items.filter(\.isAvailable).map(\.id))
        #expect(shelf.items.map(\.isAvailable) == [false])
        #expect(try String(contentsOf: original, encoding: .utf8) == "OTHER")
    }

    @Test func aSlowDiskDoesNotHoldUpTheOtherCardsOrMakeThemLookMissing() async throws {
        let time = TestClock()
        let shelf = Shelf(clock: time.clock)
        let near = FileReference(url: try files.makeFile("near.txt"))
        let far = FileReference(url: try files.makeFile("far.txt"))
        shelf.append([.file(near), .file(far)])
        shelf.volumeOf = { $0.id == far.id ? "server" : "local" }
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        try #require(shelf.volumes.start(on: "server") { answer.wait() } != nil)
        let moved = near.url.deletingLastPathComponent().appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: near.url, to: moved)
        var changes = 0
        shelf.onChange = { changes += 1 }

        shelf.refreshFiles()
        try await waitUntil { shelf.items[0].url == moved }
        #expect(changes == 1 && shelf.items.allSatisfy(\.isAvailable))
        time.advance(by: 1)
        #expect(changes == 2 && shelf.items.map(\.problem) == [nil, .unanswered])
        #expect(shelf.refreshedItem(id: near.id)?.url == moved)
        #expect(shelf.volumes.start(on: "server") { 1 } == nil)
        answer.signal()
        try await waitUntil { shelf.items[1].isAvailable }
        #expect(changes == 3 && shelf.items.map(\.id) == [near.id, far.id])
    }

    @Test func enteringWhileAnActionIsWaitingShowsTheOtherFilesOnTheSilentDiskToo() async throws {
        let time = TestClock()
        let shelf = Shelf(clock: time.clock)
        let first = FileReference(url: try files.makeFile("first.txt"))
        let second = FileReference(url: try files.makeFile("second.txt"))
        shelf.volumeOf = { _ in "server" }
        shelf.append([.file(first), .file(second)])
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        try #require(shelf.volumes.start(on: "server") { answer.wait() } != nil)
        try #require(shelf.refreshedItem(id: first.id)?.problem == .unanswered)
        shelf.refreshFiles()
        time.advance(by: 1)
        #expect(shelf.items.map(\.problem) == [.unanswered, .unanswered])
        answer.signal()
        try await waitUntil { !shelf.volumes.hasPendingAnswers }
        #expect(shelf.items.map(\.isAvailable) == [true, true])
    }

    @Test func undoWhileADiskIsUnresponsiveDoesNotRestoreAnAvailableCard() async throws {
        let time = TestClock()
        let shelf = Shelf(clock: time.clock)
        shelf.volumeOf = { _ in "server" }
        let first = FileReference(url: try files.makeFile("first.txt"))
        let second = FileReference(url: try files.makeFile("second.txt"))
        shelf.append([.file(first), .file(second)])
        let removal = try #require(shelf.removeForUndo([second.id]))
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        try #require(shelf.volumes.start(on: "server") { answer.wait() } != nil)
        shelf.refreshFiles()
        time.advance(by: 1)
        try #require(shelf.items[0].problem == .unanswered)
        shelf.restore(removal)
        #expect(shelf.items.map(\.problem) == [.unanswered, .unanswered])
        shelf.refreshFiles()
        #expect(shelf.items.map(\.problem) == [.unanswered, .unanswered])
        answer.signal()
        try await waitUntil { !shelf.volumes.hasPendingAnswers }
        #expect(shelf.items.map(\.isAvailable) == [true, true])
    }

    @Test(arguments: [false, true], [false, true])
    func undoOnASilentDiskKeepsTheLostOriginalAndItsReplacement(removeOriginal: Bool, afterRest: Bool) async throws {
        let time = TestClock()
        let workspace = afterRest ? Workspace(name: "Work", coat: .mike) : nil
        let cat = Cat(workspace, storage: files.storage, clock: time.clock)
        let shelf = cat.shelf
        shelf.volumeOf = { _ in "server" }
        let original = FileReference(url: try files.makeFile("report.txt", contents: "ORIGINAL"))
        let other = try files.makeFile("other.txt", contents: "OTHER")
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: other.path)
        shelf.append([.file(original)])
        try FileManager.default.removeItem(at: original.url)
        try FileManager.default.moveItem(at: other, to: original.url)
        let replacement = FileReference(url: original.url)
        shelf.append([.file(replacement)])
        try #require(shelf.items.map(\.problem) == [.unverified, nil])
        cat.remove([removeOriginal ? original.id : replacement.id])

        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        try #require(shelf.volumes.start(on: "server") { answer.wait() } != nil)
        if afterRest {
            cat.rest()
            cat.wake()
        }
        shelf.refreshFiles()
        time.advance(by: 1)
        try #require(shelf.items.first?.problem == .unanswered)
        cat.undoRemoval()
        #expect(shelf.items.map(\.id) == [original.id, replacement.id])
        #expect(shelf.items.map(\.problem) == [.unanswered, .unanswered])

        answer.signal()
        try await waitUntil { !shelf.volumes.hasPendingAnswers }
        #expect(shelf.items.map(\.id) == [original.id, replacement.id])
        #expect(shelf.items.map(\.problem) == [.unverified, nil])
        #expect(try String(contentsOf: original.url, encoding: .utf8) == "OTHER")
    }

    @Test func droppingAReplacementWhileWaitingDoesNotMergeItIntoTheLostOriginal() async throws {
        let time = TestClock()
        let shelf = Shelf(clock: time.clock)
        shelf.volumeOf = { _ in "server" }
        let original = FileReference(url: try files.makeFile("report.txt"))
        shelf.append([.file(original)])
        try FileManager.default.removeItem(at: original.url)
        try await shelf.refreshFilesAndWait()
        try #require(shelf.items.first?.problem == .missing)

        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        try #require(shelf.volumes.start(on: "server") { answer.wait() } != nil)
        shelf.refreshFiles()
        time.advance(by: 1)
        let replacement = FileReference(unchecked: try files.makeFile("report.txt", contents: "OTHER"))
        #expect(shelf.append([.file(replacement)]).addedCount == 1)
        #expect(shelf.items.map(\.problem) == [.unanswered, .unanswered])
        answer.signal()
        try await waitUntil { !shelf.volumes.hasPendingAnswers }
        #expect(shelf.items.map(\.id) == [original.id, replacement.id])
        #expect(shelf.items.map(\.problem) == [.unverified, nil])
    }

    @Test func anEarlierAnswerDoesNotClearAWarningWhileTheSameDiskIsStillSilent() async throws {
        let time = TestClock()
        let shelf = Shelf(clock: time.clock)
        shelf.volumeOf = { _ in "server" }
        let first = FileReference(url: try files.makeFile("first.txt"))
        let second = FileReference(url: try files.makeFile("second.txt"))
        shelf.append([.file(first), .file(second)])
        let early = DispatchSemaphore(value: 0), late = DispatchSemaphore(value: 0)
        let started = DispatchGroup()
        defer { early.signal(); late.signal() }
        try #require(shelf.volumes.start(on: "server") { early.wait() } != nil)
        shelf.refreshFiles()
        started.enter()
        try #require(shelf.volumes.start(on: "server") { started.leave(); late.wait() } != nil)
        try #require(shelf.refreshedItem(id: first.id)?.problem == .unanswered)
        time.advance(by: 1)
        try #require(shelf.items.map(\.problem) == [.unanswered, .unanswered])
        early.signal()
        try await waitUntil { started.wait(timeout: .now()) == .success }
        await drainMainQueue()
        #expect(shelf.items.map(\.problem) == [.unanswered, .unanswered])
        late.signal()
        try await waitUntil { !shelf.volumes.hasPendingAnswers }
        #expect(shelf.items.map(\.isAvailable) == [true, true])
    }

    @Test func aFileDroppedWhileItsDiskIsSilentIsCheckedEvenIfTheMountGoesAway() async throws {
        let time = TestClock()
        let shelf = Shelf(clock: time.clock)
        var mount = "server"
        shelf.volumeOf = { _ in mount }
        let first = FileReference(url: try files.makeFile("first.txt"))
        shelf.append([.file(first)])
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        try #require(shelf.volumes.start(on: mount) { answer.wait() } != nil)
        shelf.refreshFiles()
        time.advance(by: 1)
        let second = FileReference(unchecked: try files.makeFile("second.txt"))
        shelf.append([.file(second)])
        try #require(shelf.items.map(\.problem) == [.unanswered, .unanswered])

        // An unchecked URL now belongs to the mount point above the one that disappeared.
        mount = "/"
        try FileManager.default.removeItem(at: second.url)
        answer.signal()
        try await waitUntil { !shelf.volumes.hasPendingAnswers }
        #expect(shelf.items.map(\.problem) == [nil, .missing])
    }

    @Test func anAnswerWaitingForTheMainQueueDoesNotMakeADiskUnresponsive() throws {
        let time = TestClock()
        let shelf = Shelf(clock: time.clock)
        let file = FileReference(url: try files.makeFile("near.txt"))
        shelf.append([.file(file)])
        shelf.refreshFiles()
        try shelf.finishChecks(on: shelf.volumeOf(file))
        // While the main queue is still occupied by another action, the local disk has already answered.
        time.advance(by: 1)
        #expect(shelf.items[0].isAvailable)
        #expect(shelf.refreshedItem(id: file.id)?.isAvailable == true)
    }

    @Test func movingAFolderBackBeforeHandingOutItsFileOverridesAnEarlierLook() async throws {
        let folder = try files.storage.makeFolder()
        let url = folder.appendingPathComponent("file.txt")
        try Data("original".utf8).write(to: url)
        let file = FileReference(url: url)
        shelf.append([.file(file)])
        let volume = shelf.volumeOf(file)
        let away = files.storage.root.appendingPathComponent("away")
        try FileManager.default.moveItem(at: folder, to: away)
        shelf.refreshFiles()
        try shelf.finishChecks(on: volume)
        try FileManager.default.moveItem(at: away, to: folder)
        try #require(shelf.refreshedItem(id: file.id)?.url == url)
        try await waitUntil { !shelf.volumes.hasPendingAnswer(volume) }
        #expect(shelf.items[0].url == url)
    }

    @Test func reenteringDuringACheckCatchesALaterRename() async throws {
        let file = FileReference(url: try files.makeFile("one.txt"))
        shelf.append([.file(file)])
        let volume = shelf.volumeOf(file)
        let two = files.storage.root.appendingPathComponent("two.txt")
        let three = files.storage.root.appendingPathComponent("three.txt")
        var names: [String] = []
        shelf.onChange = { [unowned shelf] in names.append(shelf.items[0].name) }
        try FileManager.default.moveItem(at: file.url, to: two)
        shelf.refreshFiles()
        try shelf.finishChecks(on: volume)
        try FileManager.default.moveItem(at: two, to: three)
        for _ in 0..<20 { shelf.refreshFiles() }
        #expect(names.isEmpty)
        try await waitUntil { !shelf.volumes.hasPendingAnswer(volume) }
        #expect(names == ["two.txt", "three.txt"])
    }

    @Test func aPendingCheckCannotRestoreARemovedItemOrAnEarlierCover() async throws {
        let file = FileReference(url: try files.makeFile("one.txt"))
        let gone = FileReference(url: try files.makeFile("gone.txt"))
        shelf.append([.file(file), .file(gone)])
        let volume = shelf.volumeOf(file)
        var rewrites: [[ShelfItem.ID]] = []
        shelf.onRewrite = { rewrites.append($0.map(\.id)) }
        try Data("first write".utf8).write(to: file.url)
        try FileManager.default.removeItem(at: gone.url)
        shelf.refreshFiles()
        try shelf.finishChecks(on: volume)
        shelf.remove([gone.id])
        try Data("second write".utf8).write(to: file.url)
        let latest = try #require(shelf.refreshedItem(id: file.id))
        try #require(latest.version != file.version)
        try await waitUntil { !shelf.volumes.hasPendingAnswer(volume) }
        #expect(shelf.items.map(\.id) == [file.id])
        #expect(shelf.items[0].version == latest.version)
        #expect(rewrites == [[file.id]])
    }

    /// Each change calls for another look, and a slow server would take its time for every one.
    @Test func looksAfterAChangeShareOneWait() throws {
        let near = FileReference(url: try files.makeFile("near.txt"))
        let far = FileReference(url: try files.makeFile("far.txt"))
        shelf.append([.file(near), .file(far)])
        var changes = 0
        shelf.onChange = { changes += 1 }
        shelf.volumeOf = { [volumes = shelf.volumes] reference in
            guard reference.id == far.id else { return "near" }
            _ = volumes.start(on: "far") { Thread.sleep(forTimeInterval: 0.9) }
            return "far"
        }
        try FileManager.default.moveItem(at: far.url, to: far.url.deletingLastPathComponent().appendingPathComponent("moved.txt"))
        let start = ContinuousClock.now
        let found = shelf.refreshedItems([near.id, far.id])
        // Two looks that both wait take 1.8 seconds.
        #expect(ContinuousClock.now - start < .milliseconds(1400))
        #expect(changes == 2 && found.map(\.problem) == [nil, .unanswered] && found[1].name == "moved.txt")
    }

    @Test func takingOutAnotherItemAtTheOldPathKeepsTheTrashedOriginal() async throws {
        let directory = try files.storage.directory()
        let trash = directory.appendingPathComponent(".Trash", isDirectory: true)
        let trashed = trash.appendingPathComponent("report.txt")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        let other = try files.makeFile("other.txt", contents: "OTHER")
        shelf.append([.file(FileReference(url: original)), .file(FileReference(url: other))])

        try FileManager.default.moveItem(at: original, to: trashed)
        try FileManager.default.moveItem(at: other, to: original)
        try await shelf.refreshFilesAndWait()
        #expect(shelf.items.map(\.isAvailable) == [false, true])
        shelf.remove(shelf.items.filter(\.isAvailable).map(\.id))
        #expect(shelf.items.map(\.isAvailable) == [false])

        try FileManager.default.moveItem(at: trashed, to: other)
        try await shelf.refreshFilesAndWait()
        let restored = try #require(shelf.items.first)
        #expect(restored.isAvailable)
        #expect(try String(contentsOf: restored.url, encoding: .utf8) == "ORIGINAL")
    }

    @Test func movingOpenedOriginalsKeepsObservingTheCardsAlreadyThere() async throws {
        let source = Shelf(followsSaves: true)
        let urls = try ["one.txt", "two.txt"].map { try files.makeFile($0, contents: "before") }
        let opened = urls.map { FileReference(url: $0) }
        let existing = urls.map { FileReference(url: $0) }
        shelf.append(existing.map(ShelfItem.file))
        source.append(opened.map(ShelfItem.file))
        for reference in opened { source.observeSaves(of: reference) }
        try #require(urls.allSatisfy { presenterCount(at: $0) == 1 })
        let removal = try #require(source.removeForUndo(opened.map(\.id)))
        shelf.append(removal.items, takingOver: removal)
        #expect(shelf.items.map(\.id) == existing.map(\.id))
        try #require(urls.allSatisfy { presenterCount(at: $0) == 1 })

        let draft = try files.makeFile("draft.txt", contents: "after")
        try await coordinatedWrite(to: urls[1]) { url in
            _ = try FileManager.default.replaceItemAt(url, withItemAt: draft)
        }
        try await waitUntil { shelf.items.last?.identity == FileIdentity(urls[1]) }
        let saved = try #require(shelf.refreshedItem(id: existing[1].id))
        #expect(saved.isAvailable && saved.identity != opened[1].identity)
        #expect(try String(contentsOf: saved.url, encoding: .utf8) == "after")
    }

    @Test func consecutiveSavesKeepTheOpenedCardAndRefreshItsContents() async throws {
        let original = FileReference(url: try files.makeFile("report.html"))
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        var changes = 0
        shelf.onChange = { changes += 1 }

        for (index, contents) in ["FIRST", "SECOND"].enumerated() {
            let replacement = try files.makeFile("new.html", contents: contents)
            let previous = shelf.items.first?.identity
            try await coordinatedWrite(to: original.url) { url in
                _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
            }
            try await waitUntil { changes > index }
            #expect(changes == index + 1)
            #expect(shelf.items.map(\.id) == [original.id])
            let item = try #require(shelf.refreshedItem(id: original.id))
            try #require(item.isAvailable)
            #expect(item.identity != previous)
            #expect(item.identity == FileIdentity(original.url))
            #expect(try String(contentsOf: item.url, encoding: .utf8) == contents)
            #expect(shelf.markdown(for: [original.id]).body.contains(contents))
        }
        let moved = files.storage.root.appendingPathComponent("moved.html")
        try FileManager.default.moveItem(at: original.url, to: moved)
        try Data("OTHER".utf8).write(to: original.url)
        let latest = try #require(shelf.refreshedItem(id: original.id))
        #expect(latest.name == "moved.html")
        #expect(try String(contentsOf: latest.url, encoding: .utf8) == "SECOND")
    }

    /// The second one asks for the file before the shelf has looked at what the first one left.
    @Test func savesWithoutAPauseAreAllFollowed() async throws {
        let original = FileReference(url: try files.makeFile("report.txt"))
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        let drafts = try (1...4).map { try files.makeFile("draft\($0).txt", contents: "\($0)") }
        for draft in drafts {
            try await coordinatedWrite(to: original.url) { _ = try FileManager.default.replaceItemAt($0, withItemAt: draft) }
        }
        try await waitUntil { shelf.items.first?.identity == FileIdentity(original.url) }
        let saved = try #require(shelf.refreshedItem(id: original.id))
        #expect(saved.isAvailable && presenterCount(at: original.url) == 1)
        #expect(try String(contentsOf: saved.url, encoding: .utf8) == "4")
    }

    @Test func aLaterWriteCannotAdoptAnUncoordinatedReplacement() async throws {
        let original = FileReference(url: try files.makeFile("report.txt"))
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        try FileManager.default.removeItem(at: original.url)
        try Data("OTHER".utf8).write(to: original.url)
        try await coordinatedWrite(to: original.url) { url in
            try Data("STILL OTHER".utf8).write(to: url)
        }
        #expect(shelf.refreshedItem(id: original.id)?.isAvailable == false)
    }

    @Test(arguments: [false, true])
    func coordinatedSwapCannotReplaceAMovedOrDeletedOriginal(move: Bool) async throws {
        let original = FileReference(url: try files.makeFile("report.txt", contents: "ORIGINAL"))
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        try await coordinatedWrite(to: original.url) { url in
            if move {
                try FileManager.default.moveItem(at: url, to: moved)
                try FileManager.default.copyItem(at: moved, to: url)
                let created = try #require(moved.resourceValues(forKeys: [.creationDateKey]).creationDate)
                try #require(url.resourceValues(forKeys: [.creationDateKey]).creationDate == created)
            } else {
                try FileManager.default.removeItem(at: url)
            }
            try Data("OTHER".utf8).write(to: url)
        }
        try await waitUntil { presenterCount(at: original.url) == 0 }
        let item = try #require(shelf.refreshedItem(id: original.id))
        #expect(item.identity == original.identity)
        #expect(item.isAvailable == move)
        if move { #expect(try String(contentsOf: item.url, encoding: .utf8) == "ORIGINAL") }
    }

    /// A safe save keeps the date as Foundation reads it. A file made less than a microsecond later is another one.
    @Test func aCoordinatedReplacementNeedsExactlyTheSameCreationDate() async throws {
        let original = FileReference(url: try files.makeFile("report.txt", contents: "ORIGINAL"))
        let created = try #require(original.identity).creationDate
        #expect(try original.url.resourceValues(forKeys: [.creationDateKey]).creationDate == created)
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        let seconds = created.timeIntervalSinceReferenceDate
        let other = Date(timeIntervalSinceReferenceDate: seconds + 5 * seconds.ulp)
        try await coordinatedWrite(to: original.url) { url in
            try FileManager.default.removeItem(at: url)
            try Data("OTHER".utf8).write(to: url)
            try FileManager.default.setAttributes([.creationDate: other], ofItemAtPath: url.path)
        }
        try await waitUntil { presenterCount(at: original.url) == 0 }
        #expect(FileIdentity(original.url)?.creationDate == other)
        #expect(shelf.refreshedItem(id: original.id)?.isAvailable == false)
    }

    @Test func deletionNoticeRejectsEvenAReplacementWithTheSameCreationDate() async throws {
        let original = FileReference(url: try files.makeFile("report.txt"))
        let replacement = try files.makeFile("other.txt", contents: "OTHER")
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        try await coordinatedWrite(to: original.url, options: .forReplacing) { url in
            _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        }
        #expect(presenterCount(at: original.url) == 0)
        #expect(shelf.refreshedItem(id: original.id)?.isAvailable == false)
    }

    /// The app can have the file while the shelf still waits for the server.
    @Test func savesOfAnOriginalWithALateServerAreFollowed() async throws {
        let original = FileReference(url: try files.makeFile("report.txt", contents: "FIRST"))
        shelf.append([.file(original)])
        let answered = DispatchSemaphore(value: 0)
        let work = shelf.volumes.start(on: shelf.volumeOf(original)) { answered.wait() }
        try #require(work != nil)
        let late = try #require(shelf.refreshedItem(id: original.id)?.original)
        shelf.observeSaves(of: late)
        answered.signal()
        #expect(late.problem == .unanswered && presenterCount(at: original.url) == 1)
        try await waitUntil { shelf.items.first?.isAvailable == true }

        let draft = try files.makeFile("draft.txt", contents: "SECOND")
        try await coordinatedWrite(to: original.url) { _ = try FileManager.default.replaceItemAt($0, withItemAt: draft) }
        try await waitUntil { shelf.items.first?.identity == FileIdentity(original.url) }
        #expect(shelf.refreshedItem(id: original.id)?.isAvailable == true)
    }

    @Test func observesOnlyOpenedRegularFilesUntilRemoval() throws {
        let first = FileReference(url: try files.makeFile("first.txt"))
        let last = FileReference(url: try files.makeFile("last.txt"))
        let folder = FileReference(url: files.storage.root)
        shelf.append([.file(first), .file(last), .file(folder)])
        shelf.observeSaves(of: first)
        shelf.observeSaves(of: first)
        shelf.observeSaves(of: folder)
        #expect(presenterCount(at: first.url) == 1)
        #expect(presenterCount(at: last.url) == 0)
        #expect(presenterCount(at: folder.url) == 0)

        shelf.observeSaves(of: last)
        shelf.remove([first.id])
        shelf.observeSaves(of: first)
        #expect(presenterCount(at: first.url) == 0)
        #expect(presenterCount(at: last.url) == 1)
        shelf.remove(shelf.items.map(\.id))
        #expect(presenterCount(at: last.url) == 0)
    }
}
