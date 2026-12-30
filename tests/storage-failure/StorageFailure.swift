import AppKit
import Foundation

/// Runs the product's saving, receiving and cleanup on a small volume that `run.py` makes and removes.
@main @MainActor
private enum StorageFailure {
    static let fm = FileManager.default
    static var volume = URL(fileURLWithPath: "/")
    static var filler: URL { volume.appendingPathComponent("filler") }

    static func main() async throws {
        setlinebuf(stdout)
        let arguments = CommandLine.arguments
        volume = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let size = try volume.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity!
        precondition(volume.path.hasPrefix("/Volumes/Okineko-") && size < 100_000_000, "Only a small test volume")
        switch arguments[1] {
        case "full": try await full()
        case "receive": try await receive()
        case "restart": try await restart()
        default: fatalError("run via run.py")
        }
    }

    static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        if condition { return }
        print("FAIL line \(line): \(message)")
        exit(1)
    }

    // MARK: Room

    /// Fills the volume, then gives back about `room` bytes.
    static func fill(leaving room: Int = 0) throws {
        fm.createFile(atPath: filler.path, contents: nil)
        let fd = open(filler.path, O_WRONLY)
        defer { close(fd) }
        var size: off_t = 0
        for length in [1 << 20, 1 << 12] {
            let block = [UInt8](repeating: 0xA5, count: length)
            while write(fd, block, length) == length { size += off_t(length) }
            expect(errno == ENOSPC, "The volume did not fill up")
        }
        if room > 0 { expect(ftruncate(fd, size - off_t(room)) == 0, "No room given back") }
        fsync(fd)
    }

    static func free() throws { try fm.removeItem(at: filler) }

    // MARK: Full volume

    static func names(_ folder: URL) -> [String] {
        (fm.subpaths(atPath: folder.path) ?? []).sorted()
    }

    static func full() async throws {
        let storage = try TemporaryStorage(temporaryDirectory: volume)
        let cat = Cat(storage: storage)
        let reader = cat.reader, shelf = cat.shelf
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = volume.appendingPathComponent("original.bin")
        shelf.append([.file(FileReference(url: original))])
        var refusal: WriteFailure?
        func drop() -> Bool {
            refusal = nil
            return reader.read(board, onSaveFailure: { refusal = $0 }) { shelf.append($0) }
        }
        func dropText(_ text: String) -> Bool {
            board.clearContents()
            board.setString(text, forType: .string)
            return drop()
        }
        func paste(_ text: String) -> Result<ShelfItem, InboundReader.PasteError> {
            board.clearContents()
            board.setString(text, forType: .string)
            return reader.readPaste(board)
        }
        expect(dropText("saved before"), "No text without a full volume")
        let saved = shelf.items[1]
        let before = names(storage.root)
        let big = "big\n" + String(repeating: "x", count: 1_000_000)

        // Text and links: nothing on the shelf, nothing left behind, and the same action works later.
        for room in [0, 300_000] {
            try fill(leaving: room)
            expect(!dropText(big), "A cut-off text was accepted with \(room) bytes left")
            expect(refusal == .full, "The refused text gives \(String(describing: refusal)) as its reason")
            expect(paste(big) == .failure(.saveFailed(.full)), "A cut-off paste was accepted, or refused for another reason")
            expect(shelf.items.count == 2 && names(storage.root) == before, "Something stayed: \(names(storage.root))")
            try free()
        }
        board.clearContents()
        let long = String(repeating: "a", count: 3000)
        board.writeObjects((0..<60).map { NSURL(string: "https://example.org/\($0)/\(long)")! })
        try fill(leaving: 100_000)
        expect(!drop() && refusal == .full, "Only some of the links were accepted, or refused for another reason")
        expect(shelf.items.count == 2 && names(storage.root) == before, "Some links stayed: \(names(storage.root).count)")
        try free()
        expect(drop() && shelf.items.count == 62, "The links could not be dropped again")
        cat.remove(shelf.items.dropFirst(2).map(\.id))
        cat.finishRemoval()
        expect(names(storage.root) == before, "The links were not removed")
        print("ok text and links")

        // A promise whose writer runs out of room.
        var receiver = DeferredPromiseReceiver(names: ["movie.bin", "small.txt"])
        expect(reader.receivePromises([receiver]) { shelf.append($0) }, "No promise accepted")
        var folder = receiver.folder!
        try fill(leaving: 300_000)
        let movie = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0) })
        var failure: Error?
        let part = folder.appendingPathComponent("movie.bin")
        fm.createFile(atPath: part.path, contents: nil)
        do { try FileHandle(forWritingTo: part).write(contentsOf: movie) } catch { failure = error }
        expect(failure != nil, "The writer had room")
        await receiver.deliver(part, to: reader, error: failure)
        expect(shelf.items.count == 2 && reader.promiseStatus.failed == 1 && reader.pendingFileCount == 1, "The failure is not shown")
        await receiver.deliver(to: reader, error: CocoaError(.userCancelled))
        expect(shelf.items.count == 2 && reader.promiseStatus.failed == 2 && reader.pendingFileCount == 0, "The failure is not shown")
        expect(reader.promiseStatus.failures == [.init(cause: .notSaved(.full), unnamed: 1), .init(cause: .notReceived, unnamed: 1)],
               "The causes are \(reader.promiseStatus.failures)")
        expect(fm.fileExists(atPath: part.path), "A file with an unknown writer was deleted")
        try free()
        try fm.removeItem(at: folder)
        print("ok failed promise")

        // The volume fills up between the writing of the file and its notification.
        receiver = DeferredPromiseReceiver(names: (0..<20).map { "movie \($0).bin" })
        expect(reader.receivePromises([receiver]) { shelf.append($0) }, "No promise accepted")
        folder = receiver.folder!
        for name in receiver.fileNames { try Data("movie".utf8).write(to: folder.appendingPathComponent(name)) }
        try fill()
        for _ in 0..<20 { await receiver.deliver(to: reader) }
        let received = shelf.items.dropFirst(2)
        print("recorded \(received.count) of 20 on the full volume")
        expect(received.count + reader.promiseStatus.failed == 20 && reader.pendingFileCount == 0, "A file is neither here nor failed")
        expect(names(folder).count == received.count, "A file without its card stayed")
        let lost = Set(receiver.fileNames).subtracting(received.map(\.name))
        expect(reader.promiseStatus.failures.map(\.cause) == (lost.isEmpty ? [] : [.notSaved(.full)])
               && Set(reader.promiseStatus.failures.flatMap(\.names)) == lost, "Lost \(lost), shown \(reader.promiseStatus.failures)")
        cat.remove(received.map(\.id))
        expect(fm.fileExists(atPath: folder.path) == !received.isEmpty, "The undo lost its files")
        cat.undoRemoval()
        expect(shelf.items.dropFirst(2).allSatisfy(\.isAvailable), "The undo does not work on a full volume")
        cat.remove(shelf.items.dropFirst(2).map(\.id))
        cat.finishRemoval()
        expect(names(storage.root) == before, "The full volume kept files")
        try free()
        receiver = DeferredPromiseReceiver(names: ["movie.bin"])
        expect(reader.receivePromises([receiver]) { shelf.append($0) }, "No promise accepted")
        try movie.write(to: receiver.folder!.appendingPathComponent("movie.bin"))
        await receiver.deliver(to: reader)
        expect(try Data(contentsOf: shelf.items[2].url) == movie && reader.promiseStatus.failed == 0, "The retry differs")
        print("ok promise on a full volume, and its retry")

        // A result written to a full destination.
        let recipient = volume.appendingPathComponent("recipient")
        let result = FileResult.html(big)
        let copy = recipient.appendingPathComponent(result.name)
        let transfers = ResultTransfers()
        var outcomes: [WriteFailure?] = []
        func offer() -> ResultTransfers.Offer { transfers.offer(result) { outcomes.append($0?.reason) } }
        for room in [0, 300_000] {
            try fill(leaving: room)
            let cutOff = offer()
            expect(send(cutOff.provider, to: copy) != nil, "The cut-off result counts as written")
            cutOff.end(.copy)
            expect(names(recipient) == ["delivered.html"], "The recipient got \(names(recipient))")
            expect(send(offer().provider, to: recipient.appendingPathComponent("delivered.html")) != nil,
                   "A file of the recipient was replaced")
            try free()
        }
        expect(send(offer().provider, to: copy) == nil, "The retry failed")
        runMainLoop()
        expect(outcomes == [.full, .exists, .full, .exists, nil], "The shelf was told \(outcomes)")
        expect(try Data(contentsOf: copy) == result.data, "The retried result differs")
        expect(transfers.countsForTermination == (0, 0), "Transfers left \(transfers.countsForTermination)")
        print("ok result")

        // An archive that does not fit on the Mac's own disk. It is written there before it is handed over.
        let contents = try storage.write(movie, named: "movie.bin")
        let kept = names(volume)
        for room in [0, 300_000] {
            try fill(leaving: room)
            var reason: String?
            do { _ = try ZIPArchive.make([.generated(contents, .promise)], in: volume) } catch { reason = (error as? FormFailure)?.reason }
            expect(reason?.contains("空き容量が足りず") == true, "The cut-off archive gives \(reason ?? "no reason")")
            try free()
            expect(names(volume) == kept, "The cut-off archive left \(names(volume))")
        }
        let archive = try ZIPArchive.make([.generated(contents, .promise)], in: volume)
        expect(archive.data.count > movie.count && names(volume) == kept, "The retried archive is wrong")
        storage.discard(contents)
        print("ok archive")

        try fill()
        cat.clear()
        cat.finishRemoval()
        storage.removeAll()
        expect(!fm.fileExists(atPath: storage.root.path), "Left \(names(storage.root))")
        try free()
        expect(!fm.fileExists(atPath: saved.url.path) && fm.fileExists(atPath: original.path), "Wrong cleanup")
        print("ok cleanup on a full volume")
    }

    private static func runMainLoop() { RunLoop.main.run(mode: .default, before: Date()) }

    private static func send(_ provider: NSFilePromiseProvider, to url: URL) -> Error? {
        var reply: Error?
        provider.delegate!.filePromiseProvider(provider, writePromiseTo: url) { error in
            MainActor.assumeIsolated { reply = error }
        }
        return reply
    }

    // MARK: Interruption

    static var storage: TemporaryStorage?

    /// Holds a delivered item and a half-written one until this process is killed or told to go on.
    static func receive() async throws {
        let storage = try TemporaryStorage(temporaryDirectory: volume)
        self.storage = storage
        storage.removeAll()
        let cat = Cat(storage: storage)
        let receiver = DeferredPromiseReceiver(names: ["whole.txt", "half.txt"])
        expect(cat.reader.receivePromises([receiver]) { cat.shelf.append($0) }, "No promise accepted")
        let note = try storage.write(Data("note".utf8), named: "note.txt")
        cat.shelf.append([.generated(note, .text)])
        try Data("whole".utf8).write(to: receiver.folder!.appendingPathComponent("whole.txt"))
        await receiver.deliver(to: cat.reader)
        let half = receiver.folder!.appendingPathComponent("half.txt")
        fm.createFile(atPath: half.path, contents: Data("ha".utf8))
        let handle = try FileHandle(forWritingTo: half)
        try handle.seekToEnd()
        print("holding", receiver.folder!.path)
        let clock = ContinuousClock.now
        _ = readLine()
        try handle.write(contentsOf: Data("lf".utf8))
        try handle.close()
        await receiver.deliver(to: cat.reader)
        expect(cat.shelf.items.count == 3 && cat.reader.promiseStatus.failed == 0, "The rest did not arrive")
        expect(try String(contentsOf: half, encoding: .utf8) == "half", "The rest differs")
        print("resumed after \((.now - clock) / .seconds(1)) s")
        storage.removeAll()
        expect(!fm.fileExists(atPath: storage.root.path), "Left \(names(storage.root))")
    }

    static func restart() async throws {
        let storage = try TemporaryStorage(temporaryDirectory: volume)
        storage.removeAll()
        print("left", names(storage.root).joined(separator: "|"))
        let cat = Cat(storage: storage)
        let receiver = DeferredPromiseReceiver(names: ["half.txt"])
        expect(cat.reader.receivePromises([receiver]) { cat.shelf.append($0) }, "No promise accepted")
        try Data("half".utf8).write(to: receiver.folder!.appendingPathComponent("half.txt"))
        await receiver.deliver(to: cat.reader)
        expect(try String(contentsOf: cat.shelf.items[0].url, encoding: .utf8) == "half", "The retry differs")
        storage.removeAll()
        expect(!fm.fileExists(atPath: receiver.folder!.path), "The retry left its folder")
    }
}
