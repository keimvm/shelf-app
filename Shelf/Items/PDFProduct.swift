import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import PDFKit

/// A single, immutable file. The strip and every drag use these same bytes.
struct PDFProduct: Sendable {
    let file: FileResult
    let pageCount: Int
    let omitted: [OmittedItem]
    let missingWebResources: Bool
    let scriptFailed: Bool
    /// First page of each included item, for the movement from a card to its page.
    let firstPages: [ShelfItem.ID: Int]

    static let pageLimit = 500

    static func make(_ items: [ShelfItem], folders: [PreviewFolder] = [], runsScripts: Bool = false) async throws -> Self {
        let writer = try PageWriter()
        var budget = FormBudget()
        var omitted: [OmittedItem] = []
        var missingWebResources = false
        var scriptFailed = false
        var firstPages: [ShelfItem.ID: Int] = [:]
        for item in items {
            try Task.checkCancellation()
            let start = writer.count
            do {
                if item.material == .html {
                    if let problem = item.problem { throw FormOmission.problem(problem) }
                    guard let page = WebPreviewFile(item) else { throw FormOmission.damaged }
                    let rendered = await HTMLPDF(page: page, folders: folders, limit: budget.files,
                                                 runsScripts: runsScripts).render()
                    budget.files -= rendered.bytesRead
                    try Task.checkCancellation()
                    try writer.appendHTML(rendered.pages.get())
                    if rendered.missingResources { missingWebResources = true }
                    if rendered.scriptFailed { scriptFailed = true }
                } else {
                    try autoreleasepool {
                        try writer.append(item.source(within: &budget).get())
                    }
                }
                firstPages[item.id] = start
            } catch let reason as FormOmission {
                // Never hand out just the beginning of a document.
                guard writer.count == start else { throw FormFailure(reason: reason.explanation, item: item.name) }
                omitted.append(OmittedItem(id: item.id, name: item.name.singleLineFilename, reason: reason))
            }
        }
        try Task.checkCancellation()
        guard writer.count > 0 else { throw FormFailure(.pdf, nothingOf: omitted) }
        let data = try writer.finish()
        let stem = items.count == 1 ? items[0].url.deletingPathExtension().lastPathComponent : "Okineko"
        let safe = !stem.isEmpty && !stem.hasPrefix(".") && stem.utf8.count <= 251 &&
            stem.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: ":/\\"))) == nil
        return PDFProduct(file: FileResult(name: (safe ? stem : "Okineko") + ".pdf", type: .pdf, data: data),
                          pageCount: writer.count, omitted: omitted, missingWebResources: missingWebResources,
                          scriptFailed: scriptFailed, firstPages: firstPages)
    }

    static func open(_ data: Data, merging: Bool) throws -> CGPDFDocument {
        guard let source = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(source) else {
            throw FormOmission.damaged
        }
        guard pdf.isUnlocked, pdf.allowsCopying, !merging || !pdf.isEncrypted else { throw FormOmission.locked }
        guard pdf.numberOfPages > 0 else { throw FormOmission.damaged }
        guard pdf.numberOfPages <= pageLimit else { throw FormOmission.tooLarge }
        return pdf
    }

    static func image(_ data: Data) throws -> CGImage {
        // Decode the primary frame, applying the camera orientation before laying out the page or reading it.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 3200]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              type.conforms(to: .image), !type.conforms(to: .pdf), !type.conforms(to: .svg),
              let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source),
                                                                options as CFDictionary) else { throw FormOmission.damaged }
        return image
    }
}

extension CGPDFPage {
    private var uprightSize: CGSize {
        let size = getBoxRect(.cropBox).size
        return rotationAngle % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    func draw(in context: CGContext, rect: CGRect) {
        context.saveGState()
        context.clip(to: rect)
        context.concatenate(getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(self)
        context.restoreGState()
    }

    /// Bounded rasterization for both thumbnails and scanned pages.
    func image(maximum: Int) -> CGImage? {
        let size = uprightSize
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = CGFloat(maximum) / max(size.width, size.height)
        let width = (size.width * scale).rounded(), height = (size.height * scale).rounded()
        guard width.isFinite, height.isFinite, width >= 1, height >= 1,
              let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        draw(in: context, rect: rect)
        return context.makeImage()
    }

    var pageRect: CGRect { CGRect(origin: .zero, size: uprightSize) }
}

private final class PageWriter {
    private let data = NSMutableData()
    private let context: CGContext
    private(set) var count = 0
    private let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)

    init() throws {
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw CocoaError(.fileWriteUnknown) }
        self.context = context
    }

    func finish() throws -> Data {
        context.closePDF()
        guard data.length <= ZIPArchive.sizeLimit else { throw FormFailure(reason: "PDF が大きすぎます。選ぶ項目を減らしてください") }
        return data as Data
    }

    private func page(_ rect: CGRect, draw: () -> Void) throws {
        try Task.checkCancellation()
        guard count < PDFProduct.pageLimit, data.length <= ZIPArchive.sizeLimit else {
            throw FormFailure(reason: "PDF の上限は \(PDFProduct.pageLimit) ページ、64 MiB です。選ぶ項目を減らしてください")
        }
        var box = rect
        context.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
        draw()
        context.endPDFPage()
        count += 1
    }

    /// Keep the WebKit text and graphics, with shorter strips aligned to the top of the sheet.
    func appendHTML(_ pages: [Data]) throws {
        for data in pages {
            try autoreleasepool {
                let pdf = try PDFProduct.open(data, merging: true)
                guard pdf.numberOfPages == 1, let strip = pdf.page(at: 1), !strip.pageRect.isEmpty else {
                    throw FormOmission.damaged
                }
                let height = min(a4.height, a4.width * strip.pageRect.height / strip.pageRect.width)
                try page(a4) {
                    strip.draw(in: context, rect: CGRect(x: 0, y: a4.height - height, width: a4.width, height: height))
                }
            }
        }
    }

    func append(_ source: FormSource) throws {
        switch source {
        case .text(let text): try typeset(text, link: nil)
        case .link(let url): try typeset(url, link: ShelfItem.webURL(url))
        case .image(let data):
            let image = try PDFProduct.image(data)
            let area = a4.insetBy(dx: 36, dy: 36)
            let scale = min(area.width / CGFloat(image.width), area.height / CGFloat(image.height))
            let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
            try page(a4) {
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height))
            }
        case .pdf(let data):
            let pdf = try PDFProduct.open(data, merging: true)
            guard let document = PDFDocument(data: data), document.pageCount == pdf.numberOfPages else {
                throw FormOmission.damaged
            }
            for number in 1...pdf.numberOfPages {
                guard let page = document.page(at: number - 1), let original = pdf.page(at: number), !original.pageRect.isEmpty,
                      original.pageRect.width.isFinite, original.pageRect.height.isFinite else { throw FormOmission.damaged }
                // PDFKit also draws visible annotations and filled fields. Drawing only the CGPDFPage loses them.
                try self.page(original.pageRect) {
                    page.displaysAnnotations = true
                    page.draw(with: .cropBox, to: context)
                }
            }
        }
    }

    private func typeset(_ text: String, link: URL?) throws {
        guard text.contains(where: { !$0.isWhitespace }) else { throw FormOmission.noText }
        let body = NSMutableAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("HiraginoSans-W3" as CFString, 13, nil),
            .init(kCTForegroundColorAttributeName as String): link == nil ? CGColor(gray: 0.12, alpha: 1)
                : CGColor(red: 0.03, green: 0.3, blue: 0.78, alpha: 1),
        ])
        if link == nil, let end = text.firstIndex(where: \.isNewline), (1...64).contains(text[..<end].count) {
            body.addAttribute(.init(kCTFontAttributeName as String),
                              value: CTFontCreateWithName("HiraginoSans-W6" as CFString, 20, nil),
                              range: NSRange(text.startIndex..<end, in: text))
        }
        let typesetter = CTTypesetterCreateWithAttributedString(body)
        let area = a4.insetBy(dx: 52, dy: 52)
        var start = 0
        while start < body.length {
            let previous = start
            try page(a4) {
                var y = area.maxY - 22
                while start < body.length, y > area.minY {
                    let length = CTTypesetterSuggestLineBreak(typesetter, start, area.width)
                    guard length > 0 else { return }
                    let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: length))
                    context.textMatrix = .identity
                    context.textPosition = CGPoint(x: area.minX, y: y)
                    CTLineDraw(line, context)
                    if let link {
                        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                        context.setURL(link as CFURL, for: CGRect(x: area.minX, y: y - 4, width: width, height: 19))
                    }
                    y -= start == 0 ? 34 : 23
                    start += length
                }
            }
            guard start > previous else { throw FormOmission.invalidText }
        }
    }
}
