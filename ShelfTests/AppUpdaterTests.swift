import AppKit
import Testing
@testable import Shelf

@MainActor
struct AppUpdaterTests {
    private let files = TestFiles()

    @Test func bundledUpdaterRequiresSignedFeedAndArchive() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let key = try #require(info["SUPublicEDKey"] as? String)
        #expect(Data(base64Encoded: key)?.count == 32)
        #expect(info["SUFeedURL"] as? String == "https://github.com/keimvm/shelf-app/releases/latest/download/appcast.xml")
        #expect(info["SURequireSignedFeed"] as? Bool == true)
        #expect(info["SURequireFeedBundleIdentifier"] as? Bool == true)
        #expect(info["SUSignedFeedFailureExpirationInterval"] as? Int == 0)
        #expect(info["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
        #expect(info["SUAllowsPackageUpdates"] as? Bool == false)
        #expect(info["SUAllowsAutomaticUpdates"] as? Bool == false)
    }

    @Test func restartChecksPendingAndDeliveredFilesAtQuitAndOnRetry() async throws {
        let termination = AppTermination()
        let updater = AppUpdater(termination: termination)
        let shelf = ShelfController(testing: files.storage)
        let sparkle = updater.controller.updater
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        let pending = try shelf.current.reader.receive(["late.txt"], into: shelf.current.shelf)
        let cancelled = termination.requestQuit(with: shelf) { alert in
            #expect(alert.buttons.first?.title == "キャンセル")
            #expect(alert.buttons.first?.keyEquivalent == "\r")
            #expect(!updater.updaterShouldRelaunchApplication(sparkle))
            #expect(termination.requestQuit(with: shelf) { _ in .alertSecondButtonReturn } == .terminateCancel)
            return .alertFirstButtonReturn
        }
        #expect(cancelled == .terminateCancel)
        #expect(shelf.current.reader.pendingFileCount == 1)

        _ = try pending.writeNextFile()
        await pending.deliver(to: shelf.current.reader)
        #expect(shelf.current.reader.pendingFileCount == 0)
        #expect(shelf.current.shelf.items.count == 1)
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        #expect(termination.requestQuit(with: shelf) { _ in .alertFirstButtonReturn } == .terminateCancel)
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        #expect(termination.requestQuit(with: shelf) { _ in .alertSecondButtonReturn } == .terminateNow)
        #expect(shelf.current.shelf.items.count == 1)
    }

    @Test func onlyRestartingWithContentsRequiresConfirmation() throws {
        let termination = AppTermination()
        let updater = AppUpdater(termination: termination)
        let shelf = ShelfController(testing: files.storage)
        let sparkle = updater.controller.updater
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        #expect(termination.requestQuit(with: shelf) { _ in .alertFirstButtonReturn } == .terminateNow)

        let note = try files.storage.write(Data("note".utf8), named: "note.txt")
        shelf.current.shelf.append([.generated(note, .text)])
        #expect(termination.requestQuit(with: shelf) { _ in .alertFirstButtonReturn } == .terminateNow)
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        updater.standardUserDriverWillFinishUpdateSession()
        #expect(termination.requestQuit(with: shelf) { _ in .alertFirstButtonReturn } == .terminateNow)
    }
    /// They are there again after the restart (F34).
    @Test func whatTheWorkspacesHaveNeedsNoConfirmation() async throws {
        let termination = AppTermination()
        let updater = AppUpdater(termination: termination)
        let store = WorkspaceStore(folder: files.storage.root.appendingPathComponent("workspaces"))
        let shelf = ShelfController(testing: files.storage, store: store)
        shelf.show(near: .zero)
        defer { shelf.hide() }
        let cat = try #require(shelf.register())
        cat.shelf.append([.generated(try cat.storage.write(Data("note".utf8), named: "note.txt"), .text)])
        let sparkle = updater.controller.updater
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        #expect(termination.requestQuit(with: shelf) { _ in .alertFirstButtonReturn } == .terminateNow)

        // What is still on its way does not arrive any more.
        let pending = try cat.reader.receive(["late.txt"], into: cat.shelf)
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        let cancelled = termination.requestQuit(with: shelf) { alert in
            #expect(alert.informativeText.contains("作業場の項目"))
            return .alertFirstButtonReturn
        }
        #expect(cancelled == .terminateCancel)
        _ = try pending.writeNextFile()
        await pending.deliver(to: cat.reader)
        #expect(cat.shelf.items.count == 2)
    }

    @Test func cancellingARestartKeepsTheZIPRunningUntilQuitIsConfirmed() async throws {
        let termination = AppTermination()
        let shelf = ShelfController(testing: files.storage, transfers: termination.transfers)
        let hand = shelf.hand
        for name in ["A", "B"] {
            hand.shelf.append([.generated(try files.storage.write(Data(name.utf8), named: name), .text)])
        }
        hand.workbench.toggleAll()
        hand.workbench.makeZIP()
        let task = try #require(hand.workbench.zipTask)
        try #require(termination.requestRestart())
        #expect(termination.requestQuit(with: shelf) { _ in .alertFirstButtonReturn } == .terminateCancel)
        #expect(!task.isCancelled && hand.workbench.zipTask == task)
        try #require(termination.requestRestart())
        #expect(termination.requestQuit(with: shelf) { _ in .alertSecondButtonReturn } == .terminateNow)
        #expect(task.isCancelled && hand.workbench.zipTask == nil)
        await task.value
        #expect(hand.workbench.selection?.body.result == nil)
    }
}
