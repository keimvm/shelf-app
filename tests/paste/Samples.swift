import AppKit

func report(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

@MainActor
func reportButtons(in window: NSWindow) {
    guard let top = NSScreen.screens.first?.frame.maxY else { return }
    for case let button as NSButton in window.contentView!.subviews {
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        report("button=\(button.title) x=\(Int(rect.midX)) y=\(Int(top - rect.midY))")
    }
}

typealias TypeID = NSPasteboard.PasteboardType

var sandboxed: Bool { ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil }

func fileTypeSummary(board: [TypeID]?, items: [[TypeID]]) -> String {
    let file = board.map { String($0.contains(.fileURL)) } ?? "nil"
    let flags = items.map { String($0.contains(.fileURL)) }.joined(separator: ",")
    return "fileType board=\(file) item=\(items.isEmpty ? "none" : flags) items=\(items.count)"
}

@MainActor
func testBoard() -> (Sample, NSPasteboard)? {
    let args = CommandLine.arguments
    guard args.count == 4, args[1] == "exchange", let sample = Sample(rawValue: args[2]),
          let id = UUID(uuidString: args[3]) else { return nil }
    guard sandboxed else {
        report("exchange requires App Sandbox")
        exit(1)
    }
    if sample == .noValue {
        report("noValue requires a live provider. Use Paste test or the Source window.")
        exit(2)
    }
    return (sample, NSPasteboard(name: .init("ShelfPaste." + id.uuidString)))
}

private final class MissingTextProvider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ board: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: TypeID) {
        report("provider requestedString=\(type == .string) supplied=false")
    }
}

enum Sample: String, CaseIterable {
    case text, web, empty, unsupported, mixed, promise, missing, sibling, missingWeb, separate, noValue, image

    static let body = "Shelf #9\n<p>検証用</p>"
    static let link = "https://example.invalid/shelf-9"
    static let file = "file:///shelf-9-does-not-exist"
    private static let bundled = Bundle.main.url(forResource: "sample", withExtension: "txt")!
    private static let absent = bundled.deletingLastPathComponent().appending(component: "missing.txt")

    @MainActor
    var items: [NSPasteboardItem] {
        switch self {
        case .text: [item([.string: Self.body])]
        case .web: [item([.URL: Self.link, .string: "label"])]
        case .empty: []
        case .unsupported: [item([TypeID("dev.keimvm.unsupported"): "x"])]
        case .mixed: [item([.fileURL: Self.bundled.absoluteString, .string: Self.body])]
        case .missing: [item([.fileURL: Self.file, .string: Self.body])]
        case .sibling: [item([.fileURL: Self.absent.absoluteString, .string: Self.body])]
        case .missingWeb: [item([.fileURL: Self.file, .URL: Self.link, .string: "label"])]
        case .separate: Self.text.items + [item([.fileURL: Self.file])]
        case .promise: [item([TypeID(NSFilePromiseReceiver.readableDraggedTypes[0]): "x", .string: Self.body])]
        case .noValue: [Self.unavailableText()]
        case .image: [Self.copiedImage()]
        }
    }

    static let imageSize = NSSize(width: 4, height: 3)

    /// As from Safari, which offers no PNG and no text.
    @MainActor
    private static func copiedImage() -> NSPasteboardItem {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(imageSize.width), pixelsHigh: Int(imageSize.height),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let item = item([.html: "<img src=\"https://example.invalid/a.png\">"])
        precondition(item.setData(bitmap.tiffRepresentation!, forType: .tiff))
        return item
    }

    @MainActor
    private static func unavailableText() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        precondition(item.setDataProvider(MissingTextProvider(), forTypes: [.string]))
        return item
    }
}

@MainActor
func item(_ values: [TypeID: String]) -> NSPasteboardItem {
    let item = NSPasteboardItem()
    for (type, value) in values {
        precondition(item.setString(value, forType: type))
    }
    return item
}

@MainActor
func write(_ items: [NSPasteboardItem], to board: NSPasteboard) -> Bool {
    board.prepareForNewContents(with: .currentHostOnly)
    return items.isEmpty || board.writeObjects(items)
}
