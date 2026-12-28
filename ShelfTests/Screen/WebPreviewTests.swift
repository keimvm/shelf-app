import AppKit
import Carbon.HIToolbox
import QuickLookUI
import Testing
import WebKit
@testable import Shelf

@MainActor
final class WebPreviewTests: ShelfControllerFixture {
    private func loaded(_ panel: ShelfQuickLookPanel) async throws -> WKWebView {
        let preview = try #require(panel.contentView as? WebPreview)
        try await waitUntil { preview.webView?.isHidden == false || !preview.texts.contains("読み込み中…") }
        let web = try #require(preview.webView, "\(preview.texts)")
        #expect(!web.isHidden && web.bounds.width > 200 && web.bounds.height > 120)
        return web
    }

    private func evaluate(_ expression: String, in web: WKWebView) async throws -> String {
        let result = try await web.evaluateJavaScript(expression, contentWorld: .defaultClient)
        return try #require(result as? String)
    }

    @Test func htmlUsesLocalStylesAndImagesButCannotRunCodeOrReplaceThePage() async throws {
        _ = try files.makeFile("note.css", contents: "h1 { color: rgb(10, 20, 30) }")
        _ = try files.makeFile("empty.css", contents: "")
        _ = try files.makeFile("image.svg", contents: #"<svg xmlns="http://www.w3.org/2000/svg" width="123" height="80"/>"#)
        let file = try addFile("日本語 #1.HTML", contents: """
            <!doctype html><link rel="stylesheet" href="note.css?x=1">
            <link rel="stylesheet" href="empty.css">
            <h1>日本語の本文</h1><img src="image.svg">
            <img src="data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20width='45'%20height='60'/%3E">
            <a href="https://example.invalid/">link</a>
            <details><summary>補足</summary>詳細の本文</details>
            <script>document.body.textContent = "script ran"</script>
            <meta http-equiv="refresh" content="0;url=data:text/html,another">
            """)
        controller.unfold(near: point)
        var opened: [URL] = []
        content.openLink = { opened.append($0); $1(true) }
        content.toggleQuickLook(file.id)
        let panel = try #require(content.quickLookPanel)
        let web = try await loaded(panel)
        #expect(try await evaluate("document.querySelector('h1').textContent", in: web) == "日本語の本文")
        #expect(try await evaluate("getComputedStyle(document.querySelector('h1')).color", in: web) == "rgb(10, 20, 30)")
        #expect(try await evaluate("String(document.styleSheets.length)", in: web) == "2")
        #expect(panel.contentView?.texts.contains(where: { $0.contains("一部の画像") }) == false)
        #expect(try await evaluate("String(document.images[0].naturalWidth)", in: web) == "123")
        #expect(try await evaluate("String(document.images[1].naturalWidth)", in: web) == "45")
        #expect(try await evaluate("document.querySelector('a').click(); 'done'", in: web) == "done")
        #expect(try await evaluate("document.querySelector('summary').click(); String(document.querySelector('details').open)",
                                   in: web) == "true")
        #expect(opened.isEmpty && content.quickLookPanel === panel)
        #expect(web.url?.scheme == WebPreviewFile.scheme && !web.configuration.websiteDataStore.isPersistent)
        #expect(!web.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(web.registeredDraggedTypes.isEmpty && !web.acceptsFirstResponder)
        let drag = TestDrag(clipboard.board)
        #expect(web.draggingEntered(drag).isEmpty && web.draggingUpdated(drag).isEmpty)
        #expect(!web.prepareForDragOperation(drag) && !web.performDragOperation(drag) && drag.pasteboardUses == 0)
        #expect(panel.contentView?.button("フォルダを許可…")?.isHidden == true)
        #expect(!panel.isKeyWindow && content.view.window?.isKeyWindow == true)
        #expect(!panel.openButton.isHidden)
    }

    @Test func xhtmlAndOldJapaneseDocumentsKeepTheirCharacters() async throws {
        let xhtml = try addFile("Page.xhtml", contents: """
            <html xmlns="http://www.w3.org/1999/xhtml"><body>本日の予定</body></html>
            """)
        let old = try addFile("Mail.htm", contents: "<meta charset=iso-2022-jp><p>\u{1B}$BF|K\\8l\u{1B}(B</p>")
        controller.unfold(near: point)
        content.toggleQuickLook(xhtml.id)
        let panel = try #require(content.quickLookPanel)
        let web = try await loaded(panel)
        #expect(try await evaluate("document.contentType", in: web) == "application/xhtml+xml")
        #expect(try await evaluate("document.body.textContent", in: web) == "本日の予定")
        content.toggleQuickLook(old.id)
        let mail = try await loaded(panel)
        #expect(try await evaluate("document.body.innerText", in: mail) == "日本語")
        // EUC-JP "息" is C2 A9, which is also "©" in UTF-8.
        let ambiguous = try addFile("Old.html", contents: "<meta charset=euc-jp><p>©</p>")
        content.toggleQuickLook(ambiguous.id)
        let legacy = try await loaded(panel)
        #expect(try await evaluate("document.body.innerText", in: legacy) == "息")
    }

    @Test func receivedHTMLLoadsAFontRelativeToItsStylesheet() async throws {
        let html = "<link rel='stylesheet' href='assets/style.css'><p>Report</p>"
        let file = try files.storage.write(Data(html.utf8), named: "received.html")
        let assets = file.url.deletingLastPathComponent().appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)
        let css = "@font-face { font-family: Report; src: url('type.ttf') } p { font-family: Report }"
        try Data(css.utf8).write(to: assets.appendingPathComponent("style.css"))
        // Use an installed system font so this fixture need not ship any font files.
        let font = CTFontCreateWithName("Geneva" as CFString, 12, nil)
        let url = try #require(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)
        try FileManager.default.copyItem(at: url, to: assets.appendingPathComponent("type.ttf"))
        shelf.append([.generated(file, .promise)])
        controller.unfold(near: point)
        content.toggleQuickLook(file.id)
        let panel = try #require(content.quickLookPanel)
        let web = try await loaded(panel)
        let status = try await web.callAsyncJavaScript(
            "await document.fonts.ready; return Array.from(document.fonts, font => font.status).join();",
            arguments: [:], in: nil, contentWorld: .defaultClient)
        #expect(status as? String == "loaded")
        #expect(panel.openButton.isHidden && (panel.contentView as? WebPreview)?.allow.isHidden == true)
    }

    @Test func linksCannotDismissAnUnrelatedPreviewAndAnOpenFailureIsVisible() async throws {
        let file = try addFile("Page.html", contents: "<p>1</p>")
        let other = try addFile("Other.html", contents: "<p>2</p>")
        controller.unfold(near: point)
        content.toggleQuickLook(file.id)
        let panel = try #require(content.quickLookPanel)
        let first = try #require(panel.contentView as? WebPreview)
        let link = try #require(URL(string: "https://example.invalid/page"))
        var answer: (@MainActor (Bool) -> Void)?
        var calls = 0
        content.openLink = { url, finish in
            #expect(url == link)
            calls += 1
            answer = finish
        }
        first.follow(nil)
        #expect(calls == 0 && first.texts.contains(where: { $0.contains("リンクを開けません") }))
        first.follow(link)
        first.follow(link)
        #expect(calls == 1)
        let failed = try #require(answer)
        failed(false)
        #expect(first.texts.contains(where: { $0.contains("リンクを開けません") }))
        answer = nil
        first.follow(link)
        #expect(calls == 2)
        let opened = try #require(answer)
        content.toggleQuickLook(other.id)
        opened(true)
        #expect(panel.isVisible && panel.item.id == other.id && first.onLink == nil)
        let second = try #require(panel.contentView as? WebPreview)
        content.openLink = { _, finish in finish(true) }
        second.follow(link)
        #expect(content.quickLookPanel == nil && content.view.window?.isKeyWindow == false)
    }

    @Test func browserLinksPreserveEscapesAndStillValidateTheHostAndScheme() {
        let href = "https://example.invalid/q[0]?ids[]=a%20b|c#details"
        #expect(WebPreviewSource.browserLink(href)?.absoluteString ==
                "https://example.invalid/q%5B0%5D?ids%5B%5D=a%20b%7Cc#details")
        let percent = "https://example.invalid/50%off?q=100%&x=%u3042&old=%83A"
        #expect(WebPreviewSource.browserLink(percent)?.absoluteString ==
                "https://example.invalid/50%25off?q=100%25&x=%25u3042&old=%83A")
        for unsafe in ["https://bad%2Fhost/a[]", "https://example.invalid:66000/?a[]",
                       "file:///tmp/page.html", "javascript:alert(0)", "example.invalid/page"] {
            #expect(WebPreviewSource.browserLink(unsafe) == nil)
        }
    }

    @Test func theReaderCanStopWaitingForImagesAndStillShowTheBody() async throws {
        let file = try addFile("Page.html", contents: "<p>読める本文</p><img src='slow.svg'>")
        _ = try files.makeFile("slow.svg", contents: #"<svg xmlns="http://www.w3.org/2000/svg" width="123" height="80"/>"#)
        controller.unfold(near: point)
        content.toggleQuickLook(file.id)
        let panel = try #require(content.quickLookPanel)
        let page = try #require(WebPreviewFile(panel.item))
        (panel.contentView as? WebPreview)?.stop()
        let slow = WebPreview(frame: panel.contentView!.bounds, page: page, folders: [], clock: time.clock)
        panel.contentView = slow
        time.advance(by: 4)
        let web = try await loaded(panel)
        time.advance(by: 5)
        #expect(try await evaluate("document.querySelector('p').innerText", in: web) == "読める本文")
        #expect(try await evaluate("String(document.images[0].naturalWidth)", in: web) == "0")
        #expect(slow.texts.contains(where: { $0.contains("一部の画像") && $0.contains("JavaScript") }))
        #expect(slow.allow.isHidden && slow.webView === web)
    }

    @Test func cancellationAndResourceDeadlineNeverReplyTwice() async throws {
        let file = try addFile("Page.html", contents: "<p>本文</p>")
        let page = try #require(WebPreviewFile(.file(file)))
        let source = WebPreviewSource(page: page, folders: [])
        let web = WKWebView()
        let main = ResourceRequest(page.url)
        let slow = ResourceRequest(page.url.deletingLastPathComponent().appendingPathComponent("image.png"))
        let cancelled = ResourceRequest(page.url.deletingLastPathComponent().appendingPathComponent("site.css"))
        source.webView(web, start: main)
        source.webView(web, start: slow)
        source.webView(web, start: cancelled)
        source.webView(web, stop: cancelled)
        source.expireResources()
        try await waitUntil { main.events.last == "finish" }
        source.stop()
        await drainMainQueue()
        #expect(main.events == ["response", "data", "finish"])
        #expect(slow.events == ["failure"])
        #expect(cancelled.events.isEmpty)
    }

    @Test func arrowsSwitchBetweenQuickLookAndReceivedSVGWithoutChangingSelection() async throws {
        let file = try addFile("Note.txt")
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="3000" height="2000"><circle r="1000"/></svg>"#
        let received = try files.storage.write(Data(svg.utf8), named: "image.svg")
        shelf.append([.generated(received, .promise)])
        controller.unfold(near: point)
        content.select(file.id, command: false)
        try press(kVK_Space)
        let panel = try #require(content.quickLookPanel)
        let quickLook = try #require(panel.contentView as? QLPreviewView)
        try press(kVK_RightArrow)
        let web = try await loaded(panel)
        #expect(quickLook.previewItem == nil && panel.openButton.isHidden)
        #expect(try await evaluate("document.documentElement.getAttribute('viewBox')", in: web) == "0 0 3000 2000")
        #expect(try await evaluate("String(document.documentElement.getBoundingClientRect().width <= innerWidth)", in: web) == "true")
        try press(kVK_LeftArrow)
        #expect(panel.contentView === quickLook && quickLook.previewItem?.previewItemURL == file.url)
        #expect(web.superview == nil && web.navigationDelegate == nil)
        try press(kVK_RightArrow)
        try press(kVK_Escape)
        await drainMainQueue()
        #expect(content.quickLookPanel == nil && !panel.isVisible && content.selectedIDs == [file.id])
    }

    @Test func timeoutDoesNotReviveThePageAndLargeFilesExplainHowToOpenThem() async throws {
        let file = try addFile("large.htm")
        let handle = try FileHandle(forWritingTo: file.url)
        try handle.truncate(atOffset: UInt64(WebPreviewFile.fileLimit + 1))
        try handle.close()
        controller.unfold(near: point)
        content.toggleQuickLook(file.id)
        let panel = try #require(content.quickLookPanel)
        let preview = try #require(panel.contentView as? WebPreview)
        try await waitUntil { preview.texts.contains(where: { $0.contains("24 MiB") }) }
        #expect(preview.webView == nil && preview.texts.contains(where: { $0.contains("原本") }))
        let page = try #require(WebPreviewFile(panel.item))
        let slow = WebPreview(frame: panel.contentView!.bounds, page: page, folders: [], clock: time.clock)
        time.advance(by: 10)
        await drainMainQueue()
        #expect(slow.webView == nil && slow.texts.contains(where: { $0.contains("中止") }))
    }
}

private final class ResourceRequest: NSObject, WKURLSchemeTask {
    let request: URLRequest
    var events: [String] = []

    init(_ url: URL) { request = URLRequest(url: url) }
    func didReceive(_ response: URLResponse) { events.append("response") }
    func didReceive(_ data: Data) { events.append("data") }
    func didFinish() { events.append("finish") }
    func didFailWithError(_ error: any Error) { events.append("failure") }
}
