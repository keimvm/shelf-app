import Foundation
import Testing
@testable import Shelf

@MainActor
struct HandedOutFilesTests {
    private let files = TestFiles()
    private let grace = 0.1
    private let handedOut: HandedOutFiles

    init() {
        handedOut = HandedOutFiles(storage: files.storage, grace: grace)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Several looks at the file happen in this time.
    private func waitForLooks() async throws {
        try await Task.sleep(for: .seconds(grace * 5))
    }

    private func waitUntilDeleted(_ url: URL) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while exists(url), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!exists(url))
    }

    private func clone(_ url: URL, to name: String) throws -> URL {
        let copy = try files.storage.directory().appendingPathComponent(name)
        try #require(clonefile(url.path, copy.path, 0) == 0)
        return copy
    }

    @Test func fileStaysUntilItIsReadAndIsThenDeleted() async throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        handedOut.offer([file])
        handedOut.release([file])
        try await waitForLooks()
        try #require(exists(file.url))
        #expect(try Data(contentsOf: file.url) == Data("note".utf8))
        try await waitUntilDeleted(file.url)
    }

    @Test func aReadBeforeTheDragEndsCounts() async throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        handedOut.offer([file])
        _ = try Data(contentsOf: file.url)
        handedOut.release([file])
        try await waitUntilDeleted(file.url)
    }

    @Test func eachFileWaitsForItsOwnReader() async throws {
        let first = try files.storage.write(Data("first".utf8), named: "first.txt")
        let last = try files.storage.write(Data("last".utf8), named: "last.txt")
        handedOut.offer([first, last])
        handedOut.release([first, last])
        _ = try Data(contentsOf: first.url)
        try await waitUntilDeleted(first.url)
        try await waitForLooks()
        #expect(try Data(contentsOf: last.url) == Data("last".utf8))
        try await waitUntilDeleted(last.url)
    }

    @Test func aKeptFileStaysUntilItIsDiscardedAndRead() async throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        handedOut.offer([file])
        handedOut.keep([file])
        _ = try Data(contentsOf: file.url)
        try await waitForLooks()
        try #require(exists(file.url))
        handedOut.discard([file])
        try await waitUntilDeleted(file.url)
    }

    @Test func aDiscardedFileWaitsForTheReceiverOfItsDrag() async throws {
        let kept = try files.storage.write(Data("note".utf8), named: "note.txt")
        let unused = try files.storage.write(Data("unused".utf8), named: "unused.txt")
        handedOut.offer([kept])
        handedOut.keep([kept])
        // A cancelled drag has no receiver.
        handedOut.offer([kept, unused])
        handedOut.discard([kept, unused])
        #expect(!exists(unused.url))
        try await waitForLooks()
        #expect(try Data(contentsOf: kept.url) == Data("note".utf8))
        try await waitUntilDeleted(kept.url)
    }

    /// One read cannot tell which of two receivers it was.
    @Test(arguments: [false, true])
    func aFileHandedOutTwiceIsDeletedOnlyIfTheFirstReceiverHadReadIt(readBetween: Bool) async throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        handedOut.offer([file])
        handedOut.keep([file])
        if readBetween { _ = try Data(contentsOf: file.url) }
        handedOut.offer([file])
        handedOut.release([file])
        _ = try Data(contentsOf: file.url)
        if readBetween { return try await waitUntilDeleted(file.url) }
        try await waitForLooks()
        #expect(exists(file.url))
    }

    @Test func aReplacementOfAReadFileStays() async throws {
        let file = try files.storage.write(Data("note".utf8), named: "note.txt")
        let control = try files.storage.write(Data("control".utf8), named: "control.txt")
        handedOut.offer([file, control])
        handedOut.release([file, control])
        try FileManager.default.removeItem(at: file.url)
        try Data("other".utf8).write(to: file.url)
        _ = try Data(contentsOf: control.url)
        try await waitUntilDeleted(control.url)
        try await waitForLooks()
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
