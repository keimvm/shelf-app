import AppKit

/// The colors and the markings under the folds of each cat (F33).
@MainActor
private struct CatFur {
    let base: NSGradient
    let dark: Bool
    let marks: [(NSBezierPath, NSColor)]

    init(_ colors: [Int], dark: Bool = false, marks: [(NSBezierPath, NSColor)] = []) {
        base = NSGradient(colors: colors.map { NSColor(rgb: $0) })!
        self.dark = dark
        self.marks = marks
    }

    static let all: [Coat: CatFur] = [
        .kuro: CatFur([0x373969, 0x23274e, 0x0f122d], dark: true),
        .chatora: tabby([0xfbbf6b, 0xe18a2d], stripes: 0xbd5624, chin: 0xfff6e6),
        .mike: CatFur([0xfffdf7, 0xebe0ce], marks: [
            (.outline("M0 0H72L46 49L13 66Z"), NSColor(rgb: 0xf29740)),
            (.outline("M102 0H144V91L100 75L86 47Z"), NSColor(rgb: 0x292536)),
        ]),
        .hachiware: CatFur([0x3b4052, 0x12141d], dark: true, marks: [
            (.outline("M72 36L87 71L137 87L72 117L7 87L57 71Z"), NSColor(rgb: 0xfff6e6)),
        ]),
        .shiro: CatFur([0xffffff, 0xdde5f1]),
        .saba: tabby([0xc2cad6, 0x8692a5], stripes: 0x45536f, chin: 0xf7f8ff),
    ]

    private static func tabby(_ colors: [Int], stripes: Int, chin: Int) -> CatFur {
        CatFur(colors, marks: [
            (.outline("M43 18H57L62 39ZM63 18H81L72 44ZM87 18H101L82 39ZM0 62L37 72L0 78ZM144 62L107 72L144 78Z"), NSColor(rgb: stripes)),
            (.outline("M72 71L111 100L72 112L33 100Z"), NSColor(rgb: chin)),
        ])
    }
}

/// The folded paper, in points on the large cat with the origin at the top left.
@MainActor
enum CatShape {
    static let chin = NSPoint(x: 72, y: 112)
    static let head = NSBezierPath.outline("M7 9Q6.5 4 11 6L45 24H99L133 6Q137.5 4 137 9L129 72L110 99L72 112L34 99L15 72Z")
    static let plus = NSBezierPath.outline("M72 45V83M53 64H91")

    /// Both drawing and hit testing use this transform, including for the empty outline in the row.
    static func transform(chin: NSPoint, scale: CGFloat) -> AffineTransform {
        AffineTransform(m11: scale, m12: 0, m21: 0, m22: -scale, tX: chin.x - Self.chin.x * scale, tY: chin.y + Self.chin.y * scale)
    }
}

/// Draws the head without its bell. The left and right folds meet at the nose.
@MainActor
struct CatHead {
    let coat: Coat
    var isTargeted = false
    var isAsleep = false

    private static let ear = NSBezierPath.outline("M7 4L45 24L18 46Z")
    private static let tip = NSBezierPath.outline("M7 4L45 24L23 26Z")
    private static let side = NSBezierPath.outline("M6 5L40 75L15 72Z")
    private static let cheek = NSBezierPath.outline("M15 72L40 75L34 99Z")
    private static let jaw = NSBezierPath.outline("M34 99L40 75L72 78L72 112Z")
    private static let chinFold = NSBezierPath.outline("M34 99L72 78L72 112Z")
    private static let seam = NSBezierPath.outline("M8 6L40 75L72 78L45 24")
    private static let forehead = NSBezierPath.outline("M45 24H99L72 78Z")
    private static let highlight = NSBezierPath.outline("M45 24H72V78Z")
    private static let shade = NSBezierPath.outline("M72 78L133 4L152 120H72Z")
    private static let eye = NSBezierPath.outline("M28 54L57 60L45 68L35 65Z")
    private static let wideEye = NSBezierPath.outline("M28 51L57 59L44 70L34 64Z")
    private static let pupil = NSBezierPath.outline("M40 56L48 58L44 66Z")
    private static let closedEye = NSBezierPath.outline("M31 60L44 65L55 61")
    private static let gold = NSGradient(starting: NSColor(rgb: 0xffe481), ending: NSColor(rgb: 0xffae36))!
    private static let ink = NSGradient(starting: NSColor(rgb: 0x482537), ending: NSColor(rgb: 0x161124))!
    private static let whiskers = NSBezierPath.outline("M19 74L31 76M25 82L34 80")
    private static let nose = NSBezierPath.outline("M66.5 76H77.5L72 82Z")

    func draw(at chin: NSPoint, scale: CGFloat) {
        let fur = CatFur.all[coat]!
        let place = CatShape.transform(chin: chin, scale: scale)
        let head = CatShape.head.placed(place)
        var right = place
        right.translate(x: 2 * CatShape.chin.x, y: 0)
        right.scale(x: -1, y: 1)

        NSGraphicsContext.saveGraphicsState()
        head.addClip()
        fur.base.draw(from: place.transform(NSPoint(x: 43, y: 10)), to: place.transform(NSPoint(x: 95, y: 112)),
                      options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
        for (mark, color) in fur.marks {
            color.setFill()
            mark.placed(place).fill()
        }
        for side in [place, right] {
            drawFolds(at: side, dark: fur.dark)
        }
        Self.forehead.placed(place).fill(0xffffff, alpha: 0.08)
        Self.highlight.placed(place).fill(0xffffff, alpha: 0.16)
        Self.shade.placed(place).fill(0x0d0d25, alpha: 0.17)
        for side in [place, right] {
            Self.seam.placed(side).stroke(0xffffff, width: 0.8 * scale, alpha: 0.2)
        }
        NSGraphicsContext.restoreGraphicsState()

        // Keep the outside edge visible on both light and dark desktops, even on the smallest cat.
        let edge = NSColor(rgb: fur.dark ? 0x909bbc : 0x6a4b46, alpha: increasesContrast ? 1 : fur.dark ? 0.72 : 0.51)
        (isTargeted ? NSColor.controlAccentColor : edge).setStroke()
        head.lineWidth = isTargeted ? 3 : increasesContrast ? 2 : 1.1
        head.lineJoinStyle = .round
        head.stroke()

        // The calico's right eye sits on a black patch.
        drawEye(at: place, scale: scale, dark: fur.dark)
        drawEye(at: right, scale: scale, dark: fur.dark || coat == .mike)
        Self.nose.placed(place).fill(coat == .kuro ? 0xfed480 : 0x73382c)
    }

    private func drawFolds(at place: AffineTransform, dark: Bool) {
        let shadow = dark ? 0x050924 : 0x572929
        Self.ear.placed(place).fill(dark ? 0x666ee0 : 0xf29074)
        Self.tip.placed(place).fill(dark ? 0xa9adff : 0xffcd8e)
        Self.side.placed(place).fill(shadow, alpha: 0.45)
        Self.cheek.placed(place).fill(0x8690ed, alpha: 0.22)
        Self.jaw.placed(place).fill(shadow, alpha: 0.37)
        Self.chinFold.placed(place).fill(dark ? 0x505ba7 : 0xfff8d4, alpha: 0.31)
    }

    private func drawEye(at place: AffineTransform, scale: CGFloat, dark: Bool) {
        if isAsleep {
            Self.closedEye.placed(place).stroke(dark ? 0xffca49 : 0x30212a, width: 3.4 * scale)
        } else {
            let eye = (isTargeted ? Self.wideEye : Self.eye).placed(place)
            (dark ? Self.gold : Self.ink).draw(in: eye, angle: -90)
            Self.pupil.placed(place).fill(dark ? 0x1f1b40 : 0xf9ab54)
        }
        Self.whiskers.placed(place).stroke(dark ? 0xc8ceff : 0x3e3135, width: 1.85 * scale, alpha: 0.9)
    }

    /// The head alone, as it is under the pointer while it is dragged.
    func image(scale: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: 144 * scale, height: 120 * scale), flipped: false) { bounds in
            MainActor.assumeIsolated {
                draw(at: NSPoint(x: bounds.midX, y: 7 * scale), scale: scale)
            }
            return true
        }
    }
}

extension NSBezierPath {
    fileprivate func fill(_ rgb: Int, alpha: CGFloat = 1) {
        NSColor(rgb: rgb, alpha: alpha).setFill()
        fill()
    }

    fileprivate func stroke(_ rgb: Int, width: CGFloat, alpha: CGFloat = 1) {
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
