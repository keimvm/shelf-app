import AppKit
import PDFKit
import Testing
import UniformTypeIdentifiers
import Vision
@testable import Shelf

@MainActor
final class FormTests: ShelfViewFixture {
    private func photo() throws -> ShelfItem {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1100, pixelsHigh: 340,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1100, height: 340).fill()
        ("OKINEKO TICKET 2026" as NSString).draw(at: NSPoint(x: 50, y: 120),
            withAttributes: [.font: NSFont.systemFont(ofSize: 78, weight: .semibold), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let bytes = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        return .file(FileReference(url: try files.storage.write(bytes, named: "案内板.jpg").url))
    }

    @Test func sameSelectionMakesPDFZIPAndTextWithoutChangingTheOriginals() async throws {
        let picture = try photo()
        let address = "https://example.org/venue"
        let plist = try PropertyListSerialization.data(fromPropertyList: ["URL": address], format: .xml, options: 0)
        let link = ShelfItem.generated(try files.storage.write(plist, named: "会場.webloc"), .webURL)
        let note = try addFile("下見メモ.txt", contents: "会場案内\nMeet at noon")
        shelf.append([picture, link])
        let originals = try shelf.items.map { try Data(contentsOf: $0.url) }
        #expect(!messages.contains("渡す形"))
        #expect(!messages.contains("カードを選ぶと使えます"))
        #expect(controller.button("選択解除") == nil)
        try select(1)
        #expect(messages.contains("1件選択中"))
        #expect(controller.button("選択解除")?.isEnabled == true)
        #expect(controller.button("PDF にする")?.accessibilityHelp() == "写真を1ページに")
        #expect(controller.button("テキストにする")?.accessibilityHelp() == "写真の文字を読み取る")
        try select(0, 2)
        let order = [picture.id, note.id, link.id]
        try controller.press("PDF にする")
        await cat.workbench.task?.value
        controller.view.layoutSubtreeIfNeeded()
        #expect(controller.tools.pageStrip != nil)
        #expect(messages.contains("3件を PDF にしました"))
        let first = try controller.dragResult(named: "Okineko.pdf")
        first.end(.copy)
        let second = try controller.dragResult(named: "Okineko.pdf")
        second.end(.copy)
        try controller.press("戻る")
        #expect(controller.selectedIDs == order)
        try controller.press("ZIP にまとめる")
        await cat.workbench.task?.value
        let archive = try controller.dragResult(named: "Okineko.zip")
        archive.end(.copy)
        let zip = try files.storage.directory().appendingPathComponent("Okineko.zip")
        try archive.provider.write(to: zip)
        try files.storage.checkZIP(at: zip, contents: [picture.name: originals[1], note.url.lastPathComponent: originals[0],
                                                       link.name: originals[2]])
        try controller.press("戻る")
        let reader = TextReader(linesInImage: { _ in ["受付", "終了 18:00"] }, textInPDF: { _ in "" })
        cat.workbench.makeReader = { reader }
        try await controller.showText()
        let expected = "受付\n終了 18:00\n\n会場案内\nMeet at noon\n\n\(address)"
        #expect(controller.textPreview?.string == expected)
        try controller.press("コピー")
        #expect(clipboard.board.string(forType: .string) == expected)
        #expect(controller.selectedIDs == order)
        #expect(try shelf.items.map { try Data(contentsOf: $0.url) } == originals)
        var copies: [Data] = []
        for provider in [second.provider, first.provider] {
            let destination = try files.storage.makeFolder().appendingPathComponent("Okineko.pdf")
            try provider.write(to: destination)
            copies.append(try Data(contentsOf: destination))
        }
        #expect(copies[0] == copies[1])
        let document = try #require(PDFDocument(data: copies[0]))
        #expect(document.pageCount == 3)
        #expect(document.page(at: 1)?.string?.contains("Meet at noon") == true)
        #expect(document.page(at: 2)?.annotations.first?.url?.absoluteString == address)
    }

    @Test func PDFPagesCanBeCombinedAndReadBackInOrder() async throws {
        let body = (1...80).map { "Line \($0)" }.joined(separator: "\n")
        let source = ShelfItem.file(try addFile("メモ.txt", contents: body))
        let part = try await PDFProduct.make([source])
        #expect(part.file.name == "メモ.pdf" && part.pageCount > 1)
        #expect(throws: FormOmission.damaged) { try PDFProduct.image(part.file.data) }
        let pdf = ShelfItem.file(FileReference(url: try files.storage.write(part.file.data, named: part.file.name).url))
        let other = ShelfItem.file(try addFile("next.txt", contents: "After"))
        let result = try await PDFProduct.make([pdf, other])
        #expect(result.pageCount == part.pageCount + 1)
        let text = try TextReader.system.textInPDF(result.file.data)
        #expect(text.hasPrefix("Line 1") && text.contains("Line 80") && text.hasSuffix("After"))
    }

    @Test func mergingDrawsTheVisibleAnnotationsOfARotatedPage() async throws {
        let note = ShelfItem.file(try addFile("Note.txt", contents: "Note"))
        let part = try await PDFProduct.make([note])
        let document = try #require(PDFDocument(data: part.file.data))
        let page = try #require(document.page(at: 0))
        let mark = PDFAnnotation(bounds: CGRect(x: 200, y: 300, width: 200, height: 200), forType: .square, withProperties: nil)
        mark.interiorColor = .red
        page.addAnnotation(mark)
        page.rotation = 90
        let bytes = try #require(document.dataRepresentation())
        let source = ShelfItem.file(FileReference(url: try files.storage.write(bytes, named: "marked.pdf").url))
        let merged = try await PDFProduct.make([source, note])
        let pdf = try PDFProduct.open(merged.file.data, merging: false)
        let image = try #require(pdf.page(at: 1)?.image(maximum: 120))
        #expect(image.width > image.height)
        let pixels = NSBitmapImageRep(cgImage: image)
        let color = try #require(pixels.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.deviceRGB))
        #expect(color.redComponent > 0.8 && color.greenComponent < 0.2 && color.blueComponent < 0.2)
    }

    @Test func damagedOrUnsupportedItemsAreNamedAndCannotGiveAnEmptyResult() async throws {
        let bad = ShelfItem.file(try addFile("broken.pdf", contents: "broken"))
        let other = ShelfItem.file(try addFile("other.bin"))
        let note = ShelfItem.file(try addFile("note.txt", contents: "Note"))
        let pdf = try await PDFProduct.make([bad, note, other])
        #expect(pdf.pageCount == 1 && pdf.omitted.map(\.reason) == [.damaged, .unsupported])
        await #expect(throws: FormFailure.self) { try await PDFProduct.make([bad, other]) }
        #expect(throws: FormFailure.self) { try TextProduct.make([bad, other]) }
    }

    @Test func cancellingRecognitionCannotPublishOverANewSelection() async throws {
        let changeCount = clipboard.board.changeCount
        let picture = try photo()
        shelf.append([picture])
        let note = try addText("keep")
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let resume = DispatchSemaphore(value: 0)
        cat.workbench.makeReader = {
            TextReader(linesInImage: { _ in
                signal.yield(())
                resume.wait()
                return ["stale"]
            }, textInPDF: { _ in "" }, cancel: { resume.signal() })
        }
        try select(0)
        try controller.press("テキストにする")
        let task = try #require(cat.workbench.task)
        for await _ in started { break }
        #expect(controller.button("コピー")?.isEnabled == false)
        try controller.press("キャンセル")
        controller.pickOnly(note.id)
        await task.value
        #expect(task.isCancelled && controller.textPreview == nil && controller.selectedIDs == [note.id])
        #expect(clipboard.board.changeCount == changeCount)
    }

    @Test func readsPrintedTextInAPhotoAndItsScannedPDF() async throws {
        let picture = try photo()
        // The virtual machine of CI cannot load the model for this. A request of its own asks, so
        // that a fault in the app's request still fails everywhere else.
        guard (try? VNImageRequestHandler(url: picture.url).perform([VNRecognizeTextRequest()])) != nil else { return }
        let text = try await Task.detached {
            let recognized = try TextProduct.make([picture])
            let scanned = try await PDFProduct.make([picture])
            return (recognized.body(.plain), try TextReader.system.textInPDF(scanned.file.data))
        }.value
        for result in [text.0, text.1] { #expect(result.contains("2026")) }
    }
}
