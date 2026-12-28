import AppKit
import Testing
@testable import Shelf

/// A result that could not be written where it was dropped (F17).
@MainActor
final class ResultFailureTests: ShelfViewFixture {
    private func showHTML(_ text: String) async throws -> GeneratedFile {
        let file = try addText(text)
        controller.pickOnly(file.id)
        try await controller.showHTMLResult()
        return file
    }

    @Test func aFailedTransferKeepsTheResultForAnotherFolder() async throws {
        let source = try await showHTML("<p>new</p>")
        let before = shelf.items
        let taken = try files.storage.makeFolder().appendingPathComponent("index.html")
        try Data("existing".utf8).write(to: taken)
        let failed = try controller.dragResult()
        failed.end(.copy)
        #expect(throws: POSIXError(.EEXIST)) { try failed.provider.write(to: taken) }
        runMainLoopOnce()
        let exists = "渡し先に同じ名前の項目があります。別のフォルダにドラッグしてください"
        #expect(messages.contains(exists))
        #expect(messages.filter { $0 == "index.html" }.count == 2)
        #expect(controller.selectedIDs == [source.id])
        #expect(shelf.items == before)

        // Neither a cancelled drag nor a request after it is a failed write.
        let cancelled = try controller.dragResult()
        cancelled.end([])
        #expect(throws: CocoaError(.userCancelled)) { try cancelled.provider.write(to: taken) }
        runMainLoopOnce()
        #expect(messages.contains(exists))

        let locked = try files.storage.makeFolder()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let refused = try controller.dragResult()
        refused.end(.copy)
        #expect(throws: POSIXError(.EACCES)) { try refused.provider.write(to: locked.appendingPathComponent("index.html")) }
        runMainLoopOnce()
        #expect(!messages.contains(exists))
        #expect(messages.contains("渡し先のフォルダに書き込めません。別のフォルダにドラッグしてください"))

        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        let retry = try controller.dragResult()
        retry.end(.copy)
        try retry.provider.write(to: copy)
        runMainLoopOnce()
        #expect(!messages.contains { $0.hasPrefix("渡し先") })
        #expect(try Data(contentsOf: copy) == Data("<p>new</p>".utf8))
        #expect(try Data(contentsOf: taken) == Data("existing".utf8))
        #expect(controller.selectedIDs == [source.id])
        #expect(controller.htmlOrigin != nil)
    }

    @Test func aLateFailureOfAnOlderResultLeavesTheNewOneAlone() async throws {
        controller.toolSettings.htmlFilename = .page
        let first = try await showHTML("first")
        let old = try controller.dragResult(named: "page.html")
        old.end(.copy)
        controller.toolSettings.htmlFilename = .index
        let second = try await showHTML("second")
        let taken = try files.storage.makeFolder().appendingPathComponent("page.html")
        try Data("existing".utf8).write(to: taken)
        #expect(throws: POSIXError(.EEXIST)) { try old.provider.write(to: taken) }
        runMainLoopOnce()
        #expect(messages.contains("前に作った page.html"))
        #expect(messages.contains("渡し先に同じ名前の項目があります。もう一度作り、別のフォルダにドラッグしてください"))
        #expect(controller.selectedIDs == [second.id])
        #expect(shelf.items.map(\.id) == [first.id, second.id])

        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        let new = try controller.dragResult()
        new.end(.copy)
        try new.provider.write(to: copy)
        runMainLoopOnce()
        #expect(try Data(contentsOf: copy) == Data("second".utf8))
        #expect(messages.contains("前に作った page.html"))
        try controller.press("戻る")
        #expect(!messages.contains("前に作った page.html"))
    }

    @Test func aFailureStaysUntilTheShelfIsShownAgain() async throws {
        _ = try await showHTML("page")
        let drag = try controller.dragResult()
        drag.end(.copy)
        controller.viewWillDisappear()
        let locked = try files.storage.makeFolder().appendingPathComponent("missing/index.html")
        #expect(throws: POSIXError(.ENOENT)) { try drag.provider.write(to: locked) }
        runMainLoopOnce()
        #expect(messages.contains("渡し先に書き込めませんでした。もう一度ドラッグするか、別のフォルダを試してください"))
        controller.viewWillDisappear()
        #expect(messages.contains("渡し先に書き込めませんでした。もう一度ドラッグするか、別のフォルダを試してください"))
        try controller.press("選択解除")
        #expect(!messages.contains { $0.hasPrefix("渡し先") })
    }
}
