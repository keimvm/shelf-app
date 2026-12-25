import AppKit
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

    @Test func quittingWaitsForTheLastFailureEvenWhenItsStartNotificationIsStillQueued() throws {
        let taken = try files.storage.directory().appendingPathComponent("index.html")
        try Data("existing".utf8).write(to: taken)
        for quitBeforeWrite in [true, false] {
            var answers: [Bool] = []
            let termination = AppTermination { answers.append($0) }
            let offer = termination.transfers.offer(.html("new"))
            offer.end(.copy)
            runMainLoopOnce()
            if quitBeforeWrite { #expect(termination.requestQuit() == .terminateLater) }
            #expect(throws: POSIXError(.EEXIST)) { try offer.provider.write(to: taken) }
            if !quitBeforeWrite { #expect(termination.requestQuit() == .terminateLater) }
            termination.transfers.cancelWaiting()
            runMainLoopOnce(in: .modalPanel)
            #expect(answers.isEmpty)
            let panel = try #require(NSApp.windows.first { $0.title == "Okineko を終了" && $0.isVisible })
            let controls = try #require(panel.contentView).descendants
            #expect(controls.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("index.html：渡し先に同じ名前") })
            let keep = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == "終了をやめる" })
            keep.performClick(nil)
            #expect(answers == [false])
            #expect(termination.requestQuit() == .terminateNow)
        }
        #expect(try Data(contentsOf: taken) == Data("existing".utf8))
    }

    @Test func quittingWaitsForAnAnswerAfterAFailedWrite() throws {
        var answers: [Bool] = []
        let termination = AppTermination { answers.append($0) }
        func panel() -> NSWindow? { NSApp.windows.first { $0.title == "Okineko を終了" && $0.isVisible } }
        func labels() throws -> [String] {
            try #require(panel()?.contentView).descendants(of: NSTextField.self).map(\.stringValue)
        }
        func press(_ title: String) throws {
            let button = try #require(panel()?.contentView?.descendants(of: NSButton.self).first { $0.title == title })
            try #require(!button.isHidden)
            button.performClick(nil)
        }
        let taken = try files.storage.directory().appendingPathComponent("index.html")
        try Data("existing".utf8).write(to: taken)
        for quits in [false, true] {
            let failing = termination.transfers.offer(FileResult.html("page"))
            let working = termination.transfers.offer(FileResult.html("page"))
            #expect(termination.requestQuit() == .terminateLater)
            #expect(throws: POSIXError(.EEXIST)) { try failing.provider.write(to: taken) }
            runMainLoopOnce(in: .modalPanel)
            #expect(try labels().first == "ファイルの転送　未開始 1 件・書き込み中 0 件")
            try working.provider.write(to: try files.storage.makeFolder().appendingPathComponent("index.html"))
            runMainLoopOnce(in: .modalPanel)
            #expect(answers.count == (quits ? 1 : 0))
            #expect(try labels() == ["渡せなかったファイルが 1 件あります",
                                     "index.html：渡し先に同じ名前の項目があります。\n終了すると作成した結果は消えます。渡し直すには終了をやめてください。"])
            let content = try #require(panel()?.contentView)
            #expect(content.frame.height >= content.fittingSize.height)
            // Dragging the result again while the panel is up waits for that transfer, too.
            let again = termination.transfers.offer(FileResult.html("page"))
            runMainLoopOnce(in: .modalPanel)
            #expect(try labels().last?.hasPrefix("すべての転送が終わると") == true)
            again.end([])
            runMainLoopOnce(in: .modalPanel)
            #expect(try labels().first == "渡せなかったファイルが 1 件あります")
            try press(quits ? "終了" : "終了をやめる")
            #expect(answers == (quits ? [false, true] : [false]))
            #expect(panel() == nil)
        }

        let offer = termination.transfers.offer(FileResult.html("page"))
        #expect(termination.requestQuit() == .terminateLater)
        try offer.provider.write(to: try files.storage.makeFolder().appendingPathComponent("index.html"))
        runMainLoopOnce(in: .modalPanel)
        #expect(answers == [false, true, true])
        #expect(try Data(contentsOf: taken) == Data("existing".utf8))
    }

    @Test(arguments: [true, false])
    func quittingCanWaitForAFileThatNobodyHasAskedForOrGiveItUp(waits: Bool) throws {
        var answers: [Bool] = []
        let termination = AppTermination { answers.append($0) }
        let offer = termination.transfers.offer(FileResult.html("page"))
        offer.end(.copy)
        #expect(termination.requestQuit() == .terminateLater)
        let content = try #require(NSApp.windows.first { $0.title == "Okineko を終了" && $0.isVisible }?.contentView)
        func buttons() -> [String] { content.descendants(of: NSButton.self).filter { !$0.isHidden }.map(\.title) }
        #expect(content.texts.last?.hasPrefix("受け取り先からの要求を待っています") == true)
        #expect(buttons() == ["終了をやめる", "待つ", "未開始分を取り消して終了"])
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        if waits {
            content.button("待つ")?.performClick(nil)
            #expect(content.texts.last?.hasPrefix("すべての転送が終わると") == true && answers.isEmpty)
            #expect(buttons() == ["終了をやめる", "未開始分を取り消して終了"])
            try offer.provider.write(to: copy) {
                runMainLoopOnce(in: .modalPanel)
                // What is being written cannot be taken back.
                #expect(content.texts == ["ファイルの転送　未開始 0 件・書き込み中 1 件",
                                          "書き込みが終わると Okineko を終了します。\n書き込み中の転送は取り消せません。"])
                #expect(buttons() == ["終了をやめる"])
            }
        } else {
            content.button("未開始分を取り消して終了")?.performClick(nil)
            #expect(throws: CocoaError(.userCancelled)) { try offer.provider.write(to: copy) }
        }
        runMainLoopOnce(in: .modalPanel)
        #expect(answers == [true] && manager.fileExists(atPath: copy.path) == waits)
    }

    @Test(arguments: [
        (POSIXError(.ENOSPC) as any Error, WriteFailure.full), (POSIXError(.EDQUOT), .full), (CocoaError(.fileWriteOutOfSpace), .full),
        (CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]), .full),
        (POSIXError(.EACCES), .refused), (POSIXError(.EROFS), .refused), (CocoaError(.fileWriteVolumeReadOnly), .refused),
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

@MainActor
extension NSFilePromiseProvider {
    func write(to url: URL, duringCompletion: @escaping @MainActor () -> Void = {}) throws {
        let delegate = try #require(self.delegate)
        var replies: [Error?] = []
        delegate.filePromiseProvider(self, writePromiseTo: url) { error in
            MainActor.assumeIsolated {
                replies.append(error)
                duringCompletion()
            }
        }
        try #require(replies.count == 1)
        if let error = replies[0] { throw error }
    }
}
