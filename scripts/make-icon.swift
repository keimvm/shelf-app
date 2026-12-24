#!/usr/bin/env swift
// Draws the origami cat on the Okineko app icon.
// Usage: swift scripts/make-icon.swift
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

func polygon(_ vertices: (CGFloat, CGFloat)...) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: vertices.map { CGPoint(x: $0.0, y: $0.1) })
    path.closeSubpath()
    return path
}

func render(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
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
    shade(tile, [0xFFF0FF, 0xD8BBFF, 0xA091FF, 0x5951DA],
          from: CGPoint(x: 38, y: 0), to: CGPoint(x: 205, y: 256))
    glow(CGPoint(x: 20, y: 13), radius: 230, tint: 0xFFFFFF, alpha: 0.45)
    ctx.addPath(tile)
    ctx.setLineWidth(3)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.48))
    ctx.strokePath()

    ctx.saveGState()
    ctx.translateBy(x: 128, y: 102)
    ctx.rotate(by: -11 * .pi / 180)
    let note = CGPath(roundedRect: CGRect(x: -65, y: -63, width: 130, height: 120),
                      cornerWidth: 16, cornerHeight: 16, transform: nil)
    shadow(note, offset: 5, blur: 16, alpha: 0.31)
    shade(note, [0xFFFFFF, 0xFFFCF3, 0xE6D6BB], from: CGPoint(x: 0, y: -63), to: CGPoint(x: 0, y: 57))
    if pixels > 16 {
        ctx.setLineWidth(pixels <= 32 ? 10 : 8)
        ctx.setStrokeColor(color(0x8272FF))
        ctx.strokeLineSegments(between: [CGPoint(x: -41, y: -40), CGPoint(x: 8, y: -40)])
        ctx.setStrokeColor(color(0x8272FF, alpha: 0.66))
        ctx.strokeLineSegments(between: [CGPoint(x: -41, y: -24), CGPoint(x: 36, y: -24)])
    }
    ctx.restoreGState()

    // The folds use the same 144-point drawing as CatHead. At Finder's smallest
    // sizes the gold eyes take the place of the pupils, whiskers and fine seams.
    let small = pixels <= 32
    ctx.translateBy(x: 128 - 72 * 1.53, y: 51.5)
    ctx.scaleBy(x: 1.53, y: 1.53)
    let head = CGMutablePath()
    head.move(to: CGPoint(x: 7, y: 9))
    head.addQuadCurve(to: CGPoint(x: 11, y: 6), control: CGPoint(x: 6.5, y: 4))
    head.addLine(to: CGPoint(x: 45, y: 24))
    head.addLine(to: CGPoint(x: 99, y: 24))
    head.addLine(to: CGPoint(x: 133, y: 6))
    head.addQuadCurve(to: CGPoint(x: 137, y: 9), control: CGPoint(x: 137.5, y: 4))
    for point in [(129, 72), (110, 99), (72, 112), (34, 99), (15, 72)] {
        head.addLine(to: CGPoint(x: point.0, y: point.1))
    }
    head.closeSubpath()
    shadow(head, offset: 9, blur: 16, alpha: 0.36)
    shade(head, [0x373969, 0x23274E, 0x0F122D], from: CGPoint(x: 43, y: 10), to: CGPoint(x: 95, y: 112))

    func fill(_ shape: CGPath, _ tint: UInt32, alpha: CGFloat = 1) {
        ctx.setFillColor(color(tint, alpha: alpha))
        ctx.addPath(shape)
        ctx.fillPath()
    }

    func bothSides(_ draw: () -> Void) {
        draw()
        ctx.saveGState()
        ctx.translateBy(x: 144, y: 0)
        ctx.scaleBy(x: -1, y: 1)
        draw()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(head)
    ctx.clip()
    bothSides {
        fill(polygon((7, 4), (45, 24), (18, 46)), 0x666EE0)
        fill(polygon((7, 4), (45, 24), (23, 26)), 0xA9ADFF)
        fill(polygon((6, 5), (40, 75), (15, 72)), 0x050924, alpha: 0.45)
        fill(polygon((15, 72), (40, 75), (34, 99)), 0x8690ED, alpha: 0.22)
        fill(polygon((34, 99), (40, 75), (72, 78), (72, 112)), 0x050924, alpha: 0.37)
        fill(polygon((34, 99), (72, 78), (72, 112)), 0x505BA7, alpha: 0.31)
    }
    fill(polygon((45, 24), (99, 24), (72, 78)), 0xFFFFFF, alpha: 0.08)
    fill(polygon((45, 24), (72, 24), (72, 78)), 0xFFFFFF, alpha: 0.16)
    fill(polygon((72, 78), (133, 4), (152, 120), (72, 120)), 0x0D0D25, alpha: 0.17)
    ctx.restoreGState()

    bothSides {
        if small {
            fill(polygon((23, 49), (60, 57), (47, 73), (32, 68)), 0xFFE481)
        } else {
            ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.2))
            ctx.setLineWidth(0.8)
            ctx.addLines(between: [CGPoint(x: 8, y: 6), CGPoint(x: 40, y: 75), CGPoint(x: 72, y: 78), CGPoint(x: 45, y: 24)])
            ctx.strokePath()
            shade(polygon((28, 54), (57, 60), (45, 68), (35, 65)), [0xFFE481, 0xFFAE36],
                  from: CGPoint(x: 43, y: 54), to: CGPoint(x: 43, y: 68))
            fill(polygon((40, 56), (48, 58), (44, 66)), 0x1F1B40)
            ctx.setStrokeColor(color(0xC8CEFF, alpha: 0.9))
            ctx.setLineWidth(1.85)
            ctx.strokeLineSegments(between: [CGPoint(x: 19, y: 74), CGPoint(x: 31, y: 76),
                                             CGPoint(x: 25, y: 82), CGPoint(x: 34, y: 80)])
        }
    }
    if !small { fill(polygon((66.5, 76), (77.5, 76), (72, 82)), 0xFED480) }
    return rep
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    .appendingPathComponent("../Shelf/Resources/Assets.xcassets/AppIcon.appiconset").standardized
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
