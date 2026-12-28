import AppKit
import Testing
@testable import Shelf

@MainActor
final class AppTerminationTests {
    private let files = TestFiles()
    private let manager = FileManager.default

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
}
