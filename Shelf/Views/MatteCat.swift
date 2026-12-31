import AppKit

/// A matte finish catches broad, soft light. Only the eyes have sharp reflections.
@MainActor
struct MatteCat {
    let cat: CatHead
    let g: CGContext

    /// The forehead and cheek stay put as the ears rise. Use the same curves at rest for hit testing.
    static func outline(_ pose: CatPose) -> NSBezierPath {
        let lift = pose.alert
        let x = 1.6 * lift, y = 3 * lift
        let half: [(CGFloat, CGFloat)] = [
            (72, 19.4),
            (63.7, 19.4), (56.6, 20.4), (50.5, 22.1),
            (42, 13.8), (34 - x, 8 - y), (27.4 - x, 7.3 - 3.7 * lift),
            (22.6 - x, 6.9 - 3.7 * lift), (19.5 - x, 10.3 - y), (18.5 - x, 15.2 - y),
            (16.7 - lift, 24), (17.4, 34.6), (18.8, 40.1),
            (11.5, 48.8), (7.7, 58.8), (7.7, 70.7),
            (7.7, 96.3), (31.2, 112), (72, 112),
        ]
        func left(_ n: Int) -> CGPoint { CGPoint(x: half[n].0, y: half[n].1) }
        func right(_ n: Int) -> CGPoint { CGPoint(x: 144 - half[n].0, y: half[n].1) }
        let path = NSBezierPath()
        path.move(to: left(0))
        for n in stride(from: 3, to: half.count, by: 3) {
            path.curve(to: left(n), controlPoint1: left(n - 2), controlPoint2: left(n - 1))
        }
        for n in stride(from: half.count - 4, through: 0, by: -3) {
            path.curve(to: right(n), controlPoint1: right(n + 2), controlPoint2: right(n + 1))
        }
        path.close()
        return path
    }

    func draw(scale: CGFloat, contrast: Bool) {
        let outline = Self.outline(cat.pose)
        g.saveGState()
        outline.addClip()
        paintCoat()
        for right in [false, true] { ear(right: right, scale: scale) }
        shade(outline, scale: scale)
        g.restoreGState()

        // The muzzle is closer than the eyes. Limit a downward nod to keep it clear of the bell.
        var pose = cat.pose
        pose.nod = pose.roundNod
        for right in [false, true] {
            eye(at: pose.point(right ? 99 : 45, 61, 14), dark: darkSide(right))
        }
        muzzle(at: pose.point(72, 75, 23))

        if let ring = cat.ring(contrast: contrast) {
            outline.stroke(ring.rgb, width: ring.width)
        } else {
            let dark = darkSide(true) && NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            outline.stroke(0x38333a, width: 0.83, alpha: 0.65)
            outline.stroke(0xe8e5dc, width: dark ? (scale < 1 ? 1.8 : 1.23) : 0.62, alpha: dark ? 0.59 : 0.44)
        }
    }

    private func darkSide(_ right: Bool) -> Bool { cat.night || right && cat.coat == .mike }

    private static let muzzlePatch = NSBezierPath.outline("M11 116C15 99 25 90 41 84C58 78 62 69 72 69C82 69 86 78 103 84C119 90 129 99 133 116Z")
    private static let centerStripe = NSBezierPath.outline("M65 13Q66 44 72 44Q78 44 79 13Z")
    private static let stripes = NSBezierPath.outline("M45 14Q48 35 58 38Q60 35 55 16ZM1 65Q27 67 28 73Q26 76 5 74ZM2 85Q20 80 28 82Q28 85 8 92Z")
    private static let ginger = NSBezierPath.outline("M-8 -3H61C62 23 54 38 36 44C26 48 17 49 2 60Z")
    private static let charcoal = NSBezierPath.outline("M82 -3C74 27 76 57 91 72C105 85 126 86 148 75V-3Z")
    private static let blaze = NSBezierPath.outline("M0 92C32 90 53 85 62 62C66 52 69 44 72 44C75 44 78 52 82 62C91 85 112 90 144 92V130H0Z")

    private func paintCoat() {
        let base = switch cat.coat {
        case .kuro: 0x363941
        case .chatora: 0xe3954c
        case .mike: 0xfff7e9
        case .hachiware: 0x3b3b40
        case .shiro: 0xf8f6f0
        case .saba: 0x9da9b7
        }
        NSBezierPath(rect: CGRect(x: 0, y: 0, width: 144, height: 120)).fill(base)
        g.saveGState()
        defer { g.restoreGState() }
        g.translateBy(x: 4 * cat.pose.turn, y: -2 * cat.pose.roundNod)
        switch cat.coat {
        case .chatora, .saba:
            let gray = cat.coat == .saba
            let color = gray ? 0x526477 : 0xa65126
            Self.muzzlePatch.fill(gray ? 0xf5f4ef : 0xfff4d9)
            Self.centerStripe.fill(color)
            Self.stripes.fill(color)
            mirror()
            Self.stripes.fill(color)
        case .mike:
            Self.ginger.fill(0xe19445)
            Self.charcoal.fill(0x434249)
        case .hachiware:
            Self.blaze.fill(0xfef6eb)
        case .kuro, .shiro: break
        }
    }

    private func mirror() {
        g.translateBy(x: 144, y: 0)
        g.scaleBy(x: -1, y: 1)
    }

    // MARK: Matte surfaces

    private static let hollow = NSBezierPath.outline("""
        M23.8 34C22.5 29 22.4 19.6 24.1 16.1C25.5 13.2 27.4 13.1 30.6 14.5C34.4 16.2 40.8 21.4 43 25.1\
        C35.2 28.2 29.1 32.4 25.2 36.4Q24.2 36.9 23.8 34Z
        """)
    private static let earLight = NSBezierPath.outline("M22 39C28 32 37.8 26 45.5 24.7")
    private static let rose = gradient((0, 0x8f5042, 1), (0.54, 0xd38873, 1), (1, 0xf9bca2, 1))
    private static let taupe = gradient((0, 0x292229, 1), (0.54, 0x5f4e51, 1), (1, 0xae8d82, 1))
    private static let fold = gradient((0, 0xffffff, 0.53), (0.55, 0, 0.07), (1, 0x281422, 0.33))
    private static let earDepth = gradient((0.33, 0x160e13, 0.22), (0.58, 0x17111b, 0.28), (0.85, 0x0c0a12, 0.06), (1, 0, 0))
    private static let earGlow = gradient((0, 0xffffff, 0.44), (1, 0xffffff, 0))

    private func ear(right: Bool, scale: CGFloat) {
        g.saveGState()
        defer { g.restoreGState() }
        if right { mirror() }
        g.translateBy(x: -1.1 * cat.pose.alert, y: -2.8 * cat.pose.alert)
        g.setAlpha(right ? 0.5 : 1)
        radial(Self.earGlow, 24, 13, 22, 27)
        g.setAlpha(1)
        radial(Self.earDepth, 30, 23, 14, 17)
        radial(darkSide(right) ? Self.taupe : Self.rose, 33, 29, 14.6, 16, in: Self.hollow)
        linear(Self.fold, 29, 14, 33, 35, in: Self.hollow, stroke: 1.3)
        g.setShadow(offset: .zero, blur: 6 * scale, color: NSColor(rgb: 0x211426, alpha: 0.8).cgColor)
        Self.earLight.stroke(0x211426, width: 2.8, alpha: 0.11)
        g.setShadow(offset: .zero, blur: 0, color: nil)
        Self.earLight.stroke(right ? 0xf3c5b0 : 0xfce6cc, width: 1.7, alpha: 0.18)
    }

    private static func volume(_ strength: CGFloat) -> CGGradient {
        gradient((0, 0xedf1ff, strength), (0.37, 0xe1e6fc, 0.055), (0.48, 0x221b25, 0.012),
                 (0.71, 0x201919, 0.095), (0.89, 0x180f21, 0.23), (1, 0x14101c, 0.39))
    }
    private static let night = volume(0.17), day = volume(0.26)
    private static let cheeks = gradient((0.5, 0x1a1311, 0), (0.8, 0x241e20, 0.065), (0.95, 0x261e21, 0.16), (1, 0x160f19, 0.19))
    private static let bounce = gradient((0, 0xfdd9b3, 0.08), (1, 0xe5dfff, 0))
    private static let rim = gradient((0, 0xffffff, 0.65), (0.34, 0xffffff, 0.15), (0.73, 0xffffff, 0.04), (0.98, 0xd0d8ff, 0.37))

    private func shade(_ outline: NSBezierPath, scale: CGFloat) {
        radial(cat.night ? Self.night : Self.day, 45, 35, 104, 85, extend: true)
        radial(Self.cheeks, 72, 65, 66, 48, extend: true)
        radial(Self.bounce, 85, 97, 63, 28)
        // Cast a shadow into the head from outside. Only the soft falloff is inside the clip.
        g.saveGState()
        g.setShadow(offset: .zero, blur: 11 * scale, color: NSColor(rgb: 0x100f19, alpha: 0.58).cgColor)
        g.addRect(CGRect(x: -24, y: -24, width: 192, height: 168))
        g.addPath(outline.cgPath)
        g.setFillColor(NSColor(rgb: 0x100f19).cgColor)
        g.fillPath(using: .evenOdd)
        g.restoreGState()
        g.setShadow(offset: .zero, blur: 6 * scale, color: NSColor.white.cgColor)
        g.beginTransparencyLayer(auxiliaryInfo: nil)
        linear(Self.rim, 12, 23, 114, 103, in: outline, stroke: 2.2)
        g.endTransparencyLayer()
    }

    // MARK: Eyes and muzzle

    private static let lid = NSBezierPath.outline("M-9 -0.4C-6 6.3 6 6.3 9 -0.4")
    private static let socket = gradient((0.25, 0x080814, 0.67), (0.62, 0x120a10, 0.54), (0.8, 0x120c20, 0.18), (1, 0x100d1c, 0))
    private static let amber = gradient((0, 0x67462a, 1), (0.4, 0xb57b36, 1), (0.72, 0xefb959, 1), (1, 0xfff0ac, 1))
    private static let pupil = gradient((0, 0x424244, 1), (0.4, 0x141318, 1), (0.71, 0x09080c, 1), (0.95, 0x241d1d, 1), (1, 0x524335, 1))
    private static let gleam = gradient((0, 0xffffff, 0.6), (1, 0xffffff, 0))

    private func eye(at center: CGPoint, dark: Bool) {
        g.saveGState()
        defer { g.restoreGState() }
        g.translateBy(x: center.x, y: center.y)
        if cat.isAsleep {
            Self.lid.placed(AffineTransform(translationByX: 0, byY: 1.35)).stroke(0xfffceb, width: 4, alpha: 0.25)
            Self.lid.stroke(0x151319, width: 4.15, alpha: 0.22)
            Self.lid.stroke(dark ? 0xf3d29a : 0x382623, width: 2.9)
            return
        }
        radial(Self.socket, 0, -1, 14.5, 15)
        oval(0, 1, 10.6, 11.1).fill(0xfff1d4, alpha: 0.16)
        oval(0, 0, 10.3, 11.1).fill(0x151318)
        let iris = oval(0, 0.25, 9.72, 10.4)
        if dark {
            linear(Self.amber, -3, -10, 2, 10, in: iris)
        } else {
            iris.fill(cat.coat == .saba ? 0x9aada5 : 0xb78146)
        }
        iris.addClip()
        let look = cat.pose.gaze, alert = cat.pose.alert
        let pupil = oval(1.05 * look.x, -0.7 + 1.2 * look.y, 7.6 + 0.6 * alert, 8.9 + 0.35 * alert)
        radial(Self.pupil, -2, -4, 12, 14, in: pupil)
        linear(Self.gleam, -6, -9, -3, -2, in: oval(-1.25, -3.3, 6.2, 5.9))
        oval(-3.35, -5.3, 1.9, 1.67).fill(0xffffff, alpha: 0.9)
        oval(3.6, 5.35, 1.1, 0.61).fill(0xffedc5, alpha: 0.46)
    }

    private static let mouth = NSBezierPath.outline("M72 77V79C72 82 67 84 64.8 81.5M72 79C72 82 77 84 79.2 81.5")
    private static let nose = NSBezierPath.outline("M66.9 73.3C66.9 71 77.1 71 77.1 73.3C77.1 75.2 73.7 78.3 72 78.3C70.3 78.3 66.9 75.2 66.9 73.3Z")
    private static let glow = gradient((0, 0xfff6e4, 0.23), (1, 0xfffae9, 0))
    private static let pink = gradient((0, 0xd3a698, 1), (0.65, 0xac7f76, 1), (1, 0x704d4b, 1))
    private static let coral = gradient((0, 0xd68e78, 1), (0.65, 0xac6156, 1), (1, 0x713434, 1))

    private func muzzle(at center: CGPoint) {
        g.saveGState()
        defer { g.restoreGState() }
        g.translateBy(x: center.x - 72, y: center.y - 75)
        let black = cat.coat == .kuro
        g.setAlpha(black ? 0.48 : 1)
        radial(Self.glow, 70, 77, 29, 18)
        g.setAlpha(1)
        Self.mouth.placed(AffineTransform(translationByX: 0, byY: 0.85)).stroke(0xffffff, width: 1.7, alpha: 0.18)
        Self.mouth.stroke(black ? 0x100e14 : 0x613d36, width: 1.7, alpha: 0.94)
        radial(black ? Self.pink : Self.coral, 70, 73, 6, 5.7, in: Self.nose)
        Self.nose.stroke(black ? 0x23171d : 0x7a443d, width: 0.77)
        oval(70.75, 73.05, 1.8, 0.54).fill(0xfff6ed, alpha: 0.45)
    }

    // MARK: Drawing in head coordinates

    private func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry))
    }

    private static func gradient(_ stops: (CGFloat, Int, CGFloat)...) -> CGGradient {
        let colors = stops.map { NSColor(rgb: $0.1, alpha: $0.2).cgColor }
        return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                          locations: stops.map(\.0))!
    }

    private func radial(_ gradient: CGGradient, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat,
                        in path: NSBezierPath? = nil, extend: Bool = false) {
        g.saveGState()
        defer { g.restoreGState() }
        path?.addClip()
        g.translateBy(x: x, y: y)
        g.scaleBy(x: rx, y: ry)
        g.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1,
                             options: path == nil && !extend ? [] : [.drawsAfterEndLocation])
    }

    private func linear(_ gradient: CGGradient, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat,
                        in path: NSBezierPath, stroke: CGFloat = 0) {
        g.saveGState()
        defer { g.restoreGState() }
        g.addPath(path.cgPath)
        if stroke > 0 {
            g.setLineWidth(stroke)
            g.setLineJoin(.round)
            g.replacePathWithStrokedPath()
        }
        g.clip()
        g.drawLinearGradient(gradient, start: CGPoint(x: x1, y: y1), end: CGPoint(x: x2, y: y2),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
}
