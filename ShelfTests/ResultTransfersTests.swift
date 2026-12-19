import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Shelf

@MainActor
final class ResultTransfersTests {
    private let files = TestFiles()
    private let transfers = ResultTransfers()
    private let manager = FileManager.default

    private func write(
        _ provider: NSFilePromiseProvider, to url: URL, duringCompletion: @escaping @MainActor () -> Void = {}
    ) throws {
        let delegate = try #require(provider.delegate)
        var replies: [Error?] = []
        delegate.filePromiseProvider(provider, writePromiseTo: url) { error in
            MainActor.assumeIsolated {
                replies.append(error)
                duringCompletion()
            }
        }
        try #require(replies.count == 1)
        if let error = replies[0] { throw error }
    }

    @Test func tenCopiesUseTheSameBytesWithoutOfferingASenderFile() throws {
        let text = "<p>棚 🗂️</p>\r\n" + String(repeating: "x", count: 1_000_000) + "\n"
        let html = HTMLResult(text: text)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var copies: [URL] = []
        for _ in 1...10 {
            let folder = try files.storage.makeFolder()
            let offer = transfers.offer(html)
            let provider = offer.provider
            let delegate = try #require(provider.delegate)
            #expect(provider.fileType == UTType.html.identifier)
            #expect(!provider.writableTypes(for: board).contains(.fileURL))
            #expect(delegate.filePromiseProvider(provider, fileNameForType: provider.fileType) == "index.html")
            let queue = try #require(delegate.operationQueue?(for: provider))
            #expect(queue !== OperationQueue.main)
            #expect(try manager.contentsOfDirectory(atPath: folder.path).isEmpty)

            let url = folder.appendingPathComponent("index.html")
            try write(provider, to: url)
            offer.end(.copy)
            copies.append(url)
            #expect(transfers.counts == (waiting: 0, writing: 0))
        }
        for url in copies {
            #expect(try Data(contentsOf: url) == Data(text.utf8))
        }
    }

    @Test func clearingTheShelfAndRestartingCannotReclaimTheRecipientsCopy() throws {
        let source = TestFiles()
        let shelf = ShelfController(storage: source.storage)
        let text = "一行目\r\n二行目\n"
        let input = try source.storage.write(Data(text.utf8), named: "source.txt")
        shelf.shelf.append([.generated(input, .text)])
        let html = HTMLResult(text: try input.readText())
        let first = transfers.offer(html)
        let delayed = transfers.offer(html)
        first.end(.copy)
        delayed.end(.copy)
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        try write(first.provider, to: copy)
        #expect(shelf.shelf.items.map(\.id) == [input.id])
        #expect(try manager.contentsOfDirectory(atPath: source.storage.root.path) == ["source.txt"])

        shelf.clear()
        #expect(!manager.fileExists(atPath: input.url.path))
        let next = try files.storage.makeFolder().appendingPathComponent("index.html")
        try write(delayed.provider, to: next)
        source.storage.removeAll()
        TemporaryStorage(root: source.storage.root).removeAll()
        #expect(!manager.fileExists(atPath: source.storage.root.path))
        #expect(try Data(contentsOf: copy) == Data(text.utf8))
        #expect(try Data(contentsOf: next) == Data(text.utf8))
    }

    @Test func delayedRequestKeepsTheOldResultAfterRegeneration() throws {
        var html = HTMLResult(text: "first")
        let provider: NSFilePromiseProvider
        do {
            let old = transfers.offer(html)
            old.end(.copy)
            provider = old.provider
        }
        html = HTMLResult(text: "second")
        let next = transfers.offer(html)
        let first = try files.storage.makeFolder().appendingPathComponent("index.html")
        let second = try files.storage.makeFolder().appendingPathComponent("index.html")
        try write(next.provider, to: second)
        next.end(.copy)
        #expect(transfers.counts == (waiting: 1, writing: 0))
        try write(provider, to: first)
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(try Data(contentsOf: first) == Data("first".utf8))
        #expect(try Data(contentsOf: second) == Data("second".utf8))
    }

    @Test func terminationReceivesChangesInTheModalRunLoop() throws {
        var notified = false
        let transfers = ResultTransfers { notified = true }
        let offer = transfers.offer(HTMLResult(text: "page"))
        offer.end(.copy)
        RunLoop.main.run(mode: .modalPanel, before: Date())
        #expect(notified)

        let url = try files.storage.directory().appendingPathComponent("index.html")
        try write(offer.provider, to: url) {
            RunLoop.main.run(mode: .modalPanel, before: Date())
            notified = false
        }
        RunLoop.main.run(mode: .modalPanel, before: Date())
        #expect(notified)
        #expect(transfers.counts == (waiting: 0, writing: 0))
    }

    @Test func cancellingOneDragAndThenAllWaitingRejectsLateRequests() throws {
        let html = HTMLResult(text: "page")
        let cancelled = transfers.offer(html)
        let accepted = transfers.offer(html)
        let url = try files.storage.directory().appendingPathComponent("index.html")
        cancelled.end([])
        accepted.end(.copy)
        #expect(transfers.counts == (waiting: 1, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try write(cancelled.provider, to: url) }
        transfers.cancelWaiting()
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try write(accepted.provider, to: url) }
        #expect(!manager.fileExists(atPath: url.path))
    }

    @Test func cancellationAndDuplicatesCannotEndAWriteInsideItsCompletion() throws {
        let active = transfers.offer(HTMLResult(text: "first"))
        let waiting = transfers.offer(HTMLResult(text: "second"))
        let folder = try files.storage.directory()
        let original = folder.appendingPathComponent("index.html")
        let duplicate = folder.appendingPathComponent("other.html")
        try write(active.provider, to: original) { [self] in
            #expect(transfers.counts == (waiting: 1, writing: 1))
            active.end([])
            transfers.cancelWaiting()
            #expect(throws: CocoaError(.userCancelled)) { try write(active.provider, to: duplicate) }
            #expect(transfers.counts == (waiting: 0, writing: 1))
        }
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try write(active.provider, to: duplicate) }
        #expect(throws: CocoaError(.userCancelled)) { try write(waiting.provider, to: duplicate) }
        #expect(!manager.fileExists(atPath: duplicate.path))
        #expect(try Data(contentsOf: original) == Data("first".utf8))
    }

    @Test func existingFileAndSymbolicLinkSurviveFailedTransfers() throws {
        let folder = try files.storage.directory()
        let original = folder.appendingPathComponent("index.html")
        let link = folder.appendingPathComponent("link.html")
        try Data("original".utf8).write(to: original)
        try manager.createSymbolicLink(at: link, withDestinationURL: original)
        for url in [original, link] {
            let offer = transfers.offer(HTMLResult(text: "new"))
            #expect(throws: POSIXError(.EEXIST)) { try write(offer.provider, to: url) }
            #expect(transfers.counts == (waiting: 0, writing: 0))
        }
        #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == original.path)
        #expect(try Data(contentsOf: original) == Data("original".utf8))
    }
}
