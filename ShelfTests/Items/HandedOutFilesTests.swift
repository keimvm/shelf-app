import Foundation
import Testing
@testable import Shelf

@MainActor
struct HandedOutFilesTests {
    private let files = TestFiles()
    private let time = TestClock()
    private let cat: Cat

    init() {
        cat = Cat(storage: files.storage, clock: time.clock)
    }

    private func exists(_ file: GeneratedFile) -> Bool { FileManager.default.fileExists(atPath: file.url.path) }

    @Test func aReadDuringTheDragDoesNotStartTheDeadlineEarly() throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        cat.shelf.append([.generated(file, .text)])
        let drag = try #require(Handover([file.id], from: cat))
        #expect(try file.readText() == "note")
        time.advance(by: 60)
        drag.finish(accepted: true)
        #expect(cat.shelf.items.isEmpty)
        time.advance(by: 86_400 - 1)
        #expect(try file.readText() == "note")
        time.advance(by: 1)
        #expect(!exists(file))
    }

    @Test func cancellingLeavesTheFileUnchangedAndOnTheShelf() throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        cat.shelf.append([.generated(file, .text)])
        let version = try #require(FileIdentity(file.url)?.version)
        let drag = try #require(Handover([file.id], from: cat))
        drag.finish(accepted: false)
        time.advance(by: HandedOutFiles.retention)
        #expect(cat.shelf.items.map(\.id) == [file.id])
        #expect(FileIdentity(file.url)?.version == version)
        #expect(try file.readText() == "note")
    }

    @Test func unreadAndEmptyFilesExpireWithTheirOwnDrag() throws {
        let first = try files.storage.write(Data("first".utf8), named: "first.txt")
        let empty = try files.storage.write(Data(), named: "empty.txt")
        let last = try files.storage.write(Data("last".utf8), named: "last.txt")
        cat.handedOut.release([first, empty])
        time.advance(by: 3600)
        cat.handedOut.release([last])
        time.advance(by: HandedOutFiles.retention - 3600)
        #expect(!exists(first) && !exists(empty) && exists(last))
        time.advance(by: 3600)
        #expect(!exists(last))
    }

    @Test func aCloneAndRepeatedReadsDoNotChangeTheDeadline() throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        cat.handedOut.release([file])
        let copy = try files.storage.directory().appendingPathComponent("copy.txt")
        try #require(clonefile(file.url.path, copy.path, 0) == 0)
        time.advance(by: 120)
        #expect(try file.readText() == "note")
        time.advance(by: HandedOutFiles.retention - 121)
        #expect(try file.readText() == "note")
        time.advance(by: 1)
        #expect(!exists(file))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "note")
    }

    @Test func aCancelledDragProtectsOnlyFilesAlreadyHandedOut() throws {
        let kept = try files.storage.write(Data("note".utf8), named: "note.txt")
        let unused = try files.storage.write(Data("unused".utf8), named: "unused.txt")
        cat.shelf.append([.generated(kept, .text), .generated(unused, .text)])
        cat.keepsItems = true
        let first = try #require(Handover([kept.id], from: cat))
        first.finish(accepted: true)
        cat.keepsItems = false
        let cancelled = try #require(Handover([kept.id, unused.id], from: cat))
        cancelled.finish(accepted: false)
        cat.clear()
        time.advance(by: Cat.undoInterval)
        #expect(!exists(unused))
        time.advance(by: HandedOutFiles.retention)
        #expect(try kept.readText() == "note")
        files.storage.removeAll()
        #expect(!exists(kept))
    }

    @Test func onlyThePreviouslyKeptFileStaysAfterAMixedDragExpires() throws {
        let file = try files.storage.write(Data("first".utf8), named: "first.txt")
        let other = try files.storage.write(Data("second".utf8), named: "second.txt")
        cat.handedOut.keep([file])
        cat.handedOut.release([file, other])
        time.advance(by: 120)
        #expect(try file.readText() == "first" && other.readText() == "second")
        time.advance(by: HandedOutFiles.retention - 120)
        #expect(!exists(other))
        #expect(try file.readText() == "first")
        files.storage.removeAll()
        #expect(!exists(file))
    }

    @Test func aReplacementAtTheSamePathStays() throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        let control = try files.storage.write(Data("control".utf8), named: "control.txt")
        cat.handedOut.release([file, control])
        try FileManager.default.removeItem(at: file.url)
        try Data("other".utf8).write(to: file.url)
        time.advance(by: HandedOutFiles.retention)
        #expect(!exists(control))
        #expect(try String(contentsOf: file.url, encoding: .utf8) == "other")
    }

    @Test func aPackageExpiresEvenWhenOnlyPartWasRead() throws {
        let folder = try files.storage.makeFolder()
        let package = folder.appendingPathComponent("note.rtfd", isDirectory: true)
        let nested = package.appendingPathComponent("contents", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let text = package.appendingPathComponent("TXT.rtf")
        let picture = nested.appendingPathComponent("picture.jpg")
        try Data("text".utf8).write(to: text)
        try Data("picture".utf8).write(to: picture)
        try Data().write(to: nested.appendingPathComponent("empty"))
        let file = GeneratedFile(url: package)
        try files.storage.record(file)
        cat.handedOut.release([file])
        #expect(try String(contentsOf: text, encoding: .utf8) == "text")
        time.advance(by: 120)
        #expect(try String(contentsOf: text, encoding: .utf8) == "text")
        #expect(FileManager.default.fileExists(atPath: picture.path))
        time.advance(by: HandedOutFiles.retention - 120)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func expiryKeepsTheFolderForAPendingPromise() async throws {
        let receiver = try cat.reader.receive(["one.txt", "two.txt"], into: cat.shelf)
        let first = try receiver.writeNextFile()
        await receiver.deliver(to: cat.reader)
        let drag = try #require(Handover(cat.shelf.items.map(\.id), from: cat))
        drag.finish(accepted: true)
        time.advance(by: HandedOutFiles.retention)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        let second = try receiver.writeNextFile()
        await receiver.deliver(to: cat.reader)
        #expect(cat.shelf.items.map(\.url) == [second])
        #expect(try String(contentsOf: second, encoding: .utf8) == "promised contents")
        cat.clear()
        cat.finishRemoval()
        #expect(!FileManager.default.fileExists(atPath: second.deletingLastPathComponent().path))
    }
}
