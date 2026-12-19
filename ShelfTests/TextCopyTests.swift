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
        controller = ShelfViewController(shelf: shelf, reader: InboundReader(storage: files.storage), copyPasteboard: pasteboard)
        window = NSWindow(contentViewController: controller)
        window.setContentSize(CGSize(width: ShelfController.size.width, height: 400))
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
        controller.view.descendants.compactMap { $0 as? NSTextView }.first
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
            #expect(controller.button("選択解除") != nil)
        }
    }

    @Test func previewFollowsAvailabilityWithoutLosingTheSelection() throws {
        let file = try add("戻ってきた文章")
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
        #expect(preview?.string == "戻ってきた文章")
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

    @Test(arguments: [false, true])
    func replacementAtTheSamePathFailsBeforePreviewOrCopy(afterPreview: Bool) throws {
        let old = try add("first")
        try controller.cell(0).onSelect?(old.id, false)
        if afterPreview { try controller.press("本文を確認") }
        try FileManager.default.moveItem(at: old.url, to: files.storage.root.appendingPathComponent("moved.txt"))
        let replacement = try files.storage.write(Data("first".utf8), named: "Note.txt")
        try #require(replacement.url == old.url)
        #expect(throws: (any Error).self) { try old.readText() }
        try controller.press(afterPreview ? "コピー" : "本文を確認")
        #expect(controller.selectedIDs == [old.id])
        #expect(shelf.items.map(\.isAvailable) == [false])
        #expect(controller.view.descendants.contains { ($0 as? NSTextField)?.stringValue == "本文を読み込めません" })
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        #expect(pasteboard.string(forType: .string) == "keep")
    }

    @Test func aLinkBackToTheSameFileCannotSupplyText() throws {
        let file = try add("private")
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        try FileManager.default.createSymbolicLink(at: file.url, withDestinationURL: moved)
        #expect(throws: (any Error).self) { try file.readText() }
    }

    @Test func invalidUTF8AndChangesToTheSameFileRequireANewPreview() throws {
        let file = try files.storage.write(Data([0xFF]), named: "bad.txt")
        shelf.append([.generated(file, .text)])
        try controller.cell(0).onSelect?(file.id, false)
        #expect(!controller.view.descendants.contains { ($0 as? NSTextField)?.stringValue == "本文を読み込めません" })
        try controller.press("本文を確認")
        #expect(preview == nil)
        #expect(controller.button("コピー") == nil)
        #expect(controller.view.descendants.contains { ($0 as? NSTextField)?.stringValue == "本文を読み込めません" })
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
