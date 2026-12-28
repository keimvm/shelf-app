import AppKit
import Testing
@testable import Shelf

@MainActor
final class TextCopyTests: ShelfViewFixture {
    override init() {
        super.init()
        clipboard.board.setString("keep", forType: .string)
    }

    private var pasteboard: NSPasteboard { clipboard.board }
    private var preview: NSTextView? { controller.textPreview }

    @Test func onlyExplicitCopyWritesTheEntirePreviewAndKeepsTheSelection() async throws {
        let body = "見出し\r\n" + String(repeating: "☕️\tテキスト\n", count: 60)
        let file = try addText(body)
        let count = pasteboard.changeCount
        #expect(controller.toolsHeight > 0)
        #expect(controller.button("テキストにする")?.isEnabled == false)
        try controller.cell(0).onSelect?(file.id, false)
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        try await controller.showText()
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
        try await controller.showText()
        controller.reload()
        try controller.press("コピー")
        #expect(pasteboard.data(forType: .string) == Data(body.utf8))
        #expect(pasteboard.string(forType: .string) == body)
        #expect(controller.selectedIDs == [file.id])
        #expect(shelf.items == [.generated(file, .text)])
        #expect(try file.readText().utf8.elementsEqual(body.utf8))
    }

    @Test func changingColumnsKeepsTheReadingPosition() async throws {
        let body = (1...80).map { "行 \($0)" }.joined(separator: "\n")
        let file = try addText(body)
        try controller.cell(0).onSelect?(file.id, false)
        try await controller.showText()
        let text = try #require(preview)
        text.scroll(NSPoint(x: 0, y: 350))
        let offset = text.visibleRect.minY
        #expect(offset > 0)
        for layout in [ShelfLayout(columns: 2), ShelfLayout(columns: 2, cardSize: .small), ShelfLayout()] {
            controller.shelfLayout = layout
            controller.view.layoutSubtreeIfNeeded()
            #expect(preview?.string == body)
            #expect(preview?.visibleRect.minY == offset)
        }
    }

    @Test func copyPreservesALeadingByteOrderMark() async throws {
        let body = "\u{FEFF}本文\n"
        let file = try addText(body)
        try controller.cell(0).onSelect?(file.id, false)
        try await controller.showText()
        #expect(preview?.string == body)
        try controller.press("コピー")
        // On macOS 27.3, NSPasteboard.string(forType:) consumes a leading UTF-8 BOM.
        #expect(pasteboard.data(forType: .string) == Data(body.utf8))
    }

    @Test func changingOrClearingTheSelectionDiscardsThePreview() async throws {
        let first = try addText("first")
        let second = try addText("second")
        try controller.cell(0).onSelect?(first.id, false)
        let oldPreview = try #require(controller.button("テキストにする"))
        try await controller.showText()
        let stale = try #require(controller.button("コピー"))
        let oldCancel = try #require(controller.button("キャンセル"))
        let oldClear = try #require(controller.button("選択解除"))
        controller.pickOnly(second.id)
        oldPreview.performClick(nil)
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        try await controller.showText()
        #expect(preview?.string == "second")
        stale.performClick(nil)
        oldCancel.performClick(nil)
        oldClear.performClick(nil)
        #expect(preview?.string == "second")
        #expect(pasteboard.string(forType: .string) == "keep")
        try controller.press("選択解除")
        #expect(controller.toolsHeight > 0)
        #expect(controller.selectedIDs.isEmpty)
        #expect(preview == nil)
        #expect(shelf.items.count == 2)
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test func filesAndPromisesAreReadAsTextButOnlyNotesOfferHTML() async throws {
        let promise = try files.storage.write(Data("value".utf8), named: "other.txt")
        shelf.append([.generated(promise, .promise)])
        try addFile("note.txt", contents: "reference")
        for (index, expected) in ["value", "reference"].enumerated() {
            controller.pickOnly(shelf.items[index].id)
            try await controller.showText()
            #expect(preview?.string == expected)
            #expect(controller.button("HTML ファイルにする") == nil)
        }
    }

    @Test func htmlDisappearsWhenTheTextBecomesUnavailable() async throws {
        let file = try addText("page")
        try select(0)
        try await controller.showText()
        let make = try #require(controller.button("HTML ファイルにする"))
        try controller.press("HTML ファイルにする")
        #expect(messages.contains("index.html"))
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        try await shelf.refreshFilesAndWait()
        #expect(controller.htmlOrigin == nil)
        #expect(controller.button("HTML ファイルにする") == nil)
        #expect(controller.selectedIDs == [file.id])
        try FileManager.default.moveItem(at: moved, to: file.url)
        try await shelf.refreshFilesAndWait()
        make.performClick(nil)
        #expect(controller.htmlOrigin == nil)
        try await controller.showText()
        #expect(controller.button("HTML ファイルにする") != nil)
    }

    @Test func previewFollowsAvailabilityWithoutLosingTheSelection() async throws {
        let file = try addText("戻ってきたテキスト")
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try controller.cell(0).onSelect?(file.id, false)
        #expect(controller.button("テキストにする")?.isEnabled == true)
        try FileManager.default.moveItem(at: file.url, to: moved)
        try await shelf.refreshFilesAndWait()
        #expect(controller.button("テキストにする")?.isEnabled == false)
        #expect(controller.selectedIDs == [file.id])
        try controller.press("選択解除")
        try controller.cell(0).onSelect?(file.id, false)
        #expect(controller.button("テキストにする")?.isEnabled == false)
        try FileManager.default.moveItem(at: moved, to: file.url)
        try await shelf.refreshFilesAndWait()
        try await controller.showText()
        #expect(preview?.string == "戻ってきたテキスト")
        try FileManager.default.moveItem(at: file.url, to: moved)
        try await shelf.refreshFilesAndWait()
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        #expect(controller.button("テキストにする")?.isEnabled == false)
        #expect(pasteboard.string(forType: .string) == "keep")
        try FileManager.default.moveItem(at: moved, to: file.url)
        try await shelf.refreshFilesAndWait()
        #expect(controller.button("テキストにする")?.isEnabled == true)
        #expect(controller.button("コピー") == nil)
        #expect(controller.selectedIDs == [file.id])
    }

    @Test(arguments: ["テキストにする", "HTML ファイルにする", "コピー", "Markdown をコピー"])
    func aSelectionMadeDuringTheRefreshKeepsItsOwnState(action: String) async throws {
        let (first, second, third) = (try addText("first"), try addText("second"), try addText("third"))
        try controller.cell(0).onSelect?(first.id, false)
        if action == "コピー" || action == "HTML ファイルにする" { try await controller.showText() }
        if action == "Markdown をコピー" {
            try controller.cell(1).onSelect?(second.id, true)
            try await controller.showText(.markdown)
        }
        try FileManager.default.removeItem(at: first.url)
        let reload = shelf.onChange
        shelf.onChange = { [weak shelf, weak controller] in
            shelf?.onChange = reload
            reload?()
            controller?.pickOnly(third.id)
        }
        try controller.press(action == "Markdown をコピー" ? "コピー" : action)
        #expect(controller.selectedIDs == [third.id])
        #expect(preview == nil)
        #expect(controller.htmlOrigin == nil)
        #expect(!messages.contains("項目が変わりました。再度確認してください"))
        #expect(controller.button("テキストにする")?.isEnabled == true)
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test(arguments: ["テキストにする", "コピー", "HTML ファイルにする"])
    func replacementAtTheSamePathFailsBeforeReadingText(action: String) async throws {
        let old = try addText("first")
        try controller.cell(0).onSelect?(old.id, false)
        if action == "コピー" || action == "HTML ファイルにする" { try await controller.showText() }
        try FileManager.default.moveItem(at: old.url, to: files.storage.root.appendingPathComponent("moved.txt"))
        let replacement = try files.storage.write(Data("first".utf8), named: "Note.txt")
        try #require(replacement.url == old.url)
        #expect(throws: (any Error).self) { try old.readText() }
        try controller.press(action)
        await cat.workbench.task?.value
        #expect(controller.selectedIDs == [old.id])
        #expect(shelf.items.map(\.isAvailable) == [false])
        #expect(controller.button("テキストにする")?.isEnabled == false)
        #expect(preview == nil)
        #expect(controller.htmlOrigin == nil)
        #expect(controller.button("コピー") == nil)
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test func invalidUTF8AndChangesToTheSameFileRequireANewPreview() async throws {
        let file = try files.storage.write(Data([0xFF]), named: "bad.txt")
        shelf.append([.generated(file, .text)])
        try controller.cell(0).onSelect?(file.id, false)
        #expect(!messages.contains("UTF-8 のテキストとして読めません"))
        try await controller.showText()
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        #expect(messages.contains("UTF-8 のテキストとして読めません"))
        try Data("é".utf8).write(to: file.url)
        try await controller.showText()
        #expect(preview?.string == "é")
        let changed = "e\u{301}"
        try Data(changed.utf8).write(to: file.url)
        try #require(FileIdentity(file.url) == file.identity)
        try controller.press("コピー")
        #expect(preview == nil)
        #expect(pasteboard.string(forType: .string) == "keep")
        try await controller.showText()
        try controller.press("コピー")
        #expect(pasteboard.string(forType: .string)?.utf8.elementsEqual(changed.utf8) == true)
    }

    // MARK: Markdown

    @Test func changingFormatLeavesSelectionAndPendingClipboardAlone() async throws {
        try addText("first")
        try addText("second")
        try select(1, 0)
        let order = controller.selectedIDs
        try await controller.showText(.markdown)
        #expect(preview?.string.contains("引用") == true)
        try controller.press("本文のみ")
        #expect(preview?.string == "second\n\nfirst")
        #expect(controller.selectedIDs == order)
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test func markdownFollowsTheOrderPickedAnewAndCopiesExactlyThePreview() async throws {
        let html = try files.storage.write(Data("<p>例</p>".utf8), named: "Report.HTM")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.org/"], format: .xml, options: 0)
        let link = try files.storage.write(plist, named: "Source.webloc")
        shelf.append([.file(FileReference(url: html.url)), .generated(link, .webURL)])
        let quote = String(repeating: "引用したテキスト\r\n", count: 30)
        let note = try addText(quote)
        let before = shelf.items
        let count = pasteboard.changeCount
        try select(1, 2, 0)
        #expect(preview == nil)
        #expect(controller.button("テキストにする")?.isEnabled == true)
        #expect(controller.button("HTML ファイルにする") == nil)
        try await controller.showText(.markdown)
        let stale = try #require(controller.button("コピー"))
        try select(1, 1, 0, 0)
        #expect(preview == nil)
        let order = [note.id, link.id, before[0].id]
        #expect(controller.selectedIDs == order)
        try await controller.showText(.markdown)
        #expect(messages.contains("1. Note.txt"))
        #expect(messages.contains("2. Source.webloc"))
        #expect(messages.contains("3. Report.HTM"))
        let expected = "引用\n\n```text\n\(quote)```\n\n出典：<https://example.org/>\n\nファイル名：` Report.HTM `\n\n```html\n<p>例</p>\n```"
        let text = try #require(preview)
        #expect(text.string.utf8.elementsEqual(expected.utf8))
        #expect(!text.isEditable && !text.isSelectable)
        #expect(text.frame.height > (text.enclosingScrollView?.contentSize.height ?? .infinity))
        #expect(messages.contains("3件を1つのテキストにしました"))
        stale.performClick(nil)
        try controller.press("キャンセル")
        #expect(preview == nil)
        #expect(controller.selectedIDs == order)
        #expect(pasteboard.changeCount == count)
        try await controller.showText(.markdown)
        try controller.press("コピー")
        #expect(pasteboard.data(forType: .string) == Data(expected.utf8))
        #expect(preview == nil)
        #expect(controller.selectedIDs == order)
        #expect(shelf.items == before)
        #expect(try Data(contentsOf: html.url) == Data("<p>例</p>".utf8))
    }

    @Test func partialCopyListsEveryOmissionAndRequiresItsOwnConfirmation() async throws {
        let other = try files.storage.write(Data("secret".utf8), named: "other.bin")
        let promise = try files.storage.write(Data("promised".utf8), named: "promised.bin")
        let badLink = try files.storage.write(Data(), named: "bad.webloc")
        shelf.append([.file(FileReference(url: other.url)), .generated(promise, .promise), .generated(badLink, .webURL)])
        try select(0, 1)
        #expect(controller.button("テキストにする")?.isEnabled == false)
        #expect(controller.button("ZIP にまとめる")?.isEnabled == true)
        try select(2)
        try await controller.showText()
        #expect(messages.contains { $0.contains("どれも文字を取り出せませんでした") })
        #expect(messages.contains("除外・不正なURL"))
        #expect(messages.filter { $0 == "除外・対象外の種類" }.count == 2)
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        let good = try addText("OK")
        try select(3)
        let order = controller.selectedIDs
        #expect(order.last == good.id)
        try await controller.showText(.markdown)
        #expect(messages.contains("4件中1件をテキストにしました"))
        #expect(messages.filter { $0 == "除外・対象外の種類" }.count == 2)
        #expect(messages.contains("1. other.bin"))
        #expect(messages.contains("2. promised.bin"))
        #expect(messages.contains("3. bad.webloc"))
        let expected = "引用\n\n```text\nOK\n```"
        #expect(preview?.string == expected)
        #expect(controller.button("コピー") == nil)
        #expect(pasteboard.string(forType: .string) == "keep")
        try controller.press("1件のみコピー")
        #expect(pasteboard.string(forType: .string) == expected)
        #expect(controller.selectedIDs == order)
        #expect(shelf.items.map(\.id) == order)
    }

    @Test func changedMarkdownBytesOrOmissionReasonRequireAnotherPreview() async throws {
        let first = try addText("é")
        let bad = try files.storage.write(Data([0xFF]), named: "bad.txt")
        shelf.append([.generated(bad, .text)])
        let count = pasteboard.changeCount
        try select(0, 1)
        #expect(!messages.contains("除外・不正なテキスト"))
        try await controller.showText(.markdown)
        #expect(messages.contains("除外・不正なテキスト"))
        try Data("e\u{301}".utf8).write(to: first.url)
        try controller.press("1件のみコピー")
        #expect(preview == nil)
        #expect(messages.contains { $0.contains("再度確認") })
        try await controller.showText(.markdown)
        try FileManager.default.removeItem(at: bad.url)
        try controller.press("1件のみコピー")
        #expect(preview == nil)
        #expect(messages.contains { $0.contains("再度確認") })
        #expect(pasteboard.changeCount == count)
        try await controller.showText(.markdown)
        #expect(messages.contains("除外・見つかりません"))
        try controller.press("1件のみコピー")
        #expect(pasteboard.data(forType: .string) == Data("引用\n\n```text\ne\u{301}\n```".utf8))
    }

    @Test func staleMarkdownActionsCannotChangeAnotherSelection() async throws {
        let first = try addText("first")
        let second = try addText("second")
        let third = try addText("third")
        try select(0, 1)
        let oldButton = try #require(controller.button("テキストにする"))
        try await controller.showText(.markdown)
        let oldCopy = try #require(controller.button("コピー"))
        try select(2)
        oldButton.performClick(nil)
        #expect(preview == nil)
        try await controller.showText(.markdown)
        shelf.remove([second.id])
        #expect(controller.selectedIDs == [first.id, third.id])
        #expect(preview == nil)
        try await controller.showText(.markdown)
        oldCopy.performClick(nil)
        #expect(pasteboard.string(forType: .string) == "keep")
        #expect(preview?.string.contains("third") == true)
        try select(1)
        #expect(controller.selectedIDs == [first.id])
        #expect(preview == nil)
        #expect(controller.button("テキストにする")?.isEnabled == true)
    }

    @Test func markdownUsesTheLatestHTMLNameAndRechecksItOnCopy() async throws {
        let note = try addText("note")
        let original = try files.storage.write(Data("HTML".utf8), named: "page.html")
        let reference = FileReference(url: original.url)
        shelf.append([.file(reference)])
        try select(0, 1)
        let renamed = files.storage.root.appendingPathComponent("updated.html")
        try FileManager.default.moveItem(at: original.url, to: renamed)
        try await controller.showText(.markdown)
        #expect(preview?.string.contains("updated.html") == true)
        #expect(messages.contains("2. updated.html"))
        try FileManager.default.moveItem(at: renamed, to: original.url)
        try controller.press("コピー")
        #expect(preview == nil)
        #expect(messages.contains { $0.contains("再度確認") })
        #expect(controller.selectedIDs == [note.id, reference.id])
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test func markdownOfAnOriginalThatMovesAgainDuringTheRefreshCanBeCopied() async throws {
        try addText("note")
        let reference = FileReference(url: try files.makeFile("page.html", contents: "HTML"))
        shelf.append([.file(reference)])
        try select(0, 1)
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
        try await controller.showText(.markdown)
        #expect(messages.contains("2. final.html"))
        let body = try #require(preview?.string)
        #expect(body.contains("` final.html `"))
        try controller.press("コピー")
        #expect(pasteboard.string(forType: .string) == body)
    }

    @Test func selectionChangesDuringCopyRefreshCannotWriteTheOldResult() async throws {
        let first = try addText("first")
        let second = try addText("second")
        try select(0, 1)
        try await controller.showText(.markdown)
        let reload = shelf.onChange
        shelf.onChange = { [controller] in
            reload?()
            controller.pickOnly(first.id)
        }
        defer { shelf.onChange = reload }
        try FileManager.default.removeItem(at: second.url)
        try controller.press("コピー")
        #expect(controller.selectedIDs == [first.id])
        #expect(controller.button("テキストにする")?.isEnabled == true)
        #expect(pasteboard.string(forType: .string) == "keep")
    }
}
