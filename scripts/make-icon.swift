// Run scripts/make-icon.sh to compile this with the cat on the shelf.
import AppKit

// The tile sits on a 256-unit square inside the macOS icon grid (824 of 1024 pixels).
let canvas = CGRect(x: 0, y: 0, width: 256, height: 256)

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func tilePath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 128, y: 0))
    for turn in 0..<4 {
        let rotation = CGAffineTransform(translationX: 128, y: 128).rotated(by: CGFloat(turn) * .pi / 2)
        path.addLine(to: CGPoint(x: 30, y: -128), transform: rotation)
        path.addCurve(to: CGPoint(x: 100, y: -117), control1: CGPoint(x: 65, y: -128),
                      control2: CGPoint(x: 83, y: -128), transform: rotation)
        path.addQuadCurve(to: CGPoint(x: 117, y: -100), control: CGPoint(x: 110, y: -111), transform: rotation)
        path.addCurve(to: CGPoint(x: 128, y: -30), control1: CGPoint(x: 128, y: -83),
                      control2: CGPoint(x: 128, y: -65), transform: rotation)
    }
    path.closeSubpath()
    return path
}

@MainActor
func render(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    let inset = CGFloat(pixels) * 100 / 1024
    let scale = (CGFloat(pixels) - 2 * inset) / canvas.width
    ctx.translateBy(x: inset, y: CGFloat(pixels) - inset)
    ctx.scaleBy(x: scale, y: -scale)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    }

    func shade(_ path: CGPath, _ colors: [UInt32], from: CGPoint, to: CGPoint) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(gradient(colors.map { color($0) }), start: from, end: to,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    func glow(_ center: CGPoint, radius: CGFloat, tint: UInt32, alpha: CGFloat) {
        let stops = gradient([color(tint, alpha: alpha), color(tint, alpha: 0)])
        ctx.drawRadialGradient(stops, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    // Quartz shadows use device coordinates, even when the drawing is scaled and flipped.
    func shadow(_ path: CGPath, offset: CGFloat, blur: CGFloat, alpha: CGFloat) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -offset * scale), blur: blur * scale,
                      color: color(0x001839, alpha: alpha))
        ctx.setFillColor(color(0x102241))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    let tile = tilePath()
    shadow(tile, offset: 5, blur: 12, alpha: 0.26)
    ctx.addPath(tile)
    ctx.clip()
    shade(tile, [0xe9e2f7, 0xc4b6ec, 0x8f81d8], from: CGPoint(x: 56, y: 0), to: CGPoint(x: 180, y: 256))
    let small = pixels <= 32
    if !small {
        glow(CGPoint(x: 88, y: 65), radius: 162, tint: 0xffffff, alpha: 0.7)
        for width in 1...16 {
            ctx.addPath(tile)
            ctx.setLineWidth(CGFloat(width * width) * 0.25 + 1)
            ctx.setStrokeColor(color(0x604eac, alpha: 0.026))
            ctx.strokePath()
        }
        ctx.addPath(tile)
        ctx.setLineWidth(4)
        ctx.setStrokeColor(color(0xffffff, alpha: 0.58))
        ctx.strokePath()
    }

    ctx.translateBy(x: 128, y: small ? 235 : 231)
    let size: CGFloat = small ? 1.66 : 1.52
    ctx.scaleBy(x: size, y: size)
    ctx.translateBy(x: -72, y: -112)
    ctx.saveGState()
    ctx.translateBy(x: 72, y: 12)
    ctx.rotate(by: -4 * .pi / 180)
    let page = CGRect(x: -31, y: small ? -24 : -38, width: 62, height: 76)
    let outline = CGPath(roundedRect: page, cornerWidth: 7, cornerHeight: 7, transform: nil)
    shadow(outline, offset: 2, blur: 6, alpha: 0.24)
    shade(outline, [0xffffff, 0xeef3fa], from: .zero, to: CGPoint(x: 16, y: 38))
    for (y, w) in [(9, 32), (20, 44), (26, 35)] {
        if small && y > 9 { break }
        let line = CGRect(x: -22, y: page.minY + CGFloat(y), width: CGFloat(w), height: y == 9 ? 5 : 3)
        ctx.addPath(CGPath(roundedRect: line, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        ctx.setFillColor(color(y == 9 ? 0x23324a : 0x94a0b2))
        ctx.fillPath()
    }
    ctx.restoreGState()
    if !small {
        ctx.saveGState()
        ctx.translateBy(x: 72, y: 111)
        ctx.scaleBy(x: 1, y: 0.21)
        glow(.zero, radius: 65, tint: 0x080c28, alpha: 0.46)
        ctx.restoreGState()
    }
    CatHead(coat: .kuro).paint(in: ctx, fine: true, tiny: small ? pixels : nil)
    return rep
}

@main
enum AppIcon {
    @MainActor static func main() throws {
        let outputDir = URL(fileURLWithPath: "Shelf/Resources/Assets.xcassets/AppIcon.appiconset")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        var images: [[String: String]] = []
        for points in [16, 32, 128, 256, 512] {
            for factor in [1, 2] {
                let filename = "icon_\(points)x\(points)\(factor == 2 ? "@2x" : "").png"
                let data = render(pixels: points * factor).representation(using: .png, properties: [:])!
                try data.write(to: outputDir.appendingPathComponent(filename))
                images.append(["filename": filename, "idiom": "mac", "scale": "\(factor)x", "size": "\(points)x\(points)"])
            }
        }

        let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
        let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: outputDir.appendingPathComponent("Contents.json"))
        print(outputDir.path)
    }
}
