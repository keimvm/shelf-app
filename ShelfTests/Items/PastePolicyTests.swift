import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Shelf

@MainActor
final class PastePolicyTests {
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private var pasteboard: NSPasteboard { clipboard.board }
    private let provider = PasteProvider()
    private lazy var reader = InboundReader(storage: files.storage)

    @Test(arguments: [TestClipboard.Unavailable.items, .types])
    func incompleteMetadataStopsPasteBeforeAnyValueIsRead(missing: TestClipboard.Unavailable) throws {
        provider.values = [.string: "secret", .URL: "https://example.org"]
        try #require(pasteboard.writeObjects([provider.item(.URL, .string)]))
        clipboard.unavailable = missing
        #expect(reader.readPaste(clipboard) == .failure(.unavailable))
        #expect(provider.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: files.storage.root.path))
    }

    @Test func pasteRejectsMultipleItemsAndReportsFilesFirst() throws {
        try #require(pasteboard.writeObjects([provider.item(.string), provider.item(.URL)]))
        #expect(reader.readPaste(clipboard) == .failure(.multiple))
        #expect(provider.requests.isEmpty)

        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.string), provider.item(.fileURL)]))
        #expect(reader.readPaste(clipboard) == .failure(.file))
        #expect(provider.requests.isEmpty)

        #expect(!FileManager.default.fileExists(atPath: files.storage.root.path))
    }

    @Test func fileTypesReportedOnlyByTheItemOrOnlyByTheBoardStillBlockPaste() throws {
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
        #expect(reader.readPaste(pasteboard) == .failure(.file))
        #expect(!FileManager.default.fileExists(atPath: files.storage.root.path))
    }

    @Test(arguments: ["http://example.org", "HTTPS://example.org/a%20b?x=1#abc"])
    func pasteRequestsOnlyTheURLAndWritesTheLink(value: String) throws {
        provider.values = [.URL: value, .string: "label", InboundReader.urlNameType: "name"]
        try #require(pasteboard.writeObjects([provider.item(.URL, .string, InboundReader.urlNameType, .tiff)]))
        let item = try reader.readPaste(pasteboard).get()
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
        provider.values = [.URL: value, .string: "label"]
        try #require(pasteboard.writeObjects([provider.item(.string, .URL)]))
        #expect(reader.readPaste(pasteboard) == .failure(reason))
        #expect(provider.requests == [.URL])
    }

    @Test func pasteDistinguishesEmptyUnavailableAndUnsupportedText() throws {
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
        try #require(pasteboard.writeObjects([provider.item(.pdf)]))
        #expect(reader.readPaste(pasteboard) == .failure(.unsupported))
        #expect(provider.requests == [.string])
    }

    // A screenshot, a photo from an iPhone and an image from Safari (verification.md §83).
    @Test(arguments: [(UTType.png, "png"), (.jpeg, "jpeg"), (.heic, "heic"), (.tiff, "png")])
    func pasteKeepsAnImageAndOnlyTurnsATIFFIntoAPNG(type: UTType, ext: String) throws {
        let flavor = NSPasteboard.PasteboardType(type.identifier)
        let data = try imageData(type)
        provider.images = [flavor: data]
        try #require(pasteboard.writeObjects([provider.item(flavor, .html, .init("com.apple.webarchive"))]))
        let item = try reader.readPaste(pasteboard).get()
        #expect(provider.requests == [flavor])
        guard case .generated(_, .image) = item else { return #expect(Bool(false), "\(item)") }
        #expect(item.name.wholeMatch(of: /画像 \d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d\.(\w+)/)?.1 == ext[...])
        let saved = try Data(contentsOf: item.url)
        #expect((saved == data) == (type != .tiff))
        let image = try #require(NSBitmapImageRep(data: saved))
        #expect(image.pixelsWide == 4 && image.pixelsHigh == 3)
    }

    @Test func pasteTakesTheFirstFormatThatNeedsNoConversion() throws {
        provider.images = [.png: try imageData(.png), .tiff: try imageData(.tiff)]
        try #require(pasteboard.writeObjects([provider.item(.tiff, .png)]))
        #expect(try Data(contentsOf: reader.readPaste(pasteboard).get().url) == provider.images[.png])
        #expect(provider.requests == [.png])
    }

    @Test(arguments: ["", "\u{FFFC}\n"])
    func pasteTakesTheImageBesideTextThatSaysNothing(text: String) throws {
        provider.values = [.string: text]
        provider.images = [.png: try imageData(.png)]
        try #require(pasteboard.writeObjects([provider.item(.string, .png)]))
        #expect(try reader.readPaste(pasteboard).get().url.pathExtension == "png")
        #expect(provider.requests == [.string, .png])
    }

    @Test func pasteRefusesWhatOnlyClaimsToBeAnImage() throws {
        for data in [nil, Data(), Data("not an image".utf8), try imageData(.png).prefix(20)] {
            provider.images[.png] = data
            pasteboard.clearContents()
            try #require(pasteboard.writeObjects([provider.item(.png)]))
            #expect(reader.readPaste(pasteboard) == .failure(.unavailable))
        }
        #expect(!FileManager.default.fileExists(atPath: files.storage.root.path))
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
        let text = "見出し\n本文\n"
        provider.values = [.string: text]
        let item = NSPasteboardItem()
        try #require(item.setDataProvider(provider, forTypes: types.map { .init($0) } + [.string]))
        try #require(pasteboard.writeObjects([item]))
        let pasted = try reader.readPaste(pasteboard).get()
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
        let item = try reader.readPaste(pasteboard).get()
        #expect(item.name == "example.org.webloc")
    }

    @Test(arguments: ["org.nspasteboard.ConcealedType", "org.nspasteboard.concealedtype"])
    func pasteRefusesConfidentialTextWithoutRequestingIt(marker: String) throws {
        let concealed = NSPasteboard.PasteboardType(marker)
        provider.values = [.string: "secret", .URL: "https://example.org"]
        try #require(pasteboard.writeObjects([provider.item(.string, .URL, .png, concealed)]))
        clipboard.reportedTypes = [.string]
        #expect(reader.readPaste(clipboard) == .failure(.concealed))
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.string)]))
        clipboard.reportedTypes = [.string, concealed]
        #expect(reader.readPaste(clipboard) == .failure(.concealed))
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([provider.item(.string), provider.item(.fileURL, concealed)]))
        clipboard.reportedTypes = [.string]
        #expect(reader.readPaste(clipboard) == .failure(.concealed))
        #expect(provider.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: files.storage.root.path))
    }

    @Test(arguments: [("\u{FFFC}", false), ("\u{FFFC}\n\u{FFFC}\n", false), ("図 \u{FFFC}", true)])
    func pasteNeedsMoreThanImagePlaceholders(text: String, accepted: Bool) throws {
        provider.values = [.string: text]
        try #require(pasteboard.writeObjects([provider.item(.string, .rtf)]))
        let result = reader.readPaste(pasteboard)
        #expect(provider.requests == [.string])
        if accepted {
            #expect(try Data(contentsOf: result.get().url) == Data(text.utf8))
        } else {
            #expect(result == .failure(.unsupported))
            #expect(!FileManager.default.fileExists(atPath: files.storage.root.path))
        }
    }

    @Test(arguments: ["https://example.org/", "見出し\n<p>例</p>\r\n"])
    func pastedStringsStayTextEvenForLinks(text: String) throws {
        provider.values = [.string: text]
        try #require(pasteboard.writeObjects([provider.item(.string)]))
        let item = try reader.readPaste(pasteboard).get()
        #expect(provider.requests == [.string])
        #expect(item.url.pathExtension == "txt")
        #expect(try Data(contentsOf: item.url) == Data(text.utf8))
    }
}
