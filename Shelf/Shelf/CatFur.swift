import AppKit

/// The colors and the marks of a coat (F33).
struct CatFur {
    /// Something of one color on the head, in the coordinates of the icon in the menu bar.
    struct Mark {
        let color: Int
        let shape: NSBezierPath
    }

    let base: (Int, Int)
    let edge: (color: Int, alpha: CGFloat)
    let eye: (Int, Int)
    let mouth: Int
    var marks: [Mark] = []

    @MainActor static func of(_ coat: Coat) -> CatFur { all[coat]! }

    @MainActor private static let all: [Coat: CatFur] = [
        .kuro: CatFur(base: (0x343d5e, 0x0a0c1c), edge: (0x7d8fc4, 0.6), eye: (0xfff0b0, 0xffb01f), mouth: 0xc9d3f3),
        .chatora: CatFur(base: (0xfbbf6b, 0xe18a2d), edge: (0x7a3e0c, 0.5), eye: (0x54301a, 0x221006), mouth: 0x6b3a16,
                         marks: [muzzle(0xfff1d9), stripes(0xb8601b)]),
        .mike: CatFur(base: (0xfffdf7, 0xebe0ce), edge: (0x503c28, 0.42), eye: (0x453c5a, 0x16121f), mouth: 0x6a5a52, marks: [
            Mark(color: 0xec9541, shape: .outline("M0 0H8.8Q10 5.6 8.9 7.3Q7.4 8.9 5 8.1Q2.6 8 0 11Z")),
            Mark(color: 0x332d3f, shape: .outline("M20 0H13Q11.3 5.2 12.7 7Q14.4 8.8 16.5 8.4Q18 9.6 20 13Z")),
        ]),
        .hachiware: CatFur(base: (0x3b4052, 0x12141d), edge: (0x8c96b4, 0.6), eye: (0xf0fbb0, 0x97c93b), mouth: 0x3a3f52, marks: [
            Mark(color: 0xfbfaf6, shape: .outline(
                "M10 6.7Q10.4 10.6 11.6 12Q12.6 13 14.9 12.9Q17 12.8 19 11.6L18 20H2L1 11.6Q3 12.8 5.1 12.9Q7.4 13 8.4 12Q9.6 10.6 10 6.7Z")),
        ]),
        .shiro: CatFur(base: (0xffffff, 0xdde5f1), edge: (0x3c5078, 0.4), eye: (0x86cdf8, 0x1f6fc4), mouth: 0x7b86a3, marks: [
            Mark(color: 0xf6c7c4, shape: .outline("M2.5 4.4L5 6L3.2 7.6ZM17.5 4.4L15 6L16.8 7.6Z")),
        ]),
        .saba: CatFur(base: (0xc2cad6, 0x8692a5), edge: (0x28344a, 0.5), eye: (0x3c465c, 0x141a28), mouth: 0x3f4a60,
                      marks: [muzzle(0xf3f5f8), stripes(0x59657a)]),
    ]

    private static func muzzle(_ color: Int) -> Mark {
        Mark(color: color, shape: NSBezierPath(ovalIn: NSRect(x: 6.1, y: 12, width: 7.8, height: 5.2)))
    }

    private static func stripes(_ color: Int) -> Mark {
        Mark(color: color, shape: .outline("""
            M9.45 4.9H10.55L10.2 8Q10 8.6 9.8 8Z\
            M7.3 4.9L8.3 4.9Q8.35 6.7 8.85 7.7Q8 7.6 7.7 6.8Z\
            M12.7 4.9L11.7 4.9Q11.65 6.7 11.15 7.7Q12 7.6 12.3 6.8Z\
            M.8 8.9Q3 8.9 4.5 9.8Q3 10 1 10.1Z\
            M1.2 11.5Q3.4 11.3 4.8 12.1Q3.4 12.5 1.6 12.9Z\
            M19.2 8.9Q17 8.9 15.5 9.8Q17 10 19 10.1Z\
            M18.8 11.5Q16.6 11.3 15.2 12.1Q16.6 12.5 18.4 12.9Z
            """))
    }
}

/// The parts that all cats have, in the coordinates of the icon in the menu bar: 20 × 20 with the origin at the top.
@MainActor
enum CatShape {
    static let head = NSBezierPath.outline(
        "M1 3.5Q.95 2.5 2.1 3L6.1 5.6Q10 5.2 13.9 5.6L17.9 3Q19.05 2.5 19 3.5L18.45 10.3Q17.9 17.5 10 17.5Q2.1 17.5 1.55 10.3Z")
    static let mouth = NSBezierPath.outline("M8.9 12.75Q9.45 13.6 10 12.85Q10.55 13.6 11.1 12.75")
    static let closedEyes = NSBezierPath.outline("M5.8 10.5Q7.05 11.8 8.3 10.5M11.7 10.5Q12.95 11.8 14.2 10.5")
    static let eyes: [NSPoint] = [NSPoint(x: 7.05, y: 10.4), NSPoint(x: 12.95, y: 10.4)]
    static let plus = NSBezierPath.outline("M10 8.7V13.9M7.4 11.3H12.6")
    /// The middle of the lower edge of the head.
    static let chin = NSPoint(x: 10, y: 17.5)
    /// The size of one unit on the cat in use, in points.
    static let unit: CGFloat = 7.33

    /// From these coordinates to those of a view that is not flipped, with the chin on `chin`.
    static func placed(chin: NSPoint, unit: CGFloat) -> AffineTransform {
        AffineTransform(m11: unit, m12: 0, m21: 0, m22: -unit, tX: chin.x - Self.chin.x * unit, tY: chin.y + Self.chin.y * unit)
    }
}

/// Draws the head of a cat without its bell.
@MainActor
struct CatHead {
    let coat: Coat
    /// A drag is over the cat.
    var isTargeted = false
    var isAsleep = false

    /// `place` leads from the coordinates of the icon to those of the view.
    func draw(at place: AffineTransform, scale: CGFloat) {
        let fur = CatFur.of(coat)
        let head = CatShape.head.placed(place)
        NSGradient(starting: NSColor(rgb: fur.base.0), ending: NSColor(rgb: fur.base.1))?.draw(in: head, angle: -70)
        NSGraphicsContext.saveGraphicsState()
        head.addClip()
        for mark in fur.marks {
            NSColor(rgb: mark.color).setFill()
            mark.shape.placed(place).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        // Dark fur needs an edge on a dark background, and bright fur on a bright one.
        (isTargeted ? NSColor.controlAccentColor : NSColor(rgb: fur.edge.color, alpha: increasesContrast ? 1 : fur.edge.alpha)).setStroke()
        head.lineWidth = isTargeted ? 3 : increasesContrast ? 2 : 1
        head.lineJoinStyle = .round
        head.stroke()

        if isAsleep {
            let eyes = CatShape.closedEyes.placed(place)
            eyes.lineWidth = 3.1 * scale
            eyes.lineCapStyle = .round
            NSColor(rgb: fur.eye.1).setStroke()
            eyes.stroke()
        } else {
            let size = NSSize(width: 7.2 * scale, height: (isTargeted ? 14 : 11.9) * scale)
            for eye in CatShape.eyes.map(place.transform) {
                NSGradient(starting: NSColor(rgb: fur.eye.0), ending: NSColor(rgb: fur.eye.1))?.draw(in: NSBezierPath(ovalIn: NSRect(
                    x: eye.x - size.width, y: eye.y - size.height, width: size.width * 2, height: size.height * 2)), angle: -90)
            }
        }
        let mouth = CatShape.mouth.placed(place)
        mouth.lineWidth = 2.6 * scale
        mouth.lineCapStyle = .round
        mouth.lineJoinStyle = .round
        NSColor(rgb: fur.mouth).setStroke()
        mouth.stroke()
    }

    /// The head alone, as it is under the pointer while it is dragged.
    func image(scale: CGFloat) -> NSImage {
        let unit = CatShape.unit * scale
        return NSImage(size: NSSize(width: 20 * unit, height: 17 * unit), flipped: false) { bounds in
            MainActor.assumeIsolated {
                draw(at: CatShape.placed(chin: NSPoint(x: bounds.midX, y: unit), unit: unit), scale: scale)
            }
            return true
        }
    }
}

extension NSBezierPath {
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
