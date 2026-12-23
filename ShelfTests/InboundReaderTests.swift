import AppKit
import Testing
@testable import Shelf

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
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private var pasteboard: NSPasteboard { clipboard.board }

    private func read() -> (accepted: Bool, items: [ShelfItem]) {
        var items: [ShelfItem] = []
        let accepted = InboundReader(storage: files.storage).read(pasteboard) { items += $0 }
        return (accepted, items)
    }

    private func makeFile(_ name: String) throws -> URL {
        let url = files.storage.root.appendingPathComponent("originals", isDirectory: true).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    @Test func fileURLsAreKeptByReference() throws {
        let a = try makeFile("a.txt")
        let b = try makeFile("b.png")
        pasteboard.writeObjects([a as NSURL, b as NSURL])

        let (accepted, items) = read()
        #expect(accepted)
        #expect(items.map(\.url.standardizedFileURL) == [a.standardizedFileURL, b.standardizedFileURL])
        let shelf = Shelf()
        shelf.append(items)
        #expect(shelf.items.map(\.id) == items.map(\.id))
        for item in shelf.items {
            guard case .file(let reference) = item else {
                Issue.record("expected a file reference, got \(item)")
                continue
            }
            #expect(reference.isAvailable && reference.bookmark != nil)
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

        let (accepted, items) = read()
        #expect(accepted)
        #expect(items.map(\.url.standardizedFileURL) == [a.standardizedFileURL])
        guard case .file = items.first else {
            Issue.record("expected a file reference")
            return
        }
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
        #expect(file.cardPreview == "example.com")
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
        #expect(file.cardPreview == "Meeting notes  \nsecond line")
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
        try #require(pasteboard.writeObjects([provider.item(.string), provider.item(.URL)]))
        #expect(reader.readPaste(clipboard) == .failure(.multiple))
        #expect(provider.requests.isEmpty)

        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.string), provider.item(.fileURL)]))
        #expect(reader.readPaste(clipboard) == .failure(.file))
        #expect(provider.requests.isEmpty)

        let fileTypes = ["public.file-url", "public.FILE-URL", "com.apple.pasteboard.promised-file-url",
                         "COM.APPLE.PASTEBOARD.PROMISED-FILE-URL"] + NSFilePromiseReceiver.readableDraggedTypes
        clipboard.reportedTypes = [.URL, .string]
        for type in fileTypes {
            pasteboard.clearContents()
            try #require(pasteboard.writeObjects([provider.item(.URL, .string, .init(type))]))
            #expect(reader.readPaste(clipboard) == .failure(.file))
            #expect(provider.requests.isEmpty)
        }
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.URL, .string)]))
        let legacyTypes = ["NSFilenamesPboardType", "Apple files promise pasteboard type", "NSPromiseContentsPboardType",
                           NSPasteboard.PasteboardType.fileContents.rawValue, "NSFileContentsPboardType", "NXTypedFileContentsPboardType:txt"]
        for type in fileTypes + legacyTypes {
            clipboard.reportedTypes = [.URL, .string, .init(type)]
            #expect(reader.readPaste(clipboard) == .failure(.file))
            #expect(provider.requests.isEmpty)
        }
        clipboard.reportedTypes = nil
        #expect(reader.readPaste(clipboard) == .failure(.unavailable))
        #expect(provider.requests == [.URL])
    }

    @Test func pasteRejectsFileWrapperWithText() throws {
        let wrapper = FileWrapper(regularFileWithContents: Data("contents".utf8))
        wrapper.preferredFilename = "abc.txt"
        try #require(pasteboard.write(wrapper))
        pasteboard.addTypes([.string], owner: nil)
        try #require(pasteboard.setString("abc.txt", forType: .string))
        try #require(pasteboard.pasteboardItems?.count == 1)
        try #require(pasteboard.types?.contains(.fileContents) == true)
        #expect(InboundReader(storage: files.storage).readPaste(pasteboard) == .failure(.file))
        #expect(!FileManager.default.fileExists(atPath: files.storage.root.path))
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
        ("FILE:///tmp/example", InboundReader.PasteError.file), ("mailto:example@example.org", .link),
        ("https:///missing", .link), ("https://example.org/a b", .link), ("http://host:65536", .link),
        ("https://%0a", .link), ("http://%2F", .link), ("https://[bad]", .link),
    ])
    func pasteNeverFallsBackToALabel(value: String, reason: InboundReader.PasteError) throws {
        let provider = PasteProvider()
        provider.values = [.URL: value, .string: "label"]
        try #require(pasteboard.writeObjects([provider.item(.string, .URL)]))
        #expect(InboundReader(storage: files.storage).readPaste(pasteboard) == .failure(reason))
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
        #expect(reader.readPaste(pasteboard) == .failure(.file))
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.png)]))
        #expect(reader.readPaste(pasteboard) == .failure(.unsupported))
        #expect(provider.requests == [.string])
    }

    // The types WebKit, Chromium and NSTextView write next to the plain text (verification.md §42).
    @Test(arguments: [
        ["public.rtf", "public.utf16-external-plain-text"],
        ["com.apple.webarchive", "public.rtf", "public.html"],
        ["public.html", "org.chromium.source-url"],
        ["org.chromium.source-url"],
        ["public.html", "public.tiff"],
    ])
    func pasteTakesOnlyThePlainTextOfStyledText(types: [String]) throws {
        let provider = PasteProvider()
        let text = "見出し\n本文\n"
        provider.values = [.string: text]
        let item = NSPasteboardItem()
        try #require(item.setDataProvider(provider, forTypes: types.map { .init($0) } + [.string]))
        try #require(pasteboard.writeObjects([item]))
        let pasted = try InboundReader(storage: files.storage).readPaste(pasteboard).get()
        #expect(provider.requests == [.string])
        #expect(pasted.name == "見出し.txt")
        #expect(try Data(contentsOf: pasted.url) == Data(text.utf8))
    }

    @Test func pasteTakesTheLinkBrowsersWriteWithTheirOwnTypes() throws {
        let titles = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")
        pasteboard.declareTypes([titles, .URL, InboundReader.urlNameType, .string], owner: nil)
        pasteboard.setPropertyList([["https://example.org/a"], ["Example"]], forType: titles)
        pasteboard.setString("https://example.org/a", forType: .URL)
        pasteboard.setString("label", forType: .string)
        let item = try InboundReader(storage: files.storage).readPaste(pasteboard).get()
        #expect(item.name == "example.org.webloc")
    }

    @Test(arguments: ["org.nspasteboard.ConcealedType", "org.nspasteboard.concealedtype"])
    func pasteRefusesConfidentialTextWithoutRequestingIt(marker: String) throws {
        let reader = InboundReader(storage: files.storage)
        let provider = PasteProvider()
        let concealed = NSPasteboard.PasteboardType(marker)
        provider.values = [.string: "secret", .URL: "https://example.org"]
        try #require(pasteboard.writeObjects([provider.item(.string, .URL, concealed)]))
        clipboard.reportedTypes = [.string]
        #expect(reader.readPaste(clipboard) == .failure(.concealed))
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.string)]))
        clipboard.reportedTypes = [.string, concealed]
        #expect(reader.readPaste(clipboard) == .failure(.concealed))
        #expect(provider.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: files.storage.root.path))
    }

    @Test(arguments: [("\u{FFFC}", false), ("\u{FFFC}\n\u{FFFC}\n", false), ("図 \u{FFFC}", true)])
    func pasteNeedsMoreThanImagePlaceholders(text: String, accepted: Bool) throws {
        let provider = PasteProvider()
        provider.values = [.string: text]
        try #require(pasteboard.writeObjects([provider.item(.string, .rtf)]))
        let result = InboundReader(storage: files.storage).readPaste(pasteboard)
        #expect(accepted ? (try? result.get()) != nil : result == .failure(.unsupported))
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
