import AppKit
import ImageIO

private enum Cover: Sendable {
    case text(String), web(String), image(CGImage), html, folder, file, missing

    actor Loader {
        static let shared = Loader()

        func load(_ url: URL, identity: FileIdentity?) -> Cover {
            guard !Task.isCancelled else { return .file }
            guard let identity else { return .file }
            if identity.isDirectory { return .folder }
            switch url.pathExtension.lowercased() {
            case "html", "htm": return .html
            case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp":
                let image = try? identity.withVerifiedFile(at: url) { handle, size -> CGImage? in
                    guard size > 0, size <= 24 * 1024 * 1024,
                          let data = try handle.read(upToCount: size), data.count == size,
                          let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: 512,
                    ] as CFDictionary)
                }
                return image.map(Cover.image) ?? .file
            default: return .file
            }
        }
    }
}

final class ShelfCardPreview: NSView {
    static let blue = NSColor(srgbRed: 0.04, green: 0.37, blue: 0.82, alpha: 1)
    private let ink = NSColor(srgbRed: 0.1, green: 0.18, blue: 0.29, alpha: 1)
    private var face: NSRect {
        NSRect(x: 5, y: 5, width: bounds.width - 10, height: bounds.height - 52)
    }
    private var task: Task<Void, Never>?
    private var cover: Cover = .file { didSet { needsDisplay = true } }
    private var format = ""
    private var icon: NSImage?
    var isSelected = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    func show(_ item: ShelfItem, icon: NSImage) {
        reset()
        self.icon = icon
        let ext = item.url.pathExtension.uppercased()
        format = ext.isEmpty || ext.count > 8 ? "ファイル" : ext
        guard item.isAvailable else { cover = .missing; return }
        let identity: FileIdentity?
        switch item {
        case .generated(let file, .text):
            cover = .text(file.cardPreview ?? item.url.deletingPathExtension().lastPathComponent)
            return
        case .generated(let file, .webURL):
            cover = .web(file.cardPreview ?? item.url.deletingPathExtension().lastPathComponent)
            return
        case .file(let file): identity = file.identity
        case .generated(let file, .promise): identity = file.identity
        }
        task = Task { [weak self] in
            let result = await Cover.Loader.shared.load(item.url, identity: identity)
            guard !Task.isCancelled else { return }
            self?.cover = result
        }
    }

    func reset() {
        task?.cancel()
        icon = nil
        cover = .file
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let paper = dark ? NSColor(srgbRed: 0.1, green: 0.15, blue: 0.23, alpha: 1)
                         : NSColor(srgbRed: 0.96, green: 0.97, blue: 1, alpha: 1)
        let card = bounds.insetBy(dx: 5, dy: 5)
        let outline = NSBezierPath(roundedRect: card, xRadius: 18, yRadius: 18)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = ink.withAlphaComponent(0.22)
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 4
        shadow.set()
        paper.setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
        if isSelected {
            let ring = NSBezierPath(roundedRect: card.insetBy(dx: -2, dy: -2), xRadius: 20, yRadius: 20)
            ring.lineWidth = 5
            (dark ? NSColor.systemCyan : Self.blue).setStroke()
            ring.stroke()
            paper.setFill()
            ring.fill()
        }
        outline.addClip()
        drawCover()
        NSColor.white.withAlphaComponent(0.32).setStroke()
        outline.stroke()
    }

    private func drawCover() {
        switch cover {
        case .text(let text):
            gradient(0xe5faf0, 0xcfeee9)
            let lines = text.split(maxSplits: 1, whereSeparator: \.isNewline)
            let title = lines.count == 2 ? String(lines[0]) : String(text.prefix(8))
            let font = NSFont(name: "HiraMinProN-W6", size: 18) ?? .systemFont(ofSize: 18, weight: .semibold)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let top = face.height < 140 ? 46.0 : 53.0
            title.draw(in: NSRect(x: 19, y: top, width: face.width - 28, height: 26),
                       withAttributes: [.font: font, .foregroundColor: color(0x143e40), .paragraphStyle: style])
            let body = lines.count == 2 ? String(lines[1]) : String(text.dropFirst(8))
            style.lineBreakMode = .byCharWrapping
            style.minimumLineHeight = 19
            (body as NSString).draw(with: NSRect(x: 19, y: top + 30, width: face.width - 28, height: face.maxY - top - 36),
                                     options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                     attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                  .foregroundColor: color(0x295758), .paragraphStyle: style])
            chip("テキスト", symbol: "text.alignleft", tint: color(0x08615e))
        case .web(let host):
            drawMap()
            chip("Web リンク", symbol: "link", tint: Self.blue)
            chip(host, symbol: nil, tint: ink)
        case .image(let cgImage):
            let size = NSSize(width: cgImage.width, height: cgImage.height)
            let scale = max(face.width / size.width, face.height / size.height)
            let crop = NSRect(x: 0, y: 0, width: face.width / scale, height: face.height / scale)
                .offsetBy(dx: (size.width - face.width / scale) / 2, dy: (size.height - face.height / scale) / 2)
            NSImage(cgImage: cgImage, size: size).draw(in: face, from: crop, operation: .sourceOver,
                                                      fraction: 1, respectFlipped: true, hints: nil)
            chip(format, symbol: "photo", tint: .white, dark: true)
        case .html:
            drawCode()
            chip("HTML", symbol: "chevron.left.forwardslash.chevron.right", tint: color(0xffbc88), dark: true)
        case .file, .folder:
            let folder = if case .folder = cover { true } else { false }
            if folder { gradient(0xd5e9ff, 0x77bfff) } else { gradient(0xffe4d0, 0xf4967c) }
            let side = round(face.height * 0.55)
            let rect = NSRect(x: face.midX - side / 2, y: face.midY + 12 - side / 2, width: side, height: side)
            icon?.draw(in: rect, from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
            chip(folder ? "フォルダ" : format, symbol: folder ? "folder" : "doc", tint: ink)
        case .missing:
            chip(format, symbol: "exclamationmark.triangle", tint: .systemRed)
            symbol("questionmark.folder", color: .secondaryLabelColor, in: NSRect(x: face.midX - 17, y: face.midY - 16, width: 34, height: 30))
        }
    }

    private func chip(_ text: String, symbol name: String?, tint: NSColor, dark: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: name == nil ? 12 : 11, weight: .semibold),
            .foregroundColor: dark ? NSColor.white : ink, .paragraphStyle: style,
        ]
        let available = face.width - (name == nil ? 22 : 56)
        let textWidth = ceil(text.size(withAttributes: attributes).width)
        let showsSymbol = name != nil && textWidth + 35 <= available
        let inset: CGFloat = showsSymbol ? 27 : 8
        let width = min(available, textWidth + inset + 8)
        let rect = NSRect(x: 16, y: name == nil ? face.maxY - 34 : 16, width: width, height: 24)
        (dark ? ink.withAlphaComponent(0.73) : .white.withAlphaComponent(0.84)).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
        if showsSymbol, let name { symbol(name, color: tint, in: NSRect(x: 24, y: 21, width: 14, height: 14)) }
        text.draw(in: NSRect(x: rect.minX + inset, y: rect.minY + 5, width: width - inset - 7, height: 16),
                  withAttributes: attributes)
    }

    private func symbol(_ name: String, color: NSColor, in rect: NSRect) {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color]))
        image?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The map and code illustrations use the original 178 × 150 drawing coordinates.
    private func fitIllustration() {
        face.clip()
        let transform = NSAffineTransform()
        transform.translateX(by: face.minX, yBy: face.minY)
        transform.scaleX(by: face.width / 178, yBy: face.height / 150)
        transform.translateX(by: -5, yBy: -5)
        transform.concat()
    }

    private func drawMap() {
        gradient(0xbde3cb, 0xecdcb9)
        NSGraphicsContext.saveGraphicsState()
        fitIllustration()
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
        if face.height < 140 {
            let shift = NSAffineTransform()
            shift.translateX(by: 0, yBy: 12)
            shift.concat()
        }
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

    private func drawCode() {
        gradient(0x1e2444, 0x725193)
        NSGraphicsContext.saveGraphicsState()
        fitIllustration()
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
        symbol("chevron.left.forwardslash.chevron.right", color: color(0xffb177),
               in: NSRect(x: 43, y: 51, width: 102, height: 64))
        NSGraphicsContext.restoreGraphicsState()
    }

    private func gradient(_ from: Int, _ to: Int) {
        NSGradient(starting: color(from), ending: color(to))?.draw(in: face, angle: 45)
    }

    private func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
