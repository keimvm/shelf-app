import AppKit
import os
import Testing
import UniformTypeIdentifiers
@testable import Shelf

@MainActor
final class ResultTransfersTests {
    private let files = TestFiles()
    private let transfers = ResultTransfers()
    private let manager = FileManager.default

    @Test func tenCopiesUseTheSameBytesWithoutOfferingASenderFile() throws {
        let text = "<p>棚 🗂️</p>\r\n" + String(repeating: "x", count: 1_000_000) + "\n"
        let html = FileResult.html(text)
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
            try provider.write(to: url)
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
        let shelf = ShelfController(testing: source.storage, transfers: transfers)
        let text = "一行目\r\n二行目\n"
        let input = try source.storage.write(Data(text.utf8), named: "source.txt")
        shelf.current.shelf.append([.generated(input, .text)])
        let html = FileResult.html(try input.readText())
        let first = transfers.offer(html)
        let delayed = transfers.offer(html)
        first.end(.copy)
        delayed.end(.copy)
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        try first.provider.write(to: copy)
        #expect(shelf.current.shelf.items.map(\.id) == [input.id])
        #expect(try manager.contentsOfDirectory(atPath: source.storage.root.path) == ["source.txt"])

        let active = transfers.offer(html)
        active.end(.copy)
        let concurrent = try files.storage.makeFolder().appendingPathComponent("index.html")
        try active.provider.write(to: concurrent) { [transfers] in
            shelf.current.clear()
            shelf.current.finishRemoval()
            #expect(transfers.counts == (waiting: 1, writing: 1))
        }
        #expect(transfers.counts == (waiting: 1, writing: 0))
        #expect(!manager.fileExists(atPath: input.url.path))
        let next = try files.storage.makeFolder().appendingPathComponent("index.html")
        try delayed.provider.write(to: next)
        source.storage.removeAll()
        TemporaryStorage(root: source.storage.root).removeAll()
        #expect(!manager.fileExists(atPath: source.storage.root.path))
        #expect(try Data(contentsOf: copy) == Data(text.utf8))
        #expect(try Data(contentsOf: concurrent) == Data(text.utf8))
        #expect(try Data(contentsOf: next) == Data(text.utf8))
    }

    @Test func delayedRequestKeepsTheOldResultAfterRegeneration() throws {
        var html = FileResult.html("first")
        let provider: NSFilePromiseProvider
        do {
            let old = transfers.offer(html)
            old.end(.copy)
            provider = old.provider
        }
        html = FileResult.html("second")
        let next = transfers.offer(html)
        let first = try files.storage.makeFolder().appendingPathComponent("index.html")
        let second = try files.storage.makeFolder().appendingPathComponent("index.html")
        try next.provider.write(to: second)
        next.end(.copy)
        #expect(transfers.counts == (waiting: 1, writing: 0))
        try provider.write(to: first)
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(try Data(contentsOf: first) == Data("first".utf8))
        #expect(try Data(contentsOf: second) == Data("second".utf8))
    }

    @Test func terminationReceivesChangesInTheModalRunLoop() throws {
        var notified = false
        let transfers = ResultTransfers { _ in notified = true }
        let offer = transfers.offer(FileResult.html("page"))
        offer.end(.copy)
        runMainLoopOnce(in: .modalPanel)
        #expect(notified)

        let url = try files.storage.directory().appendingPathComponent("index.html")
        try offer.provider.write(to: url) {
            runMainLoopOnce(in: .modalPanel)
            notified = false
        }
        runMainLoopOnce(in: .modalPanel)
        #expect(notified)
        #expect(transfers.counts == (waiting: 0, writing: 0))
    }

    @Test func cancellingOneDragAndThenAllWaitingRejectsLateRequests() throws {
        let html = FileResult.html("page")
        let cancelled = transfers.offer(html)
        let accepted = transfers.offer(html)
        let url = try files.storage.directory().appendingPathComponent("index.html")
        cancelled.end([])
        accepted.end(.copy)
        #expect(transfers.counts == (waiting: 1, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try cancelled.provider.write(to: url) }
        transfers.cancelWaiting()
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try accepted.provider.write(to: url) }
        #expect(!manager.fileExists(atPath: url.path))
    }

    enum Ending: CaseIterable { case dragCancelled, allCancelled, written, failed }

    /// The pasteboard keeps the provider until the next drag. A ZIP would take up gigabytes of the disk until then.
    @Test(arguments: Ending.allCases)
    func aFinishedTransferLetsGoOfItsResultWhileThePasteboardKeepsTheProvider(_ ending: Ending) throws {
        let isReleased = OSAllocatedUnfairLock(initialState: false)
        func offer() -> ResultTransfers.Offer {
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: 100_000, alignment: 1)
            bytes.initializeMemory(as: UInt8.self, repeating: 0x78, count: 100_000)
            let data = Data(bytesNoCopy: bytes, count: 100_000, deallocator: .custom { bytes, _ in
                bytes.deallocate()
                isReleased.withLock { $0 = true }
            })
            return transfers.offer(FileResult(name: "Okineko.zip", type: .zip, data: data))
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let transfer = offer()
        board.clearContents()
        #expect(board.writeObjects([transfer.provider]))
        #expect(!isReleased.withLock { $0 })
        let url = try files.storage.directory().appendingPathComponent("Okineko.zip")
        if ending != .dragCancelled { transfer.end(.copy) }
        switch ending {
        case .dragCancelled: transfer.end([])
        case .allCancelled: transfers.cancelWaiting()
        case .written: try transfer.provider.write(to: url)
        case .failed:
            try Data().write(to: url)
            #expect(throws: POSIXError(.EEXIST)) { try transfer.provider.write(to: url) }
        }
        #expect(isReleased.withLock { $0 })
    }

    @Test func cancellationAndDuplicatesCannotEndAWriteInsideItsCompletion() throws {
        let active = transfers.offer(FileResult.html("first"))
        let waiting = transfers.offer(FileResult.html("second"))
        let folder = try files.storage.directory()
        let original = folder.appendingPathComponent("index.html")
        let duplicate = folder.appendingPathComponent("other.html")
        try active.provider.write(to: original) { [self] in
            #expect(transfers.counts == (waiting: 1, writing: 1))
            active.end([])
            transfers.cancelWaiting()
            #expect(throws: CocoaError(.userCancelled)) { try active.provider.write(to: duplicate) }
            #expect(transfers.counts == (waiting: 0, writing: 1))
        }
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try active.provider.write(to: duplicate) }
        #expect(throws: CocoaError(.userCancelled)) { try waiting.provider.write(to: duplicate) }
        #expect(!manager.fileExists(atPath: duplicate.path))
        #expect(try Data(contentsOf: original) == Data("first".utf8))
    }

    @Test func onlyAStartedWriteReportsItsOutcome() throws {
        let page = FileResult.html("page")
        var outcomes: [ResultTransfers.Failure?] = []
        func offer() -> ResultTransfers.Offer { transfers.offer(page) { outcomes.append($0) } }
        let url = try files.storage.directory().appendingPathComponent("index.html")
        let cancelled = offer()
        cancelled.end([])
        let unasked = offer()
        unasked.end(.copy)
        transfers.cancelWaiting()
        for offer in [cancelled, unasked] {
            #expect(throws: CocoaError(.userCancelled)) { try offer.provider.write(to: url) }
        }
        runMainLoopOnce()
        #expect(outcomes.isEmpty)

        try offer().provider.write(to: url)
        let duplicate = offer()
        #expect(throws: POSIXError(.EEXIST)) { try duplicate.provider.write(to: url) }
        runMainLoopOnce()
        try #require(outcomes.count == 2)
        #expect(outcomes[0] == nil)
        #expect(outcomes[1]?.resultID == page.id)
        #expect(outcomes[1]?.name == "index.html")
        #expect(outcomes[1]?.reason == .exists)
    }

    @Test(arguments: [
        (POSIXError(.ENOSPC) as any Error, WriteFailure.full), (POSIXError(.EDQUOT), .full), (CocoaError(.fileWriteOutOfSpace), .full),
        (CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]), .full),
        (POSIXError(.EACCES), .refused), (POSIXError(.EPERM), .refused), (POSIXError(.EROFS), .refused),
        (CocoaError(.fileWriteNoPermission), .refused), (CocoaError(.fileWriteVolumeReadOnly), .refused),
        (NSError(domain: "provider", code: Int(ENOSPC), userInfo: [NSUnderlyingErrorKey: POSIXError(.EPERM)]), .refused),
        (NSError(domain: "provider", code: Int(ENOSPC)), .other),
        (POSIXError(.EEXIST), .exists), (CocoaError(.fileWriteFileExists), .exists),
        (POSIXError(.EIO), .other), (NSError(domain: NSPOSIXErrorDomain, code: Int.max), .other),
    ])
    func writeErrorsAreToldApartByWhatHelps(error: any Error, reason: WriteFailure) {
        #expect(WriteFailure(error) == reason)
    }

    @Test func existingFileAndSymbolicLinkSurviveFailedTransfers() throws {
        let folder = try files.storage.directory()
        let original = folder.appendingPathComponent("index.html")
        let link = folder.appendingPathComponent("link.html")
        try Data("original".utf8).write(to: original)
        try manager.createSymbolicLink(at: link, withDestinationURL: original)
        for url in [original, link] {
            let offer = transfers.offer(FileResult.html("new"))
            #expect(throws: POSIXError(.EEXIST)) { try offer.provider.write(to: url) }
            #expect(transfers.counts == (waiting: 0, writing: 0))
        }
        #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == original.path)
        #expect(try Data(contentsOf: original) == Data("original".utf8))
    }
}
