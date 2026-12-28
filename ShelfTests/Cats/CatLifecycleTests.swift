import Foundation
import Testing
@testable import Shelf

/// The operations below must also work before any window or card is made.
@MainActor
struct CatLifecycleTests {
    private let files = TestFiles()

    private func workspaces() -> WorkspaceController {
        let store = WorkspaceStore(folder: files.storage.root.appendingPathComponent("workspaces"))
        return WorkspaceController(storage: files.storage, store: store)
    }

    @discardableResult
    private func add(_ text: String, to cat: Cat) throws -> ShelfItem {
        let item = ShelfItem.generated(try cat.storage.write(Data(text.utf8), named: "\(text).txt"), .text)
        cat.shelf.append([item])
        return item
    }

    @Test func statusFollowsTheCatWithoutAWindow() async throws {
        let manager = workspaces()
        let cat = try #require(manager.register())
        let empty = cat.status
        cat.rename("春")
        cat.keepsItems = false
        let pending = try cat.reader.receive(["photo.jpg"], into: cat.shelf)
        #expect(cat.status.title == "作業場「春」" && cat.status.keepsItems)
        #expect(cat.status.pending == 1 && !cat.status.isUnused)
        #expect(!manager.canRegister && !manager.rest(cat) && !manager.delete(cat))
        await pending.deliver(to: cat.reader, error: CocoaError(.fileWriteUnknown))
        #expect(cat.status.pending == 0 && cat.status.failed == 1 && cat.status.hasProblem)
        #expect(manager.canRegister && cat.canRest)
        let item = try add("写真", to: cat)
        #expect(cat.status.availableCount == 1)
        cat.clear()
        #expect(cat.status.items.isEmpty && cat.status.undoCount == 1)
        cat.undoRemoval()
        #expect(cat.status.items == [item] && cat.status.undoCount == 0)
        #expect(empty.isUnused && empty.items.isEmpty && empty.name != cat.name)
    }

    @Test func aSuccessEndsWithItsTimeOrTheNextOperation() {
        let time = TestClock()
        let cat = Cat(storage: files.storage, clock: time.clock)
        let clipboard = TestClipboard()
        clipboard.board.setString("本文", forType: .string)
        cat.paste(from: clipboard)
        time.advance(by: 1.5)
        #expect(cat.status.result?.text == "1件追加しました")
        time.advance(by: 0.1)
        #expect(cat.status.result == nil)

        // The end of the first success does not cut the second one short.
        cat.paste(from: clipboard)
        time.advance(by: 1)
        cat.clear()
        #expect(cat.status.result == nil)
        cat.undoRemoval()
        time.advance(by: 1)
        #expect(cat.status.result?.text == "2件を戻しました")
        time.advance(by: 0.6)
        #expect(cat.status.result == nil)
    }

    @Test func registeringAndMovingTreatMissingOriginalsAndUndoDifferently() throws {
        let manager = workspaces()
        let other = try #require(manager.register())
        let hand = manager.hand
        manager.use(hand)
        let original = try files.makeFile("gone.txt")
        let card = ShelfItem.file(FileReference(url: original))
        hand.shelf.append([card])
        let removed = try add("取り消せる", to: hand)
        hand.remove([removed.id])
        let text = try add("移す", to: hand)
        try FileManager.default.removeItem(at: original)

        try #require(manager.move([card, text], to: other) != nil)
        #expect(manager.current === hand && hand.undoCount == 1)
        #expect(other.shelf.items.map(\.id) == [text.id])
        #expect(hand.shelf.items.map(\.id) == [card.id])
        #expect(FileManager.default.fileExists(atPath: removed.url.path))

        let workspace = try #require(manager.register())
        #expect(manager.current === workspace && hand.undoCount == 0)
        #expect(hand.shelf.items.isEmpty && workspace.shelf.items.map(\.id) == [card.id])
        #expect(!workspace.shelf.items[0].isAvailable)
        #expect(!FileManager.default.fileExists(atPath: removed.url.path))
    }

    @Test func switchingLetsAZIPFinishButRestingCancelsItEvenIfTheSameSelectionReturns() async throws {
        let manager = workspaces()
        let cat = try #require(manager.register())
        let a = try add("A", to: cat)
        let b = try add("B", to: cat)
        let work = cat.workbench
        work.select([b.id, a.id])
        work.make(.zip)
        let first = try #require(work.task)
        manager.use(manager.hand)
        #expect(!first.isCancelled)
        await first.value
        #expect(!first.isCancelled && work.task == nil)
        guard case .zip(let archive, _) = work.selection?.body else {
            Issue.record("ZIP did not finish")
            return
        }
        #expect(archive.names == ["B.txt", "A.txt"])

        work.make(.zip)
        let second = try #require(work.task)
        try #require(manager.rest(cat))
        #expect(second.isCancelled && work.selection == nil)
        try #require(manager.wake(cat.id) === cat)
        work.select([b.id, a.id])
        await second.value
        #expect(work.selectedIDs == [b.id, a.id] && work.selection?.body.result == nil)
        #expect(work.task == nil)
    }

    @Test func aNewPreviewOfTheSameIDsIsSafeFromAnEarlierCopy() async throws {
        let cat = Cat(storage: files.storage)
        let a = try add("A", to: cat)
        let b = try add("B", to: cat)
        let ids = [b.id, a.id]
        let work = cat.workbench
        work.select(ids)
        work.make(.text)
        await work.task?.value
        work.show(.markdown)
        let clipboard = TestClipboard()
        try #require(clipboard.setString("keep", forType: .string))
        let count = clipboard.board.changeCount
        cat.onChange = { [weak cat] change in
            guard case .items = change else { return }
            cat?.onChange = nil
            work.clear()
            work.select(ids)
            work.make(.text)
        }
        try FileManager.default.removeItem(at: a.url)
        #expect(!work.copyText(to: clipboard))
        #expect(clipboard.board.changeCount == count)
        await work.task?.value
        work.show(.markdown)
        guard case .text(let preview, .markdown) = work.selection?.body else {
            Issue.record("The new preview was overwritten")
            return
        }
        #expect(work.selectedIDs == ids && preview.omitted.map(\.id) == [a.id])
        #expect(work.copyText(to: clipboard))
        #expect(clipboard.board.string(forType: .string) == preview.body(.markdown))
    }

    @Test func aFailedTransferIsForgottenWithItsResultWhenTheCatRests() async throws {
        let manager = workspaces()
        let cat = try #require(manager.register())
        cat.workbench.select([try add("本文", to: cat).id])
        cat.workbench.make(.text)
        await cat.workbench.task?.value
        cat.workbench.makeHTML(filename: .index)
        let transfers = ResultTransfers()
        let offer = cat.offer(try #require(cat.workbench.selection?.body.result), via: transfers)
        offer.end(.copy)
        let missing = files.storage.root.appendingPathComponent("missing/index.html")
        #expect(throws: POSIXError(.ENOENT)) { try offer.provider.write(to: missing) }
        runMainLoopOnce()
        #expect(cat.status.notices.count == 1)
        #expect(manager.rest(cat))
        manager.wake(cat.id)
        #expect(cat.shelf.items.count == 1 && cat.workbench.selection == nil && cat.status.notices.isEmpty)
    }

    @Test func aDirectDragOnlyReleasesTheOriginalsItCanStillIdentify() throws {
        let cat = Cat(storage: files.storage)
        defer { cat.shelf.releaseAccess() }
        let first = ShelfItem.file(FileReference(url: try files.makeFile("stable.txt", contents: "original")))
        let second = ShelfItem.file(FileReference(url: try files.makeFile("lost.txt")))
        cat.shelf.append([first, second])
        let drag = try #require(Handover([second.id, first.id], from: cat))
        try FileManager.default.removeItem(at: second.url)
        try Data("different".utf8).write(to: second.url)
        drag.finish(accepted: true)
        #expect(cat.shelf.items.map(\.id) == [second.id])
        #expect(cat.shelf.items.first?.isAvailable == false)
        #expect(cat.status.notices == [ShelfNotice(unconfirmed: [second.name])])
        #expect(try Data(contentsOf: first.url) == Data("original".utf8))
        #expect(try Data(contentsOf: second.url) == Data("different".utf8))
    }

    @Test func aDirectDragUsesTheOrderAndTheKeepSettingAtTheStart() throws {
        let cat = Cat(storage: files.storage)
        let a = try add("A", to: cat)
        let b = try add("B", to: cat)
        cat.keepsItems = true
        let drag = try #require(Handover([b.id, a.id], from: cat))
        #expect(drag.items == [b, a])
        cat.keepsItems = false
        drag.finish(accepted: true)
        #expect(cat.shelf.items == [a, b])
        let cancelled = try #require(Handover([b.id], from: cat))
        cancelled.finish(accepted: false)
        #expect(cat.shelf.items == [a, b])
        let next = try #require(Handover([a.id], from: cat))
        let c = try add("C", to: cat)
        cat.keepsItems = true
        next.finish(accepted: true)
        #expect(cat.shelf.items == [b, c] && cat.undoCount == 0)
        cat.clear()
        cat.finishRemoval()
        #expect(try a.generatedFile?.readText() == "A" && b.generatedFile?.readText() == "B")
        #expect(!FileManager.default.fileExists(atPath: c.url.path))
    }
}
