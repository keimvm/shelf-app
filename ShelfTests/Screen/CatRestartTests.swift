import AppKit
import Testing
@testable import Shelf

/// What is there again after the app was quit, and what is told when it cannot be saved (F33).
@MainActor
final class CatRestartTests: CatsFixture {
    @Test func onlyTheWorkspacesAreThereAgain() throws {
        let page = try original("本文.md")
        let cats = try ["会社案内", "見積"].map(makeCat)
        cats[0].shelf.append([page])
        hand.shelf.append([.generated(try hand.storage.write(Data("手元".utf8), named: "手元.txt"), .text)])
        controller.use(cats[0])
        restart()
        #expect(controller.cats.map(\.name) == ["手元", "会社案内", "見積"])
        #expect(controller.current.name == "会社案内" && hand.shelf.items.isEmpty)
        #expect(controller.cats.map(\.coat) == [.kuro] + cats.map(\.coat))
        controller.unfold(near: point)
        #expect(controller.current.shelf.items.map(\.id) == cats[0].shelf.items.map(\.id))
        #expect(content.cat.keepsItems && pocket.face.count == 2)
        #expect(controller.current.shelf.refreshedItems(controller.current.shelf.items.map(\.id)).allSatisfy { $0.isAvailable })
    }

    @Test func aRemovedItemIsGoneAfterTheRestartEvenIfItCouldBeUndone() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        let url = try #require(cat.shelf.items.first?.url)
        controller.current.clear()
        #expect(controller.current.undoCount == 1 && FileManager.default.fileExists(atPath: url.path))
        controller.current.undoRemoval()
        #expect(cat.shelf.items.count == 1)
        controller.current.clear()
        restart()
        #expect(controller.cats.last?.shelf.items.isEmpty == true && !FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aNewTextWithTheSameNameBelongsOnlyToItsOwnCard() throws {
        controller.unfold(near: point)
        let cat = try #require(controller.register())
        controller.finishNaming()
        let original = try clipboard.dropText("header\nBEFORE", into: cat.shelf, using: cat.reader)
        try #require(controller.workspaces.save())
        try FileManager.default.removeItem(at: original.url)
        let later = try clipboard.dropText("header\nDIFFERENT", into: cat.shelf, using: cat.reader)
        try #require(original.url == later.url)
        try #require(cat.shelf.items[0].isAvailable == false)
        restart()
        try #require(controller.current.id == cat.id)
        let restored = controller.current.shelf.items
        try #require(restored.count == 2 && restored[0].id == original.id && restored[1].id == later.id)
        #expect(!restored[0].isAvailable)
        #expect(throws: (any Error).self) { try restored[0].generatedFile?.readText() }
        controller.current.remove([original.id])
        controller.current.finishRemoval()
        let remaining = try #require(controller.current.shelf.refreshedItem(id: later.id))
        #expect(remaining.isAvailable)
        #expect(try remaining.generatedFile?.readText() == "header\nDIFFERENT")
    }

    @Test func aListPutAsideDoesNotPreventCleaningUpLaterWorkspaces() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: folder.appendingPathComponent("Workspaces.json"))
        restart()
        try #require(controller.workspaces.store?.hasUnreadList == true)
        recordAnnouncements()
        controller.unfold(near: point)
        #expect(announcements == [ShelfNotice.unreadWorkspaces.message])
        let cat = try makeCat("afterUnread")
        controller.show(near: point)
        let url = try #require(cat.shelf.items.first?.url)
        let drag = try content.drag(pocket.papers)
        drag.end(.copy)
        controller.current.clear()
        controller.delete(cat)
        try #require(controller.cats.count == 1)
        try #require(FileManager.default.fileExists(atPath: url.path))
        restart()
        #expect(!FileManager.default.fileExists(atPath: url.path), "known disposable file should be cleaned at quit")
        restart()
        #expect(!FileManager.default.fileExists(atPath: url.path), "still present two launches after deletion")
    }

    @Test func aMoveKeepsBothCopiesUntilTheNewListIsSafe() throws {
        let source = try makeCat("移動する本文")
        let target = try makeCat("行き先")
        try #require(controller.workspaces.save())
        let item = try #require(source.shelf.items.first)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try #require(controller.transfer(.move([item]), from: source, to: target))
        try #require(controller.workspaces.saveProblem != nil && controller.workspaces.store?.needsRecovery == true)
        let copy = try #require(target.shelf.items.last?.generatedFile)
        #expect(copy.url != item.url && source.shelf.items.isEmpty)
        controller.workspaces.finish()
        #expect(try item.generatedFile?.readText() == "移動する本文")
        #expect(try copy.readText() == "移動する本文")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let recovered = start()
        #expect(recovered.cats[1].shelf.items.isEmpty)
        #expect(try recovered.cats[2].shelf.items.last?.generatedFile?.readText() == "移動する本文")
        recovered.workspaces.finish()
        #expect(!manager.fileExists(atPath: item.url.path))
        #expect(try copy.readText() == "移動する本文")
    }

    @Test func aFailedSaveAfterMovingItemsShowsTheNoticeAboveTheCards() throws {
        let target = try makeCat("行き先")
        hand.shelf.append([try original("a.txt")])
        controller.unfold(near: point)
        controller.toggleBox()
        try #require(content.cover != nil && controller.current === target)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try #require(controller.transfer(.move(hand.shelf.items), from: hand, to: target))
        let failure = try #require(controller.workspaces.saveProblem)
        #expect(content.cover == nil && !row.box.isOpen)
        #expect(target.failure == failure && content.view.texts.contains(failure.message))
    }

    @Test func aFullDiskIsToldOnce() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        cat.rename("見積")
        #expect(!controller.workspaces.save() && content.cat.failure != nil)
        content.cat.failure = nil
        #expect(!controller.workspaces.save() && content.cat.failure == nil)
        try FileManager.default.removeItem(at: folder)
        #expect(controller.workspaces.save())
    }

    @Test func aHiddenSaveFailureIsReportedAndRecovered() throws {
        let cat = try makeCat("persisted")
        try #require(controller.workspaces.save())
        controller.unfold(near: point)
        let note = try clipboard.dropText("not saved", into: cat.shelf, using: cat.reader)
        let url = note.url
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        controller.hide()
        time.advance(by: 0.5)
        try #require(controller.workspaces.saveProblem != nil)
        controller.unfold(near: point)
        #expect(content.cat.failure == controller.workspaces.saveProblem)
        controller.hide()
        let termination = AppTermination()
        let updater = AppUpdater(termination: termination)
        for updating in [false, true] {
            if updating { try #require(updater.updaterShouldRelaunchApplication(updater.controller.updater)) }
            let reply = termination.requestQuit(with: controller) { alert in
                #expect(alert.messageText.contains("保存できません"))
                #expect(alert.buttons.first?.title == "キャンセル" && alert.buttons.first?.keyEquivalent == "\r")
                #expect(alert.buttons.last?.title == (updating ? "再起動してアップデート" : "このまま終了"))
                return .alertFirstButtonReturn
            }
            #expect(reply == .terminateCancel)
        }
        // A forced termination can still happen. Only the directory with the files was writable.
        controller.workspaces.finish()
        try #require(manager.fileExists(atPath: url.path))
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let loaded = start()
        #expect(loaded.current.shelf.items.contains(where: { $0.id == note.id }))
        #expect(try String(contentsOf: url, encoding: .utf8) == "not saved")
        #expect(loaded.workspaces.save())
        #expect(loaded.workspaces.store?.needsRecovery == false)
        #expect(start().current.shelf.items.map(\.id) == cat.shelf.items.map(\.id))
    }
}
