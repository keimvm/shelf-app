import AppKit
import AVFoundation

/// What an item looks like: a sheet of paper in the proportions of its contents, or the icon of the file. The cards, the
/// cat and the image under a drag all show the same one.
///
/// It is drawn in flipped coordinates.
@MainActor
struct CardPaper {
    static let radius: CGFloat = 7

    var cover = CardCover.file
    var icon: NSImage?

    /// Width by height. `nil` for what has no sheet and shows its icon.
    private var aspect: CGFloat? {
        switch cover {
        // A very long picture would leave nothing to see. It is cut off at the ends.
        case .image(let image), .video(let image), .pdf(let image):
            min(2.2, max(0.45, CGFloat(image.width) / CGFloat(max(1, image.height))))
        case .text, .excerpt: 0.82
        case .web: 1.35
        case .html: 178.0 / 150
        case .file, .folder: nil
        case .missing: 1.2
        }
    }

    var isSheet: Bool { aspect != nil }

    /// The largest place in `area`, standing on its lower edge like something on a shelf.
    func place(in area: NSRect) -> NSRect {
        let aspect = aspect ?? 1
        let width = min(area.width, area.height * aspect)
        let size = NSSize(width: round(width), height: round(width / aspect))
        return NSRect(x: round(area.midX - size.width / 2), y: area.maxY - size.height, width: size.width, height: size.height)
    }

    func draw(in rect: NSRect) {
        guard isSheet else {
            icon?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        let outline = NSBezierPath(roundedRect: rect, xRadius: Self.radius, yRadius: Self.radius)
        if case .missing = cover {
            NSColor.shelfBacking.setFill()
            outline.fill()
            outline.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.shelfSecondary.setStroke()
            outline.stroke()
            symbol("questionmark.folder", color: .shelfSecondary,
                   in: NSRect(x: rect.midX - 15, y: rect.minY + rect.height * 0.32 - 13, width: 30, height: 26))
            return
        }
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = ShelfCardPreview.ink.withAlphaComponent(0.3)
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 5
        shadow.set()
        NSColor.white.setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        drawCover(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        // A white page would have no edge on a light shelf.
        let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        ShelfCardPreview.ink.withAlphaComponent(increasesContrast ? 0.8 : 0.16).setStroke()
        edge.stroke()
    }

    private func drawCover(in rect: NSRect) {
        // The letters follow the size of the sheet, down to one that can still be read.
        let scale = max(0.85, rect.height / 112)
        let page = rect.insetBy(dx: 9 * min(1, scale), dy: 9 * min(1, scale))
        switch cover {
        case .text(let title, let body):
            gradient(0xf2fcf8, 0xd9f2ec, in: rect)
            let size = 14 * scale
            let font = NSFont(name: "HiraMinProN-W6", size: size) ?? .systemFont(ofSize: size, weight: .semibold)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let line = ceil(size * 1.5)
            title.draw(in: NSRect(x: page.minX, y: page.minY, width: page.width, height: line),
                       withAttributes: [.font: font, .foregroundColor: color(0x143e40), .paragraphStyle: style])
            drawBody(body, in: page.divided(atDistance: line + 3, from: .minYEdge).remainder, fontSize: 11 * scale,
                     wrapping: .byCharWrapping)
        case .excerpt(let text):
            gradient(0xffffff, 0xeef3fa, in: rect)
            drawBody(text, in: page, fontSize: 11 * scale, wrapping: .byWordWrapping)
        case .web(let host):
            drawMap(in: rect)
            chip(host, fontSize: min(12, 11 * scale), in: rect)
        case .image(let image):
            drawFilling(image, in: rect)
        case .video(let frame):
            drawFilling(frame, in: rect)
            // Tells a movie from a photo, whose sheets are alike.
            let side = min(34, rect.width * 0.4, rect.height * 0.4)
            let mark = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
            ShelfCardPreview.ink.withAlphaComponent(0.7).setFill()
            NSBezierPath(ovalIn: mark).fill()
            symbol("play.fill", color: .white, in: mark.insetBy(dx: side * 0.31, dy: side * 0.29).offsetBy(dx: side * 0.03, dy: 0))
        case .pdf(let page):
            drawFilling(page, in: rect)
        case .html:
            drawCode(in: rect)
        case .file, .folder, .missing: break
        }
    }

    private func drawFilling(_ image: CGImage, in rect: NSRect) {
        let size = NSSize(width: image.width, height: image.height)
        let scale = max(rect.width / size.width, rect.height / size.height)
        let crop = NSRect(x: 0, y: 0, width: rect.width / scale, height: rect.height / scale)
            .offsetBy(dx: (size.width - rect.width / scale) / 2, dy: (size.height - rect.height / scale) / 2)
        NSImage(cgImage: image, size: size).draw(in: rect, from: crop, operation: .sourceOver,
                                                fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawBody(_ text: String, in rect: NSRect, fontSize: CGFloat, wrapping: NSLineBreakMode) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = wrapping
        style.minimumLineHeight = round(fontSize * 1.5)
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
                                             .foregroundColor: color(0x295758), .paragraphStyle: style])
    }

    /// Where a link leads. Its card has the title of the page as its name.
    private func chip(_ text: String, fontSize: CGFloat, in rect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: ShelfCardPreview.ink, .paragraphStyle: style,
        ]
        let size = text.size(withAttributes: attributes)
        let width = min(rect.width - 10, ceil(size.width) + 12)
        let plate = NSRect(x: rect.midX - width / 2, y: rect.maxY - ceil(size.height) - 9, width: width, height: ceil(size.height) + 4)
        NSColor.white.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 6, yRadius: 6).fill()
        text.draw(in: plate.insetBy(dx: 6, dy: 2), withAttributes: attributes)
    }

    private struct Symbol: Hashable {
        let name: String
        let color: NSColor
        let size: NSSize
    }

    /// Drawing a symbol takes longer than the rest of a card. An image made by a handler keeps its pixels.
    private static var symbols: [Symbol: NSImage] = [:]

    private func symbol(_ name: String, color: NSColor, in rect: NSRect) {
        let key = Symbol(name: name, color: color, size: rect.size)
        let image = Self.symbols[key] ?? NSImage(size: rect.size, flipped: false) { [vector = vector(name, color: color)] in
            vector?.draw(in: $0)
            return true
        }
        Self.symbols[key] = image
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func vector(_ name: String, color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [color]))
    }

    /// The map and code illustrations use the original 178 × 150 drawing coordinates.
    private func fitIllustration(in face: NSRect) {
        face.clip()
        let transform = NSAffineTransform()
        transform.translateX(by: face.minX, yBy: face.minY)
        transform.scaleX(by: face.width / 178, yBy: face.height / 150)
        transform.translateX(by: -5, yBy: -5)
        transform.concat()
    }

    private func drawMap(in face: NSRect) {
        gradient(0xbde3cb, 0xecdcb9, in: face)
        NSGraphicsContext.saveGraphicsState()
        fitIllustration(in: face)
        let coast = NSBezierPath()
        coast.move(to: NSPoint(x: 0, y: 150))
        coast.curve(to: NSPoint(x: 190, y: 48), controlPoint1: NSPoint(x: 140, y: 110), controlPoint2: NSPoint(x: 70, y: 70))
        coast.line(to: NSPoint(x: 190, y: 160))
        coast.line(to: NSPoint(x: 0, y: 160))
        NSGradient(starting: color(0xb9ecfc), ending: color(0x68a7eb))?.draw(in: coast, angle: 43)
        NSColor.white.setStroke()
        coast.lineWidth = 3
        coast.stroke()
        for i in 0..<14 {
            let contour = NSBezierPath()
            let x = CGFloat(i) * 7
            contour.move(to: NSPoint(x: x - 100, y: 100 + x))
            contour.curve(to: NSPoint(x: 60 + x, y: 0), controlPoint1: NSPoint(x: 90 + x, y: 50 + x),
                          controlPoint2: NSPoint(x: x - 20, y: 30))
            color(0x589e7a).withAlphaComponent(0.22).setStroke()
            contour.stroke()
        }
        NSColor.white.setStroke()
        let road = NSBezierPath()
        road.move(to: NSPoint(x: 0, y: 130))
        road.curve(to: NSPoint(x: 190, y: 26), controlPoint1: NSPoint(x: 68, y: 50), controlPoint2: NSPoint(x: 95, y: 99))
        road.lineWidth = 7
        road.stroke()
        color(0xefb65e).setStroke()
        road.lineWidth = 3
        road.stroke()
        let marker = NSBezierPath()
        marker.move(to: NSPoint(x: 96, y: 90))
        marker.curve(to: NSPoint(x: 76, y: 59), controlPoint1: NSPoint(x: 92, y: 85),
                     controlPoint2: NSPoint(x: 76, y: 69))
        marker.appendArc(withCenter: NSPoint(x: 96, y: 59), radius: 20, startAngle: 180, endAngle: 360)
        marker.curve(to: NSPoint(x: 96, y: 90), controlPoint1: NSPoint(x: 116, y: 69),
                     controlPoint2: NSPoint(x: 100, y: 85))
        marker.close()
        NSGradient(starting: color(0x54aaff), ending: color(0x043fc0))?.draw(in: marker, angle: 65)
        marker.lineWidth = 2.5
        NSColor.white.setStroke()
        marker.stroke()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: 88, y: 51, width: 16, height: 16)).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawCode(in face: NSRect) {
        gradient(0x1e2444, 0x725193, in: face)
        NSGraphicsContext.saveGraphicsState()
        fitIllustration(in: face)
        for i in 0..<16 {
            let line = NSBezierPath()
            let y = CGFloat(i) * 12
            line.move(to: NSPoint(x: 0, y: y))
            line.line(to: NSPoint(x: 200, y: y - 46))
            line.lineWidth = 2.5
            line.lineCapStyle = .round
            line.setLineDash([16 + CGFloat(i % 5) * 8, 8, 28, 9], count: 4, phase: 0)
            color([0xabb8ff, 0xffc3a1, 0x88dbd7][i % 3]).withAlphaComponent(0.25).setStroke()
            line.stroke()
        }
        // AppKit does not keep the pixels of an image that is stretched unevenly.
        vector("chevron.left.forwardslash.chevron.right", color: color(0xffb177))?
            .draw(in: NSRect(x: 43, y: 51, width: 102, height: 64), from: .zero, operation: .sourceOver,
                  fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func gradient(_ from: Int, _ to: Int, in face: NSRect) {
        NSGradient(starting: color(from), ending: color(to))?.draw(in: face, angle: 45)
    }

    private func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
