import AppKit
import Testing
@testable import Shelf

@MainActor
final class FilePromiseTests {
    private let files = TestFiles()
    private let cat: Cat
    private var shelf: Shelf { cat.shelf }
    private var reader: InboundReader { cat.reader }

    init() { cat = Cat(storage: files.storage) }

    private func takeAll() {
        cat.clear()
        cat.finishRemoval()
    }

    @Test func concurrentDeliveriesAddEachFileOnceInOneUpdate() async throws {
        let names = (1...48).map { "\($0).txt" }
        let receiver = try reader.receive(names, into: shelf)
        let folder = try #require(receiver.folder)
        let urls = try names.map { name in
            let url = folder.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }
        var changes = 0
        let reload = shelf.onChange
        shelf.onChange = { changes += 1; reload?() }
        receiver.deliverConcurrently(urls)
        await drainMainQueue()
        #expect(changes == 1 && reader.pendingFileCount == 0)
        #expect(shelf.items.count == names.count && Set(shelf.items.map(\.url)) == Set(urls))
        for item in shelf.items {
            #expect(try Data(contentsOf: item.url) == Data(item.name.utf8))
        }
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func interleavedDropsKeepTheirDestinationsAndTheOrderOfArrival() async throws {
        let first = DeferredPromiseReceiver(names: ["a.txt", "c.txt", "d.txt"])
        let second = DeferredPromiseReceiver(names: ["b.txt"])
        var delivered: [[URL]] = [[], []]
        for (index, receiver) in [first, second].enumerated() {
            // The last file of the first drop arrives during the append of the second drop.
            let next = receiver === second ? first : nil
            let accepted = reader.receivePromises([receiver]) { [shelf] items in
                delivered[index] += items.map(\.url)
                shelf.append(items)
                next?.deliverNext()
            }
            try #require(accepted)
        }
        let urls = try [first, second, first].map { receiver in
            let url = try receiver.writeNextFile()
            receiver.deliverNext()
            return url
        }
        let last = try first.writeNextFile()
        await drainMainQueue()
        await drainMainQueue()
        #expect(delivered == [[urls[0], urls[2], last], [urls[1]]])
        #expect(shelf.items.map(\.url) == urls + [last])
        #expect(reader.pendingFileCount == 0)
        takeAll()
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.storage.root.path).isEmpty)
    }

    @Test(arguments: [false, true])
    func anExtraFileCannotKeepTheFolderOrUseUpAnotherReceiversCount(stillReceiving: Bool) async throws {
        let first = DeferredPromiseReceiver(names: ["first.txt"])
        let last = DeferredPromiseReceiver(names: ["last.txt"])
        let accepted = reader.receivePromises(stillReceiving ? [first, last] : [first]) { [shelf] in shelf.append($0) }
        try #require(accepted)
        let nextDrop = try reader.receive([], into: shelf)
        let file = try first.writeNextFile()
        let folder = file.deletingLastPathComponent()
        let extra = folder.appendingPathComponent("extra.txt")
        try Data("extra".utf8).write(to: extra)
        first.deliverNext()
        first.deliverNext(extra)
        await drainMainQueue()
        #expect(shelf.items.map(\.url) == [file, extra])
        #expect(try String(contentsOf: extra, encoding: .utf8) == "extra")
        #expect(reader.pendingFileCount == (stillReceiving ? 2 : 1))
        takeAll()
        #expect(FileManager.default.fileExists(atPath: folder.path) == stillReceiving)
        if stillReceiving {
            await last.deliver(to: reader, error: CocoaError(.userCancelled))
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
        await nextDrop.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(reader.pendingFileCount == 0)
    }

    @Test func failuresOfSeveralReceiversKeepTheNamesAndCountUnidentifiedFiles() async throws {
        let receivers = [["a.txt"], ["b.txt"], []].map(DeferredPromiseReceiver.init)
        let accepted = reader.receivePromises(receivers) { [shelf] in shelf.append($0) }
        try #require(accepted)

        // The unnamed file fails first. The notice still lists the known names in offer order.
        for receiver in receivers.reversed() { receiver.deliverNext(error: CocoaError(.userCancelled)) }
        await drainMainQueue()
        let status = reader.promiseStatus
        #expect(shelf.items.isEmpty && status.pending == 0 && status.failed == 3)
        #expect(status.failures == [.init(cause: .notReceived, names: ["a.txt", "b.txt"], unnamed: 1)])
    }

    @Test func failedReceptionCannotEstablishOwnershipOfAPartialFile() async throws {
        let receiver = try reader.receive(["partial.txt"], into: shelf)
        let partial = try receiver.writeNextFile()

        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))

        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.isEmpty)
        files.storage.removeAll()
        #expect(try String(contentsOf: partial, encoding: .utf8) == "promised contents")
        #expect(FileManager.default.fileExists(atPath: partial.deletingLastPathComponent().path))
    }

    @Test(arguments: [0, 1])
    func failedReceptionPreservesOtherFilesInTheDrop(failedIndex: Int) async throws {
        let receiver = try reader.receive(["first.txt", "second.txt"], into: shelf)
        var files: [URL] = []
        for index in 0..<2 {
            let url = try receiver.writeNextFile()
            files.append(url)
            let error = index == failedIndex ? CocoaError(.fileWriteUnknown) : nil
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
