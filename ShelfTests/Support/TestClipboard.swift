import AppKit
import Testing
@testable import Shelf

/// A pasteboard of one test, which counts how often it is asked for its types.
@MainActor
final class TestClipboard: ShelfClipboard {
    let board = NSPasteboard.withUniqueName()
    enum Unavailable { case items, types }
    var unavailable: Unavailable?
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
        return unavailable == .items ? nil : board.pasteboardItems
    }

    var types: [NSPasteboard.PasteboardType]? {
        metadataReads += 1
        return unavailable == .types ? nil : reportedTypes ?? board.types
    }

    func clearContents() -> Int { board.clearContents() }
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        !refusesWrites && board.setString(string, forType: type)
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

/// Supplies its values only when they are asked for, as other apps can.
final class PasteProvider: NSObject, NSPasteboardItemDataProvider {
    typealias Flavor = NSPasteboard.PasteboardType
    var values: [Flavor: String] = [:]
    private(set) var requests: [Flavor] = []

    func item(_ types: Flavor...) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        precondition(item.setDataProvider(self, forTypes: types))
        return item
    }

    func pasteboard(_ board: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: Flavor) {
        requests.append(type)
        if let value = values[type] { item.setString(value, forType: type) }
    }
}
