import Foundation
import Testing
@testable import Shelf

@MainActor
final class ShelfRefreshTests: ShelfFixture {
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

    @Test(arguments: [false, true])
    func takingOutTheReplacementKeepsTheMissingOriginal(inTrash: Bool) async throws {
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        let other = try files.makeFile("other.txt", contents: "OTHER")
        let first = FileReference(url: original)
        let second = FileReference(url: other)
        shelf.append([.file(first), .file(second)])

        let trash = files.storage.root.appendingPathComponent(".Trash", isDirectory: true)
        let trashed = trash.appendingPathComponent("report.txt")
        if inTrash {
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: original, to: trashed)
        } else {
            try FileManager.default.removeItem(at: original)
        }
        try FileManager.default.moveItem(at: other, to: original)
        try await shelf.refreshFilesAndWait()
        if !inTrash { #expect(shelf.items.map(\.url) == [original, original]) }
        #expect(shelf.items.map(\.isAvailable) == [false, true])

        let taken = shelf.remove(shelf.items.filter(\.isAvailable).map(\.id))
        #expect(taken.map(\.id) == [second.id])
        #expect(shelf.items.map(\.id) == [first.id])
        #expect(shelf.items.map(\.isAvailable) == [false])
        #expect(try String(contentsOf: original, encoding: .utf8) == "OTHER")

        if inTrash {
            try FileManager.default.moveItem(at: trashed, to: other)
            try await shelf.refreshFilesAndWait()
            let restored = try #require(shelf.items.first)
            #expect(restored.isAvailable && restored.id == first.id)
            #expect(try String(contentsOf: restored.url, encoding: .utf8) == "ORIGINAL")
        }
    }

    @Test func aSlowDiskDoesNotHoldUpTheOtherCardsOrMakeThemLookMissing() async throws {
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
        shelf.volumeOf = { $0.id == far.id ? "far" : "near" }
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        var changes = 0
        shelf.onChange = { [volumes = shelf.volumes] in
            changes += 1
            // The rename has arrived. Hold the server silent for both subsequent checks.
            if changes == 1 { _ = volumes.start(on: "far") { answer.wait() } }
        }
        try FileManager.default.moveItem(at: far.url, to: far.url.deletingLastPathComponent().appendingPathComponent("moved.txt"))
        let start = ContinuousClock.now
        let found = shelf.refreshedItems([near.id, far.id])
        // A fresh one-second budget for each follow-up would take two seconds.
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(900) && elapsed < .milliseconds(1400))
        #expect(changes == 2 && found.map(\.problem) == [nil, .unanswered] && found[1].name == "moved.txt")
    }
}
