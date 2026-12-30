import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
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

/// A picture of 4 × 3 pixels.
func imageData(_ type: UTType) throws -> Data {
    let context = try #require(CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

/// Supplies its values only when they are asked for, as other apps can.
final class PasteProvider: NSObject, NSPasteboardItemDataProvider {
    typealias Flavor = NSPasteboard.PasteboardType
    var values: [Flavor: String] = [:]
    var images: [Flavor: Data] = [:]
    private(set) var requests: [Flavor] = []

    func item(_ types: Flavor...) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        precondition(item.setDataProvider(self, forTypes: types))
        return item
    }

    func pasteboard(_ board: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: Flavor) {
        requests.append(type)
        if let value = values[type] { item.setString(value, forType: type) }
        if let image = images[type] { item.setData(image, forType: type) }
    }
}
