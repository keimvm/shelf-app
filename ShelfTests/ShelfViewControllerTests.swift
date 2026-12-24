import AppKit
import Testing
@testable import Shelf

@MainActor
final class ShelfViewControllerTests {
    private let files = TestFiles()
    private let shelf: Shelf
    private let clipboard = TestClipboard()
    private let reader: InboundReader
    private let controller: ShelfViewController
    private let window: NSWindow
    private var opened: [URL] = []
    private let first = GeneratedFile(url: URL(fileURLWithPath: "/nonexistent/first.txt"))
    private let second = GeneratedFile(url: URL(fileURLWithPath: "/nonexistent/second.txt"))

    init() {
        let cat = Cat(storage: files.storage)
        shelf = cat.shelf
        shelf.append([.generated(first, .text), .generated(second, .text)])
        reader = cat.reader
        controller = ShelfViewController(testing: cat, clipboard: clipboard)
        window = controller.makeTestWindow()
        controller.openFile = { [weak self] url in
            self?.opened.append(url)
            return true
        }
    }

    isolated deinit {
        window.close()
        shelf.releaseAccess()
    }

    /// The view of the item named `name`.
    private func itemView(named name: String) throws -> ShelfDragOriginView {
        try #require(controller.view.descendants.compactMap { $0 as? ShelfDragOriginView }.first {
            $0.subviews.contains { ($0 as? NSTextField)?.stringValue == name }
        })
    }

    private func removeButton(in itemView: ShelfDragOriginView) throws -> NSButton {
        try #require(itemView.subviews.compactMap { $0 as? NSButton }.first)
    }

    private func startEmpty() {
        // Selecting a card opens the tools. In a window left at its old height they would cover the card.
        controller.onSizeChange = { [unowned self] in window.setContentSize(controller.panelSize) }
        shelf.remove([first.id, second.id])
    }

    private var messages: [String] {
        controller.view.descendants.compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func dropFiles(_ urls: [URL]) throws {
        let drop = try #require(controller.view.subviews.compactMap { $0 as? ShelfDropView }.first)
        clipboard.board.clearContents()
        try #require(clipboard.board.writeObjects(urls as [NSURL]))
        try #require(drop.onDrop?(clipboard.board) == true)
        controller.view.layoutSubtreeIfNeeded()
    }

    private func startWithFiles(_ urls: [URL], layout: ShelfLayout = ShelfLayout()) throws {
        startEmpty()
        controller.shelfLayout = layout
        try dropFiles(urls)
    }

    private func duplicateBadge() throws -> NSTextField {
        let badges = controller.view.descendants.compactMap { $0 as? NSTextField }.filter {
            $0.stringValue == "追加済み" && !$0.isHiddenOrHasHiddenAncestor
        }
        try #require(badges.count == 1)
        return badges[0]
    }

    @Test func duplicateDropRevealsTheOriginalAndKeepsThePreviewAndOrder() throws {
        let urls = try (1...6).map { try files.makeFile("\($0).html", contents: "Page \($0)") }
        try startWithFiles(urls)
        let before = shelf.items
        try controller.cell(5).onSelect?(before[5].id, true)
        try controller.cell(4).onSelect?(before[4].id, true)
        try controller.press("Markdown にまとめる")
        let body = try #require(controller.textPreview?.string)

        try dropFiles([urls[0], urls[5]])
        #expect(shelf.items == before)
        let first = try controller.cell(0).view
        #expect(first.visibleRect.contains(first.bounds))
        let badge = try duplicateBadge()
        #expect(first.bounds.contains(badge.convert(badge.bounds, to: first)))
        #expect(!messages.contains("6件追加しました"))
        #expect(controller.selectedIDs == [before[5].id, before[4].id])
        #expect(controller.textPreview?.string == body)

        let sameName = try files.storage.makeFolder().appendingPathComponent("1.html")
        try Data("Other page".utf8).write(to: sameName)
        try dropFiles([urls[0], sameName, urls[2]])
        #expect(shelf.items.map(\.url) == urls + [sameName])
        #expect(messages.contains("1件追加しました"))
        #expect(!messages.contains("追加済み"))
        let last = try controller.cell(6).view
        #expect(last.visibleRect.contains(last.bounds))
        #expect(controller.selectedIDs == [before[5].id, before[4].id])
        #expect(controller.textPreview?.string == body)
    }

    @Test func duplicateBadgeFollowsTheCardWithoutInterceptingClicks() throws {
        let urls = try (1...4).map { try files.makeFile("\($0).txt") }
        try startWithFiles(urls, layout: ShelfLayout(columns: 2, cardSize: .tiny))
        try dropFiles([urls[1]])
        try dropFiles([urls[2]])
        let strip = try #require(controller.view.descendants.compactMap { $0 as? CardStrip }.first)
        let cell = try controller.cell(2)
        cell.isHovered = true
        let badge = try duplicateBadge()
        let rect = badge.convert(badge.bounds, to: cell.view)
        let center = cell.view.convert(NSPoint(x: rect.midX, y: rect.midY), to: strip.superview)
        #expect(cell.view.bounds.contains(rect))
        #expect(strip.hitTest(center) === cell.view)
        for button in cell.view.subviews.compactMap({ $0 as? NSButton }) {
            #expect(!button.frame.intersects(rect))
        }
    }

    @Test(arguments: ShelfLayout.CardSize.allCases)
    func adjacentCardsMatchTheArrowsAtBothEndsAndInTheMiddle(size: ShelfLayout.CardSize) throws {
        let urls = try (1...4).map { try files.makeFile("\($0).txt") }
        try startWithFiles(urls, layout: ShelfLayout(columns: 2, cardSize: size))
        let strip = try #require(controller.view.descendants.compactMap { $0 as? CardStrip }.first)
        let arrows = strip.pager.arrangedSubviews.compactMap { $0 as? NSButton }
        let previous = try #require(arrows.first)
        let next = try #require(arrows.last)
        func check(_ first: Int) throws {
            controller.view.layoutSubtreeIfNeeded()
            #expect(messages.contains("\(first + 1)〜\(first + 2) / 4"))
            #expect(previous.isEnabled == (first > 0))
            #expect(next.isEnabled == (first < 2))
            for index in first...(first + 1) {
                let card = try controller.cell(index).view
                #expect(card.visibleRect.contains(card.bounds))
            }
            for index in [first - 1, first + 2] where shelf.items.indices.contains(index) {
                let card = try controller.cell(index).view
                let visible = card.visibleRect.intersection(card.bounds)
                #expect(visible.width > 5)
                #expect(visible.width < card.bounds.width)
                let point = card.convert(NSPoint(x: visible.midX, y: visible.midY), to: strip.superview)
                #expect(strip.hitTest(point) === strip)
            }
        }
        try check(2)
        previous.performClick(nil)
        try check(1)
        strip.contentView.scroll(to: .zero)
        try check(0)
        next.performClick(nil)
        try check(1)
        controller.shelfLayout = ShelfLayout(columns: 4, cardSize: size)
        #expect(strip.pager.isHidden)
        for index in shelf.items.indices {
            let card = try controller.cell(index).view
            #expect(card.visibleRect.contains(card.bounds))
        }
    }

    @Test(arguments: [
        ("A.PNG", ToolInput.png), ("A.JpG", .jpeg), ("A.JPEG", .jpeg), ("A.HEIC", .heic),
        ("A.TXT", .txt), ("A.htm", .html), ("A.HTML", .html), ("A.pdf", .other), (".env", .other),
    ])
    func fileNameRequiresOptInForTheMatchingFormat(name: String, input: ToolInput) throws {
        startEmpty()
        let file = FileReference(url: try files.makeFile(name))
        shelf.append([.file(file)])
        let count = clipboard.board.changeCount
        try controller.cell(0).onSelect?(file.id, false)
        #expect(controller.button("ファイル名をコピー") == nil)
        controller.toolSettings.setVisible(true, tool: .copyName, for: input)
        controller.view.layoutSubtreeIfNeeded()
        let button = try #require(controller.button("ファイル名をコピー"))
        #expect(button.frame.width >= button.fittingSize.width)
        #expect(controller.view.bounds.contains(button.convert(button.bounds, to: controller.view)))
        controller.toolSettings.reset(input)
        button.performClick(nil)
        #expect(clipboard.board.changeCount == count)
        controller.toolSettings.setVisible(true, tool: .copyName, for: input)
        try controller.press("ファイル名をコピー")
        #expect(clipboard.board.string(forType: .string) == name)
        #expect(controller.selectedIDs == [file.id])
        #expect(clipboard.metadataReads == 0)
    }

    @Test func copyingTheLatestNameDropsOnlyTheLastExtensionAndRejectsReplacements() throws {
        startEmpty()
        controller.toolSettings.setVisible(true, tool: .copyName, for: .txt)
        controller.toolSettings.includesExtension = false
        let original = FileReference(url: try files.makeFile("old.txt"))
        shelf.append([.file(original)])
        try controller.cell(0).onSelect?(original.id, false)
        let moved = files.storage.root.appendingPathComponent("new.name.txt")
        try FileManager.default.moveItem(at: original.url, to: moved)
        _ = try files.makeFile("old.txt")
        try controller.press("ファイル名をコピー")
        #expect(clipboard.board.string(forType: .string) == "new.name")
        let count = clipboard.board.changeCount
        try FileManager.default.removeItem(at: moved)
        _ = try files.makeFile("new.name.txt")
        try controller.press("ファイル名をコピー")
        #expect(clipboard.board.changeCount == count)
        #expect(controller.button("ファイル名をコピー") == nil)
        #expect(messages.contains(ItemProblem.unverified.advice))
        #expect(controller.selectedIDs == [original.id])
    }

    @Test func foldersPromisesAndFinderLinksDoNotBecomeGeneratedLinks() throws {
        startEmpty()
        controller.toolSettings.setVisible(true, tool: .copyName, for: .other)
        controller.toolSettings.setVisible(true, tool: .copyLink, for: .web)
        let folder = FileReference(url: try files.storage.makeFolder())
        let promise = try files.storage.write(Data(), named: "promised.webloc")
        let file = FileReference(url: try files.makeFile("finder.webloc"))
        shelf.append([.file(folder), .generated(promise, .promise), .file(file)])
        for (index, item) in shelf.items.enumerated() {
            controller.pickOnly(item.id)
            #expect(try controller.cell(index).showsSelection)
            #expect(controller.button("リンクをコピー") == nil)
            #expect((controller.button("ファイル名をコピー") != nil) == (item.id == file.id))
        }
    }

    @Test func onlyAnExplicitCopyWritesTheVerifiedWebURL() throws {
        startEmpty()
        let link = "https://example.org/path?q=%20#section"
        clipboard.board.setString(link, forType: .URL)
        try controller.press("ペースト")
        let item = try #require(shelf.items.first)
        let count = clipboard.board.changeCount
        let reads = clipboard.metadataReads
        try controller.cell(0).onSelect?(item.id, false)
        #expect(controller.button("リンクをコピー") == nil)
        controller.toolSettings.setVisible(true, tool: .copyLink, for: .web)
        #expect(clipboard.board.changeCount == count)
        clipboard.refusesWrites = true
        try controller.press("リンクをコピー")
        #expect(messages.contains("コピーできませんでした"))
        clipboard.refusesWrites = false
        try controller.press("リンクをコピー")
        #expect(clipboard.board.string(forType: .string) == link)
        #expect(!messages.contains("コピーできませんでした"))
        let copied = clipboard.board.changeCount
        let bytes = try Data(contentsOf: item.url)
        let invalid = try PropertyListSerialization.data(fromPropertyList: ["URL": "file:///tmp"], format: .xml, options: 0)
        try invalid.write(to: item.url)
        try controller.press("リンクをコピー")
        #expect(messages.contains("リンクを読み込めません"))
        try bytes.write(to: item.url, options: .atomic)
        try controller.press("リンクをコピー")
        #expect(controller.button("リンクをコピー") == nil)
        #expect(clipboard.board.changeCount == copied)
        #expect(clipboard.metadataReads == reads)
        #expect(controller.selectedIDs == [item.id])
    }

    @Test func onlyPasteReadsTheClipboardAndTheResultCanBeDraggedOut() throws {
        startEmpty()
        let button = try #require(controller.button("ペースト"))
        #expect(button.acceptsFirstMouse(for: nil))
        #expect(!button.needsPanelToBecomeKey)
        #expect(button.frame.maxX < ShelfLayout.defaultSize.width / 2 - 18)
        #expect(button.frame.width >= button.fittingSize.width)
        #expect(controller.view.bounds.size == ShelfLayout.defaultSize)
        #expect(controller.toolsHeight == 0)

        let body = "<h1>原文</h1>\r\n"
        let file = try files.storage.write(Data(body.utf8), named: "original.txt")
        shelf.append([.generated(file, .text)])
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 400))
        let move = try event(.mouseMoved, in: controller.view)
        controller.mouseEntered(with: move)
        controller.mouseMoved(with: move)
        try controller.cell(0).onSelect?(file.id, false)
        try controller.press("本文を確認")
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
        let origin = try itemView(named: pasted.name)
        let drag = try controller.drag(origin)
        #expect(drag.writers as? [URL] == [pasted.url])
        drag.end([])
        #expect(clipboard.metadataReads == 2)
    }

    @Test func failedPasteAndRetryKeepThePreviewAndSelectionOrder() throws {
        startEmpty()
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 500))
        let a = try files.storage.write(Data("first".utf8), named: "a.txt")
        let b = try files.storage.write(Data("second".utf8), named: "b.txt")
        shelf.append([.generated(a, .text), .generated(b, .text)])
        try controller.cell(1).onSelect?(b.id, false)
        try controller.cell(0).onSelect?(a.id, true)
        try controller.press("Markdown にまとめる")
        let preview = try #require(controller.textPreview)
        let expected = preview.string
        let before = shelf.items
        let height = controller.toolsHeight
        clipboard.board.setString("https://example.org/path", forType: .URL)
        clipboard.unavailable = true
        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 1)
        #expect(messages.contains("クリップボードを読み取れませんでした。コピーし直してからペーストしてください"))
        #expect(shelf.items == before)
        #expect(controller.selectedIDs == [b.id, a.id])
        #expect(preview.isDescendant(of: controller.view))

        clipboard.unavailable = false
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

    private func paste(_ value: String, as type: NSPasteboard.PasteboardType) throws {
        clipboard.board.clearContents()
        try #require(clipboard.board.setString(value, forType: type))
        try controller.press("ペースト")
    }

    @Test func tinyShelfFitsASingleToolAndItsHTMLResult() throws {
        startEmpty()
        controller.shelfLayout = ShelfLayout(columns: 2, cardSize: .tiny)
        controller.toolSettings.setVisible(false, tool: .text, for: .text)
        controller.toolSettings.htmlFilename = .preview
        func resize() {
            window.setContentSize(controller.panelSize)
            controller.view.layoutSubtreeIfNeeded()
            #expect(controller.view.bounds.width == 252)
        }
        resize()
        try paste("<h1>原文</h1>", as: .string)
        let item = try #require(shelf.items.first)
        try controller.cell(0).onSelect?(item.id, false)
        resize()
        let button = try #require(controller.button("HTML ファイルにする"))
        #expect(button.frame.width >= button.fittingSize.width)
        #expect(controller.view.bounds.contains(button.convert(button.bounds, to: controller.view)))
        try controller.press("HTML ファイルにする")
        resize()
        let origin = try #require(controller.resultOrigin(named: "preview.html"))
        #expect(origin.accessibilityValue() as? String == "HTML 1件")
        let drag = try controller.drag(origin)
        #expect(drag.image.accessibilityDescription == "HTML 1件をコピー、preview.html")
        drag.end([])
        #expect(controller.view.bounds.contains(origin.convert(origin.bounds, to: controller.view)))
        for label in origin.descendants.compactMap({ $0 as? NSTextField }) {
            #expect(label.frame.width >= label.fittingSize.width)
        }
    }

    @Test func pastedHTMLCanBeDeliveredTwice() throws {
        startEmpty()
        try pasteAndDeliverHTML(keeping: [])
    }

    @Test func pastingAnAnswerKeepsTheMarkdownOrderUntilTheAnswerIsSelected() throws {
        startEmpty()
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 500))
        let originals = TestFiles()
        let page = try originals.storage.write(Data("<p>原本</p>\n".utf8), named: "Page.html")
        try paste("引用文", as: .string)
        shelf.append([.file(FileReference(url: page.url))])
        try paste("https://example.org/shelf", as: .URL)
        try #require(shelf.items.count == 3)
        let indices = [0, 2, 1]
        let order = indices.map { shelf.items[$0].id }
        for (position, index) in indices.enumerated() {
            try controller.cell(index).onSelect?(order[position], position > 0)
        }
        try controller.press("Markdown にまとめる")
        try controller.press("コピー")
        let expected = "引用\n\n```text\n引用文\n```\n\n出典：<https://example.org/shelf>\n\nファイル名：` Page.html `\n\n```html\n<p>原本</p>\n```"
        #expect(clipboard.board.data(forType: .string) == Data(expected.utf8))
        #expect(controller.selectedIDs == order)

        try pasteAndDeliverHTML(keeping: order)
        #expect(try Data(contentsOf: page.url) == Data("<p>原本</p>\n".utf8))
    }

    private func pasteAndDeliverHTML(keeping order: [ShelfItem.ID]) throws {
        let sources = shelf.items
        let answer = "<h1>回答 ☕️</h1>\r\n"
        try paste(answer, as: .string)
        try #require(shelf.items.count == sources.count + 1)
        #expect(controller.selectedIDs == order)
        let reply = try #require(shelf.items.last)
        controller.pickOnly(reply.id)
        #expect(controller.selectedIDs == [reply.id])
        try controller.press("HTML ファイルにする")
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
    }

    @Test func pasteLeavesTheHTMLResultReadyToDrag() throws {
        startEmpty()
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 400))
        try paste("<h1>Original</h1>", as: .string)
        let original = try #require(shelf.items.first)
        try controller.cell(0).onSelect?(original.id, false)
        try controller.press("HTML ファイルにする")
        let html = try #require(controller.htmlOrigin)
        try paste("second", as: .string)
        #expect(shelf.items.count == 2)
        #expect(controller.selectedIDs == [original.id])
        #expect(html.isDescendant(of: controller.view))
        let drag = try controller.dragResult()
        drag.end(.copy)
        let destination = try files.storage.makeFolder().appendingPathComponent("index.html")
        try drag.provider.write(to: destination)
        #expect(try Data(contentsOf: destination) == Data("<h1>Original</h1>".utf8))
    }

    @Test func pasteErrorsLeavePromiseStatusAndItemsAlone() async throws {
        startEmpty()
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
        let blocked = URL(fileURLWithPath: files.storage.root.path, isDirectory: false)
        try Data("keep".utf8).write(to: blocked)
        try controller.cell(1).onSelect?(second.id, false)
        let before = shelf.items
        clipboard.board.setString("new", forType: .string)
        try controller.press("ペースト")
        #expect(clipboard.metadataReads == 2)
        #expect(messages.contains("一時ファイルを保存できず、追加できませんでした。もう一度ペーストしてください"))
        #expect(try Data(contentsOf: blocked) == Data("keep".utf8))
        #expect(shelf.items == before)
        #expect(controller.selectedIDs == [second.id])
        try controller.press("選択解除")
        #expect(!messages.contains("一時ファイルを保存できず、追加できませんでした。もう一度ペーストしてください"))
        #expect(clipboard.metadataReads == 2)
    }

    @Test func aLateFileLeavesTheReasonForTheRefusedPasteInPlace() async throws {
        startEmpty()
        let kept = try files.storage.write(Data("kept".utf8), named: "kept.txt")
        shelf.append([.generated(kept, .text)])
        try controller.cell(0).onSelect?(kept.id, false)
        let receiver = try reader.receive(["late.txt"], into: shelf)
        let refusal = "この形式は追加できません。テキストか Web リンクをコピーしてください"
        try paste("x", as: .init("dev.keimvm.unsupported"))
        #expect(messages.contains(refusal))
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(messages.contains(refusal))
        #expect(shelf.items.map(\.name) == ["kept.txt", "late.txt"])
        #expect(controller.selectedIDs == [kept.id])
        try controller.press("本文を確認")
        #expect(!messages.contains(refusal))
    }

    @Test func aDropThatCannotBeSavedSaysWhyAndTheNextOneClearsIt() throws {
        startEmpty()
        let root = URL(fileURLWithPath: files.storage.root.path, isDirectory: false)
        try Data("keep".utf8).write(to: root)
        let drop = try #require(controller.view.subviews.compactMap { $0 as? ShelfDropView }.first)
        let refusal = "一時ファイルを保存できず、追加できませんでした。もう一度ドラッグしてください"
        for (value, type) in [("text", NSPasteboard.PasteboardType.string), ("https://example.org", .URL)] {
            clipboard.board.clearContents()
            try #require(clipboard.board.setString(value, forType: type))
            #expect(drop.onDrop?(clipboard.board) == false)
            #expect(messages.contains(refusal))
            #expect(shelf.items.isEmpty)
        }
        var reason: WriteFailure?
        #expect(!reader.receivePromises([DeferredPromiseReceiver(names: ["a.txt"])], onSaveFailure: { reason = $0 }) { _ in })
        #expect(reason != nil)
        #expect(reader.pendingFileCount == 0)
        #expect(try Data(contentsOf: root) == Data("keep".utf8))

        try FileManager.default.removeItem(at: root)
        #expect(drop.onDrop?(clipboard.board) == true)
        #expect(!messages.contains(refusal))
        #expect(shelf.items.count == 1)
    }

    private func showHTML(_ text: String) throws -> GeneratedFile {
        let file = try files.storage.write(Data(text.utf8), named: "source.txt")
        shelf.append([.generated(file, .text)])
        controller.pickOnly(file.id)
        try controller.press("HTML ファイルにする")
        return file
    }

    @Test func aFailedTransferKeepsTheResultForAnotherFolder() throws {
        startEmpty()
        let source = try showHTML("<p>new</p>")
        let before = shelf.items
        let taken = try files.storage.makeFolder().appendingPathComponent("index.html")
        try Data("existing".utf8).write(to: taken)
        let failed = try controller.dragResult()
        failed.end(.copy)
        #expect(throws: POSIXError(.EEXIST)) { try failed.provider.write(to: taken) }
        runMainLoopOnce()
        let exists = "渡し先に同じ名前の項目があります。別のフォルダにドラッグしてください"
        #expect(messages.contains(exists))
        #expect(messages.filter { $0 == "index.html" }.count == 2)
        #expect(controller.selectedIDs == [source.id])
        #expect(shelf.items == before)

        // Neither a cancelled drag nor a request after it is a failed write.
        let cancelled = try controller.dragResult()
        cancelled.end([])
        #expect(throws: CocoaError(.userCancelled)) { try cancelled.provider.write(to: taken) }
        runMainLoopOnce()
        #expect(messages.contains(exists))

        let locked = try files.storage.makeFolder()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let refused = try controller.dragResult()
        refused.end(.copy)
        #expect(throws: POSIXError(.EACCES)) { try refused.provider.write(to: locked.appendingPathComponent("index.html")) }
        runMainLoopOnce()
        #expect(!messages.contains(exists))
        #expect(messages.contains("渡し先のフォルダに書き込めません。別のフォルダにドラッグしてください"))

        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        let retry = try controller.dragResult()
        retry.end(.copy)
        try retry.provider.write(to: copy)
        runMainLoopOnce()
        #expect(!messages.contains { $0.hasPrefix("渡し先") })
        #expect(try Data(contentsOf: copy) == Data("<p>new</p>".utf8))
        #expect(try Data(contentsOf: taken) == Data("existing".utf8))
        #expect(controller.selectedIDs == [source.id])
        #expect(controller.htmlOrigin != nil)
    }

    @Test func aLateFailureOfAnOlderResultLeavesTheNewOneAlone() throws {
        startEmpty()
        controller.toolSettings.htmlFilename = .page
        let first = try showHTML("first")
        let old = try controller.dragResult(named: "page.html")
        old.end(.copy)
        controller.toolSettings.htmlFilename = .index
        let second = try showHTML("second")
        let taken = try files.storage.makeFolder().appendingPathComponent("page.html")
        try Data("existing".utf8).write(to: taken)
        #expect(throws: POSIXError(.EEXIST)) { try old.provider.write(to: taken) }
        runMainLoopOnce()
        #expect(messages.contains("前に作った page.html"))
        #expect(messages.contains("渡し先に同じ名前の項目があります。もう一度作り、別のフォルダにドラッグしてください"))
        #expect(controller.selectedIDs == [second.id])
        #expect(shelf.items.map(\.id) == [first.id, second.id])

        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        let new = try controller.dragResult()
        new.end(.copy)
        try new.provider.write(to: copy)
        runMainLoopOnce()
        #expect(try Data(contentsOf: copy) == Data("second".utf8))
        #expect(messages.contains("前に作った page.html"))
        try controller.press("戻る")
        #expect(!messages.contains("前に作った page.html"))
    }

    @Test func aFailureStaysUntilTheShelfIsShownAgain() throws {
        startEmpty()
        _ = try showHTML("page")
        let drag = try controller.dragResult()
        drag.end(.copy)
        controller.viewWillDisappear()
        let locked = try files.storage.makeFolder().appendingPathComponent("missing/index.html")
        #expect(throws: POSIXError(.ENOENT)) { try drag.provider.write(to: locked) }
        runMainLoopOnce()
        #expect(messages.contains("渡し先に書き込めませんでした。もう一度ドラッグするか、別のフォルダを試してください"))
        controller.viewWillDisappear()
        #expect(messages.contains("渡し先に書き込めませんでした。もう一度ドラッグするか、別のフォルダを試してください"))
        try controller.press("選択解除")
        #expect(!messages.contains { $0.hasPrefix("渡し先") })
    }

    @Test func nothingInFrontOfTheShelfOrTheCatTakesTheDropsForItself() throws {
        let dropView = try #require(controller.view.descendants.compactMap { $0 as? ShelfDropView }.first)
        for target in [dropView, controller.pocket] {
            #expect(target.registeredDraggedTypes.contains(.fileURL))
            #expect(target.descendants.allSatisfy { !$0.registeredDraggedTypes.contains(.fileURL) })
        }
    }

    @Test func sameNamesShowOnlyTheFoldersNeededToTellOriginalsApart() throws {
        startEmpty()
        func original(_ folder: String) throws -> ShelfItem {
            let directory = files.storage.root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("校正.txt")
            try Data(folder.utf8).write(to: file)
            return .file(FileReference(url: file))
        }
        let osaka = try original("大阪/朝刊")
        let tokyo = try original("東京/朝刊")
        let evening = try original("東京/夕刊")
        shelf.append([osaka])
        #expect(try controller.cell(0).view.toolTip == "校正.txt\n原本")
        shelf.append([tokyo, evening])
        #expect(messages.contains("原本 · 大阪/朝刊"))
        #expect(messages.contains("原本 · 東京/朝刊"))
        #expect(messages.contains("原本 · 夕刊"))
        #expect(try controller.cell(0).view.toolTip == "校正.txt\n原本 · 大阪/朝刊")
        #expect(try controller.cell(0).textField?.stringValue == "校正.txt")
        let origin = try #require(try controller.cell(0).view as? ShelfDragOriginView)
        #expect(origin.accessibilityLabel() == "校正.txt\n原本 · 大阪/朝刊")
        #expect(origin.accessibilityHelp() == "ドラッグでこの1件をコピー")
        let drag = try controller.drag(origin)
        #expect(drag.writers as? [URL] == [osaka.url])
        drag.end([])
        let renamed = tokyo.url.deletingLastPathComponent().appendingPathComponent("別名.txt")
        try FileManager.default.moveItem(at: tokyo.url, to: renamed)
        shelf.refreshFiles()
        #expect(try controller.cell(0).view.toolTip == "校正.txt\n原本 · 朝刊")
        #expect(try controller.cell(1).view.toolTip == "別名.txt\n原本")
        shelf.remove([evening.id])
        #expect(try controller.cell(0).view.toolTip == "校正.txt\n原本")
    }

    @Test func temporaryItemsShowTheirSourcesAndNeverTheirStorageFolders() throws {
        startEmpty()
        let first = TestFiles(), second = TestFiles()
        let received = try [first, second].map {
            ShelfItem.generated(GeneratedFile(url: try $0.makeFile("同名.txt")), .promise)
        }
        shelf.append([.file(FileReference(url: try files.makeFile("同名.txt")))] + received)
        #expect(try controller.cell(0).view.toolTip == "同名.txt\n原本")
        #expect(try controller.cell(1).view.toolTip == "同名.txt\n受信 1・一時")
        #expect(try controller.cell(2).view.toolTip == "同名.txt\n受信 2・一時")
        shelf.remove([received[0].id])
        #expect(try controller.cell(1).view.toolTip == "同名.txt\n受信・一時")
        try paste("メモ", as: .string)
        try paste("https://example.invalid/one", as: .URL)
        #expect(messages.contains("一時テキスト"))
        #expect(messages.contains("一時リンク"))
        #expect(opened.isEmpty)
    }

    @Test func pastedHTMLHeadingsOnlyChangeThePreview() throws {
        startEmpty()
        let html = [
            "<!DOCTYPE html>\n<html><head><TITLE lang='ja'>朝刊\n 特集</title></head>",
            "<!DOCTYPE html>\n<html><body><h1 id='news'>夕刊の<strong>記事</strong></h1>",
            "<!DOCTYPE html>\n" + String(repeating: "x", count: 256) + "<title>範囲外</title>",
        ]
        for text in html { try paste(text, as: .string) }
        #expect(shelf.items.map(\.name) == ["<!DOCTYPE html>.txt", "<!DOCTYPE html> 2.txt", "<!DOCTYPE html> 3.txt"])
        for (index, title) in ["朝刊 特集", "夕刊の記事", "<!DOCTYPE html>"].enumerated() {
            let cell = try controller.cell(index)
            let preview = try #require(cell.view.subviews.first { $0 is ShelfCardPreview })
            #expect(preview.accessibilityLabel() == title)
            let item = shelf.items[index]
            #expect(try Data(contentsOf: item.url) == Data(html[index].utf8))
        }
    }

    @Test func longCaptionsKeepTheSerialWithTheExtensionAndClearTheControls() throws {
        startEmpty()
        let names = [
            ("調べもの6.webloc", "6.webloc"),
            ("長い日本語のファイル名と連番の折り返し_0029.txt", "0029.txt"),
            ("123456789.webloc", "9.webloc"),
        ]
        shelf.append(try names.map { .file(FileReference(url: try files.makeFile($0.0))) })
        for size in ShelfLayout.CardSize.allCases {
            controller.shelfLayout = ShelfLayout(columns: 3, cardSize: size)
            window.setContentSize(controller.panelSize)
            for (index, (name, suffix)) in names.enumerated() {
                let cell = try controller.cell(index)
                cell.selectionNumber = 123
                cell.isHovered = true
                cell.view.layoutSubtreeIfNeeded()
                let label = try #require(cell.textField)
                #expect(label.stringValue.replacingOccurrences(of: "\n", with: "") == name)
                #expect(label.stringValue.hasSuffix(suffix))
                let fields = cell.view.subviews.compactMap { $0 as? NSTextField }
                let source = try #require(fields.first { $0.stringValue == "原本" })
                #expect(!label.frame.intersects(source.frame))
                let card = cell.view.bounds.insetBy(dx: 5, dy: 0)
                let buttons = cell.view.subviews.compactMap { $0 as? NSButton }
                for field in [source, label] {
                    #expect(card.contains(field.frame))
                    #expect(buttons.allSatisfy { !$0.frame.intersects(field.frame) })
                }
            }
        }
    }

    @Test func onlyReleasingInsideTheSameItemBelowTheDragThresholdSelectsIt() throws {
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 400))
        controller.view.layoutSubtreeIfNeeded()
        let origin = try itemView(named: "first.txt")
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        origin.mouseDown(with: try event(.leftMouseDown, in: origin, x: 1))
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, x: -1))
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, x: 23))
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 22.9))
        #expect(controller.selectedIDs.isEmpty)
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, x: 22.9))
        #expect(controller.selectedIDs == [first.id])
        #expect(try controller.cell(0).showsSelection)

        let other = try itemView(named: "second.txt")
        other.mouseDown(with: try event(.leftMouseDown, in: other))
        other.mouseUp(with: try event(.leftMouseUp, in: other))
        controller.reload()
        #expect(controller.selectedIDs == [first.id, second.id])
        #expect(try controller.cell(0).selectionNumber == 1 && controller.cell(1).selectionNumber == 2)
    }

    private func click(_ index: Int, _ flags: NSEvent.ModifierFlags = [], count: Int = 1) throws {
        let origin = try controller.cell(index).view
        origin.mouseDown(with: try event(.leftMouseDown, in: origin, flags: flags, count: count))
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, flags: flags, count: count))
    }

    @Test func doubleClickOpensTheCurrentOriginalOnceOnReleaseAndRestoresTheSelection() throws {
        startEmpty()
        let original = FileReference(url: try files.makeFile("old.txt", contents: "ORIGINAL"))
        shelf.append([.file(original)])
        try click(0)
        #expect(controller.selectedIDs == [original.id])
        let origin = try controller.cell(0).view
        origin.mouseDown(with: try event(.leftMouseDown, in: origin, count: 2))
        #expect(opened.isEmpty)
        let moved = files.storage.root.appendingPathComponent("new.txt")
        try FileManager.default.moveItem(at: original.url, to: moved)
        _ = try files.makeFile("old.txt", contents: "REPLACEMENT")
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, count: 2))
        #expect(opened == [moved])
        // The first click was only the beginning of the second.
        #expect(controller.selectedIDs.isEmpty)
        #expect(shelf.items.map(\.id) == [original.id])
        try click(0)
        try click(0, count: 2)
        try click(0, count: 3)
        #expect(opened == [moved, moved])
        #expect(try String(contentsOf: moved, encoding: .utf8) == "ORIGINAL")
    }

    @Test func failedFolderOpenShowsFeedbackAndLeavesTheCardOnTheShelf() throws {
        startEmpty()
        let folder = FileReference(url: try files.storage.makeFolder())
        shelf.append([.file(folder)])
        controller.openFile = { url in
            #expect(url == folder.url)
            return false
        }
        try click(0)
        try click(0, count: 2)
        #expect(messages.contains("開けませんでした。右クリックで Finder に表示し、そこから開いてください"))
        #expect(controller.selectedIDs.isEmpty)
        #expect(shelf.items.map(\.id) == [folder.id])
    }

    @Test func draggingAfterEditingOpensAndDeliversTheSameOriginal() throws {
        startEmpty()
        let url = try files.makeFile("edit.txt", contents: "Before")
        let file = FileReference(url: url)
        shelf.append([.file(file)])
        try click(0, .capsLock)
        try click(0, .capsLock, count: 2)
        let openedURL = try #require(opened.first)
        #expect(openedURL == url)
        try Data("After".utf8).write(to: openedURL)
        let drag = try controller.drag(itemView(named: "edit.txt"))
        let source = try #require(drag.writers.first as? URL)
        #expect(try Data(contentsOf: source) == Data("After".utf8))
        drag.end([])
        #expect(shelf.items.map(\.id) == [file.id])
    }

    @Test func doubleClickLeavesGeneratedItemsAsTheyWere() throws {
        startEmpty()
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 400))
        shelf.append([
            .generated(try files.storage.write(Data(), named: "a.txt"), .text),
            .generated(try files.storage.write(Data(), named: "b.webloc"), .webURL),
            .generated(try files.storage.write(Data(), named: "c.txt"), .promise),
        ])
        for (index, item) in shelf.items.enumerated() {
            try click(index)
            #expect(controller.selectedIDs == [item.id])
            try click(index, count: 2)
            #expect(controller.selectedIDs.isEmpty)
        }
        #expect(opened.isEmpty)
    }

    @Test(arguments: [true, false])
    func doubleClickSkipsDeletedAndTrashedOriginalsEvenWithAReplacement(trashed: Bool) throws {
        startEmpty()
        let file = FileReference(url: try files.makeFile("old.txt"))
        shelf.append([.file(file)])
        try click(0)
        if trashed {
            let trash = files.storage.root.appendingPathComponent(".Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: file.url, to: trash.appendingPathComponent("old.txt"))
        } else {
            try FileManager.default.removeItem(at: file.url)
        }
        _ = try files.makeFile("old.txt")
        try click(0, count: 2)
        #expect(opened.isEmpty)
        #expect(messages.contains(trashed ? "ゴミ箱の中" : "置き直しが必要"))
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test func openingStopsIfRefreshingTheFileChangesTheSelection() throws {
        startEmpty()
        let original = FileReference(url: try files.makeFile("old.txt"))
        let other = FileReference(url: try files.makeFile("other.txt"))
        shelf.append([.file(original), .file(other)])
        try click(0)
        try FileManager.default.moveItem(at: original.url, to: files.storage.root.appendingPathComponent("new.txt"))
        let reload = shelf.onChange
        shelf.onChange = { [weak controller] in
            reload?()
            do {
                try controller?.cell(1).onSelect?(other.id, false)
            } catch {
                Issue.record(error)
            }
        }
        try click(0, count: 2)
        #expect(controller.selectedIDs == [other.id])
        #expect(opened.isEmpty)
    }

    @Test func openingRequiresTwoPlainClicksOnTheSameCard() throws {
        startEmpty()
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 400))
        let a = FileReference(url: try files.makeFile("a.txt"))
        let b = FileReference(url: try files.makeFile("b.txt"))
        shelf.append([.file(a), .file(b)])
        // A second click that does not complete a double click picks the card or leaves it out like any other.
        try click(0)
        try click(1, count: 2)
        #expect(controller.selectedIDs == [a.id, b.id])
        try click(0)
        #expect(controller.selectedIDs == [b.id])
        for flag: NSEvent.ModifierFlags in [.shift, .option, .control, .command] {
            try click(1, flag)
            try click(1, count: 2)
            #expect(controller.selectedIDs == [b.id])
            try click(1)
            try click(1, flag, count: 2)
            #expect(controller.selectedIDs == [b.id])
        }
        #expect(opened.isEmpty)
        try click(1)
        #expect(controller.selectedIDs.isEmpty)
        try click(1, count: 2)
        #expect(opened == [b.url])
        #expect(controller.selectedIDs == [b.id])
    }

    @Test func interruptedClicksCannotOpenEvenAnAlreadySelectedCard() throws {
        startEmpty()
        let file = FileReference(url: try files.makeFile("a.txt"))
        shelf.append([.file(file)])
        let cell = try controller.cell(0)
        let origin = try itemView(named: "a.txt")
        try click(0)
        _ = origin.menu(for: try event(.rightMouseDown, in: origin))
        try click(0, count: 2)
        try click(0)
        cell.prepareForReuse()
        try click(0, count: 2)
        try click(0)
        cell.show(.generated(first, .text))
        cell.show(.file(file))
        try click(0, count: 2)
        try click(0)
        try removeButton(in: origin).performClick(nil)
        #expect(shelf.items.isEmpty)
        controller.cat.undoRemoval()
        try click(0, count: 2)
        try click(0)
        let restored = try itemView(named: "a.txt")
        restored.mouseDown(with: try event(.leftMouseDown, in: restored, count: 2))
        restored.mouseUp(with: try event(.leftMouseUp, in: restored, x: 23, count: 2))
        #expect(opened.isEmpty)
        #expect(shelf.items.map(\.id) == [file.id])
        try click(0)
        try click(0, count: 2)
        #expect(opened == [file.url])
    }

    @Test func draggingOnTheSecondPressOnlyDeliversACopy() throws {
        startEmpty()
        let file = FileReference(url: try files.makeFile("a.txt"))
        shelf.append([.file(file)])
        try click(0)
        let origin = try itemView(named: "a.txt")
        let drag = try controller.drag(origin, count: 2)
        #expect(drag.writers as? [URL] == [file.url])
        #expect(shelf.items.map(\.id) == [file.id] && controller.selectedIDs == [file.id])
        drag.end(.copy)
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, count: 2))
        #expect(shelf.items.isEmpty && controller.selectedIDs.isEmpty)
        #expect(opened.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.url.path))
    }

    @Test func clicksToggleInClickOrderWithAndWithoutCommand() throws {
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 400))
        try click(1)
        try click(0, .command)
        controller.reload()
        #expect(controller.selectedIDs == [second.id, first.id])
        let cell = try controller.cell(0)
        #expect(cell.selectionNumber == 2)
        #expect(try controller.cell(1).selectionNumber == 1)
        cell.isHovered = true
        let badge = try #require(cell.view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "2" })
        #expect(!badge.isHidden)
        #expect(try !badge.frame.intersects(removeButton(in: itemView(named: "first.txt")).frame))
        try click(1, .command)
        #expect(controller.selectedIDs == [first.id])
        #expect(try controller.cell(0).selectionNumber == 1)
        try click(1, .command)
        #expect(controller.selectedIDs == [first.id, second.id])
        try click(0)
        #expect(controller.selectedIDs == [second.id])
        try click(1, .command)
        #expect(controller.selectedIDs.isEmpty)
        #expect(controller.toolsHeight == 0)
    }

    @Test func theButtonSelectsAvailableItemsInShelfOrderAndClearsAnyOrder() throws {
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 500))
        let a = try files.storage.write(Data("a".utf8), named: "a.txt")
        let b = try files.storage.write(Data("b".utf8), named: "b.txt")
        shelf.remove([second.id])
        shelf.append([.generated(a, .text), .generated(b, .text)])
        controller.reload()
        func clickAll() throws { controller.selectAllButton.performClick(nil) }

        try controller.cell(2).onSelect?(b.id, false)
        try clickAll()
        #expect(controller.selectedIDs == [a.id, b.id])
        #expect(try controller.cell(1).selectionNumber == 1)
        #expect(try controller.cell(2).selectionNumber == 2)
        try clickAll()
        #expect(controller.selectedIDs.isEmpty)
        #expect(controller.toolsHeight == 0)

        try controller.cell(2).onSelect?(b.id, false)
        try controller.cell(1).onSelect?(a.id, true)
        try controller.cell(0).onSelect?(first.id, true)
        #expect(controller.selectedIDs == [b.id, a.id, first.id])
        try clickAll()
        #expect(controller.selectedIDs.isEmpty)
    }

    private func selectThirdThenFirst() throws -> (ShelfItem, ShelfItem, ShelfItem) {
        startEmpty()
        window.setContentSize(CGSize(width: ShelfLayout.defaultSize.width, height: 400))
        let a = ShelfItem.file(FileReference(url: try files.makeFile("a.txt", contents: "A")))
        let b = ShelfItem.file(FileReference(url: try files.makeFile("b.txt", contents: "B")))
        let c = ShelfItem.file(FileReference(url: try files.makeFile("c.txt", contents: "C")))
        shelf.append([a, b, c])
        try click(2)
        try click(0, .command)
        try #require(controller.selectedIDs == [c.id, a.id])
        return (a, b, c)
    }

    @Test func dragUsesTheSelectionOnlyWhenStartingOnASelectedCard() throws {
        let (a, b, c) = try selectThirdThenFirst()
        let origin = try itemView(named: a.name)
        let selected = try controller.drag(origin)
        #expect(selected.writers as? [URL] == [c.url, a.url])
        #expect(selected.image.accessibilityDescription == "選択分2件をコピー、c.txt")
        selected.end([])
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(controller.selectedIDs == [c.id, a.id])
        #expect(shelf.items == [a, b, c])
        #expect(opened.isEmpty)

        let all = try controller.drag(#require(controller.dragAllOrigin))
        #expect(all.writers as? [URL] == [a.url, b.url, c.url])
        #expect(all.image.accessibilityDescription == "全3件をコピー、a.txt")
        all.end([])
        let single = try controller.drag(itemView(named: b.name))
        #expect(single.writers as? [URL] == [b.url])
        #expect(single.image.accessibilityDescription == "この1件をコピー、b.txt")
        single.end(.copy)
        #expect(shelf.items == [a, c])
        #expect(controller.selectedIDs == [c.id, a.id])

        try click(0)
        #expect(controller.selectedIDs == [c.id])
        #expect(opened.isEmpty)
        try click(0, count: 2)
        #expect(opened == [a.url])
        // In the order from before the first click.
        #expect(controller.selectedIDs == [c.id, a.id])
        #expect(shelf.items == [a, c])
    }

    @Test func keptItemsCanBeDraggedAgainWithTheirSelection() throws {
        let (a, b, c) = try selectThirdThenFirst()
        controller.cat.keepsItems = true
        let origin = try itemView(named: a.name)
        try controller.drag(origin).end([])
        #expect(shelf.items == [a, b, c] && controller.selectedIDs == [c.id, a.id])
        for destination in ["first", "second"] {
            let folder = try files.storage.directory().appendingPathComponent(destination)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let drag = try controller.drag(origin)
            let urls = try #require(drag.writers as? [URL])
            #expect(urls == [c.url, a.url])
            for url in urls { try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent)) }
            drag.end(.copy)
            #expect(try String(contentsOf: folder.appendingPathComponent("c.txt"), encoding: .utf8) == "C")
            #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "A")
            #expect(shelf.items == [a, b, c] && controller.selectedIDs == [c.id, a.id])
        }

        // The choice at the start of the drag counts.
        let staying = try controller.drag(origin)
        controller.cat.keepsItems = false
        staying.end(.copy)
        #expect(shelf.items == [a, b, c])
        let leaving = try controller.drag(origin)
        controller.cat.keepsItems = true
        leaving.end(.copy)
        #expect(shelf.items == [b])
    }

    @Test func aKeptOriginalReplacedDuringTheDragIsStillReported() throws {
        let (a, b, c) = try selectThirdThenFirst()
        controller.cat.keepsItems = true
        let drag = try controller.drag(itemView(named: b.name))
        try FileManager.default.removeItem(at: b.url)
        try Data("OTHER".utf8).write(to: b.url)
        drag.end(.copy)
        #expect(shelf.items.map(\.id) == [a.id, b.id, c.id])
        #expect(messages.contains { $0.contains("1件は渡せたか未確認です") })
    }

    @Test func draggingAfterReorderingTakesOutJustTheTwoSelectedFiles() throws {
        let (a, b, c) = try selectThirdThenFirst()
        try controller.press("選択順")
        let up = try #require(controller.view.descendants.compactMap { $0 as? NSButton }.first { $0.title == "↑" && $0.tag == 1 })
        up.performClick(nil)

        let drag = try controller.drag(itemView(named: c.name))
        let urls = try #require(drag.writers as? [URL])
        #expect(urls == [a.url, c.url])
        #expect(drag.image.accessibilityDescription == "選択分2件をコピー、a.txt")
        #expect(try urls.map { try String(contentsOf: $0, encoding: .utf8) } == ["A", "C"])
        drag.end(.copy)
        #expect(shelf.items == [b])
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test func selectedDragKeepsItsIDsAcrossRefreshAndCompletion() throws {
        let (a, b, c) = try selectThirdThenFirst()
        let renamed = files.storage.root.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: c.url, to: renamed)
        let reload = shelf.onChange
        shelf.onChange = { [weak shelf, weak controller] in
            shelf?.onChange = reload
            reload?()
            controller?.pickOnly(b.id)
        }

        let drag = try controller.drag(itemView(named: a.name))
        #expect(drag.writers as? [URL] == [renamed, a.url])
        #expect(controller.selectedIDs == [b.id])
        shelf.remove([a.id])
        try FileManager.default.removeItem(at: a.url)
        let replacement = ShelfItem.file(FileReference(url: try files.makeFile(a.name, contents: "NEW")))
        let late = try clipboard.dropText("late", into: shelf, using: reader)
        shelf.append([replacement])
        #expect(drag.image.accessibilityDescription == "選択分2件をコピー、renamed.txt")
        drag.end(.copy)
        #expect(shelf.items == [b, late, replacement])
        #expect(controller.selectedIDs == [b.id])
        #expect(try String(contentsOf: a.url, encoding: .utf8) == "NEW")
        #expect(try String(contentsOf: renamed, encoding: .utf8) == "C")
    }

    @Test(arguments: [false, true])
    func draggingAMissingSelectedCardOnlyOffersAvailableSelection(allMissing: Bool) throws {
        let (a, b, c) = try selectThirdThenFirst()
        try FileManager.default.removeItem(at: a.url)
        _ = try files.makeFile(a.name, contents: "NEW")
        let origin = try itemView(named: a.name)
        if allMissing {
            try FileManager.default.removeItem(at: c.url)
            controller.dragSession.startDragging = { _, _, _, _ in Issue.record("No selected file is available") }
            origin.mouseDown(with: try event(.leftMouseDown, in: origin))
            origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 24))
            #expect(shelf.items.map(\.id) == [a.id, b.id, c.id])
            #expect(controller.selectedIDs == [c.id, a.id])
        } else {
            let drag = try controller.drag(origin)
            #expect(drag.writers as? [URL] == [c.url])
            #expect(drag.image.accessibilityDescription == "選択分1件をコピー、c.txt")
            drag.end(.copy)
            #expect(shelf.items.map(\.id) == [a.id, b.id])
            #expect(controller.selectedIDs == [a.id])
        }
    }

    @Test func dragPreviewSkipsTheMissingLeaderAndStaysFixedWhenMoreItemsArrive() throws {
        let (a, b, c) = try selectThirdThenFirst()
        try FileManager.default.removeItem(at: c.url)
        let selected = try controller.drag(itemView(named: a.name))
        #expect(selected.writers as? [URL] == [a.url])
        #expect(selected.image.accessibilityDescription == "選択分1件をコピー、a.txt")
        #expect(try controller.cell(2).view.accessibilityHelp()
                == ItemProblem.missing.advice + " ドラッグで選択分1件をコピー")
        selected.end([])
        let all = try #require(controller.dragAllOrigin)
        let drag = try controller.drag(all)
        let late = try clipboard.dropText("late", into: shelf, using: reader)
        #expect(all.accessibilityLabel() == "ドラッグで渡せる全3件をコピー")
        #expect(drag.writers as? [URL] == [a.url, b.url])
        #expect(drag.image.accessibilityDescription == "全2件をコピー、a.txt")
        drag.end(.copy)
        #expect(shelf.items.map(\.id) == [c.id, late.id])
    }

    @Test func dragAllExcludesAnArrivalDuringTheFileRefresh() throws {
        let (a, b, c) = try selectThirdThenFirst()
        try FileManager.default.removeItem(at: a.url)
        let late = ShelfItem.file(FileReference(url: try files.makeFile("late.txt")))
        let reload = shelf.onChange
        shelf.onChange = { [weak shelf] in
            shelf?.onChange = reload
            shelf?.append([late])
        }
        let drag = try controller.drag(#require(controller.dragAllOrigin))
        #expect(drag.writers as? [URL] == [b.url, c.url])
        #expect(drag.image.accessibilityDescription == "全2件をコピー、b.txt")
        drag.end(.copy)
        #expect(shelf.items.map(\.id) == [a.id, late.id])
    }

    @Test func draggingOrOpeningAMenuCancelsTheClick() throws {
        let origin = try itemView(named: "first.txt")
        var drags = 0
        origin.onDragOut = { _ in drags += 1 }
        let drag = try event(.leftMouseDragged, in: origin, x: 23)
        origin.mouseDragged(with: drag)
        #expect(drags == 0)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        origin.mouseDragged(with: drag)
        origin.mouseDragged(with: drag)
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(drags == 1)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        _ = origin.menu(for: try event(.rightMouseDown, in: origin))
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test(arguments: [true, false])
    func reuseOrAnIDChangeDiscardsThePress(reuse: Bool) throws {
        let cell = try controller.cell(0)
        let origin = try itemView(named: "first.txt")
        var drags = 0
        cell.onDragOut = { _, _ in drags += 1 }
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        if reuse { cell.prepareForReuse() } else { cell.show(.generated(second, .text)) }
        origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 24))
        #expect(drags == 0)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin))
        if reuse { cell.prepareForReuse() } else { cell.show(.generated(first, .text)) }
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(controller.selectedIDs.isEmpty)
    }

    @Test func removeButtonTakesOnlyItsItemOff() throws {
        try removeButton(in: itemView(named: "second.txt")).performClick(nil)
        #expect(shelf.items.map(\.id) == [first.id] && controller.cat.undoCount == 1)
        controller.cat.undoRemoval()
        #expect(shelf.items.map(\.id) == [first.id, second.id])
    }

    @Test func removeButtonGetsClicksOnlyWhileShown() throws {
        let itemView = try itemView(named: "first.txt")
        let button = try removeButton(in: itemView)
        let center = itemView.convert(NSPoint(x: button.frame.midX, y: button.frame.midY), to: itemView.superview)
        #expect(button.isHidden)
        #expect(itemView.hitTest(center) === itemView)

        button.isHidden = false
        #expect(itemView.hitTest(center) === button)
        // Elsewhere on the item a press still starts a drag.
        let label = itemView.convert(NSPoint(x: itemView.bounds.midX, y: 10), to: itemView.superview)
        #expect(itemView.hitTest(label) === itemView)
    }

    @Test(arguments: [false, true], [false, true])
    func dragFollowsTheOriginalIfItMovesAgainDuringReload(bulk: Bool, delete: Bool) throws {
        startEmpty()
        let original = FileReference(url: try files.makeFile("a.txt", contents: "ORIGINAL"))
        let other = FileReference(url: try files.makeFile("kept.txt", contents: "KEPT"))
        shelf.append([.file(original), .file(other)])
        let origin = if bulk { try #require(controller.dragAllOrigin) } else { try itemView(named: "a.txt") }
        let second = files.storage.root.appendingPathComponent("b.txt")
        let third = files.storage.root.appendingPathComponent("c.txt")
        try FileManager.default.moveItem(at: original.url, to: second)
        let reload = shelf.onChange
        shelf.onChange = { [weak shelf] in
            shelf?.onChange = reload
            reload?()
            do {
                if delete {
                    try FileManager.default.removeItem(at: second)
                } else {
                    try FileManager.default.moveItem(at: second, to: third)
                }
                try Data("OTHER".utf8).write(to: second)
            } catch {
                Issue.record(error)
            }
        }

        if delete && !bulk {
            controller.dragSession.startDragging = { _, _, _, _ in Issue.record("The original was deleted") }
            origin.mouseDown(with: try event(.leftMouseDown, in: origin))
            origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: 24))
        } else {
            let drag = try controller.drag(origin)
            let urls = try #require(drag.writers as? [URL])
            let contents = try urls.map { try String(contentsOf: $0, encoding: .utf8) }
            #expect(contents == (delete ? [] : ["ORIGINAL"]) + (bulk ? ["KEPT"] : []))
            drag.end(.copy)
        }
        #expect(shelf.items.map(\.id) == (delete ? [original.id] : []) + (bulk ? [] : [other.id]))
        #expect(try String(contentsOf: second, encoding: .utf8) == "OTHER")
    }

    @Test(arguments: [false, true])
    func anOriginalReplacedDuringTheDragStaysOnTheShelf(bulk: Bool) throws {
        startEmpty()
        let original = FileReference(url: try files.makeFile("a.txt", contents: "ORIGINAL"))
        let other = FileReference(url: try files.makeFile("kept.txt", contents: "KEPT"))
        shelf.append([.file(original), .file(other)])
        let origin = if bulk { try #require(controller.dragAllOrigin) } else { try itemView(named: "a.txt") }
        let drag = try controller.drag(origin)
        try #require(clipboard.board.clearContents() != 0 && clipboard.board.writeObjects(drag.writers as! [NSURL]))
        try FileManager.default.removeItem(at: original.url)
        _ = try files.makeFile("a.txt", contents: "OTHER")

        let received = try #require(clipboard.board.readObjects(forClasses: [NSURL.self]) as? [NSURL])
        let contents = try received.compactMap(\.filePathURL).map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(contents == (bulk ? ["KEPT"] : []))
        drag.end(.copy)
        #expect(shelf.items.map(\.id) == (bulk ? [original.id] : [original.id, other.id]))
        #expect(messages.contains("1件は渡せたか未確認です。渡し先の内容を確かめてから、もう一度ドラッグしてください"))
        #expect(shelf.items.map(\.problem) == (bulk ? [.unverified] : [.unverified, nil]))
    }

    @Test(arguments: [ItemProblem.trashed, .disconnected, .unanswered, .unverified, .missing, .unreadable, .temporaryMissing])
    func aProblemFitsTheSmallestCardAndIsReadOutWithItsAdvice(problem: ItemProblem) throws {
        startEmpty()
        controller.shelfLayout = ShelfLayout(columns: 2, cardSize: .tiny)
        let reference = FileReference(url: try files.makeFile("資料.txt"))
        shelf.append([.file(reference)])
        let cell = try controller.cell(0)
        cell.show(.file(reference.with(problem)))
        cell.selectionNumber = nil
        let status = try #require(cell.view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == problem.title })
        #expect(!status.isHidden)
        #expect(status.intrinsicContentSize.width <= status.frame.width)
        #expect(cell.view.accessibilityLabel() == "資料.txt\n原本（\(problem.title)）")
        #expect(cell.view.toolTip?.hasSuffix(problem.advice) == true)
        for button in cell.view.subviews.compactMap({ $0 as? NSButton }) where button.accessibilityLabel()?.contains("選択") == true {
            #expect(button.isHidden)
        }

        for layout in [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout()] {
            let item = ShelfItem.file(reference.with(problem))
            let pane = ToolPane()
            pane.show(ShelfSelection([item.id], in: [item], showsOrder: false), settings: ToolSettings(), layout: layout)
            pane.widthAnchor.constraint(equalToConstant: layout.size.width).isActive = true
            pane.setFrameSize(NSSize(width: layout.size.width, height: pane.fittingSize.height))
            pane.layoutSubtreeIfNeeded()
            let advice = try #require(pane.descendants.compactMap { $0 as? NSTextField }.first { $0.stringValue == problem.advice })
            #expect(pane.bounds.contains(advice.convert(advice.bounds, to: pane)))
            let needed = advice.attributedStringValue.boundingRect(
                with: NSSize(width: advice.frame.width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin)
            #expect(advice.frame.height >= floor(needed.height))
        }
    }

    @Test(arguments: [false, true])
    func dropCountsOnlyAvailableOriginalsUntilRestored(inTrash: Bool) throws {
        startEmpty()
        let other = try files.makeFile("other.txt")
        let file = try files.makeFile("original.txt", contents: "ORIGINAL")
        let trash = files.storage.root.appendingPathComponent(".Trash", isDirectory: true)
        let dropped = inTrash ? trash.appendingPathComponent("original.txt") : file
        if inTrash {
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: file, to: dropped)
        } else {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        }
        try #require(clipboard.board.writeObjects([other as NSURL, dropped as NSURL]))
        let accepted = reader.read(clipboard.board) { [shelf] in shelf.append($0) }
        try #require(accepted)
        let all = try #require(controller.dragAllOrigin)
        #expect(all.accessibilityLabel() == "ドラッグで渡せる全1件をコピー")
        let title = inTrash ? "ゴミ箱の中" : "読み取れません"
        #expect(messages.contains(title))
        try controller.press("全選択")
        let available = try #require(shelf.items.first)
        #expect(controller.selectedIDs == [available.id])

        if inTrash {
            try FileManager.default.moveItem(at: dropped, to: file)
        } else {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        shelf.refreshFiles()
        #expect(!messages.contains(title))
        #expect(all.accessibilityLabel() == "ドラッグで渡せる全2件をコピー")
        let drag = try controller.drag(all)
        #expect(drag.writers as? [URL] == [other, file])
        drag.end([])
        all.mouseUp(with: try event(.leftMouseUp, in: all, x: all.bounds.midX, y: all.bounds.midY))
        #expect(controller.selectedIDs == [available.id])
    }

    @Test func quickLookFromAnOldMenuFollowsRenamesAndRejectsAReplacement() throws {
        startEmpty()
        let file = FileReference(url: try files.makeFile("before.txt"))
        shelf.append([.file(file)])
        window.orderFrontRegardless()
        let menu = try #require(try itemView(named: "before.txt").onMenu?())
        let preview = try #require(menu.item(withTitle: "クイックルック"))
        let moved = files.storage.root.appendingPathComponent("after.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        _ = try files.makeFile("before.txt", contents: "OTHER")
        menu.performActionForItem(at: menu.index(of: preview))
        let panel = try #require(controller.quickLookPanel)
        #expect(panel.item.url == moved)
        panel.performClose(nil)
        #expect(controller.quickLookPanel == nil)
        try FileManager.default.removeItem(at: moved)
        _ = try files.makeFile("after.txt", contents: "OTHER")
        menu.performActionForItem(at: menu.index(of: preview))
        #expect(controller.quickLookPanel == nil)
        #expect(controller.selectedIDs.isEmpty && opened.isEmpty)
        #expect(clipboard.metadataReads == 0)
    }

    @Test func openInTheMenuFollowsRenamesAndLeavesTheSelection() throws {
        startEmpty()
        let file = FileReference(url: try files.makeFile("before.txt"))
        let other = FileReference(url: try files.makeFile("other.txt"))
        let received = try files.storage.write(Data("x".utf8), named: "received.txt")
        shelf.append([.file(file), .file(other), .generated(received, .promise)])
        try controller.cell(1).onSelect?(other.id, true)
        let menu = try #require(try itemView(named: "before.txt").onMenu?())
        #expect(menu.items.prefix(3).map(\.title) == ["開く", "クイックルック", "Finder に表示"])
        let moved = files.storage.root.appendingPathComponent("after.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        _ = try files.makeFile("before.txt", contents: "OTHER")
        menu.performActionForItem(at: 0)
        #expect(opened == [moved] && controller.selectedIDs == [other.id])
        try FileManager.default.removeItem(at: moved)
        _ = try files.makeFile("after.txt", contents: "OTHER")
        menu.performActionForItem(at: 0)
        #expect(opened == [moved])
        #expect(controller.menu(for: received.id)?.item(withTitle: "開く") == nil)
    }

    @Test func theOpenButtonNamesTheApp() {
        #expect(ShelfQuickLookPanel.openTitle(for: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")) == "Finder で開く")
        #expect(ShelfQuickLookPanel.openTitle(for: nil) == "開く")
    }

    @Test func quickLookGestureCancelsThePressAndReuseClearsTheAction() throws {
        startEmpty()
        let file = FileReference(url: try files.makeFile("sample.txt"))
        shelf.append([.file(file)])
        let cell = try controller.cell(0)
        let origin = try itemView(named: "sample.txt")
        var requests: [ShelfItem.ID] = []
        cell.onQuickLook = { requests.append($0) }
        let down = try event(.leftMouseDown, in: origin)
        origin.mouseDown(with: down)
        origin.quickLook(with: down)
        origin.mouseUp(with: try event(.leftMouseUp, in: origin))
        #expect(requests == [file.id])
        #expect(controller.selectedIDs.isEmpty)
        cell.prepareForReuse()
        #expect(origin.onQuickLook == nil)
        cell.show(.generated(first, .text))
        #expect(origin.onQuickLook == nil)
        #expect(!origin.subviews.contains { $0.toolTip == "クイックルック" })
    }

    @Test func finderAndQuickLookAreDisabledWhenAnotherFileReplacesTheOriginal() throws {
        let original = try files.makeFile("report.txt", contents: "ORIGINAL")
        shelf.append([.file(FileReference(url: original))])
        controller.reload()
        let view = try itemView(named: "report.txt")
        try FileManager.default.removeItem(at: original)
        try Data("OTHER".utf8).write(to: original)

        let menu = try #require(view.onMenu?())
        let reveal = try #require(menu.item(withTitle: "Finder に表示"))
        #expect(!reveal.isEnabled)
        let preview = try #require(menu.item(withTitle: "クイックルック"))
        #expect(!preview.isEnabled)
        #expect(menu.item(withTitle: "開く")?.isEnabled == false)
    }

    @Test func oldMenuLeavesANewItemAtTheSamePathOnTheShelf() throws {
        startEmpty()
        let old = try clipboard.dropText("Note\nfirst", into: shelf, using: reader)
        let menu = try #require(try itemView(named: "Note.txt").onMenu?())
        let remove = try #require(menu.item(withTitle: "シェルフから外す"))
        try FileManager.default.moveItem(at: old.url, to: files.storage.root.appendingPathComponent("moved.txt"))
        let new = try clipboard.dropText("Note\nsecond", into: shelf, using: reader)
        #expect(old.url == new.url)

        menu.performActionForItem(at: menu.index(of: remove))
        #expect(shelf.items == [new])
        menu.performActionForItem(at: menu.index(of: remove))
        #expect(shelf.items == [new])
    }

    @Test func itemMenuEmptiesTheShelf() throws {
        let menu = try #require(try itemView(named: "first.txt").onMenu?())
        #expect(menu.items.map(\.title) == ["Finder に表示", "シェルフから外す", "", "渡しても残す", "シェルフを空にする"])
        let clear = try #require(menu.items.last)
        #expect(clear.isEnabled)
        menu.performActionForItem(at: menu.index(of: clear))
        #expect(shelf.items.isEmpty && controller.cat.undoCount == 2)
    }

    @Test func shelfMenuEmptiesTheShelfWhenItHoldsItems() throws {
        let menu = try #require(controller.view.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items.map(\.title) == ["渡しても残す", "シェルフを空にする"])
        #expect(menu.items[1].isEnabled)
        menu.performActionForItem(at: 1)
        #expect(shelf.items.isEmpty && controller.cat.undoCount == 2)

        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(!menu.items[1].isEnabled)
        // What comes next can be meant for several places as well.
        #expect(menu.items[0].isEnabled)
    }

    /// A small shelf has no room for the button, so the menu and the pin on the cat do its work.
    @Test(arguments: [2, 4])
    func keepingCanBeTurnedOnAndSeenInEverySize(columns: Int) throws {
        controller.shelfLayout = ShelfLayout(columns: columns)
        controller.view.layoutSubtreeIfNeeded()
        let button = controller.keepButton
        #expect(button.isHidden == (columns == 2))
        shelf.append([.file(FileReference(url: try files.makeFile("a.txt")))])
        controller.reload()
        for isOn in [true, false] {
            if columns == 2 {
                let menu = try #require(controller.view.menu)
                menu.delegate?.menuNeedsUpdate?(menu)
                #expect(menu.items[0].state == (isOn ? .off : .on))
                menu.performActionForItem(at: 0)
            } else {
                button.performClick(nil)
            }
            #expect(controller.cat.keepsItems == isOn && button.isOn == isOn)
            #expect(button.accessibilityValue() as? Int == (isOn ? 1 : 0))
            #expect(controller.pocket.papers.toolTip?.contains("残ります") == isOn)
            #expect(controller.pocket.keepsItems == isOn)
        }
    }
}

@MainActor
func event(
    _ type: NSEvent.EventType, in view: NSView, x: CGFloat = 20, y: CGFloat = 20, flags: NSEvent.ModifierFlags = [],
    count: Int = 1
) throws -> NSEvent {
    let window = try #require(view.window)
    let point = view.convert(NSPoint(x: x, y: y), to: nil)
    return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: count, pressure: 1))
}

extension NSView {
    var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) }
}

extension ShelfViewController {
    func makeTestWindow(height: CGFloat = ShelfLayout.defaultSize.height) -> NSWindow {
        let size = NSSize(width: ShelfLayout.defaultSize.width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = self
        window.setContentSize(size)
        view.layoutSubtreeIfNeeded()
        return window
    }

    var textPreview: NSTextView? {
        view.descendants.compactMap { $0 as? NSTextView }.first
    }

    var dragAllOrigin: ShelfDragOriginView? {
        // Only the controller of the shelf gives the cat its window.
        if pocket.window == nil { view.window?.addChildWindow(PocketPanel(pocket), ordered: .above) }
        return pocket.papers
    }

    var htmlOrigin: ShelfDragOriginView? {
        resultOrigin(named: "index.html")
    }

    func resultOrigin(named name: String) -> ShelfDragOriginView? {
        view.descendants.compactMap { $0 as? ShelfDragOriginView }.first {
            $0.accessibilityLabel() == "\(name) をドラッグしてコピー"
        }
    }

    func drag(_ origin: ShelfDragOriginView, count: Int = 1) throws
        -> (writers: [Any], image: NSImage, source: ShelfDragSource, end: (NSDragOperation) -> Void) {
        var started: ([NSDraggingItem], ShelfDragSource)?
        let start = dragSession.startDragging
        defer { dragSession.startDragging = start }
        dragSession.startDragging = { _, items, _, source in
            #expect(started == nil)
            started = (items, source)
        }
        let center = NSPoint(x: origin.bounds.midX, y: origin.bounds.midY)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin, x: center.x, y: center.y, count: count))
        origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: center.x + 4, y: center.y, count: count))
        let (items, source) = try #require(started)
        #expect(source.operationMask(for: .outsideApplication) == .copy)
        // Only another cat takes items inside the app, and nothing takes the result of a tool.
        #expect(source.operationMask(for: .withinApplication) == (source.ids.isEmpty ? [] : .private))
        let image = try #require(items.first?.imageComponents?.first?.contents as? NSImage)
        #expect(items.dropFirst().flatMap { $0.imageComponents ?? [] }.allSatisfy { $0.contents == nil })
        #expect(image.accessibilityDescription == source.announcement)
        #expect(image.tiffRepresentation != nil)
        return (items.map(\.item), image, source, source.end)
    }

    func dragResult(named name: String = "index.html") throws -> (provider: NSFilePromiseProvider, end: (NSDragOperation) -> Void) {
        let origin = try #require(resultOrigin(named: name))
        let (writers, _, source, end) = try drag(origin)
        try #require(writers.count == 1 && source.ids.isEmpty)
        let provider = try #require(writers.first as? NSFilePromiseProvider)
        let delegate = try #require(provider.delegate)
        #expect(delegate.filePromiseProvider(provider, fileNameForType: provider.fileType) == name)
        return (provider, end)
    }

    func cell(_ index: Int) throws -> ShelfItemView {
        view.layoutSubtreeIfNeeded()
        let grid = try #require(view.descendants.compactMap { $0 as? NSCollectionView }.first)
        return try #require(grid.item(at: IndexPath(item: index, section: 0)) as? ShelfItemView)
    }

    /// Leaves out what is selected, and clicks the card of `id`.
    func pickOnly(_ id: ShelfItem.ID) {
        for other in selectedIDs where other != id { select(other, command: true) }
        if !selectedIDs.contains(id) { select(id, command: false) }
    }

    func button(_ title: String) -> NSButton? {
        view.descendants.compactMap { $0 as? NSButton }.first { $0.title == title }
    }

    func press(_ title: String) throws {
        let button = try #require(button(title))
        button.performClick(nil)
        view.layoutSubtreeIfNeeded()
    }
}
