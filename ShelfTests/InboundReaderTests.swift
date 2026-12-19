import AppKit
import Testing
@testable import Shelf

@MainActor
final class TestClipboard: ShelfClipboard {
    let board: NSPasteboard
    var unavailable = false
    var reportedTypes: [NSPasteboard.PasteboardType]?
    private(set) var metadataReads = 0

    init(board: NSPasteboard) { self.board = board }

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
        board.setString(string, forType: type)
    }
}

private final class PasteProvider: NSObject, NSPasteboardItemDataProvider {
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

@MainActor
final class InboundReaderTests {
    @MainActor
    private final class Received {
        var items: [ShelfItem] = []
    }

    private let files = TestFiles()
    private let pasteboard = NSPasteboard.withUniqueName()

    isolated deinit {
        pasteboard.releaseGlobally()
    }

    private func read() -> (accepted: Bool, items: [ShelfItem]) {
        let received = Received()
        let accepted = InboundReader(storage: files.storage).read(pasteboard) { received.items += $0 }
        return (accepted, received.items)
    }

    private func makeFile(_ name: String, contents: String = "x") throws -> URL {
        let url = files.storage.root.appendingPathComponent("originals", isDirectory: true).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test func fileURLsAreKeptByReference() throws {
        let a = try makeFile("a.txt")
        let b = try makeFile("b.png")
        pasteboard.writeObjects([a as NSURL, b as NSURL])

        let (accepted, items) = read()
        #expect(accepted)
        #expect(items.map(\.url.standardizedFileURL) == [a.standardizedFileURL, b.standardizedFileURL])
        for item in items {
            guard case .file(let reference) = item else {
                Issue.record("expected a file reference, got \(item)")
                continue
            }
            #expect(reference.bookmark != nil)
        }
        // Nothing is generated for files.
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.storage.root.path) == ["originals"])
    }

    @Test func fileURLsWinOverText() throws {
        let a = try makeFile("a.txt")
        let item = NSPasteboardItem()
        item.setString(a.absoluteString, forType: .fileURL)
        item.setString("some text", forType: .string)
        pasteboard.writeObjects([item])

        let (_, items) = read()
        #expect(items.count == 1)
        #expect(items.first.map { if case .file = $0 { true } else { false } } == true)
    }

    @Test func webURLBecomesWeblocNamedByTitle() throws {
        let item = NSPasteboardItem()
        item.setString("https://example.com/page", forType: .URL)
        item.setString("Example: Page", forType: InboundReader.urlNameType)
        item.setString("https://example.com/page", forType: .string)
        pasteboard.writeObjects([item])

        let (accepted, items) = read()
        #expect(accepted)
        guard case .generated(let file, .webURL) = items.first else {
            Issue.record("expected a generated web link")
            return
        }
        let url = file.url
        #expect(url.lastPathComponent == "Example- Page.webloc")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String]
        #expect(plist == ["URL": "https://example.com/page"])
    }

    @Test func webURLWithoutTitleIsNamedByHost() throws {
        pasteboard.writeObjects([URL(string: "https://www.example.org/a/b")! as NSURL])
        let (_, items) = read()
        #expect(items.first?.name == "www.example.org.webloc")
    }

    @Test(arguments: [
        String(repeating: "a", count: 260),
        String(repeating: "長いページ名", count: 100),
        String(repeating: "👨‍👩‍👧‍👦", count: 100),
    ])
    func longWebPageTitleCanBeSavedTwice(title: String) throws {
        let item = NSPasteboardItem()
        item.setString("https://example.com/page", forType: .URL)
        item.setString(title, forType: InboundReader.urlNameType)
        pasteboard.writeObjects([item])

        let first = read()
        let second = read()
        #expect(first.accepted && second.accepted)
        let a = try #require(first.items.first?.url)
        let b = try #require(second.items.first?.url)
        #expect(a != b)
        #expect(b.lastPathComponent.hasSuffix(" 2.webloc"))
        for url in [a, b] {
            #expect(url.lastPathComponent.utf8.count <= 255)
            #expect(url.pathExtension == "webloc")
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String]
            #expect(plist == ["URL": "https://example.com/page"])
        }
    }

    @Test func textBecomesTxtNamedByFirstLine() throws {
        pasteboard.setString("\n  Meeting notes  \nsecond line", forType: .string)

        let (accepted, items) = read()
        #expect(accepted)
        guard case .generated(let file, .text) = items.first else {
            Issue.record("expected generated text")
            return
        }
        let url = file.url
        #expect(url.lastPathComponent == "Meeting notes.txt")
        #expect(try String(contentsOf: url, encoding: .utf8) == "\n  Meeting notes  \nsecond line")
    }

    @Test func sameTextTwiceGetsNumberedNames() throws {
        pasteboard.setString("hello", forType: .string)
        let first = read().items
        let second = read().items
        #expect(first.map(\.name) == ["hello.txt"])
        #expect(second.map(\.name) == ["hello 2.txt"])
    }

    @Test func emptyPasteboardIsRejected() {
        let (accepted, items) = read()
        #expect(!accepted)
        #expect(items.isEmpty)
    }

    @Test func pasteRejectsMultipleItemsAndFileTypesBeforeRequestingAnyValue() throws {
        let reader = InboundReader(storage: files.storage)
        let provider = PasteProvider()
        let clipboard = TestClipboard(board: pasteboard)
        try #require(pasteboard.writeObjects([provider.item(.string), provider.item(.URL)]))
        #expect(reader.readPaste(clipboard) == .failure(.unsupported))
        #expect(provider.requests.isEmpty)

        let fileTypes = ["public.file-url", "com.apple.pasteboard.promised-file-url"] + NSFilePromiseReceiver.readableDraggedTypes
        clipboard.reportedTypes = [.URL, .string]
        for type in fileTypes {
            pasteboard.clearContents()
            try #require(pasteboard.writeObjects([provider.item(.URL, .string, .init(type))]))
            #expect(reader.readPaste(clipboard) == .failure(.unsupported))
            #expect(provider.requests.isEmpty)
        }
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.URL, .string)]))
        for type in fileTypes + ["NSFilenamesPboardType", "Apple files promise pasteboard type", "NSPromiseContentsPboardType"] {
            clipboard.reportedTypes = [.URL, .string, .init(type)]
            #expect(reader.readPaste(clipboard) == .failure(.unsupported))
            #expect(provider.requests.isEmpty)
        }
        clipboard.reportedTypes = nil
        #expect(reader.readPaste(clipboard) == .failure(.unavailable))
        #expect(provider.requests == [.URL])
    }

    @Test(arguments: ["http://example.org", "HTTPS://example.org/a%20b?x=1#abc"])
    func pasteRequestsOnlyTheURLAndWritesTheLink(value: String) throws {
        let provider = PasteProvider()
        provider.values = [.URL: value, .string: "label", InboundReader.urlNameType: "name"]
        try #require(pasteboard.writeObjects([provider.item(.URL, .string, InboundReader.urlNameType)]))
        let item = try InboundReader(storage: files.storage).readPaste(pasteboard).get()
        #expect(provider.requests == [.URL])
        #expect(item.name == "example.org.webloc")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: item.url), format: nil)
        #expect(plist as? [String: String] == ["URL": value])
    }

    @Test(arguments: [
        "file:///tmp/example", "mailto:example@example.org", "https:///missing", "https://example.org/a b",
        "http://host:65536", "https://%0a", "http://%2F", "https://[bad]",
    ])
    func pasteNeverFallsBackToALabel(value: String) throws {
        let provider = PasteProvider()
        provider.values = [.URL: value, .string: "label"]
        try #require(pasteboard.writeObjects([provider.item(.string, .URL)]))
        #expect(InboundReader(storage: files.storage).readPaste(pasteboard) == .failure(.unsupported))
        #expect(provider.requests == [.URL])
    }

    @Test func pasteDistinguishesEmptyUnavailableAndUnsupportedText() throws {
        let reader = InboundReader(storage: files.storage)
        let provider = PasteProvider()
        #expect(reader.readPaste(pasteboard) == .failure(.empty))
        try #require(pasteboard.writeObjects([provider.item(.string)]))
        #expect(reader.readPaste(pasteboard) == .failure(.unavailable))
        #expect(provider.requests == [.string])
        pasteboard.clearContents()
        pasteboard.setString("", forType: .string)
        #expect(reader.readPaste(pasteboard) == .failure(.empty))
        pasteboard.clearContents()
        pasteboard.setString(" \n FiLe:///tmp/secret", forType: .string)
        #expect(reader.readPaste(pasteboard) == .failure(.unsupported))
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.png)]))
        #expect(reader.readPaste(pasteboard) == .failure(.unsupported))
        #expect(provider.requests == [.string])
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.string, .rtf)]))
        #expect(reader.readPaste(pasteboard) == .failure(.unsupported))
        #expect(provider.requests == [.string])
    }

    @Test(arguments: ["https://example.org/", "見出し\n<p>例</p>\r\n"])
    func pastedStringsStayTextEvenForLinks(text: String) throws {
        let provider = PasteProvider()
        provider.values = [.string: text]
        try #require(pasteboard.writeObjects([provider.item(.string)]))
        let item = try InboundReader(storage: files.storage).readPaste(pasteboard).get()
        #expect(provider.requests == [.string])
        #expect(item.url.pathExtension == "txt")
        #expect(try Data(contentsOf: item.url) == Data(text.utf8))
    }

    @Test(arguments: [
        ("a/b:c", "a-b-c"),
        ("   ", "テキスト"),
        ("\r\n\n週報\u{2028}本文", "週報"),
        ("\n   \n本文", "テキスト"),
        ("\r\n\n", "テキスト"),
        (".hidden", "hidden"),
        (String(repeating: "あ", count: 60), String(repeating: "あ", count: 40)),
        (String(repeating: "👩‍💻", count: 41), String(repeating: "👩‍💻", count: 40)),
    ])
    func fileNameFromText(text: String, expected: String) {
        #expect(InboundReader.fileName(fromText: text) == expected)
    }
}
