import AppKit
import PDFKit
import Testing
@testable import Shelf

@MainActor
final class HTMLPDFTests: ShelfControllerFixture {
    @Test func scriptsRunOnlyForTheExplicitConversionIncludingDelayedTextAndCanvas() async throws {
        // The canvas is drawn in software. The virtual GPU of CI leaves an accelerated one blank in a PDF.
        let html = """
            <!doctype html><html lang="ja"><meta charset="utf-8">
            <h1>Static</h1><canvas id="graph" width="660" height="740"></canvas>
            <script>
            document.querySelector("h1").textContent = "Loading";
            window.addEventListener("load", () => setTimeout(() => {
                requestAnimationFrame(() => {
                    const context = document.getElementById("graph").getContext("2d", { willReadFrequently: true });
                    context.fillStyle = "#00ff00";
                    context.fillRect(0, 0, 660, 740);
                    document.querySelector("h1").textContent = titleForPDF();
                });
            }, 180));
            </script>
            <script src="label.js"></script><script type="module" src="chart.mjs"></script>
            """
        let file = try addFile("Chart.html", contents: html)
        _ = try files.makeFile("label.js", contents: "function titleForPDF() { return 'Report ' + window.total; }")
        _ = try files.makeFile("chart.mjs", contents: "window.total = 20 + 22;")
        controller.toolSettings.showsScriptedPDFButton = true
        controller.unfold(near: point)
        content.pickOnly(file.id)
        let action = "JavaScript を実行して PDF にする"
        #expect(content.tools.buttons.map(\.title) == ["選択解除", "テキストにする", "PDF にする", "ZIP にまとめる", action])
        for (button, heading) in [(action, "Report 42"), ("PDF にする", "Static")] {
            try content.press(button)
            await controller.current.workbench.task?.value
            content.view.layoutSubtreeIfNeeded()
            try #require(content.tools.pageStrip != nil, "\(content.view.texts)")
            #expect(!content.view.texts.contains { $0.contains("実行できませんでした") })
            let result = try content.dragResult(named: "Chart.pdf")
            result.end(.copy)
            let destination = try files.storage.makeFolder().appendingPathComponent("Chart.pdf")
            try result.provider.write(to: destination)
            let data = try Data(contentsOf: destination)
            let document = try #require(PDFDocument(data: data))
            #expect(document.string?.trimmingCharacters(in: .whitespacesAndNewlines) == heading)
            let pdf = try PDFProduct.open(data, merging: false)
            let image = try #require(pdf.page(at: 1)?.image(maximum: 240))
            let pixels = NSBitmapImageRep(cgImage: image)
            let color = try #require(pixels.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.deviceRGB))
            let green = color.greenComponent > 0.8 && color.redComponent < 0.2 && color.blueComponent < 0.2
            #expect(green == (button == action))
            try content.press("戻る")
        }
        #expect(try String(contentsOf: file.url, encoding: .utf8) == html)
        let note = try putText(html)
        content.pickOnly(note.id)
        #expect(content.button(action) == nil)
    }

    @Test func editingHTMLAfterSelectionRequiresANewPressForTheChangedVersion() async throws {
        let file = try addFile("local.html", contents: "<p>Before</p>")
        controller.toolSettings.showsScriptedPDFButton = true
        controller.unfold(near: point)
        content.pickOnly(file.id)
        let changed = "<p>Before</p><script>document.querySelector('p').textContent = 'After';</script>"
        try Data(changed.utf8).write(to: file.url)
        let run = "JavaScript を実行して PDF にする"
        try content.press(run)
        #expect(controller.current.workbench.task == nil)
        #expect(content.view.texts.contains("項目が変わりました。再度確認してください"))
        try content.press(run)
        await controller.current.workbench.task?.value
        let data = try #require(controller.current.workbench.selection?.body.result?.data)
        #expect(PDFDocument(data: data)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "After")
    }

    @Test func failedScriptsKeepTheRestOfThePageAndWarnAboutIncompleteRendering() async throws {
        let html = """
            <!doctype html><p>Before</p>
            <script>throw new Error('private detail')</script>
            <script>
            if (window.origin === 'null' && !window.RTCPeerConnection && !window.webkit?.messageHandlers?.openLink)
                document.querySelector('p').textContent = 'After';
            </script>
            """
        let file = try addFile("local.html", contents: html)
        let product = try await PDFProduct.make([.file(file)], runsScripts: true)
        #expect(product.scriptFailed)
        let pdf = try #require(PDFDocument(data: product.file.data))
        #expect(pdf.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "After")
    }

    @Test func savedPDFShowsTheStyledPageWithoutMarkupOrScripts() async throws {
        let html = """
            <!doctype html><html lang="ja"><meta charset="utf-8"><link rel="stylesheet" href="style.css">
            <h1>利用案内</h1><p>HIDDEN</p><img src="banner.svg">
            <script>document.body.textContent = "SCRIPT"</script>
            <meta http-equiv="refresh" content="0;url=data:text/html,REDIRECT">
            """
        let file = try addFile("案内.HTML", contents: html)
        _ = try files.makeFile("style.css", contents: """
            body { margin: 0; background: blue } p { display: none }
            img { position: absolute; top: 40%; left: 40%; width: 20%; height: 20% }
            """)
        _ = try files.makeFile("banner.svg", contents: """
            <svg xmlns="http://www.w3.org/2000/svg" width="100" height="100"><rect width="100" height="100" fill="red"/></svg>
            """)
        controller.unfold(near: point)
        content.pickOnly(file.id)
        #expect(content.button("PDF にする")?.accessibilityHelp() == "ページの見た目を保存")
        try content.press("PDF にする")
        await controller.current.workbench.task?.value
        content.view.layoutSubtreeIfNeeded()
        try #require(content.tools.pageStrip != nil, "\(content.view.texts)")
        let result = try content.dragResult(named: "案内.pdf")
        result.end(.copy)
        let destination = try files.storage.makeFolder().appendingPathComponent("案内.pdf")
        try result.provider.write(to: destination)
        let data = try Data(contentsOf: destination)
        let document = try #require(PDFDocument(data: data))
        #expect(document.pageCount == 1)
        #expect(document.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "利用案内")
        #expect(document.findString("利用案内", withOptions: []).count == 1)
        let pdf = try PDFProduct.open(data, merging: false)
        let image = try #require(pdf.page(at: 1)?.image(maximum: 240))
        let pixels = NSBitmapImageRep(cgImage: image)
        let center = try #require(pixels.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.deviceRGB))
        let side = try #require(pixels.colorAt(x: image.width / 4, y: image.height / 2)?.usingColorSpace(.deviceRGB))
        #expect(center.redComponent > 0.8 && center.blueComponent < 0.2)
        #expect(side.redComponent < 0.2 && side.blueComponent > 0.8)
        #expect(try String(contentsOf: file.url, encoding: .utf8) == html)
        try content.press("戻る")
        try await content.showText()
        #expect(content.textPreview?.string == html)
    }

    @Test func aLongReceivedPageKeepsItsLinesAndPlaceAmongOtherItems() async throws {
        let lines = (1...90).map { "Row-\($0)" }
        let body = lines.map { "<div>\($0)</div>" }.joined()
        let html = "<!doctype html><style>body{margin:0;font:20px/32px sans-serif}</style>" + body
        let file = try files.storage.write(Data(html.utf8), named: "received.htm")
        let page = ShelfItem.generated(file, .promise)
        let before = ShelfItem.file(try addFile("first.txt", contents: "First"))
        let note = try files.storage.write(Data("<p>Last</p>".utf8), named: "code.txt")
        let after = ShelfItem.generated(note, .text)
        let product = try await PDFProduct.make([before, page, after])
        let pdf = try #require(PDFDocument(data: product.file.data))
        #expect(product.firstPages == [before.id: 0, page.id: 1, after.id: 4])
        #expect(pdf.pageCount == 5)
        let text = try #require(pdf.string)
        #expect(text.split(whereSeparator: \.isNewline).map(String.init) == ["First"] + lines + ["<p>Last</p>"])
    }

    @Test func unavailableResourcesAndUnrenderableDocumentsNeverTurnIntoSourceCode() async throws {
        let page = ShelfItem.file(try addFile("Page.xhtml", contents: """
            <html xmlns="http://www.w3.org/1999/xhtml"><body>Report<img src="missing.png"/></body></html>
            """))
        let empty = ShelfItem.file(try addFile("empty.html", contents: ""))
        let large = ShelfItem.file(try addFile("tall.html", contents: "<div style='height:1000000px'>Too tall</div>"))
        let product = try await PDFProduct.make([empty, large, page])
        #expect(product.missingWebResources)
        #expect(product.omitted.map(\.reason) == [.damaged, .tooLarge])
        let pdf = try #require(PDFDocument(data: product.file.data))
        #expect(pdf.pageCount == 1)
        #expect(pdf.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "Report")
    }

    @Test func cancellationAndTimeoutEndThePendingCapture() async throws {
        let file = try addFile("report.html", contents: "<h1>Report</h1>")
        let page = try #require(WebPreviewFile(.file(file)))
        for cancel in [true, false] {
            let renderer = HTMLPDF(page: page, folders: [], limit: FormBudget.fileLimit)
            let (started, signal) = AsyncStream.makeStream(of: Void.self)
            let clock = MainClock(schedule: { delay, work in
                self.time.clock.schedule(delay, work)
                signal.yield(())
            })
            let task = Task { await renderer.render(clock: clock) }
            for await _ in started { break }
            if cancel { task.cancel() } else { time.advance(by: 6) }
            let capture = await task.value
            if cancel {
                #expect(throws: CancellationError.self) { try capture.pages.get() }
            } else {
                #expect(throws: FormOmission.problem(.unanswered)) { try capture.pages.get() }
            }
            time.advance(by: 10)
        }
    }
}
