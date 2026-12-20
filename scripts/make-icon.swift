#!/usr/bin/env swift
// Draws Keeper, the Okineko app icon.
// Usage: swift scripts/make-icon.swift
import AppKit

// Keeper sits on a 256-unit square inside the macOS icon grid (824 of 1024 pixels).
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

func pocketPath() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 29, y: 83))
    path.addCurve(to: CGPoint(x: 44, y: 76), control1: CGPoint(x: 28, y: 73), control2: CGPoint(x: 35, y: 70))
    path.addLine(to: CGPoint(x: 85, y: 102))
    path.addCurve(to: CGPoint(x: 171, y: 102), control1: CGPoint(x: 108, y: 99), control2: CGPoint(x: 148, y: 99))
    path.addLine(to: CGPoint(x: 212, y: 76))
    path.addCurve(to: CGPoint(x: 227, y: 83), control1: CGPoint(x: 221, y: 70), control2: CGPoint(x: 228, y: 73))
    path.addLine(to: CGPoint(x: 219, y: 151))
    path.addCurve(to: CGPoint(x: 128, y: 218), control1: CGPoint(x: 214, y: 195), control2: CGPoint(x: 183, y: 218))
    path.addCurve(to: CGPoint(x: 37, y: 151), control1: CGPoint(x: 73, y: 218), control2: CGPoint(x: 42, y: 195))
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
    shadow(tile, offset: 6, blur: 10, alpha: 0.2)
    ctx.addPath(tile)
    ctx.clip()
    shade(tile, [0x92FFFA, 0x27E8DF, 0x00B7DE, 0x027BEB],
          from: CGPoint(x: 38, y: 8), to: CGPoint(x: 225, y: 246))
    glow(CGPoint(x: 26, y: 49), radius: 161, tint: 0xB8FFDC, alpha: 0.73)
    glow(CGPoint(x: 233, y: 38), radius: 174, tint: 0x02DCCC, alpha: 0.57)
    ctx.addPath(tile)
    ctx.setLineWidth(3)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.32))
    ctx.strokePath()

    // The note and its two lines rotate together behind the ears.
    ctx.saveGState()
    ctx.translateBy(x: 127, y: 104)
    ctx.rotate(by: -12 * .pi / 180)
    let note = CGPath(roundedRect: CGRect(x: -61, y: -60, width: 124, height: 124),
                      cornerWidth: 18, cornerHeight: 18, transform: nil)
    shadow(note, offset: 7, blur: 17, alpha: 0.38)
    shade(note, [0xFFFFFF, 0xFFFFF0, 0xFFE8C4], from: CGPoint(x: 26, y: -51), to: CGPoint(x: 44, y: 14))
    if pixels > 16 {
        ctx.setLineWidth(pixels <= 32 ? 9 : 6)
        ctx.setStrokeColor(color(0xFF9654))
        ctx.strokeLineSegments(between: [CGPoint(x: -42, y: -39), CGPoint(x: 12, y: -39)])
        ctx.setStrokeColor(color(0xFFC174))
        ctx.strokeLineSegments(between: [CGPoint(x: -42, y: -25), CGPoint(x: 34, y: -25)])
    }
    ctx.restoreGState()

    let pocket = pocketPath()
    shadow(pocket, offset: 10, blur: 19, alpha: 0.36)
    shadow(pocket, offset: 5, blur: 6, alpha: 0.33)
    ctx.addPath(pocket)
    ctx.clip()
    shade(pocket, [0x314262, 0x162342, 0x0A0C21, 0x05071A],
          from: CGPoint(x: 106, y: 82), to: CGPoint(x: 141, y: 209))
    glow(CGPoint(x: 92, y: 80), radius: 94, tint: 0x8494AB, alpha: 0.53)
    glow(CGPoint(x: 215, y: 86), radius: 60, tint: 0x0D1931, alpha: 0.77)
    // Cast light inward from outside the pocket, keeping both ears crisp.
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 14 * scale, color: color(0x83AFFF, alpha: 0.78))
    ctx.addRect(canvas)
    ctx.addPath(pocket)
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
    ctx.addPath(pocket)
    ctx.setStrokeColor(color(0xC1E1FF, alpha: 0.33))
    ctx.setLineWidth(2)
    ctx.strokePath()

    // Keep the eyes distinct when the mouth would be smaller than a pixel.
    for x in [98.0, 158.0] {
        let width: CGFloat = pixels <= 32 ? 24 : 16.6
        let eye = CGPath(ellipseIn: CGRect(x: x - width / 2, y: 134, width: width, height: 29), transform: nil)
        ctx.setFillColor(color(0x030518))
        ctx.fillEllipse(in: eye.boundingBox.offsetBy(dx: 0, dy: 2))
        shade(eye, [0xFFFFF4, 0xFFD74C, 0xFFA408], from: CGPoint(x: x, y: 135), to: CGPoint(x: x, y: 162))
        glow(CGPoint(x: x - 1, y: 141), radius: 7, tint: 0xFFFFFF, alpha: 0.85)
    }
    if pixels > 32 {
        ctx.move(to: CGPoint(x: 120, y: 162))
        ctx.addQuadCurve(to: CGPoint(x: 128, y: 161), control: CGPoint(x: 124, y: 168))
        ctx.addQuadCurve(to: CGPoint(x: 136, y: 162), control: CGPoint(x: 132, y: 168))
        ctx.setLineWidth(4.1)
        ctx.setStrokeColor(color(0xD6E6FF, alpha: 0.94))
        ctx.strokePath()
    }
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
