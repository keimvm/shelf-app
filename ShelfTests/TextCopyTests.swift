import AppKit
import Testing
@testable import Shelf

@MainActor
final class TextCopyTests {
    private let files = TestFiles()
    private let shelf = Shelf()
    private let pasteboard = NSPasteboard.withUniqueName()
    private let controller: ShelfViewController
    private let window: NSWindow

    init() {
        pasteboard.setString("keep", forType: .string)
        controller = ShelfViewController(shelf: shelf, reader: InboundReader(storage: files.storage), clipboard: pasteboard)
        window = controller.makeTestWindow(height: 400)
        shelf.onChange = { [weak controller] in controller?.reload() }
    }

    isolated deinit {
        window.close()
        pasteboard.releaseGlobally()
    }

    private func add(_ text: String) throws -> GeneratedFile {
        let file = try files.storage.write(Data(text.utf8), named: "Note.txt")
        shelf.append([.generated(file, .text)])
        return file
    }

    private var preview: NSTextView? {
        controller.textPreview
    }

    @Test func onlyExplicitCopyWritesTheEntirePreviewAndKeepsTheSelection() throws {
        let body = "見出し\r\n" + String(repeating: "☕️\tテキスト\n", count: 60)
        let file = try add(body)
        let count = pasteboard.changeCount
        #expect(controller.toolsHeight == 0)
        #expect(controller.button("本文を確認") == nil)
        try controller.cell(0).onSelect?(file.id, false)
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        try controller.press("本文を確認")
        let textView = try #require(preview)
        let scroll = try #require(textView.enclosingScrollView)
        #expect(!textView.isEditable && !textView.isSelectable)
        #expect(textView.string.utf8.elementsEqual(body.utf8))
        #expect(scroll.hasVerticalScroller)
        #expect(textView.frame.height > scroll.contentSize.height)
        #expect(pasteboard.changeCount == count)
        try controller.press("キャンセル")
        #expect(preview == nil)
        #expect(controller.selectedIDs == [file.id])
        #expect(pasteboard.changeCount == count)
        try controller.press("本文を確認")
        controller.reload()
        try controller.press("コピー")
        #expect(pasteboard.data(forType: .string) == Data(body.utf8))
        #expect(pasteboard.string(forType: .string) == body)
        #expect(controller.selectedIDs == [file.id])
        #expect(shelf.items == [.generated(file, .text)])
        #expect(try file.readText().utf8.elementsEqual(body.utf8))
    }

    @Test func changingColumnsKeepsTheReadingPosition() throws {
        let body = (1...80).map { "行 \($0)" }.joined(separator: "\n")
        let file = try add(body)
        try controller.cell(0).onSelect?(file.id, false)
        try controller.press("本文を確認")
        let text = try #require(preview)
        text.scroll(NSPoint(x: 0, y: 350))
        let offset = text.visibleRect.minY
        #expect(offset > 0)
        for layout in [ShelfLayout(columns: 2), ShelfLayout(columns: 2, cardSize: .small), ShelfLayout()] {
            controller.shelfLayout = layout
            window.setContentSize(controller.panelSize)
            controller.view.layoutSubtreeIfNeeded()
            #expect(preview?.string == body)
            #expect(preview?.visibleRect.minY == offset)
        }
    }

    @Test func copyPreservesALeadingByteOrderMark() throws {
        let body = "\u{FEFF}本文\n"
        let file = try add(body)
        try controller.cell(0).onSelect?(file.id, false)
        try controller.press("本文を確認")
        #expect(preview?.string == body)
        try controller.press("コピー")
        // On macOS 27.3, NSPasteboard.string(forType:) consumes a leading UTF-8 BOM.
        #expect(pasteboard.data(forType: .string) == Data(body.utf8))
    }

    @Test func changingOrClearingTheSelectionDiscardsThePreview() throws {
        let first = try add("first")
        let second = try add("second")
        try controller.cell(0).onSelect?(first.id, false)
        let oldPreview = try #require(controller.button("本文を確認"))
        try controller.press("本文を確認")
        let stale = try #require(controller.button("コピー"))
        let oldCancel = try #require(controller.button("キャンセル"))
        let oldClear = try #require(controller.button("選択解除"))
        try controller.cell(1).onSelect?(second.id, false)
        oldPreview.performClick(nil)
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        try controller.press("本文を確認")
        #expect(preview?.string == "second")
        stale.performClick(nil)
        oldCancel.performClick(nil)
        oldClear.performClick(nil)
        #expect(preview?.string == "second")
        #expect(pasteboard.string(forType: .string) == "keep")
        try controller.press("選択解除")
        #expect(controller.toolsHeight == 0)
        #expect(controller.selectedIDs.isEmpty)
        #expect(preview == nil)
        #expect(shelf.items.count == 2)
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test func aTextExtensionDoesNotMakeOtherKindsPreviewable() throws {
        for kind in [ShelfItem.Kind.promise, .webURL] {
            let file = try files.storage.write(Data("value".utf8), named: "other.txt")
            shelf.append([.generated(file, kind)])
        }
        let url = try files.storage.write(Data("reference".utf8), named: "original.txt").url
        shelf.append([.file(FileReference(url: url))])
        for (index, item) in shelf.items.enumerated() {
            try controller.cell(index).onSelect?(item.id, false)
            #expect(controller.button("本文を確認") == nil)
            #expect(controller.button("HTML ファイルにする") == nil)
            #expect(controller.button("選択解除") != nil)
        }
    }

    @Test func htmlDisappearsWhenTheTextBecomesUnavailable() throws {
        let file = try add("page")
        try select([0])
        let make = try #require(controller.button("HTML ファイルにする"))
        try controller.press("HTML ファイルにする")
        #expect(labels.contains("index.html"))
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        shelf.refreshFiles()
        #expect(controller.htmlOrigin == nil)
        #expect(controller.button("HTML ファイルにする") == nil)
        #expect(controller.selectedIDs == [file.id])
        try FileManager.default.moveItem(at: moved, to: file.url)
        shelf.refreshFiles()
        make.performClick(nil)
        #expect(controller.htmlOrigin == nil)
        #expect(controller.button("HTML ファイルにする") != nil)
    }

    @Test func previewFollowsAvailabilityWithoutLosingTheSelection() throws {
        let file = try add("戻ってきたテキスト")
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try controller.cell(0).onSelect?(file.id, false)
        #expect(controller.button("本文を確認") != nil)
        try FileManager.default.moveItem(at: file.url, to: moved)
        shelf.refreshFiles()
        #expect(controller.button("本文を確認") == nil)
        #expect(controller.selectedIDs == [file.id])
        try controller.press("選択解除")
        try controller.cell(0).onSelect?(file.id, false)
        #expect(controller.button("本文を確認") == nil)
        try FileManager.default.moveItem(at: moved, to: file.url)
        shelf.refreshFiles()
        try controller.press("本文を確認")
        #expect(preview?.string == "戻ってきたテキスト")
        try FileManager.default.moveItem(at: file.url, to: moved)
        shelf.refreshFiles()
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        #expect(controller.button("本文を確認") == nil)
        #expect(pasteboard.string(forType: .string) == "keep")
        try FileManager.default.moveItem(at: moved, to: file.url)
        shelf.refreshFiles()
        #expect(controller.button("本文を確認") != nil)
        #expect(controller.button("コピー") == nil)
        #expect(controller.selectedIDs == [file.id])
    }

    @Test(arguments: ["本文を確認", "HTML ファイルにする", "コピー", "Markdown をコピー"])
    func aSelectionMadeDuringTheRefreshKeepsItsOwnState(action: String) throws {
        let (first, second, third) = (try add("first"), try add("second"), try add("third"))
        let original = FileReference(url: try files.makeFile("page.html"))
        shelf.append([.file(original)])
        try controller.cell(0).onSelect?(first.id, false)
        if action == "コピー" { try controller.press("本文を確認") }
        if action == "Markdown をコピー" {
            try controller.cell(1).onSelect?(second.id, true)
            try controller.press("Markdown にまとめる")
        }
        try FileManager.default.moveItem(at: original.url, to: files.storage.root.appendingPathComponent("renamed.html"))
        let reload = shelf.onChange
        let select = try #require(try controller.cell(2).onSelect)
        shelf.onChange = { [weak shelf] in
            shelf?.onChange = reload
            reload?()
            select(third.id, false)
        }
        try controller.press(action == "Markdown をコピー" ? "コピー" : action)
        #expect(controller.selectedIDs == [third.id])
        #expect(preview == nil)
        #expect(controller.htmlOrigin == nil)
        #expect(!labels.contains("項目が変わりました。再度確認してください"))
        #expect(controller.button("本文を確認") != nil)
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test(arguments: ["本文を確認", "コピー", "HTML ファイルにする"])
    func replacementAtTheSamePathFailsBeforeReadingText(action: String) throws {
        let old = try add("first")
        try controller.cell(0).onSelect?(old.id, false)
        if action == "コピー" { try controller.press("本文を確認") }
        try FileManager.default.moveItem(at: old.url, to: files.storage.root.appendingPathComponent("moved.txt"))
        let replacement = try files.storage.write(Data("first".utf8), named: "Note.txt")
        try #require(replacement.url == old.url)
        #expect(throws: (any Error).self) { try old.readText() }
        try controller.press(action)
        #expect(controller.selectedIDs == [old.id])
        #expect(shelf.items.map(\.isAvailable) == [false])
        #expect(labels.contains("本文を読み込めません"))
        #expect(preview == nil)
        #expect(controller.htmlOrigin == nil)
        #expect(controller.button("コピー") == nil)
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test func invalidUTF8AndChangesToTheSameFileRequireANewPreview() throws {
        let file = try files.storage.write(Data([0xFF]), named: "bad.txt")
        shelf.append([.generated(file, .text)])
        try controller.cell(0).onSelect?(file.id, false)
        #expect(!labels.contains("本文を読み込めません"))
        try controller.press("本文を確認")
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        #expect(labels.contains("本文を読み込めません"))
        try Data("é".utf8).write(to: file.url)
        try controller.press("本文を確認")
        #expect(preview?.string == "é")
        let changed = "e\u{301}"
        try Data(changed.utf8).write(to: file.url)
        try #require(FileIdentity(file.url) == file.identity)
        try controller.press("コピー")
        #expect(preview == nil)
        #expect(pasteboard.string(forType: .string) == "keep")
        try controller.press("本文を確認")
        try controller.press("コピー")
        #expect(pasteboard.string(forType: .string)?.utf8.elementsEqual(changed.utf8) == true)
    }
}

extension TextCopyTests {
    private var labels: [String] {
        controller.view.descendants.compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private func select(_ indices: [Int]) throws {
        for index in indices {
            try controller.cell(index).onSelect?(shelf.items[index].id, true)
        }
        controller.view.layoutSubtreeIfNeeded()
    }

    @Test func hidingMarkdownKeepsThePreviewAndDoesNotSuggestTheSelectionIsUnsupported() throws {
        _ = try add("first")
        _ = try add("second")
        try select([1, 0])
        let order = controller.selectedIDs
        try controller.press("Markdown にまとめる")
        let text = try #require(preview)
        controller.toolSettings.setVisible(false, tool: .markdown, for: .multiple)
        #expect(preview === text)
        try controller.press("コピー")
        #expect(pasteboard.string(forType: .string) == text.string)
        #expect(controller.selectedIDs == order)
        #expect(controller.button("Markdown にまとめる") == nil)
        #expect(!labels.contains { $0.contains("対象は") })
        controller.toolSettings.reset(.multiple)
        #expect(controller.button("Markdown にまとめる") != nil)
    }

    @Test func markdownFollowsTheCorrectedOrderAndCopiesExactlyThePreview() throws {
        let html = try files.storage.write(Data("<p>例</p>".utf8), named: "Report.HTM")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.org/"], format: .xml, options: 0)
        let link = try files.storage.write(plist, named: "Source.webloc")
        shelf.append([.file(FileReference(url: html.url)), .generated(link, .webURL)])
        let quote = String(repeating: "引用したテキスト\r\n", count: 30)
        let note = try add(quote)
        let before = shelf.items
        let count = pasteboard.changeCount
        try select([1, 2, 0])
        #expect(preview == nil)
        #expect(controller.button("本文を確認") == nil)
        #expect(controller.button("HTML ファイルにする") == nil)
        try controller.press("Markdown にまとめる")
        let stale = try #require(controller.button("コピー"))
        let up = try #require(controller.view.descendants.compactMap { $0 as? NSButton }.first { $0.title == "↑" && $0.tag == 1 })
        up.performClick(nil)
        #expect(preview == nil)
        let order = [note.id, link.id, before[0].id]
        #expect(controller.selectedIDs == order)
        #expect(labels.contains("1. Note.txt"))
        #expect(labels.contains("2. Source.webloc"))
        #expect(labels.contains("3. Report.HTM"))
        try controller.press("Markdown にまとめる")
        let expected = "引用\n\n```text\n\(quote)```\n\n出典：<https://example.org/>\n\nファイル名：` Report.HTM `\n\n```html\n<p>例</p>\n```"
        let text = try #require(preview)
        #expect(text.string.utf8.elementsEqual(expected.utf8))
        #expect(!text.isEditable && !text.isSelectable)
        #expect(text.frame.height > (text.enclosingScrollView?.contentSize.height ?? .infinity))
        #expect(labels.contains("3件選択・3件コピー可"))
        stale.performClick(nil)
        try controller.press("キャンセル")
        #expect(preview == nil)
        #expect(controller.selectedIDs == order)
        #expect(pasteboard.changeCount == count)
        try controller.press("Markdown にまとめる")
        try controller.press("コピー")
        #expect(pasteboard.data(forType: .string) == Data(expected.utf8))
        #expect(preview == nil)
        #expect(controller.selectedIDs == order)
        #expect(shelf.items == before)
        #expect(try Data(contentsOf: html.url) == Data("<p>例</p>".utf8))
    }

    @Test func partialCopyListsEveryOmissionAndRequiresItsOwnConfirmation() throws {
        let other = try files.storage.write(Data("secret".utf8), named: "other.txt")
        let promise = try files.storage.write(Data("promised".utf8), named: "promised.html")
        let badLink = try files.storage.write(Data(), named: "bad.webloc")
        shelf.append([.file(FileReference(url: other.url)), .generated(promise, .promise), .generated(badLink, .webURL)])
        try select([0, 1])
        #expect(controller.button("Markdown にまとめる") == nil)
        #expect(controller.button("ZIP にまとめる") != nil)
        #expect(!labels.contains { $0.contains("対象は") })
        controller.toolSettings.setVisible(false, tool: .zip, for: .multiple)
        #expect(labels.contains { $0.contains("対象は") })
        controller.toolSettings.reset(.multiple)
        try select([2])
        try controller.press("Markdown にまとめる")
        #expect(labels.contains("3件選択・0件コピー可・3件除外"))
        #expect(labels.contains("除外・不正なURL"))
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        #expect(controller.button("0件のみコピー") == nil)
        try controller.press("キャンセル")
        let good = try add("OK")
        try select([3])
        let order = controller.selectedIDs
        #expect(order.last == good.id)
        try controller.press("Markdown にまとめる")
        #expect(labels.contains("4件選択・1件コピー可・3件除外"))
        #expect(labels.filter { $0 == "除外・対象外の種類" }.count == 2)
        #expect(labels.contains("1. other.txt"))
        #expect(labels.contains("2. promised.html"))
        #expect(labels.contains("3. bad.webloc"))
        let expected = "引用\n\n```text\nOK\n```"
        #expect(preview?.string == expected)
        #expect(controller.button("コピー") == nil)
        #expect(pasteboard.string(forType: .string) == "keep")
        try controller.press("1件のみコピー")
        #expect(pasteboard.string(forType: .string) == expected)
        #expect(controller.selectedIDs == order)
        #expect(shelf.items.map(\.id) == order)
    }

    @Test func changedMarkdownBytesOrOmissionReasonRequireAnotherPreview() throws {
        let first = try add("é")
        let bad = try files.storage.write(Data([0xFF]), named: "bad.txt")
        shelf.append([.generated(bad, .text)])
        let count = pasteboard.changeCount
        try select([0, 1])
        #expect(!labels.contains("除外・不正なテキスト"))
        try controller.press("Markdown にまとめる")
        #expect(labels.contains("除外・不正なテキスト"))
        try Data("e\u{301}".utf8).write(to: first.url)
        try controller.press("1件のみコピー")
        #expect(preview == nil)
        #expect(labels.contains { $0.contains("再度確認") })
        try controller.press("Markdown にまとめる")
        try FileManager.default.removeItem(at: bad.url)
        try controller.press("1件のみコピー")
        #expect(preview == nil)
        #expect(labels.contains { $0.contains("再度確認") })
        #expect(pasteboard.changeCount == count)
        try controller.press("Markdown にまとめる")
        #expect(labels.contains("除外・見つかりません"))
        try controller.press("1件のみコピー")
        #expect(pasteboard.data(forType: .string) == Data("引用\n\n```text\ne\u{301}\n```".utf8))
    }

    @Test func staleMarkdownActionsCannotChangeAnotherSelection() throws {
        let first = try add("first")
        let second = try add("second")
        let third = try add("third")
        try select([0, 1])
        let oldButton = try #require(controller.button("Markdown にまとめる"))
        try controller.press("Markdown にまとめる")
        let oldCopy = try #require(controller.button("コピー"))
        try select([2])
        oldButton.performClick(nil)
        #expect(preview == nil)
        try controller.press("Markdown にまとめる")
        shelf.remove([second.id])
        #expect(controller.selectedIDs == [first.id, third.id])
        #expect(preview == nil)
        try controller.press("Markdown にまとめる")
        oldCopy.performClick(nil)
        #expect(pasteboard.string(forType: .string) == "keep")
        #expect(preview?.string.contains("third") == true)
        try select([1])
        #expect(controller.selectedIDs == [first.id])
        #expect(preview == nil)
        #expect(controller.button("本文を確認") != nil)
    }

    @Test func markdownUsesTheLatestHTMLNameAndRechecksItOnCopy() throws {
        let note = try add("note")
        let original = try files.storage.write(Data("HTML".utf8), named: "page.html")
        let reference = FileReference(url: original.url)
        defer { shelf.releaseAccess() }
        shelf.append([.file(reference)])
        try select([0, 1])
        let renamed = files.storage.root.appendingPathComponent("updated.html")
        try FileManager.default.moveItem(at: original.url, to: renamed)
        try controller.press("Markdown にまとめる")
        #expect(preview?.string.contains("updated.html") == true)
        #expect(labels.contains("2. updated.html"))
        try FileManager.default.moveItem(at: renamed, to: original.url)
        try controller.press("コピー")
        #expect(preview == nil)
        #expect(labels.contains { $0.contains("再度確認") })
        #expect(controller.selectedIDs == [note.id, reference.id])
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test func markdownOfAnOriginalThatMovesAgainDuringTheRefreshCanBeCopied() throws {
        _ = try add("note")
        let reference = FileReference(url: try files.makeFile("page.html", contents: "HTML"))
        defer { shelf.releaseAccess() }
        shelf.append([.file(reference)])
        try select([0, 1])
        let second = files.storage.root.appendingPathComponent("second.html")
        let final = files.storage.root.appendingPathComponent("final.html")
        try FileManager.default.moveItem(at: reference.url, to: second)
        let reload = shelf.onChange
        shelf.onChange = { [weak shelf] in
            shelf?.onChange = reload
            reload?()
            do {
                try FileManager.default.moveItem(at: second, to: final)
            } catch {
                Issue.record(error)
            }
        }
        try controller.press("Markdown にまとめる")
        #expect(labels.contains("2. final.html"))
        let body = try #require(preview?.string)
        #expect(body.contains("` final.html `"))
        try controller.press("コピー")
        #expect(pasteboard.string(forType: .string) == body)
    }

    @Test func selectionChangesDuringCopyRefreshCannotWriteTheOldResult() throws {
        let first = try add("first")
        _ = try add("second")
        let other = try add("unselected")
        try select([0, 1])
        try controller.press("Markdown にまとめる")
        let cell = try controller.cell(0)
        shelf.onChange = { [controller] in
            controller.reload()
            cell.onSelect?(first.id, false)
        }
        defer { shelf.onChange = nil }
        try FileManager.default.removeItem(at: other.url)
        try controller.press("コピー")
        #expect(controller.selectedIDs == [first.id])
        #expect(controller.button("本文を確認") != nil)
        #expect(pasteboard.string(forType: .string) == "keep")
    }
}
