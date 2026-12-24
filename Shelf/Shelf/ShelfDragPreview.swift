import AppKit

/// The image under a drag.
struct ShelfDragPreview {
    enum Scope {
        case single, selection, all

        func title(count: Int) -> String {
            switch self {
            case .single: "この1件をコピー"
            case .selection: "選択分\(count)件をコピー"
            case .all: "全\(count)件をコピー"
            }
        }
    }

    let title: String
    let detail: String
    /// What the items look like, the first one on top. At most three are shown.
    var papers: [CardPaper]
    var announcement: String { "\(title)、\(detail)" }

    private static let tilts: [CGFloat] = [-4, 7, -12]
    private static let paperSide: CGFloat = 84

    /// Where the pointer holds the image, from its lower left corner: on the papers, above the title.
    @MainActor static func grip(in size: NSSize) -> NSPoint { NSPoint(x: size.width / 2, y: size.height / 2) }

    /// The papers with the title on the lower edge. It is drawn once, as the drag shows it from outside the app.
    @MainActor func image() -> NSImage {
        let heading = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let text = heading.size()
        let pill = NSSize(width: ceil(text.width) + 24, height: 26)
        let size = NSSize(width: max(pill.width, 132), height: 124)
        let scale: CGFloat = 2
        let image = NSImage(size: size)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return image }
        // The papers are drawn from the top.
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let middle = NSPoint(x: size.width / 2, y: 54)
        for (index, paper) in papers.prefix(Self.tilts.count).enumerated().reversed() {
            NSGraphicsContext.saveGraphicsState()
            let turn = NSAffineTransform()
            turn.translateX(by: middle.x, yBy: middle.y)
            turn.rotate(byDegrees: papers.count == 1 ? 0 : Self.tilts[index])
            turn.concat()
            let place = paper.place(in: NSRect(x: 0, y: 0, width: Self.paperSide, height: Self.paperSide))
            paper.draw(in: NSRect(x: -place.width / 2, y: -place.height / 2, width: place.width, height: place.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        let plate = NSRect(x: (size.width - pill.width) / 2, y: size.height - pill.height - 2, width: pill.width, height: pill.height)
        ShelfCardPreview.blue.setFill()
        NSBezierPath(roundedRect: plate, xRadius: 13, yRadius: 13).fill()
        heading.draw(at: NSPoint(x: plate.minX + 12, y: plate.midY - text.height / 2))
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = size
        image.addRepresentation(bitmap)
        image.accessibilityDescription = announcement
        return image
    }
}
