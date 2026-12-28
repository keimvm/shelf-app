import Foundation
import Testing
@testable import Shelf

@MainActor
final class MarkdownTests {
    private let files = TestFiles()
    private let shelf = Shelf()
    private let manager = FileManager.default
    private let mebibyte = 1024 * 1024

    isolated deinit {
        shelf.releaseAccess()
    }

    private func generated(_ data: Data, kind: ShelfItem.Kind = .text) throws -> GeneratedFile {
        let file = try files.storage.write(data, named: kind == .webURL ? "Link.webloc" : "Note.txt")
        shelf.append([.generated(file, kind)])
        return file
    }

    private func original(_ name: String, _ data: Data) throws -> FileReference {
        let url = try files.storage.directory().appendingPathComponent(name)
        try data.write(to: url)
        let reference = FileReference(url: url)
        shelf.append([.file(reference)])
        return reference
    }

    private func webloc(_ url: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["URL": url], format: .xml, options: 0)
    }

    private struct Omission: Equatable {
        let id: ShelfItem.ID
        let reason: FormOmission
    }

    private func markdown(_ ids: [ShelfItem.ID]) throws -> (body: String, omissions: [Omission]) {
        let product = try TextProduct.read(shelf.refreshedInOrder(ids))
        return (product.body(.markdown), product.omitted.map { Omission(id: $0.id, reason: $0.reason) })
    }

    @Test func preservesExactSourcesInRequestedOrderOnly() throws {
        let code = "<p>例</p>\n````\n<script>alert(1)</script>"
        let url = "HTTPS://example.org/a(b)?x=1&y=%3E%0A#top"
        let quote = "\u{FEFF}e\u{301}\r\n\r\n```\r\n\t本文\r\n"
        let html = try original("Page.HtMl", Data(code.utf8))
        _ = try generated(Data("unselected".utf8))
        let link = try generated(webloc(url), kind: .webURL)
        let text = try generated(Data(quote.utf8))
        let before = shelf.items

        let textBlock = "引用\n\n````text\n\(quote)````"
        let linkBlock = "出典：<\(url)>"
        let htmlBlock = "ファイル名：` Page.HtMl `\n\n`````html\n\(code)\n`````"
        let ids = [text.id, link.id, html.id]
        let preview = try markdown(ids)
        #expect(preview.omissions.isEmpty)
        #expect(preview.body.utf8.elementsEqual("\(textBlock)\n\n\(linkBlock)\n\n\(htmlBlock)".utf8))
        let reordered = try markdown([html.id, text.id])
        #expect(reordered.body.utf8.elementsEqual("\(htmlBlock)\n\n\(textBlock)".utf8))
        #expect(try markdown([]).body.isEmpty)
        #expect(shelf.items == before)
    }

    @Test func closingFenceDoesNotAddAnEmptyLine() throws {
        for ending in ["\n", "\r\n", "\r", "\n\n"] {
            let code = "<p>line</p>" + ending
            let file = try original("sample\(shelf.items.count).html", Data(code.utf8))
            let body = try markdown([file.id]).body
            #expect(body.hasSuffix("```html\n\(code)```"))
        }
    }

    @Test func fileNameCannotEndItsCodeSpanOrStartAnotherLine() throws {
        let file = try original("```\n# [title](x)<img>.hTm", Data("<p>".utf8))
        #expect(try markdown([file.id]).body ==
                "ファイル名：```` ``` # [title](x)<img>.hTm ````\n\n```html\n<p>\n```")
    }

    @Test func malformedPropertyListsAndUnsafeLinksAreOmitted() throws {
        let missingKey = try PropertyListSerialization.data(fromPropertyList: ["link": "https://example.org"], format: .xml, options: 0)
        let wrongType = try PropertyListSerialization.data(fromPropertyList: ["URL": 1], format: .binary, options: 0)
        let links = ["page.html", "https:relative", "https:///path", "file:///tmp/file", "javascript:alert(1)",
                     "http://host:65536", "https://a/%zz", "https://x/>\n# heading", "https://host/a b",
                     "https://%0a", "http://%2F", "https://[bad]"]
        let data = try [Data("not a plist".utf8), missingKey, wrongType] + links.map(webloc)
        let ids = try data.map { try generated($0, kind: .webURL).id }
        let result = try markdown(ids)
        #expect(result.body.isEmpty)
        #expect(result.omissions == ids.map { .init(id: $0, reason: .invalidLink) })
    }

    @Test func excludesInvalidTextAndUnsupportedItemsInPlace() throws {
        let bad = try original("broken.html", Data([0xFF]))
        let binary = try original("binary.htm", Data([65, 0, 66]))
        let text = try generated(Data([0xC0, 0xAF]))
        let good = try generated(Data("ok".utf8))
        let other = try original("other.bin", Data("ignored".utf8))
        let link = try original("original.webloc", webloc("http://example.org"))
        let folder = files.storage.root.appendingPathComponent("folder.html", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let shortcut = files.storage.root.appendingPathComponent("shortcut.htm")
        try manager.createSymbolicLink(at: shortcut, withDestinationURL: other.url)
        let directory = FileReference(url: folder)
        let symlink = FileReference(url: shortcut)
        shelf.append([.file(directory), .file(symlink)])

        #expect(!ShelfForm.pdf.offer(for: [.file(symlink)]).isUsable)
        #expect(!ShelfForm.text.offer(for: [.file(symlink)]).isUsable)
        #expect(ShelfForm.zip.offer(for: [.file(symlink)]).detail == "1件の問題を確認")
        let unsupported = [directory.id, symlink.id, other.id, link.id]
        let invalid = [text.id, binary.id, bad.id]
        let result = try markdown(unsupported + [good.id] + invalid)
        #expect(result.body == "引用\n\n```text\nok\n```")
        #expect(result.omissions == unsupported.map { .init(id: $0, reason: .unsupported) }
                + invalid.map { .init(id: $0, reason: .invalidText) })
    }

    @Test func followsRenameIgnoresReplacementAndOmitsTrashAndDeletion() throws {
        let file = try original("page.html", Data("ORIGINAL".utf8))
        let moved = files.storage.root.appendingPathComponent("renamed.htm")
        try manager.moveItem(at: file.url, to: moved)
        try Data("OTHER".utf8).write(to: file.url)
        let expected = "ファイル名：` renamed.htm `\n\n```html\nORIGINAL\n```"
        #expect(try markdown([file.id]).body == expected)

        let trash = files.storage.root.appendingPathComponent(".Trash", isDirectory: true)
        try manager.createDirectory(at: trash, withIntermediateDirectories: false)
        let trashed = trash.appendingPathComponent("page.html")
        try manager.moveItem(at: moved, to: trashed)
        #expect(try markdown([file.id]).omissions == [.init(id: file.id, reason: .problem(.trashed))])
        try manager.moveItem(at: trashed, to: moved)
        #expect(try markdown([file.id]).body == expected)
        try manager.removeItem(at: moved)
        #expect(try markdown([file.id]).omissions == [.init(id: file.id, reason: .problem(.missing))])
        #expect(try Data(contentsOf: file.url) == Data("OTHER".utf8))
    }

    @Test(arguments: [false, true])
    func followsTheOriginalIfItMovesAgainDuringRefresh(delete: Bool) throws {
        let page = try original("page.html", Data("ORIGINAL".utf8))
        let moved = files.storage.root.appendingPathComponent("second.html")
        let final = files.storage.root.appendingPathComponent("final.html")
        try manager.moveItem(at: page.url, to: moved)
        shelf.onChange = { [manager, shelf] in
            shelf.onChange = nil
            do {
                if delete {
                    try manager.removeItem(at: moved)
                } else {
                    try manager.moveItem(at: moved, to: final)
                }
                try Data("OTHER".utf8).write(to: moved)
            } catch {
                Issue.record(error)
            }
        }
        let result = try markdown([page.id])
        #expect(result.body == (delete ? "" : "ファイル名：` final.html `\n\n```html\nORIGINAL\n```"))
        #expect(result.omissions == (delete ? [.init(id: page.id, reason: .problem(.unverified))] : []))
        #expect(try markdown([page.id]).body == result.body)
    }

    @Test func aReplacementAfterTheRefreshCannotSupplyTheSource() throws {
        let link = try generated(webloc("https://example.org/original"), kind: .webURL)
        let refreshed = try #require(shelf.refreshedItem(id: link.id))
        #expect(try TextProduct.make([refreshed]).body(.plain) == "https://example.org/original")
        try webloc("https://example.org/other").write(to: link.url, options: .atomic)
        #expect(refreshed.isAvailable)
        #expect(try TextProduct.read([refreshed]).pieces.isEmpty)
    }

    @Test func reportsAReadFailureWithoutSubstitutingAnotherFile() throws {
        let file = try generated(Data("private".utf8))
        let page = try original("private.html", Data("private".utf8))
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: file.url.path)
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: page.url.path)
        let preview = try markdown([file.id, page.id])
        #expect(preview.body.isEmpty)
        #expect(preview.omissions == [file.id, page.id].map { .init(id: $0, reason: .problem(.unreadable)) })
    }

    @Test func boundsEachSourceIncludingPlistAndLeavesSingleCopyUnbounded() throws {
        let bytes = Data(repeating: 65, count: mebibyte + 1)
        let quote = try generated(bytes)
        let html = try original("large.html", bytes)
        let web = try generated(webloc("http://example.org/" + String(repeating: "a", count: mebibyte)), kind: .webURL)
        let ids = [html.id, quote.id, web.id]
        let preview = try markdown(ids)
        #expect(preview.body.isEmpty)
        #expect(preview.omissions == ids.map { .init(id: $0, reason: .tooLarge) })
        #expect(try quote.readText().utf8.elementsEqual(bytes))
        let product = try TextProduct.make([.generated(quote, .text)])
        #expect(product.note?.utf8.elementsEqual(bytes) == true)
        #expect(product.body(.plain).utf8.elementsEqual(bytes))
    }

    @Test func totalCountsInvalidSourcesAndPlistBytesButSkipsWhatDoesNotFit() throws {
        let bad = try generated(Data(repeating: 0xFF, count: mebibyte))
        let full = Data(repeating: 65, count: mebibyte)
        let text = try generated(full)
        let html = try original("page.html", full)
        let plist = try webloc("http://example.org")
        let link = try generated(plist, kind: .webURL)
        let over = try generated(full)
        let fits = try generated(Data(repeating: 66, count: mebibyte - plist.count))
        let last = try generated(Data("C".utf8))
        let result = try markdown([bad.id, text.id, html.id, link.id, over.id, fits.id, last.id])
        #expect(result.omissions == [.init(id: bad.id, reason: .invalidText),
                                     .init(id: over.id, reason: .tooLarge),
                                     .init(id: last.id, reason: .tooLarge)])
        #expect(result.body.contains("出典：<http://example.org>"))
        #expect(result.body.hasSuffix(String(repeating: "B", count: mebibyte - plist.count) + "\n```"))
    }

    @Test func changedSelectionAndRemovalInvalidateTheOldResult() throws {
        let a = try generated(Data("a".utf8))
        let b = try generated(Data("b".utf8))
        let ids = [b.id, a.id]
        let preview = try markdown(ids)
        shelf.remove([b.id])
        _ = try generated(Data("replacement".utf8))
        #expect(preview.body == "引用\n\n```text\nb\n```\n\n引用\n\n```text\na\n```")
        let current = try markdown(ids)
        #expect(current.body == "引用\n\n```text\na\n```")
        #expect(current.omissions.isEmpty)
    }

    @Test func pendingFailedAndLatePromisesStaySeparateFromTheRequestedItems() async throws {
        let quote = try generated(Data("chosen".utf8))
        let reader = InboundReader(storage: files.storage)
        let receiver = try reader.receive(["bad.html", "late.html"], into: shelf)
        let preview = try markdown([quote.id])
        #expect(reader.promiseStatus.pending == 2)
        #expect(preview.omissions.isEmpty)
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(try markdown([quote.id]).body == preview.body)
        #expect(reader.promiseStatus.pending == 1)
        #expect(reader.promiseStatus.failed == 1)
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(reader.promiseStatus.pending == 0)
        #expect(reader.promiseStatus.failed == 1)
        let late = try #require(shelf.items.last)
        #expect(try markdown([quote.id]).body == "引用\n\n```text\nchosen\n```")
        let both = try markdown([late.id, quote.id])
        #expect(both.body.hasSuffix(preview.body))
        #expect(both.body.contains("late.html"))
    }
}
