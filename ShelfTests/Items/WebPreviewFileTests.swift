import Foundation
import Testing
@testable import Shelf

@MainActor
final class WebPreviewFileTests {
    private let files = TestFiles()
    private let manager = FileManager.default

    private func page(_ name: String = "原本.html", body: String = "本文") throws -> WebPreviewFile {
        let file = FileReference(url: try files.makeFile(name, contents: body))
        return try #require(WebPreviewFile(.file(file)))
    }

    @Test(arguments: ["html", "HTM", "shtml", "shtm", "xhtml", "xht", "xhtm", "svg"])
    func choosesTheTypeForWebKit(_ ext: String) throws {
        let file = try page("Page.\(ext)")
        let mime = ext == "svg" ? "image/svg+xml" : ext.hasPrefix("x") ? "application/xhtml+xml" : "text/html"
        let result = try file.read(file.url, folders: [], remaining: 6)
        #expect(result.mimeType == mime && result.encoding == "utf-8")
        #expect(result.data == Data("本文".utf8))
    }

    @Test func foldersOtherFilesAndPastedTextStayOutOfWebKit() throws {
        for name in ["page.webarchive", "page.svgz", "page.rtf", "photo.png", "text"] {
            let url = try files.makeFile(name)
            #expect(WebPreviewFile(.file(FileReference(url: url))) == nil)
        }
        let folder = files.storage.root.appendingPathComponent("folder.html", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(WebPreviewFile(.file(FileReference(url: folder))) == nil)
        // Pasted code is shown as it is.
        let clipboard = TestClipboard()
        clipboard.board.setString("<h1>見出し</h1>", forType: .string)
        #expect(WebPreviewFile(try InboundReader(storage: files.storage).readPaste(clipboard).get()) == nil)
        let generated = try files.storage.write(Data("text".utf8), named: "text.html")
        #expect(WebPreviewFile(.generated(generated, .promise)) != nil)
    }

    @Test func readsTheVerifiedFileOnlyWithinTheBudget() throws {
        let empty = try page("empty.html", body: "")
        #expect(throws: WebPreviewFile.Failure.empty) {
            try empty.read(empty.url, folders: [], remaining: 1)
        }
        let file = try page()
        #expect(throws: WebPreviewFile.Failure.tooLarge) {
            try file.read(file.url, folders: [], remaining: 5)
        }
        let new = try files.makeFile("replacement.html", contents: "別のファイル")
        try manager.moveItem(at: file.item.url, to: files.storage.root.appendingPathComponent("moved.html"))
        try manager.moveItem(at: new, to: file.item.url)
        #expect(throws: (any Error).self) { try file.read(file.url, folders: [], remaining: 100) }
        #expect(try String(contentsOf: file.item.url, encoding: .utf8) == "別のファイル")
    }

    @Test func onlyRelativeStyleFontAndImagePathsStayWithinThePageDirectory() throws {
        let file = try page()
        let base = files.storage.root
        let folder = base.appendingPathComponent("Page_files")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let css = try files.makeFile("Page_files/資料 #1.css", contents: "body{}")
        _ = try files.makeFile("Page_files/font.woff2")
        _ = try files.makeFile("Page_files/\u{301}photo.png")
        _ = try files.makeFile(".\u{301}photo.png")
        let sibling = try files.makeFile("photo.png")
        try manager.createSymbolicLink(at: folder.appendingPathComponent("linked.png"), withDestinationURL: sibling)
        try manager.createSymbolicLink(at: base.appendingPathComponent("link"), withDestinationURL: folder)
        _ = try files.makeFile(".hidden.png")
        _ = try files.makeFile("side.txt")
        func read(_ path: String) throws -> WebPreviewFile.Resource {
            let request = try #require(URL(string: path, relativeTo: file.url)?.absoluteURL)
            return try file.read(request, folders: [], remaining: 100)
        }
        #expect(try read("Page_files/%E8%B3%87%E6%96%99%20%231.css?v=1").data == Data(contentsOf: css))
        #expect(try read("Page_files/font.woff2").mimeType == "font/woff2")
        #expect(try read("photo.png").mimeType == "image/png")
        for path in ["../photo.png", "/photo.png", "%2E%2E/photo.png", "Page_files/%2e%2e/photo.png",
                     "Page_files%2Ffont.woff2", "Page_files%2F%CC%81photo.png", ".%CC%81photo.png",
                     "photo.png%00.png", ".hidden.png", "side.txt",
                     "link/font.woff2", "Page_files/linked.png", "file://\(sibling.path)", "https://example.org/photo.png"] {
            #expect(throws: (any Error).self, "\(path)") { try read(path) }
        }
    }

    @Test func localScriptsAreOnlyAvailableForTheRequestedPDFAndUseTheSameFileChecks() throws {
        let file = try page()
        let source = try files.makeFile("chart.js", contents: "draw()")
        try manager.createSymbolicLink(at: files.storage.root.appendingPathComponent("link.js"), withDestinationURL: source)
        let request = try #require(URL(string: "chart.js", relativeTo: file.url)?.absoluteURL)
        #expect(throws: WebPreviewFile.Failure.unavailable) { try file.read(request, folders: [], remaining: 80) }
        #expect(throws: WebPreviewFile.Failure.tooLarge) {
            try file.read(request, folders: [], remaining: 4, runsScripts: true)
        }
        let script = try file.read(request, folders: [], remaining: 80, runsScripts: true)
        #expect(script.mimeType == "text/javascript" && script.data == Data("draw()".utf8))
        for path in ["../chart.js", "link.js", "https://example.invalid/chart.js", source.absoluteString] {
            let url = try #require(URL(string: path, relativeTo: file.url)?.absoluteURL)
            #expect(throws: (any Error).self) { try file.read(url, folders: [], remaining: 80, runsScripts: true) }
        }
    }

    @Test func anEditWhileOtherPagesRenderDoesNotRunNewScripts() throws {
        let file = try page()
        try #require(file.item.version != nil)
        let changed = Data("<script>draw()</script>".utf8)
        try changed.write(to: file.item.url)
        #expect(throws: WebPreviewFile.Failure.unavailable) {
            try file.read(file.url, folders: [], remaining: 80, runsScripts: true)
        }
        #expect(try file.read(file.url, folders: [], remaining: 80).data == changed)
    }

    @Test func letsThePageDeclareItsEncodingForLegacyJapanese() {
        let ascii = Data("<meta charset=ISO-2022-JP>\u{1B}$BF|K\\8l\u{1B}(B".utf8)
        #expect(WebPreviewFile.Resource(ascii, "text/html").encoding == nil)
        #expect(WebPreviewFile.Resource(Data([0x82, 0xA0]), "text/html").encoding == nil)
        #expect(WebPreviewFile.Resource(Data("日本語".utf8), "image/png").encoding == nil)
    }

    @Test(arguments: [
        ("text/html", "<meta charset=euc-jp>"),
        ("text/html", "<META http-equiv='Content-Type' content='text/html; charset=EUC-JP'>"),
        ("application/xhtml+xml", "<?xml version='1.0' encoding='EUC-JP'?>"),
        ("image/svg+xml", "<?xml version=\"1.0\" encoding=\"EUC-JP\"?>"),
        ("text/css", "@charset \"EUC-JP\";"),
    ])
    func aDeclaredEncodingWinsOverBytesThatAlsoReadAsUTF8(_ mime: String, _ declaration: String) {
        #expect(WebPreviewFile.Resource(Data((declaration + "©").utf8), mime).encoding == nil)
    }

    @Test(arguments: [
        "<!-- <meta charset=euc-jp> -->",
        "<meta name=description content='charset=euc-jp'>",
        "<p>charset=euc-jp</p>",
        "\u{FEFF}<meta charset=euc-jp>",
    ])
    func textThatOnlyMentionsACharsetStaysUTF8(_ head: String) {
        #expect(WebPreviewFile.Resource(Data((head + "日本語").utf8), "text/html").encoding == "utf-8")
    }

    @Test func grantsAreForTheContainingFolderAndSurviveRestartUntilRemoved() throws {
        let file = try page()
        let subfolder = try files.storage.makeFolder()
        #expect(throws: (any Error).self) { try PreviewFolder(subfolder, for: file.item) }
        let folder = try PreviewFolder(files.storage.root, for: file.item)
        #expect(folder.contains(file.item.url))
        #expect(!folder.contains(URL(fileURLWithPath: files.storage.root.path + "-other/doc.html")))
        let defaults = TestDefaults()
        let settings = PreviewFolders(defaults: defaults)
        settings.allow(folder)
        settings.allow(folder)
        let restored = PreviewFolders(defaults: defaults)
        #expect(restored.folders == [folder])
        restored.forget(folder)
        #expect(PreviewFolders(defaults: defaults).folders.isEmpty)
    }

    @Test func aGrantDoesNotFollowARenamedFolderOrOpenItsReplacement() throws {
        let directory = try files.storage.makeFolder()
        let url = directory.appendingPathComponent("Report.html")
        try Data("本文".utf8).write(to: url)
        let grant = try PreviewFolder(directory, for: .file(FileReference(url: url)))
        #expect(try grant.withAccess(for: url) { true })
        let moved = files.storage.root.appendingPathComponent("renamed")
        try manager.moveItem(at: directory, to: moved)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("別の本文".utf8).write(to: url)
        var reads = 0
        for page in [url, moved.appendingPathComponent("Report.html")] {
            #expect(throws: CocoaError.self) { try grant.withAccess(for: page) { reads += 1 } }
        }
        #expect(reads == 0)
    }
}
