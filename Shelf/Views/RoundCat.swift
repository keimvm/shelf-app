import AppKit

/// A cat as soft as a rice cake, in the same clay and glaze. Its cheeks settle towards the floor, and its eyes are
/// large, low and far apart. The icon in the menu bar has the same outline.
extension CatShape {
    /// Cubic curves from the forehead over the left ear and cheek to the chin. The right side mirrors them.
    private static let half = [(72, 27), (66, 27), (60, 27), (54, 28.5), (47, 18), (38, 10), (32, 9), (25, 8), (21, 18), (21, 45),
                               (12, 56), (6, 70), (6, 84), (6, 104), (26, 112), (72, 112)].map { CGPoint(x: $0.0, y: $0.1) }

    var round: NSBezierPath {
        // The edge of a ball stays where it is while the face turns. Only the ears are further back.
        let left = Self.half.map { place($0, depth: { -8 * $0 }) }
        let right = Self.half.map { place(CGPoint(x: 144 - $0.x, y: $0.y), depth: { -8 * $0 }) }
        let path = NSBezierPath()
        path.move(to: left[0])
        for i in stride(from: 1, to: left.count, by: 3) {
            path.curve(to: left[i + 2], controlPoint1: left[i], controlPoint2: left[i + 1])
        }
        for i in stride(from: right.count - 2, to: 0, by: -3) {
            path.curve(to: right[i - 2], controlPoint1: right[i], controlPoint2: right[i - 1])
        }
        path.close()
        return path
    }

    /// The face is a ball. Whatever is nearer to the nose moves further when it turns.
    func onBall(_ point: CGPoint) -> CGPoint {
        let x = (point.x - 72) / 66, y = (point.y - 74) / 46
        return place(point, depth: { _ in max(-8, 30 * (1 - x * x - y * y)) })
    }

    /// The depth depends on how far up the ear the point is, from 0 on the head to 1 at the tip. The tip rises the most.
    private func place(_ point: CGPoint, depth: (CGFloat) -> CGFloat) -> CGPoint {
        let ear = max(0, (27 - point.y) / 18), lift = earLift
        return pose.point(point.x + (point.x < 72 ? -ear : ear) * lift.dx, point.y - ear * lift.dy, depth(ear))
    }

    /// Lay a flat drawing on the ball.
    func wrap(_ flat: NSBezierPath, mirrored: Bool = false) -> NSBezierPath {
        let path = NSBezierPath()
        var points = [NSPoint](repeating: .zero, count: 3)
        func point(_ i: Int) -> CGPoint { onBall(CGPoint(x: mirrored ? 144 - points[i].x : points[i].x, y: points[i].y)) }
        for index in 0..<flat.elementCount {
            switch flat.element(at: index, associatedPoints: &points) {
            case .moveTo: path.move(to: point(0))
            case .lineTo: path.line(to: point(0))
            case .cubicCurveTo: path.curve(to: point(2), controlPoint1: point(0), controlPoint2: point(1))
            case .quadraticCurveTo: path.curve(to: point(1), controlPoint: point(0))
            case .closePath: path.close()
            @unknown default: preconditionFailure("Unknown element in a drawing")
            }
        }
        return path
    }
}

extension CatHead {
    func paintRound(_ fur: CatFur, in g: CGContext, fine: Bool) {
        let shape = shape
        func draw(_ letters: String, mirrored: Bool = false) -> NSBezierPath { shape.wrap(.outline(letters), mirrored: mirrored) }
        func glow(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, _ rgb: Int, alpha: CGFloat) {
            let center = shape.onBall(CGPoint(x: x, y: y))
            NSGradient(starting: NSColor(rgb: rgb, alpha: alpha), ending: NSColor(rgb: rgb, alpha: 0))?
                .draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
        }
        let shadow = night ? 0x08071d : 0x62301c

        // The painted chin of these coats has the corners of the folded face. Cover it, also while the head nods.
        if coat == .chatora || coat == .saba {
            let muzzle = draw("M72 60Q77 60 80 66Q84 73 94 75Q114 80 114 100Q114 129 72 129Q30 129 30 100Q30 80 50 75Q60 73 64 66Q67 60 72 60Z")
            muzzle.stroke(shadow, width: 2.4, alpha: 0.10)
            muzzle.fill(coat == .saba ? 0xf3f4f1 : 0xfff3dc)
        }
        for right in [false, true] {
            let ear = draw("M27 41Q24 16 32 15.5Q38 16 47 30Q35 33 27 41Z", mirrored: right)
            ear.stroke(shadow, width: 3, alpha: 0.14)
            ear.shade(fur.ear, angle: right ? 110 : 70)
        }
        // Rounded all the way to the edge, so there is a single soft shade in place of the facets.
        NSGradient(colors: [NSColor(rgb: shadow, alpha: 0), NSColor(rgb: shadow, alpha: 0.05), NSColor(rgb: shadow, alpha: night ? 0.5 : 0.3)],
                   atLocations: [0, 0.6, 1], colorSpace: .sRGB)?
            .draw(fromCenter: CGPoint(x: 60, y: 54), radius: 10, toCenter: CGPoint(x: 70, y: 64), radius: 76, options: .drawsAfterEndingLocation)
        shape.outline.stroke(0xffffff, width: 3, alpha: night ? 0.16 : 0.4)
        reflection(in: g, at: pose.point(63, 43, 17), fine: fine)
        foot(draw("M20 104Q34 112 72 112Q110 112 124 104"), fur: fur)

        for right in [false, true] {
            glow(right ? 122 : 22, 88, radius: 13, night ? 0xe07a9a : 0xf0705a, alpha: night ? 0.34 : 0.42)
            roundEye(right: right)
            for whisker in ["M12 86Q18 86 24 88", "M14 96Q20 94 25 94"] {
                draw(whisker, mirrored: right).stroke(coat == .kuro ? 0xe2bb62 : 0x4a2a20, width: 1.5, alpha: 0.85)
            }
        }
        let line = coat == .kuro ? 0xf0c251 : 0x74302a
        draw("M64 87Q68.5 92.5 72 87.5Q75.5 92.5 80 87").stroke(line, width: 2)
        let nose = draw("M66 79Q72 77 78 79Q77 84 72 86Q67 84 66 79Z")
        nose.shade(coat == .kuro ? Self.gold : [0xd9806c, 0xa8483c])
        nose.stroke(line, width: 0.8)
    }

    private func roundEye(right: Bool) {
        let shape = shape, k = pose.alert
        let gold = night || coat == .mike && right
        if isAsleep {
            let lid = shape.wrap(.outline("M28 68Q40 82 52 68"), mirrored: right)
            // Gold needs an edge where it crosses white fur.
            if gold { lid.stroke(0x060616, width: 5.2, alpha: 0.55) }
            lid.stroke(gold ? 0xf0bf4c : 0x3a2320, width: 3.4)
            return
        }
        // A pupil and the light on it are the same way round in both eyes, so these are placed and not mirrored.
        func oval(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSBezierPath {
            shape.wrap(NSBezierPath(ovalIn: CGRect(x: (right ? 104 : 40) + x - width, y: 70 + y - height, width: 2 * width, height: 2 * height)))
        }
        let eye = oval(0, 0, 12.5 + k, 13.5 + 1.5 * k)
        eye.stroke(gold ? 0x060616 : 0x3a1e16, width: 3, alpha: gold ? 0.55 : 0.3)
        eye.shade(gold ? Self.gold : [0x6b3518, 0xc07a35], angle: gold ? 48 : 90)
        NSGraphicsContext.saveGraphicsState()
        eye.addClip()
        let x = pose.gaze.x * 4, y = pose.gaze.y * 3
        oval(x, y, (gold ? 7 : 9.5) + k, 10.5 + k).fill(gold ? 0x14132e : 0x1b1118)
        oval(x - 3.2, y - 4.6, 3, 3.6).fill(0xffffff, alpha: 0.95)
        oval(x + 3.6, y + 5, 1.5, 1.7).fill(0xffffff, alpha: 0.7)
        NSGraphicsContext.restoreGraphicsState()
        eye.stroke(gold ? 0xf0bf4c : 0x2a181c, width: 0.85)
    }
}
