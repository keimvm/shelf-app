import AppKit
import Testing
@testable import Shelf

final class TestFiles {
    let storage = makeStorage()

    static func makeStorage() -> TemporaryStorage {
        // Match Items.noindex. An indexer reading a test file can otherwise count as a receiver (F9).
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfTests-\(UUID().uuidString).noindex", isDirectory: true)
        return TemporaryStorage(root: root)
    }

    func makeFile(_ name: String, contents: String = "x") throws -> URL {
        let url = try storage.directory().appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    deinit {
        try? FileManager.default.removeItem(at: storage.root)
    }
}

final class TestDefaults {
    private let name = "ShelfTests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: name)!
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}

@MainActor
final class TestClipboard: ShelfClipboard {
    let board = NSPasteboard.withUniqueName()
    var unavailable = false
    var refusesWrites = false
    var reportedTypes: [NSPasteboard.PasteboardType]?
    private(set) var metadataReads = 0

    isolated deinit {
        board.releaseGlobally()
    }

    func dropText(_ text: String, into shelf: Shelf, using reader: InboundReader) throws -> ShelfItem {
        board.clearContents()
        try #require(board.setString(text, forType: .string))
        let count = shelf.items.count
        let accepted = reader.read(board) { shelf.append($0) }
        try #require(accepted)
        try #require(shelf.items.count == count + 1)
        return try #require(shelf.items.last)
    }

    var pasteboardItems: [NSPasteboardItem]? {
        metadataReads += 1
        return unavailable ? nil : board.pasteboardItems
    }

    var types: [NSPasteboard.PasteboardType]? {
        metadataReads += 1
        return reportedTypes ?? board.types
    }

    func clearContents() -> Int { board.clearContents() }
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        !refusesWrites && board.setString(string, forType: type)
    }
}

extension ShelfController {
    /// Shows the cat and opens the shelf on it, unless it already is.
    func unfold(near point: CGPoint) {
        show(near: point)
        open()
    }
}

extension InboundReader {
    func receive(_ names: [String], into shelf: Shelf) throws -> DeferredPromiseReceiver {
        let receiver = DeferredPromiseReceiver(names: names)
        let accepted = receivePromises([receiver]) { shelf.append($0) }
        try #require(accepted)
        return receiver
    }
}

/// Runs what a finished transfer left for the main run loop.
@MainActor
func runMainLoopOnce(in mode: RunLoop.Mode = .default) {
    RunLoop.main.run(mode: mode, before: Date())
}
