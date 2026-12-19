import AppKit
import Testing
@testable import Shelf

/// The shelf hides once it is emptied, but not while promised files are still arriving (F7).
@MainActor
final class FilePromiseTests {
    private let files = TestFiles()
    private let controller: ShelfController
    private var reader: InboundReader { controller.reader }
    private var shelf: Shelf { controller.shelf }

    init() {
        controller = ShelfController(storage: files.storage)
        let frame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        controller.show(near: CGPoint(x: frame.midX, y: frame.midY))
    }

    isolated deinit {
        controller.hide()
    }

    private func takeAll() {
        controller.remove(shelf.items.map(\.id), keepingFilesFor: 0)
    }

    private func receive(_ receiver: DeferredPromiseReceiver) {
        let shelf = shelf
        reader.receivePromises([receiver]) { shelf.append($0) }
    }

    @Test func lastItemDoesNotHideShelfWhileAFileIsStillArriving() async throws {
        let existing = GeneratedFile(url: files.storage.root.appendingPathComponent("existing.txt"))
        shelf.append([.generated(existing, .text)])
        let receiver = DeferredPromiseReceiver(names: ["promised.txt"])

        let shelf = shelf
        let accepted = reader.receivePromises([receiver]) { shelf.append($0) }
        #expect(accepted)
        #expect(reader.pendingFileCount == 1)
        takeAll()
        #expect(shelf.items.isEmpty)
        #expect(controller.isVisible)

        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.map(\.name) == ["promised.txt"])
        #expect(controller.isVisible)

        takeAll()
        #expect(!controller.isVisible)
    }

    @Test func waitsForEveryFileAcrossOverlappingDrops() async throws {
        let first = DeferredPromiseReceiver(names: ["first.txt", "second.txt"])
        let second = DeferredPromiseReceiver(names: ["third.txt"])
        receive(first)
        receive(second)
        #expect(reader.pendingFileCount == 3)

        let firstFile = try first.writeNextFile()
        let firstFolder = firstFile.deletingLastPathComponent()
        await first.deliver(to: reader)
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: firstFile.path))
        #expect(FileManager.default.fileExists(atPath: firstFolder.path))
        #expect(reader.pendingFileCount == 2)
        #expect(controller.isVisible)

        let otherFile = try second.writeNextFile()
        await second.deliver(to: reader)
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: otherFile.deletingLastPathComponent().path))
        #expect(reader.pendingFileCount == 1)
        #expect(controller.isVisible)

        let lastFile = try first.writeNextFile()
        await first.deliver(to: reader)
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.map(\.name) == ["second.txt"])
        #expect(FileManager.default.fileExists(atPath: lastFile.path))
        #expect(controller.isVisible)
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: firstFolder.path))
        #expect(!controller.isVisible)
    }

    @Test func clearingDuringDeliveryKeepsTheFolderUntilTheLastFailure() async throws {
        let first = DeferredPromiseReceiver(names: ["first.txt"])
        let second = DeferredPromiseReceiver(names: ["second.txt"])
        let shelf = shelf
        reader.receivePromises([first, second]) { shelf.append($0) }
        let file = try first.writeNextFile()
        let folder = file.deletingLastPathComponent()
        await first.deliver(to: reader)

        controller.clear()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(controller.isVisible)

        await second.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(!controller.isVisible)
    }

    @Test func deferredHideFinishesWhenEveryPendingFileFails() async {
        let existing = GeneratedFile(url: files.storage.root.appendingPathComponent("existing.txt"))
        shelf.append([.generated(existing, .text)])
        let receiver = DeferredPromiseReceiver(names: ["first.txt", "second.txt"])
        receive(receiver)
        takeAll()
        let error = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)

        await receiver.deliver(to: reader, error: error)
        #expect(reader.pendingFileCount == 1)
        #expect(controller.isVisible)
        await receiver.deliver(to: reader, error: error)
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.isEmpty)
        #expect(!controller.isVisible)
    }

    @Test(arguments: [["failed.txt"], []])
    func failedReceptionDoesNotHideAnUnusedEmptyShelf(names: [String]) async {
        let receiver = DeferredPromiseReceiver(names: names)
        receive(receiver)
        #expect(reader.pendingFileCount == 1)

        await receiver.deliver(to: reader, error: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        #expect(reader.pendingFileCount == 0)
        #expect(controller.isVisible)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: files.storage.root.path)) == [])
    }

    @Test func failedReceptionCannotEstablishOwnershipOfAPartialFile() async throws {
        let receiver = DeferredPromiseReceiver(names: ["partial.txt"])
        receive(receiver)
        let partial = try receiver.writeNextFile()

        await receiver.deliver(to: reader, error: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError))

        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.isEmpty)
        files.storage.removeAll()
        #expect(try String(contentsOf: partial, encoding: .utf8) == "promised contents")
        #expect(FileManager.default.fileExists(atPath: partial.deletingLastPathComponent().path))
    }

    @Test(arguments: [0, 1])
    func failedReceptionPreservesOtherFilesInTheDrop(failedIndex: Int) async throws {
        let receiver = DeferredPromiseReceiver(names: ["first.txt", "second.txt"])
        receive(receiver)
        var files: [URL] = []
        for index in 0..<2 {
            let url = try receiver.writeNextFile()
            files.append(url)
            let error = index == failedIndex ? NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError) : nil
            await receiver.deliver(to: reader, error: error)
            if index == 0 {
                // The next provider still needs this folder, even if the first delivery failed.
                #expect(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
            }
        }

        let kept = files[1 - failedIndex]
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.map(\.url) == [kept])
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(FileManager.default.fileExists(atPath: files[failedIndex].path))
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: kept.path))
        #expect(try String(contentsOf: files[failedIndex], encoding: .utf8) == "promised contents")
    }
}
