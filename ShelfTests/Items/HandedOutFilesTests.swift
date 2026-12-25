import Foundation
import Testing
@testable import Shelf

@MainActor
struct HandedOutFilesTests {
    private let files = TestFiles()
    private let time = TestClock()
    private let handedOut: HandedOutFiles

    init() {
        handedOut = HandedOutFiles(storage: files.storage, clock: time.clock)
    }

    private func exists(_ file: GeneratedFile) -> Bool { FileManager.default.fileExists(atPath: file.url.path) }

    private func clone(_ url: URL, to name: String) throws -> URL {
        let copy = try files.storage.directory().appendingPathComponent(name)
        try #require(clonefile(url.path, copy.path, 0) == 0)
        return copy
    }

    /// However long a receiver takes to begin, the file is there.
    @Test func fileStaysUntilItIsReadAndIsThenDeleted() throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        handedOut.offer([file])
        handedOut.release([file])
        time.advance(by: 86_400)
        #expect(try Data(contentsOf: file.url) == Data("note".utf8))
        time.advance(by: HandedOutFiles.longestWait + HandedOutFiles.grace)
        #expect(!exists(file))
    }

    /// A receiver that takes a file bit by bit keeps it from one look to the next.
    @Test func fileStaysAsLongAsEachLookFindsItInUse() throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        handedOut.offer([file])
        handedOut.release([file])
        for _ in 1...5 {
            #expect(try Data(contentsOf: file.url) == Data("note".utf8))
            time.advance(by: HandedOutFiles.grace)
        }
        try #require(exists(file))
        time.advance(by: HandedOutFiles.grace)
        #expect(!exists(file))
    }

    @Test func aReadBeforeTheDragEndsCounts() throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        handedOut.offer([file])
        _ = try Data(contentsOf: file.url)
        handedOut.release([file])
        time.advance(by: 2 * HandedOutFiles.grace - 1)
        #expect(exists(file))
        time.advance(by: 1)
        #expect(!exists(file))
    }

    @Test func eachFileWaitsForItsOwnReader() throws {
        let first = try files.storage.write(Data("first".utf8), named: "first.txt")
        let last = try files.storage.write(Data("last".utf8), named: "last.txt")
        handedOut.offer([first, last])
        handedOut.release([first, last])
        _ = try Data(contentsOf: first.url)
        time.advance(by: 3600)
        #expect(!exists(first))
        #expect(try Data(contentsOf: last.url) == Data("last".utf8))
        time.advance(by: 3600)
        #expect(!exists(last))
    }

    @Test func aCancelledDragProtectsOnlyFilesAlreadyHandedOut() throws {
        let kept = try files.storage.write(Data("note".utf8), named: "note.txt")
        let unused = try files.storage.write(Data("unused".utf8), named: "unused.txt")
        handedOut.keep([kept])
        _ = try Data(contentsOf: kept.url)
        handedOut.offer([kept, unused])
        // No destination accepted the second drag. The user then cleared the shelf.
        handedOut.discard([kept, unused])
        #expect(!exists(unused))
        time.advance(by: 3600)
        #expect(try Data(contentsOf: kept.url) == Data("note".utf8))
        files.storage.removeAll()
        #expect(!exists(kept))
    }

    @Test(arguments: [false, true])
    func onlyThePreviouslyKeptFileStaysAfterAMixedDrag(readBetween: Bool) throws {
        let file = try files.storage.write(Data("first".utf8), named: "first.txt")
        let other = try files.storage.write(Data("second".utf8), named: "second.txt")
        handedOut.keep([file])
        if readBetween { _ = try Data(contentsOf: file.url) }
        handedOut.offer([file, other])
        handedOut.release([file, other])
        _ = try Data(contentsOf: file.url)
        _ = try Data(contentsOf: other.url)
        time.advance(by: 3600)
        #expect(!exists(other))
        #expect(try Data(contentsOf: file.url) == Data("first".utf8))
        files.storage.removeAll()
        #expect(!exists(file))
    }

    @Test func aReplacementOfAReadFileStays() throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        let control = try files.storage.write(Data("control".utf8), named: "control.txt")
        handedOut.offer([file, control])
        handedOut.release([file, control])
        try FileManager.default.removeItem(at: file.url)
        try Data("other".utf8).write(to: file.url)
        _ = try Data(contentsOf: control.url)
        time.advance(by: 3600)
        #expect(!exists(control))
        #expect(try String(contentsOf: file.url, encoding: .utf8) == "other")
    }

    @Test(arguments: [false, true])
    func useIsFoundOnceForEachTime(cloning: Bool) throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt").url
        var use = FileUse(of: file)
        func wasUsed() -> Bool { use.update() }
        #expect(!wasUsed() && !use.isComplete)
        _ = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        #expect(!wasUsed() && !use.isComplete)
        for index in 1...3 {
            if cloning {
                _ = try clone(file, to: "copy\(index).txt")
            } else {
                _ = try Data(contentsOf: file)
            }
            #expect(wasUsed() && use.isComplete)
            #expect(!wasUsed() && use.isComplete)
        }
    }

    @Test func aPackageIsCompleteWhenAllItsFilesWereUsed() throws {
        let package = try files.storage.makeFolder().appendingPathComponent("note.rtfd", isDirectory: true)
        let nested = package.appendingPathComponent("contents", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let text = package.appendingPathComponent("TXT.rtf")
        let picture = nested.appendingPathComponent("picture.jpg")
        let target = try files.makeFile("outside.txt")
        try Data("text".utf8).write(to: text)
        try Data("picture".utf8).write(to: picture)
        try Data().write(to: nested.appendingPathComponent("empty"))
        try FileManager.default.createSymbolicLink(at: package.appendingPathComponent("link"), withDestinationURL: target)
        let before = try FileManager.default.attributesOfItem(atPath: text.path)[.modificationDate] as? Date

        var use = FileUse(of: package)
        func wasUsed() -> Bool { use.update() }
        _ = try FileManager.default.contentsOfDirectory(atPath: package.path)
        #expect(!wasUsed() && !use.isComplete)
        _ = try Data(contentsOf: text)
        #expect(wasUsed() && !use.isComplete)
        try FileManager.default.removeItem(at: picture)
        #expect(wasUsed() && use.isComplete)
        #expect(!wasUsed())
        #expect(try FileManager.default.attributesOfItem(atPath: text.path)[.modificationDate] as? Date == before)
    }
}
