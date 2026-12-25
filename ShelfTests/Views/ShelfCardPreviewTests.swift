import AVFoundation
import Testing
@testable import Shelf

struct ShelfCardPreviewTests {
    private let files = TestFiles()
    private let loader = CardCover.Loader.shared

    @Test(arguments: ["txt", "text", "MD", "markdown", "log"])
    func showsTheBeginningOfUTF8Files(ext: String) async throws {
        let body = "表題\n" + String(repeating: "あ", count: 700)
        let url = try files.makeFile("note.\(ext)", contents: "\u{feff} \n" + body)
        guard case .excerpt(let text) = await loader.load(url, identity: FileIdentity(url)) else {
            Issue.record("Expected a text preview")
            return
        }
        #expect(text == String(body.prefix(256)))
    }

    @Test func firstPageKeepsItsAspectRatioAndContents() async throws {
        let url = try files.storage.directory().appendingPathComponent("report.PDF")
        var box = CGRect(x: 0, y: 0, width: 300, height: 600)
        let pdf = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        pdf.fill(box)
        pdf.endPDFPage()
        pdf.beginPDFPage(nil)
        pdf.endPDFPage()
        pdf.closePDF()
        guard case .pdf(let page) = await loader.load(url, identity: FileIdentity(url)) else {
            Issue.record("Expected the first PDF page")
            return
        }
        #expect(page.width == 256 && page.height == 512)
        try expectRed(page)
    }

    @Test(arguments: [("mp4", AVFileType.mp4), ("MOV", .mov), ("m4v", .m4v)])
    func movieFrameAppliesRotationAndLimitsTheLongEdge(ext: String, type: AVFileType) async throws {
        let url = try files.storage.directory().appendingPathComponent("clip.\(ext)")
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 320,
        ])
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var pixelBuffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 640, 320, kCVPixelFormatType_32BGRA, nil, &pixelBuffer) == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        do {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let pixels = try #require(CVPixelBufferGetBaseAddress(buffer))
            pixels.initializeMemory(as: UInt32.self, repeating: 0xffff0000, count: CVPixelBufferGetDataSize(buffer) / 4)
        }
        try #require(adaptor.append(buffer, withPresentationTime: .zero))
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)

        guard case .video(let image) = await loader.load(url, identity: FileIdentity(url)) else {
            Issue.record("Expected a still from \(url.lastPathComponent)")
            return
        }
        #expect(image.width == 256 && image.height == 512)
        try expectRed(image)

        let stale = try #require(FileIdentity(files.makeFile("other.\(ext)")))
        if case .file = await loader.load(url, identity: stale) { return }
        Issue.record("Unexpected frame from a different file")
    }

    private func expectRed(_ image: CGImage) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(pixel[0] > 204 && pixel[1] < 51 && pixel[2] < 51)
    }

    @Test func unreadableContentsUseTheFileIcon() async throws {
        let invalid = ["empty.txt": Data(), "binary.md": Data("a\0b".utf8), "invalid.txt": Data([0xff]),
                       "broken.pdf": Data("no page".utf8), "broken.mp4": Data("no frame".utf8)]
        for (name, data) in invalid {
            let url = try files.storage.directory().appendingPathComponent(name)
            try data.write(to: url)
            if case .file = await loader.load(url, identity: FileIdentity(url)) { continue }
            Issue.record("Expected the file icon for \(name)")
        }
    }

    @Test func aReplacementNeverSuppliesThePreview() async throws {
        let url = try files.makeFile("original.txt")
        let identity = try #require(FileIdentity(url))
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: url, to: moved)
        _ = try files.makeFile("original.txt", contents: "replacement")
        guard case .file = await loader.load(url, identity: identity) else {
            Issue.record("Unexpected preview of the replacement")
            return
        }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: moved)
        if case .file = await loader.load(url, identity: identity) { return }
        Issue.record("Followed a symbolic link")
    }

    @MainActor @Test func aCancelledRequestDoesNotSupplyAPreview() async throws {
        let url = try files.makeFile("note.txt")
        let task = Task { [loader] in await loader.load(url, identity: FileIdentity(url)) }
        task.cancel()
        if case .file = await task.value { return }
        Issue.record("Unexpected preview after cancellation")
    }
}
