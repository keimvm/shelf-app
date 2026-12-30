import AppKit

/// Paint under the glaze. Cache one texture per coat, so neither a redraw nor a turn of the head changes the brushwork.
@MainActor
struct CatFur {
    let painting: CGImage
    let ear: [Int]
    let rim: Int
    private static var cache: [Coat: CatFur] = [:]

    static func forCoat(_ coat: Coat) -> CatFur {
        if let ready = cache[coat] { return ready }
        let fur = CatFur(coat)
        cache[coat] = fur
        return fur
    }

    private init(_ coat: Coat) {
        let base: [Int]
        (base, ear, rim) = switch coat {
        case .kuro: ([0x272a5e, 0x15173a, 0x0b0c22], [0xb2aeff, 0x524eaa, 0x312f71], 0x9c7458)
        case .hachiware: ([0x383841, 0x211f27, 0x131217], [0xb4a8b4, 0x6a6572, 0x3f3b47], 0x8f7e72)
        case .chatora: ([0xf7b45c, 0xe88e2f, 0xd57a20], [0xffccae, 0xf5a886, 0xd46a46], 0x7a3d17)
        case .mike: ([0xfdf9f0, 0xf8f1e4, 0xefe4d2], [0xffdac2, 0xf6b9a2, 0xd8816a], 0x86705a)
        case .shiro: ([0xfffefb, 0xfaf9f5, 0xd5ebe6], [0xffdfd8, 0xf7cdc3, 0xe8aba0], 0x74888a)
        case .saba: ([0xb7c3cc, 0x9aa8b5, 0x8292a1], [0xeac5bf, 0xdab0ac, 0xbc8a8a], 0x3a4962)
        }
        let g = CGContext(data: nil, width: 576, height: 544, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: true)
        g.translateBy(x: 0, y: 512)
        g.scaleBy(x: 4, y: -4)
        NSBezierPath(rect: CGRect(x: 0, y: -8, width: 144, height: 136)).shade(base, angle: 79)
        Self.paint(coat)
        painting = g.makeImage()!
    }

    private static func paint(_ coat: Coat) {
        var seed: UInt32 = 27
        func random() -> CGFloat {
            seed = 1664525 &* seed &+ 1013904223
            return CGFloat(seed) / CGFloat(UInt32.max)
        }

        func patch(_ outline: String, _ color: Int, slant: CGFloat = 0) {
            let shape = NSBezierPath.outline(outline)
            shape.stroke(color, width: 2.8, alpha: 0.25)
            shape.fill(color)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            for x in stride(from: -80, to: 222, by: 7) {
                let start = CGPoint(x: x, y: 0)
                NSBezierPath(points: [start, CGPoint(x: start.x + slant, y: 120)])
                    .stroke(random() < 0.5 ? 0xffecd1 : 0x2e170d, width: 2 + 5 * random(), alpha: 0.09 * random())
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        switch coat {
        case .chatora, .saba:
            let color = coat == .saba ? 0x2f4168 : 0x8c3d12
            patch("M72 70Q90 80 110 99L72 119L34 99Q54 81 72 70Z", coat == .saba ? 0xf3f4f1 : 0xfff3dc)
            let stripes = ["M43 17Q48 36 62 48L56 17Z", "M65 17Q66 38 72 55Q78 38 79 17Z",
                           "M0 58Q23 61 41 73L0 68Z", "M0 79Q19 79 37 90L0 86Z"]
            for (index, stripe) in stripes.enumerated() {
                let path = NSBezierPath.outline(stripe)
                for side in index == 1 ? [1] : [1, -1] {
                    if side < 0 { path.transform(using: AffineTransform(m11: -1, m12: 0, m21: 0, m22: 1, tX: 144, tY: 0)) }
                    path.stroke(color, width: 3, alpha: 0.2)
                    path.fill(color, alpha: 0.91)
                    path.stroke(0xffddb5, width: 0.9, alpha: 0.34)
                }
            }
        case .mike:
            patch("M0 0H71Q78 36 45 51Q18 62 0 72Z", 0xec8a34, slant: 56)
            patch("M98 0H144V89Q99 75 92 62Q80 41 98 0Z", 0x2b2738, slant: -38)
        case .hachiware:
            patch("M72 33Q58 72 43 74L0 88L72 124L144 88L101 74Q86 72 72 33Z", 0xfdf8ee)
        case .shiro:
            // Fine cracks in celadon. Adjacent cells share their corners.
            var previous: [CGPoint] = []
            for y in stride(from: 0, through: 120, by: 6) {
                var row: [CGPoint] = []
                for x in stride(from: 0, through: 144, by: 6) {
                    let point = CGPoint(x: CGFloat(x) + 5 * random(), y: CGFloat(y) + 5 * random())
                    for other in [row.last, previous.isEmpty ? nil : previous[row.count]].compactMap(\.self) where random() > 0.22 {
                        NSBezierPath(points: [other, point]).stroke(0x638984, width: 0.42, alpha: 0.11 + 0.23 * random())
                    }
                    row.append(point)
                }
                previous = row
            }
        case .kuro: break
        }
        if coat == .kuro || coat == .hachiware {
            // Streaks where the liquid glaze ran down from the rim.
            for _ in 0..<200 {
                let x = 8 + 128 * random(), y = 23 - max(0, abs(x - 72) - 27) * 0.5 + random() * 5
                if coat == .hachiware, abs(x - 72) < 15 { continue }
                let length = 8 + random() * 30
                let color = NSColor(rgb: coat == .kuro ? 0x9ba4f0 : 0xc3bfcc, alpha: 0.08 + 0.27 * random())
                let streak = NSBezierPath(points: [CGPoint(x: x, y: y), CGPoint(x: x + 0.8, y: y),
                                                   CGPoint(x: x + (x - 72) * 0.04, y: y + length)], closed: true)
                NSGradient(starting: color, ending: color.withAlphaComponent(0))?.draw(in: streak, angle: 90)
            }
        } else {
            for _ in 0..<40 {
                let size = 0.4 + random() * 0.65
                NSBezierPath(ovalIn: CGRect(x: random() * 144, y: random() * 110, width: size, height: size)).fill(0x70482c, alpha: 0.24)
            }
        }
    }
}

extension NSBezierPath {
    convenience init(points: [CGPoint], closed: Bool = false) {
        self.init()
        guard let first = points.first else { return }
        move(to: first)
        for point in points.dropFirst() { line(to: point) }
        if closed { close() }
    }

    func shade(_ colors: [Int], angle: CGFloat = 90) {
        NSGradient(colors: colors.map { NSColor(rgb: $0) })?.draw(in: self, angle: angle)
    }

    func fill(_ rgb: Int, alpha: CGFloat = 1) {
        NSColor(rgb: rgb, alpha: alpha).setFill()
        fill()
    }

    func stroke(_ rgb: Int, width: CGFloat, alpha: CGFloat = 1) {
        NSColor(rgb: rgb, alpha: alpha).setStroke()
        lineCapStyle = .round
        lineJoinStyle = .round
        lineWidth = width
        stroke()
    }

    /// A path from the letters of SVG, as far as the drawings here use them. All coordinates are absolute.
    static func outline(_ letters: String) -> NSBezierPath {
        let path = NSBezierPath()
        let scanner = Scanner(string: letters)
        func number() -> CGFloat { CGFloat(scanner.scanDouble()!) }
        func point() -> NSPoint { NSPoint(x: number(), y: number()) }
        while let letter = scanner.scanCharacter() {
            switch letter {
            case "M": path.move(to: point())
            case "L": path.line(to: point())
            case "H": path.line(to: NSPoint(x: number(), y: path.currentPoint.y))
            case "V": path.line(to: NSPoint(x: path.currentPoint.x, y: number()))
            case "Q":
                let control = point()
                path.curve(to: point(), controlPoint: control)
            case "C":
                let first = point(), second = point()
                path.curve(to: point(), controlPoint1: first, controlPoint2: second)
            case "Z": path.close()
            default: preconditionFailure("Unknown letter in an outline")
            }
        }
        return path
    }

    func placed(_ transform: AffineTransform) -> NSBezierPath {
        let path = copy() as! NSBezierPath
        path.transform(using: transform)
        return path
    }
}

extension NSColor {
    convenience init(rgb: Int, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }
}
