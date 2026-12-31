import AppKit

/// Both drawing and hit testing start with the same silhouette. Only the picture moves during a drag.
@MainActor
struct CatShape {
    static let chin = CGPoint(x: 72, y: 112)
    static let plus = NSBezierPath.outline("M72 45V83M53 64H91")

    static func transform(chin: NSPoint, scale: CGFloat) -> AffineTransform {
        AffineTransform(m11: scale, m12: 0, m21: 0, m22: -scale, tX: chin.x - Self.chin.x * scale, tY: chin.y + Self.chin.y * scale)
    }

    var pose = CatPose.still

    func ear(_ right: Bool) -> CGPoint {
        let lift = pose.alert * (1 - min(1, abs(pose.tilt) / 8))
        return pose.point(right ? 137 + 2 * lift : 7 - 2 * lift, 4.5 - pose.alert * 2 - 3 * lift, -7)
    }

    var outline: NSBezierPath {
        let p = pose.point
        let corners = [p(15, 72, -11), ear(false), p(45, 24, 8), p(72, 24 + 5 * pose.alert, 14),
                       p(99, 24, 8), ear(true), p(129, 72, -11), p(110, 99, 1), p(72, 112, 8), p(34, 99, 1)]
        let path = NSBezierPath()
        for (index, corner) in corners.enumerated() {
            func toward(_ other: CGPoint) -> CGPoint {
                let dx = other.x - corner.x, dy = other.y - corner.y
                let k = min(0.4, 5.5 / hypot(dx, dy))
                return CGPoint(x: corner.x + k * dx, y: corner.y + k * dy)
            }
            let start = toward(corners[(index + corners.count - 1) % corners.count])
            if index == 0 { path.move(to: start) } else { path.line(to: start) }
            path.curve(to: toward(corners[(index + 1) % corners.count]), controlPoint: corner)
        }
        path.close()
        return path
    }
}

/// Draws every series at the same chin point. Glazed clay also serves as the fallback for the GPU.
@MainActor
struct CatHead {
    let coat: Coat
    var design = CatDesign.classic
    var isTargeted = false
    var isAsleep = false
    var pose = CatPose.still
    var act = CatAct.rest
    /// The open shelf lies right above the ears, so there is no room for a leap.
    var isUnderShelf = false

    var night: Bool { coat == .kuro || coat == .hachiware }
    var shape: CatShape { CatShape(pose: pose) }

    func draw(at chin: NSPoint, scale: CGFloat, contrast: Bool = false) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let g = NSGraphicsContext.current!.cgContext
        // The same shadow sets every pale coat off from a bright page.
        g.setShadow(offset: CGSize(width: 0.8 * scale, height: -1.8 * scale), blur: 4 * scale,
                    color: NSColor(rgb: 0x1a122e, alpha: 0.6).cgColor)
        g.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { g.endTransparencyLayer() }
        if let figure = design.figure, CatStudio.draw(self, by: figure, at: chin, scale: scale, contrast: contrast) { return }
        g.translateBy(x: chin.x, y: chin.y)
        g.scaleBy(x: scale, y: -scale)
        g.translateBy(x: -72, y: -112)
        if design == .matte {
            MatteCat(cat: self, g: g).draw(scale: scale, contrast: contrast)
        } else {
            paint(in: g, fine: scale > 0.9, contrast: contrast)
        }
    }

    /// Glazed clay, also used for the app icon in the same top-down coordinates.
    func paint(in g: CGContext, fine: Bool, tiny: Int? = nil, contrast: Bool = false) {
        let outline = shape.outline
        let fur = CatFur.forCoat(coat)
        g.saveGState()
        outline.addClip()
        drawPainting(fur, in: g)
        for right in [false, true] {
            facets(right: right, fur: fur)
        }
        if tiny == nil {
            let p = pose.point
            reflection(in: g, at: p(50, 34, 17), fine: fine)
            foot(NSBezierPath(points: [p(34, 99, 1), p(72, 112, 8), p(110, 99, 1)]), fur: fur)
        }
        for right in [false, true] { eye(right: right, tiny: tiny) }
        g.restoreGState()
        outline.stroke(fur.rim, width: tiny == nil ? 1 : 3, alpha: night ? 0.85 : 0.6)
        if let ring = ring(contrast: contrast) { outline.stroke(ring.rgb, width: ring.width) }
        let w: CGFloat = tiny == nil ? 5.5 : 8
        let nose = NSBezierPath(points: [pose.point(72 - w, 76, 31), pose.point(72 + w, 76, 31), pose.point(72, 82, 31)], closed: true)
        nose.shade(coat == .kuro ? Self.gold : [0xb75545, 0x74302a])
        nose.stroke(coat == .kuro ? 0xf0c251 : 0x74302a, width: 0.8)
    }

    /// The line around a cat that takes a drop, or that has to stand out.
    func ring(contrast: Bool) -> (rgb: Int, width: CGFloat)? {
        isTargeted ? (0x0a7aff, 3) : contrast ? (night ? 0xc9cff1 : 0x563d36, 2) : nil
    }

    /// The bare clay below the glaze, where the figurine stands.
    private func foot(_ line: NSBezierPath, fur: CatFur) {
        line.stroke(0x331a12, width: 9, alpha: 0.15)
        line.stroke(fur.rim, width: 5, alpha: 0.35)
        line.stroke(0xc59771, width: 3.2, alpha: night ? 0.48 : 0.82)
    }

    private func drawPainting(_ fur: CatFur, in g: CGContext) {
        g.saveGState()
        // The painted surface turns with the face, with a little extra room beyond the silhouette.
        g.translateBy(x: 3 * pose.turn, y: -2 * pose.nod + 120)
        g.scaleBy(x: 1, y: -1)
        g.draw(fur.painting, in: CGRect(x: 0, y: -8, width: 144, height: 136))
        g.restoreGState()
    }

    private func facets(right: Bool, fur: CatFur) {
        func p(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CGPoint { pose.point(right ? 144 - x : x, y, z) }
        let tip = shape.ear(right), brow = p(45, 24, 8), temple = p(18, 46, 1)
        let side = p(15, 72, -11), cheek = p(40, 75, 14), jaw = p(34, 99, 1)
        let nose = p(72, 78, 30), middle = p(72, 24 + 5 * pose.alert, 14), chin = p(72, 112, 8)
        let ear = NSBezierPath(points: [tip, brow, temple], closed: true)
        ear.shade(fur.ear, angle: right ? 155 : 25)
        if night {
            NSGraphicsContext.saveGraphicsState()
            ear.addClip()
            let color = NSColor(rgb: 0x120f3c, alpha: 0.75)
            NSGradient(starting: color, ending: color.withAlphaComponent(0))?
                .draw(fromCenter: p(24, 29, 0), radius: 0, toCenter: p(24, 29, 0), radius: 24, options: [])
            // The same streaks continue over the hollow of the ear.
            let g = NSGraphicsContext.current!.cgContext
            g.setAlpha(0.46)
            drawPainting(fur, in: g)
            NSGraphicsContext.restoreGraphicsState()
        }
        let shadow = night ? 0x08071d : 0x62301c
        NSBezierPath(points: [tip, p(23, 26, -1), temple]).fill(shadow, alpha: 0.16)
        NSBezierPath(points: [tip, temple, side]).fill(shadow, alpha: 0.33)
        NSBezierPath(points: [side, cheek, jaw]).fill(shadow, alpha: right ? 0.22 : 0.12)
        NSBezierPath(points: [jaw, cheek, nose]).fill(shadow, alpha: 0.14)
        NSBezierPath(points: [jaw, nose, chin]).fill(right ? shadow : 0xffead7, alpha: night ? 0.04 : 0.10)
        NSBezierPath(points: [brow, middle, nose]).fill(right ? shadow : 0xffffff, alpha: right ? 0.13 : 0.07)
        if right { NSBezierPath(points: [tip, nose, chin, jaw, side]).fill(shadow, alpha: night ? 0.2 : 0.08) }

        let seam = NSBezierPath(points: [tip, temple, cheek, nose, brow])
        if night {
            let glaze = NSBezierPath(points: [nose, cheek, jaw, nose, chin])
            for width: CGFloat in [5, 3, 1.8] { glaze.stroke(0xc28654, width: width, alpha: 0.025) }
        }
        let pool = coat == .shiro ? 0x4aaca2 : shadow
        for width: CGFloat in [7, 4, 2] {
            seam.stroke(pool, width: width, alpha: coat == .shiro ? 0.08 : 0.035)
        }
        seam.stroke(night ? 0xffc981 : 0xffffff, width: 0.65, alpha: night ? 0.30 : 0.68)
        NSBezierPath(points: [middle, nose, chin]).stroke(night ? 0xffc981 : 0xffffff, width: 0.8, alpha: night ? 0.25 : 0.85)
        NSBezierPath(points: [side, tip, brow, middle]).stroke(0xffffff, width: 2.6, alpha: right ? 0.24 : 0.42)
    }

    private func reflection(in g: CGContext, at center: CGPoint, fine: Bool) {
        g.saveGState()
        defer { g.restoreGState() }
        g.translateBy(x: center.x - 15 * pose.turn, y: center.y - 9 * pose.nod)
        g.rotate(by: -0.20)
        g.saveGState()
        g.scaleBy(x: night ? 45 : 29, y: night ? 37 : 20)
        NSGradient(starting: NSColor(rgb: 0xe7efff, alpha: night ? 0.30 : 0.54), ending: NSColor(rgb: 0xe7efff, alpha: 0))?
            .draw(fromCenter: .zero, radius: 0, toCenter: .zero, radius: 1, options: [])
        g.restoreGState()
        guard fine else { return }
        // Two panes of a window reflected in the glaze, fading towards the bottom.
        g.concatenate(CGAffineTransform(a: 1, b: 0.03, c: 0.12, d: 1, tx: 0, ty: 0))
        g.setShadow(offset: .zero, blur: 4, color: NSColor.white.withAlphaComponent(0.45).cgColor)
        for x in (night ? [-17, -3] : [-3]) {
            let pane = NSBezierPath(roundedRect: CGRect(x: x, y: -14, width: 13, height: 26), xRadius: 2, yRadius: 3)
            NSGradient(starting: .white.withAlphaComponent(0.38), ending: .white.withAlphaComponent(0.01))?.draw(in: pane, angle: 90)
        }
        NSBezierPath.outline("M-18 -2L10 0").stroke(0x2c3158, width: 1.5, alpha: night ? 0.18 : 0.06)
    }

    private static let gold = [0xfff2bd, 0xf3c955, 0xd99a2b, 0xf0c251, 0xb87a1e]

    private func eye(right: Bool, tiny: Int?) {
        let gold = night || coat == .mike && right
        let k = pose.alert
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let grow: CGFloat = tiny == nil ? 1 : 1.3
            let x = 43 + (x - 43) * grow
            return pose.point(right ? 144 - x : x, 61 + (y - 61) * grow, 13)
        }
        if isAsleep {
            NSBezierPath(points: [p(31, 60), p(44, 65), p(55, 61)]).stroke(gold ? 0xf0bf4c : 0x3a2320, width: 3)
        } else {
            let eye = NSBezierPath(points: [p(28 - 0.5 * k, 54 - k), p(57 - 0.5 * k, 60 - 4.5 * k),
                                           p(45, 68 + 3 * k), p(35 - 1.5 * k, 65 + 1.5 * k)], closed: true)
            eye.stroke(gold ? 0x060616 : 0x3a1e16, width: 2.4, alpha: gold ? 0.55 : 0.25)
            eye.shade(gold ? Self.gold : [0x4a2a2a, 0x1b1118], angle: gold ? 48 : 90)
            eye.stroke(gold ? 0xf0bf4c : 0x2a181c, width: 0.85)
            guard tiny != 16 else { return }
            NSGraphicsContext.saveGraphicsState()
            eye.addClip()
            let pupil = NSBezierPath(points: [p(40 - 3 * k, 56 - 2.5 * k), p(48 + 2 * k, 58 - k), p(44, 66 + 3 * k)])
            pupil.transform(using: AffineTransform(translationByX: pose.gaze.x * 5, byY: pose.gaze.y * 2.5))
            pupil.fill(gold ? 0x14132e : 0xffba54)
            let reflection = p(right ? 51 : 39, right ? 62 : 58.5)
            NSBezierPath(ovalIn: CGRect(x: reflection.x - 1.3, y: reflection.y - 0.8, width: 2.6, height: 1.6)).fill(0xffffff, alpha: 0.9)
            NSGraphicsContext.restoreGraphicsState()
        }
        if tiny == nil {
            func whisker(_ x: CGFloat, _ y: CGFloat, _ end: CGPoint, gold: Bool) {
                let line = NSBezierPath(points: [p(x, y + 0.7), p(x, y - 0.7), end], closed: true)
                let color = gold ? 0xe2bb62 : 0x4a2a20
                line.fill(color)
                line.stroke(color, width: 0.56)
            }
            whisker(17, 74, p(32, 76), gold: gold)
            whisker(24, 82, p(35, 80), gold: coat == .kuro)
        }
    }

    func image(scale: CGFloat) -> NSImage {
        // With room for the shadow on every side.
        NSImage(size: NSSize(width: 152 * scale, height: 128 * scale), flipped: false) { bounds in
            MainActor.assumeIsolated { draw(at: NSPoint(x: bounds.midX, y: 11 * scale), scale: scale) }
            return true
        }
    }
}
