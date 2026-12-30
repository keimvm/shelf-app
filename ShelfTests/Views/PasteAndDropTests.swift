import AppKit
import Testing
@testable import Shelf

/// What comes in by a paste or a drop, and what is said when it cannot.
@MainActor
final class PasteAndDropTests: ShelfViewFixture {
    @Test func onlyPasteReadsTheClipboardAndTheResultCanBeDraggedOut() async throws {
        let button = try #require(controller.button("ペースト"))
        #expect(button.acceptsFirstMouse(for: nil))
        #expect(!button.needsPanelToBecomeKey)
        #expect(button.convert(button.bounds, to: controller.view).maxX < ShelfLayout.defaultSize.width / 2 - 18)
        #expect(button.frame.width >= button.fittingSize.width)
        #expect(controller.view.bounds.size == ShelfLayout.defaultSize)
        #expect(controller.toolsHeight == 0)

        let body = "<h1>原文</h1>\r\n"
        let file = try addText(body)
        let move = try event(.mouseMoved, in: controller.view)
        controller.mouseEntered(with: move)
        controller.mouseMoved(with: move)
        try controller.cell(0).onSelect?(file.id, false)
        try await controller.showText()
        try controller.press("コピー")
        #expect(messages.contains("コピーしました"))
        #expect(clipboard.board.string(forType: .string) == body)
        #expect(clipboard.metadataReads == 0)

        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 2)
        try #require(shelf.items.count == 2)
        #expect(messages.contains("1件追加しました"))
        let pasted = shelf.items[1]
        #expect(pasted.url.pathExtension == "txt")
        #expect(try Data(contentsOf: pasted.url) == Data(body.utf8))
        #expect(controller.selectedIDs == [file.id])
        let origin = try controller.card(named: pasted.name)
        let drag = try controller.drag(origin)
        #expect(drag.writers as? [URL] == [pasted.url])
        drag.end([])
        #expect(clipboard.metadataReads == 2)
    }

    @Test func failedPasteAndRetryKeepThePreviewAndSelectionOrder() async throws {
        let a = try addText("first", named: "a.txt")
        let b = try addText("second", named: "b.txt")
        try select(1, 0)
        try await controller.showText(.markdown)
        let preview = try #require(controller.textPreview)
        let expected = preview.string
        let before = shelf.items
        let height = controller.toolsHeight
        clipboard.board.setString("https://example.org/path", forType: .URL)
        clipboard.unavailable = .items
        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 1)
        #expect(messages.contains("クリップボードを読み取れませんでした。コピーし直してからペーストしてください"))
        #expect(shelf.items == before)
        #expect(controller.selectedIDs == [b.id, a.id])
        #expect(preview.isDescendant(of: controller.view))

        clipboard.unavailable = nil
        controller.mouseMoved(with: try event(.mouseMoved, in: controller.view))
        #expect(clipboard.metadataReads == 1)
        #expect(shelf.items == before)
        try controller.press("ペースト")
        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 5)
        #expect(!messages.contains("クリップボードを読み取れませんでした。コピーし直してからペーストしてください"))
        #expect(shelf.items.map(\.name) == ["a.txt", "b.txt", "example.org.webloc", "example.org 2.webloc"])
        #expect(controller.selectedIDs == [b.id, a.id])
        #expect(controller.toolsHeight == height)
        #expect(preview.isDescendant(of: controller.view))
        try controller.press("コピー")
        #expect(clipboard.board.string(forType: .string) == expected)
        #expect(clipboard.metadataReads == 5)
    }

    @Test func pastingAnAnswerKeepsTheMarkdownOrderUntilTheAnswerIsSelected() async throws {
        let originals = TestFiles()
        let page = try originals.storage.write(Data("<p>原本</p>\n".utf8), named: "Page.html")
        try paste("引用文")
        shelf.append([.file(FileReference(url: page.url))])
        try paste("https://example.org/shelf", as: .URL)
        try #require(shelf.items.count == 3)
        let order = [0, 2, 1].map { shelf.items[$0].id }
        try select(0, 2, 1)
        try await controller.showText(.markdown)
        try controller.press("コピー")
        let expected = "引用\n\n```text\n引用文\n```\n\n出典：<https://example.org/shelf>\n\nファイル名：` Page.html `\n\n```html\n<p>原本</p>\n```"
        #expect(clipboard.board.data(forType: .string) == Data(expected.utf8))
        #expect(controller.selectedIDs == order)

        let sources = shelf.items
        let answer = "<h1>回答 ☕️</h1>\r\n"
        try paste(answer)
        try #require(shelf.items.count == sources.count + 1)
        #expect(controller.selectedIDs == order)
        let reply = try #require(shelf.items.last)
        controller.pickOnly(reply.id)
        #expect(controller.selectedIDs == [reply.id])
        try await controller.showHTMLResult()
        let result = try #require(controller.htmlOrigin)
        let recipients = TestFiles()
        for _ in 0..<2 {
            let drag = try controller.dragResult()
            drag.end(.copy)
            let destination = try recipients.storage.makeFolder().appendingPathComponent("index.html")
            try drag.provider.write(to: destination)
            #expect(try Data(contentsOf: destination) == Data(answer.utf8))
            #expect(shelf.items == sources + [reply])
            #expect(controller.selectedIDs == [reply.id])
            #expect(result.isDescendant(of: controller.view))
        }
        #expect(try Data(contentsOf: page.url) == Data("<p>原本</p>\n".utf8))
    }

    @Test func pasteLeavesTheHTMLResultReadyToDrag() async throws {
        try paste("<h1>Original</h1>")
        let original = try #require(shelf.items.first)
        try controller.cell(0).onSelect?(original.id, false)
        try await controller.showHTMLResult()
        let html = try #require(controller.htmlOrigin)
        #expect(html.accessibilityValue() as? String == "HTML 1件")
        try paste("second")
        #expect(shelf.items.count == 2)
        #expect(controller.selectedIDs == [original.id])
        #expect(html.isDescendant(of: controller.view))
        let drag = try controller.drag(html)
        #expect(drag.image.accessibilityDescription == "HTML 1件をコピー、index.html")
        drag.end([])
        let result = try controller.dragResult()
        result.end(.copy)
        let destination = try files.storage.makeFolder().appendingPathComponent("index.html")
        try result.provider.write(to: destination)
        #expect(try Data(contentsOf: destination) == Data("<h1>Original</h1>".utf8))
    }

    @Test func pasteErrorsLeavePromiseStatusAndItemsAlone() async throws {
        let receiver = try reader.receive(["late.txt"], into: shelf)
        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 1)
        #expect(messages.contains("受信待ち 1件"))
        #expect(messages.contains("ペーストする内容がありません。コピーしてからもう一度試してください"))
        #expect(!messages.contains("ここにドロップ"))
        clipboard.board.setString("file:///tmp/test", forType: .string)
        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 3)
        #expect(messages.contains("ファイルはペーストできません。シェルフにドラッグしてください"))
        #expect(!messages.contains("ペーストする内容がありません。コピーしてからもう一度試してください"))
        #expect(shelf.items.isEmpty)
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(messages.contains("受信完了・失敗 1件"))
        clipboard.board.clearContents()
        clipboard.board.setString("retry", forType: .string)
        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 5)
        #expect(messages.contains("受信完了・失敗 1件"))
        #expect(!messages.contains("ファイルはペーストできません。シェルフにドラッグしてください"))
        #expect(shelf.items.map(\.name) == ["retry.txt"])
    }

    @Test func saveFailureKeepsTheSelectionAndDoesNotRetry() throws {
        let originals = TestFiles()
        let file = FileReference(url: try originals.makeFile("a.txt"))
        shelf.append([.file(file)])
        try select(0)
        let blocked = URL(fileURLWithPath: files.storage.root.path, isDirectory: false)
        try Data("keep".utf8).write(to: blocked)
        let before = shelf.items
        clipboard.board.setString("new", forType: .string)
        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 2)
        #expect(messages.contains("一時ファイルを保存できず、追加できませんでした。もう一度ペーストしてください"))
        #expect(try Data(contentsOf: blocked) == Data("keep".utf8))
        #expect(shelf.items == before)
        #expect(controller.selectedIDs == [file.id])
        try controller.press("選択解除")
        #expect(!messages.contains("一時ファイルを保存できず、追加できませんでした。もう一度ペーストしてください"))
        #expect(clipboard.metadataReads == 2)
    }

    @Test func aLateFileLeavesTheReasonForTheRefusedPasteInPlace() async throws {
        let kept = try addText(named: "kept.txt")
        try select(0)
        let receiver = try reader.receive(["late.txt"], into: shelf)
        let refusal = "この形式は追加できません。テキスト、画像、Web リンクのどれかをコピーしてください"
        try paste("x", as: .init("dev.keimvm.unsupported"))
        #expect(messages.contains(refusal))
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(messages.contains(refusal))
        #expect(shelf.items.map(\.name) == ["kept.txt", "late.txt"])
        #expect(controller.selectedIDs == [kept.id])
        try await controller.showText()
        #expect(!messages.contains(refusal))
    }

    @Test func aDropThatCannotBeSavedSaysWhyAndTheNextOneClearsIt() throws {
        let root = URL(fileURLWithPath: files.storage.root.path, isDirectory: false)
        try Data("keep".utf8).write(to: root)
        let refusal = "一時ファイルを保存できず、追加できませんでした。もう一度ドラッグしてください"
        for (value, type) in [("text", NSPasteboard.PasteboardType.string), ("https://example.org", .URL)] {
            clipboard.board.clearContents()
            try #require(clipboard.board.setString(value, forType: type))
            #expect(try !drop())
            #expect(messages.contains(refusal))
            #expect(shelf.items.isEmpty)
        }
        var reason: WriteFailure?
        #expect(!reader.receivePromises([DeferredPromiseReceiver(names: ["a.txt"])], onSaveFailure: { reason = $0 }) { _ in })
        #expect(reason != nil)
        #expect(reader.pendingFileCount == 0)
        #expect(try Data(contentsOf: root) == Data("keep".utf8))

        try FileManager.default.removeItem(at: root)
        #expect(try drop())
        #expect(!messages.contains(refusal))
        #expect(shelf.items.count == 1)
    }
}
