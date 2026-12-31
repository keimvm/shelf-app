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

        try #require(manager.transfer(.move([card, text]), from: hand, to: other))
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

    @Test func twoCatsKeepSeparateCardsForOneOriginalAndIndependentTemporaryFiles() throws {
        let manager = workspaces()
        let source = try #require(manager.register())
        let target = try #require(manager.register())
        let original = ShelfItem.file(FileReference(url: try files.makeFile("案内.txt", contents: "案内")))
        source.shelf.append([original])
        let note = try add("メモ", to: source)
        let ids = [note.id, original.id]
        source.workbench.select(ids)
        try #require(manager.transfer(.copy([note, original]), from: source, to: target))
        #expect(source.shelf.items == [original, note] && source.workbench.selectedIDs == ids)
        let copies = target.shelf.items
        try #require(copies.count == 2)
        #expect(Set(copies.map(\.id)).isDisjoint(with: ids))
        #expect(copies[0].url != note.url && copies[1].url == original.url && copies[1].identity == original.identity)
        #expect(try copies[0].generatedFile?.readText() == "メモ")
        #expect(target.status.result?.text == "2件追加しました")
        #expect(manager.transfer(.copy([original]), from: source, to: target))
        #expect(target.shelf.items == copies && target.status.result?.isDuplicate == true)
        #expect(presenterCount(at: original.url) == 0)
        #expect(!manager.transfer(.copy([original]), from: source, to: source))

        // The copy has its own ID even when it is moved again, and the first cat can go away.
        try #require(manager.transfer(.move([copies[1]]), from: target, to: manager.hand))
        #expect(manager.hand.shelf.items.map(\.id) == [copies[1].id])
        #expect(source.shelf.items == [original, note])
        source.clear()
        source.finishRemoval()
        #expect(!FileManager.default.fileExists(atPath: note.url.path))
        #expect(try copies[0].generatedFile?.readText() == "メモ")
        #expect(try String(contentsOf: original.url, encoding: .utf8) == "案内")
    }

    @Test func removingACopyWhileTheOriginalCatIsReceivingDoesNotInterruptTheNextFile() async throws {
        let manager = workspaces()
        let target = try #require(manager.register())
        let source = manager.hand
        let receiver = try source.reader.receive(["first.txt", "second.txt"], into: source.shelf)
        let folder = try #require(receiver.folder)
        let first = folder.appendingPathComponent("first.txt")
        try Data("first".utf8).write(to: first)
        await receiver.deliver(to: source.reader)
        try #require(manager.transfer(.copy(source.shelf.items), from: source, to: target))
        let copy = try #require(target.shelf.items.first)
        #expect(copy.url.deletingLastPathComponent() != folder)
        #expect(try Data(contentsOf: copy.url) == Data("first".utf8))
        target.clear()
        target.finishRemoval()
        #expect(!FileManager.default.fileExists(atPath: copy.url.path))
        #expect(try Data(contentsOf: first) == Data("first".utf8))
        let second = folder.appendingPathComponent("second.txt")
        try Data("second".utf8).write(to: second)
        await receiver.deliver(to: source.reader)
        #expect(source.reader.pendingFileCount == 0 && source.shelf.items.map(\.url) == [first, second])
        #expect(try Data(contentsOf: second) == Data("second".utf8))
    }

    @Test func aFailedCopyLeavesEverythingIncludingTheFinishedPDF() async throws {
        let manager = workspaces()
        let target = try #require(manager.register())
        let source = manager.hand
        let note = try add("報告", to: source)
        let original = ShelfItem.file(FileReference(url: try files.makeFile("ロゴ.png")))
        source.shelf.append([original])
        source.workbench.select([note.id])
        source.workbench.make(.pdf)
        await source.workbench.task?.value
        let pdf = try #require(source.workbench.selection?.body.result)
        // A file where a directory would have to be made.
        let blocked = URL(fileURLWithPath: target.storage.root.path, isDirectory: false)
        try FileManager.default.createDirectory(at: blocked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("other".utf8).write(to: blocked, options: .withoutOverwriting)
        for transfer in [CatTransfer.copy([original, note]), .pdf(pdf)] {
            #expect(!manager.transfer(transfer, from: source, to: target))
            #expect(source.failure != nil && source.shelf.items == [note, original] && target.shelf.items.isEmpty)
            #expect(source.workbench.selection?.body.result?.id == pdf.id)
            #expect(try Data(contentsOf: blocked) == Data("other".utf8))
            source.failure = nil
        }
    }

    @Test func aFinishedPDFCanBeUsedInAZIPAndRestoredAfterRestart() async throws {
        let manager = workspaces()
        let target = try #require(manager.register())
        let report = try add("精算書", to: target)
        let source = manager.hand
        let receipt = try add("領収書", to: source)
        source.workbench.select([receipt.id])
        source.workbench.make(.pdf)
        await source.workbench.task?.value
        let pdf = try #require(source.workbench.selection?.body.result)
        #expect(!manager.transfer(.pdf(pdf), from: source, to: source))
        #expect(!manager.transfer(.pdf(.html("page")), from: source, to: target))
        try #require(manager.transfer(.pdf(pdf), from: source, to: target))
        #expect(source.workbench.selection?.body.result?.id == pdf.id && source.shelf.items == [receipt])
        let item = try #require(target.shelf.items.last)
        #expect(item.name == pdf.name && item.material == .pdf && item.canQuickLook && item.original == nil)
        #expect(try Data(contentsOf: item.url) == pdf.data)
        #expect(manager.rest(target))
        #expect(!manager.transfer(.pdf(pdf), from: source, to: target))
        try #require(manager.wake(target.id) === target)
        source.clear()
        source.finishRemoval()
        manager.finish()

        let next = workspaces()
        let restored = try #require(next.cats.last)
        try #require(restored.shelf.items == [report, item])
        let archive = try ZIPArchive.make(restored.shelf.items)
        let saved = try files.makeFile("経費.zip")
        try archive.data.write(to: saved)
        try files.storage.checkZIP(at: saved, contents: [report.name: Data("精算書".utf8), pdf.name: pdf.data])
        restored.remove([item.id])
        restored.undoRemoval()
        #expect(try Data(contentsOf: item.url) == pdf.data)
        restored.remove([item.id])
        restored.finishRemoval()
        #expect(!FileManager.default.fileExists(atPath: item.url.path))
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
