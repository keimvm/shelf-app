import AppKit
import AVFoundation

/// The pages of the finished file, in order. Only render the pages in sight.
final class PageStrip: NSScrollView {
    private let pages: Pages

    init(_ product: PDFProduct) {
        pages = Pages(product)
        super.init(frame: .zero)
        backgroundColor = .shelfLine.withAlphaComponent(0.06)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        documentView = pages
        heightAnchor.constraint(equalToConstant: 100 + (scrollerStyle == .legacy ? 16 : 0)).isActive = true
        setAccessibilityLabel("PDF のページ")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func position(for id: ShelfItem.ID, in view: NSView) -> NSPoint? {
        guard let index = pages.product.firstPages[id] else { return nil }
        let rect = pages.frame(at: index)
        guard pages.visibleRect.intersects(rect) else { return nil }
        return pages.convert(NSPoint(x: rect.midX, y: rect.midY), to: view)
    }

    private final class Pages: NSView {
        let product: PDFProduct
        private static let step: CGFloat = 76
        private var images: [Int: CGImage] = [:]
        private var requested: Range<Int> = 0..<0
        private var rendering: Task<Void, Never>? { willSet { rendering?.cancel() } }

        init(_ product: PDFProduct) {
            self.product = product
            super.init(frame: NSRect(x: 0, y: 0, width: CGFloat(product.pageCount) * Self.step + 8, height: 100))
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        isolated deinit { rendering?.cancel() }

        func frame(at index: Int) -> NSRect {
            NSRect(x: CGFloat(index) * Self.step + 11, y: 6, width: 62, height: 88)
        }

        override func draw(_ dirtyRect: NSRect) {
            let first = max(0, Int(visibleRect.minX / Self.step) - 1)
            let end = min(product.pageCount, Int(visibleRect.maxX / Self.step) + 1)
            guard first < end, let context = NSGraphicsContext.current?.cgContext else { return }
            let range = first..<end
            if requested != range {
                requested = range
                images = images.filter { range.contains($0.key) }
                let missing = range.filter { images[$0] == nil }
                rendering = Task.detached(priority: .userInitiated) { [weak self, product] in
                    guard let pdf = try? PDFProduct.open(product.file.data, merging: false) else { return }
                    for index in missing {
                        guard !Task.isCancelled else { return }
                        let image = pdf.page(at: index + 1)?.image(maximum: 176)
                        await MainActor.run {
                            guard let self, !Task.isCancelled else { return }
                            self.images[index] = image
                            self.setNeedsDisplay(self.frame(at: index))
                        }
                    }
                }
            }
            for index in range {
                let rect = frame(at: index)
                guard dirtyRect.intersects(rect) else { continue }
                let image = images[index]
                let area = image.map { AVMakeRect(aspectRatio: CGSize(width: $0.width, height: $0.height), insideRect: rect) } ?? rect
                NSColor.white.setFill()
                area.fill()
                if let image { context.draw(image, in: area) }
                NSColor.shelfLine.setStroke()
                NSBezierPath(rect: area).stroke()
            }
        }
    }
}
