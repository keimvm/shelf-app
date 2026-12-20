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
        let updater = AppUpdater()
        let shelf = ShelfController(storage: files.storage)
        let sparkle = updater.controller.updater
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        let pending = try shelf.reader.receive(["late.txt"], into: shelf.shelf)
        let cancelled = updater.allowsQuit(with: shelf) { alert in
            #expect(alert.buttons.first?.title == "キャンセル")
            #expect(alert.buttons.first?.keyEquivalent == "\r")
            #expect(!updater.allowsQuit(with: shelf) { _ in .alertSecondButtonReturn })
            return .alertFirstButtonReturn
        }
        #expect(!cancelled)
        #expect(shelf.reader.pendingFileCount == 1)

        _ = try pending.writeNextFile()
        await pending.deliver(to: shelf.reader)
        #expect(shelf.reader.pendingFileCount == 0)
        #expect(shelf.shelf.items.count == 1)
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        #expect(!updater.allowsQuit(with: shelf) { _ in .alertFirstButtonReturn })
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        #expect(updater.allowsQuit(with: shelf) { _ in .alertSecondButtonReturn })
        #expect(shelf.shelf.items.count == 1)
    }

    @Test func onlyRestartingWithContentsRequiresConfirmation() throws {
        let updater = AppUpdater()
        let shelf = ShelfController(storage: files.storage)
        let sparkle = updater.controller.updater
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        #expect(updater.allowsQuit(with: shelf) { _ in .alertFirstButtonReturn })

        let note = try files.storage.write(Data("note".utf8), named: "note.txt")
        shelf.shelf.append([.generated(note, .text)])
        #expect(updater.allowsQuit(with: shelf) { _ in .alertFirstButtonReturn })
        #expect(updater.updaterShouldRelaunchApplication(sparkle))
        updater.standardUserDriverWillFinishUpdateSession()
        #expect(updater.allowsQuit(with: shelf) { _ in .alertFirstButtonReturn })
    }
}
