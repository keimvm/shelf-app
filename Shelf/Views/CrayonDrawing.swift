import simd

/// The part of the drawing that stays the same: a cat on cut paper, colored in with its coat.
struct CrayonDrawing {
    private(set) var sketch = CrayonSketch()
    /// Ranges of the ribs, from the back to the front.
    let shadows, papers, head, paws: Range<Int>

    /// The colors of everything but the fur. A paw without one is left white.
    struct Look {
        let line, ear: Int
        var paw: (below: Int, above: Int)?
        var toe: Int?
        var pad = 0xf58c93
        var pawLine: Float = 3

        static func of(_ coat: Coat) -> Look {
            switch coat {
            case .kuro: Look(line: 0x241d2b, ear: 0xd98a94, paw: (0x7d77a0, 0x564c6b), toe: 0xfff6e6, pawLine: 1.9)
            case .hachiware: Look(line: 0x2b2430, ear: 0xe08f98)
            case .chatora: Look(line: 0x5a2f22, ear: 0xf08a86, paw: (0xffc65a, 0xf2913a), pad: 0xcf4a5c)
            case .mike: Look(line: 0x4d3330, ear: 0xf08a86)
            case .shiro: Look(line: 0x54474c, ear: 0xf6a0a8)
            case .saba: Look(line: 0x353c4d, ear: 0xee9aa2, paw: (0xbccbdb, 0x8398b0))
            }
        }
    }

    private typealias Pen = CrayonSketch.Pen
    static let white = 0xfffaf0
    static let pawPlaces: [SIMD2<Float>] = [SIMD2(41, 104), SIMD2(103, 104.4)]

    init(_ coat: Coat) {
        let look = Look.of(coat)
        sketch.shadow(of: Self.sheet)
        for (i, paw) in Self.pawSheets.enumerated() { sketch.shadow(of: paw, on: UInt32(i + 1), height: 4) }
        shadows = 0..<sketch.ribs.count
        for (i, paw) in Self.pawSheets.enumerated() { sketch.paper(paw, Pen(Self.white, on: UInt32(i + 1), height: 4)) }
        sketch.paper(Self.sheet, Pen(Self.white))
        papers = shadows.upperBound..<sketch.ribs.count
        sketch.colorIn(coat)
        sketch.drawEars(look.ear)
        sketch.drawOutline(look.line)
        head = papers.upperBound..<sketch.ribs.count
        sketch.drawPaws(look)
        paws = head.upperBound..<sketch.ribs.count
    }

    // MARK: Shapes

    fileprivate static let body = CrayonLine(through: [
        (10.1, 84), (10, 73), (11.2, 61), (15, 50), (20.6, 40), (23.4, 28), (26.6, 15.6), (31.6, 12.4), (38.4, 17.6), (47, 29.6),
        (58, 28.8), (73, 28.2), (88, 29), (97, 29.8), (105.8, 19), (114, 12.2), (120.4, 12.8), (122, 23), (124.4, 37.4), (129.8, 48),
        (132.9, 59), (134.1, 71), (133.9, 85), (130.8, 97), (121, 104.4), (104, 106.6), (72, 107.4), (40, 106.8), (22, 104.8), (12.6, 96),
    ], step: 1.6, closed: true)
    /// Where the first layer of color ends, just inside the line.
    fileprivate static let inside = body.placed { SIMD2(72, 68) + ($0 - SIMD2(72, 68)) * SIMD2(0.968, 0.955) }
    fileprivate static let sheet = body.grown(by: 5, seed: 2)
    fileprivate static let muzzle = region([
        (72, 74.6), (79, 75.4), (85.4, 79.4), (89.6, 86), (97, 91.4), (103, 99), (104, 112), (40, 112), (41, 99), (47.4, 91.4), (54.6, 86),
        (58.8, 79.4), (65, 75.4),
    ])
    fileprivate static let pawShapes = zip(pawPlaces, [-1, 1] as [Float]).map { place, side in
        CrayonLine(through: [
            (-9.6, 2), (-9 + side * 0.3, -4), (-4.4, -8.3), (1 + side * 0.5, -8.9), (6.4, -7), (9.6, -1.6), (9, 2.8), (5, 4.8), (-5, 4.9),
        ], step: 1.2, closed: true).placed { $0 + place }
    }
    fileprivate static let pawSheets = pawShapes.enumerated().map { $1.grown(by: 4.4, seed: Float($0 + 4)) }

    fileprivate static func region(_ marks: [(Float, Float)]) -> CrayonLine { CrayonLine(through: marks, step: 2, closed: true) }
}

// MARK: - Lines

private extension CrayonSketch {
    /// One go around the head. It starts under the left cheek and passes its own start, as a hand does.
    mutating func drawOutline(_ color: Int) {
        let body = CrayonDrawing.body.points, start = Int((Float(body.count) * 0.93).rounded())
        var round = (body[start...] + body[..<start]).enumerated().map { i, point in
            let uneven = 0.16 * sin(Float(i) / Float(body.count) * 21 + 1)
            return CrayonPoint(at: point.at, pressure: 1 + uneven + 0.14 * simd_smoothstep(50, 104, point.at.y))
        }
        round += round.prefix(9).enumerated().map { i, point in
            CrayonPoint(at: point.at + Float(i) * SIMD2(0.34, 0.1), pressure: point.pressure * (1 - Float(i) * 0.05))
        }
        // Pressed like this the line has no gap in any of the usual sizes.
        stroke(CrayonLine(round), Pen(color, seed: 21), width: 4.4, pressure: 1.22)
    }

    /// A petal of pink that gets lighter towards the tip, and a fold drawn over it.
    mutating func drawEars(_ color: Int) {
        let petals: [[(Float, Float)]] = [[(35, 29.4), (33.4, 25.6), (31.9, 21), (31.4, 18.4)],
                                          [(112.2, 29.8), (113.8, 26.6), (116, 22), (117, 19.4)]]
        let folds: [[(Float, Float)]] = [[(33.6, 30.4), (32.5, 26.6), (31.4, 22), (31.4, 19.4)],
                                         [(113.8, 30.8), (114.9, 27.6), (116.5, 23), (117, 20.4)]]
        func petal(_ marks: [(Float, Float)], _ pressures: [Float]) -> CrayonLine {
            CrayonLine(through: zip(marks, pressures).map { CrayonPoint(at: SIMD2($0.0, $0.1), pressure: $1) }, step: 1)
        }
        for i in 0...1 {
            var pen = Pen(color, seed: Float(31 + i))
            stroke(petal(petals[i], [1.16, 1.02, 0.66, 0.3]), pen, width: 12.4, pressure: 1.1)
            pen.color *= 0.86
            pen.seed += 2
            stroke(petal(folds[i], [1, 1, 0.7, 0.4]), pen, width: 3.4, pressure: 0.7)
        }
    }

    mutating func drawPaws(_ look: CrayonDrawing.Look) {
        for (i, paw) in CrayonDrawing.pawShapes.enumerated() {
            func pen(_ color: Int, _ kind: UInt32 = Pen.crayon, seed: Int, shake: Float = 0.55) -> Pen {
                Pen(color, kind, seed: Float(seed + i), shake: shake, on: UInt32(i + 1), height: 4)
            }
            paper(paw.grown(by: look.pawLine / 2 + 0.7, seed: 0), pen(CrayonDrawing.white, seed: 0))
            if let color = look.paw {
                scribble(.init(angle: 66, gap: 5, inset: 3.6, slip: 0.5, sway: 1.4), pen(color.below, Pen.paint, seed: 40),
                         width: 7, pressure: 0.9, in: [paw])
                scribble(.init(angle: 58, gap: 3.6, inset: 1.8, slip: 0.6), pen(color.above, seed: 44),
                         width: 4.8, pressure: 0.98, in: [paw])
            }
            stroke(CrayonLine(paw.points + paw.points.prefix(3)), pen(look.line, seed: 50, shake: 1), width: look.pawLine, pressure: 1.22)
        }
    }
}

// MARK: - Coats

private extension CrayonSketch {
    mutating func colorIn(_ coat: Coat) {
        let body = CrayonDrawing.body
        func crayon(_ color: Int, seed: Float) -> Pen { Pen(color, seed: seed, shake: 0.55) }
        func paint(_ color: Int, seed: Float) -> Pen { Pen(color, Pen.paint, seed: seed, shake: 0.55) }
        switch coat {
        case .kuro:
            paper(CrayonDrawing.inside, Pen(0x706a97))
            scribble(.init(angle: 124, gap: 5.3, inset: 1.2, bow: -6, sway: 2), crayon(0x483f58, seed: 5),
                     width: 6.8, pressure: 0.97, in: [body])
            // Nothing busy around the eyes.
            let calm = CrayonLine((0..<48).map { i in
                let angle = Float(i) / 48 * 2 * .pi
                return CrayonPoint(at: SIMD2(72 + cos(angle) * 55, 82 + sin(angle) * 24))
            })
            scribble(.init(angle: 12, gap: 3.6, inset: 3, slip: 3, bow: 8), crayon(0x483f58, seed: 14),
                     width: 7.4, pressure: 0.8, in: [calm])
            shade(0x382e4a, pressure: 0.6)
            // The sheen lies over the black, bent round the head and far from the face.
            let sheen: [[(Float, Float)]] = [[(22.4, 66), (24.6, 58), (28.8, 50), (34.6, 43)], [(41, 39.4), (44.6, 37.4), (48.4, 36.4)]]
            for (i, marks) in sheen.enumerated() {
                let pen = Pen(0x8078ab, seed: Float(61 + i), shake: 0.7)
                stroke(CrayonLine(through: marks, step: 1.4), pen, width: 4.4, pressure: 0.9, taper: 0.6)
            }
        case .hachiware:
            shade(0xc9c8e4, pressure: 0.8, to: 0.93)
            let left = [body, CrayonDrawing.region([
                (4, 78), (4, 0), (44, 0), (68, 20), (69, 34), (62, 52), (50, 64), (34, 70), (22, 82), (14, 92),
            ])]
            let right = [body, CrayonDrawing.region([
                (140, 80), (140, 0), (100, 0), (76, 20), (75.5, 34), (82, 52), (94, 64), (110, 70), (122, 82), (130, 94),
            ])]
            for (patch, angles, seed) in [(left, (62, 56), 1), (right, (118, 124), 2)] as [([CrayonLine], (Float, Float), Float)] {
                scribble(.init(angle: angles.0, gap: 6, inset: 5.6, slip: 1.2, sway: 1.4), paint(0x65608f, seed: seed),
                         width: 10.4, pressure: 0.9, in: patch)
                scribble(.init(angle: angles.1, gap: 4.1), crayon(0x3d3450, seed: seed + 3), width: 5.9, pressure: 0.98, in: patch)
            }
        case .mike:
            shade(0xecd6c4, pressure: 0.85, to: 0.93)
            let left = [body, CrayonDrawing.region([
                (4, 74), (4, 0), (46, 0), (62, 20), (60, 40), (48, 54), (32, 60), (20, 74), (10, 84),
            ])]
            let right = [body, CrayonDrawing.region([
                (140, 70), (140, 0), (100, 0), (84, 20), (84, 38), (94, 52), (110, 58), (124, 70), (134, 80),
            ])]
            scribble(.init(angle: 62, gap: 6, inset: 4, slip: 1, sway: 1.4), paint(0xffcb62, seed: 2), width: 8, pressure: 0.9, in: left)
            scribble(.init(angle: 54, gap: 4.3, slip: 2), crayon(0xf28d3c, seed: 4), width: 5.4, pressure: 0.96, in: left)
            scribble(.init(angle: 120, gap: 5.6, inset: 4, slip: 1, sway: 1.4), paint(0xa07f7c, seed: 7),
                     width: 8, pressure: 0.9, in: right)
            scribble(.init(angle: 128, gap: 4.2), crayon(0x5a3f40, seed: 8), width: 5.4, pressure: 1.02, in: right)
        case .shiro:
            shade(0xb4cdf0, pressure: 0.9, to: 0.93)
        case .chatora:
            colorTabby(paint(0xffcb62, seed: 6), crayon(0xf4943c, seed: 9), angles: (66, 58), pressure: 0.92,
                       stripes: 0xb4552a, shade: 0xcf6a26)
        case .saba:
            colorTabby(paint(0xc3d3e4, seed: 6), crayon(0x879cb5, seed: 9), angles: (64, 57), pressure: 0.9,
                       stripes: 0x48566f, shade: 0x5b7090)
        }
    }

    private mutating func colorTabby(_ below: Pen, _ above: Pen, angles: (Float, Float), pressure: Float, stripes: Int, shade color: Int) {
        let muzzle = CrayonDrawing.muzzle
        scribble(.init(angle: angles.0, gap: 6.2, inset: 5, slip: 1.4, sway: 1.4), below, width: 12.4, pressure: 0.9,
                 in: [CrayonDrawing.inside], except: muzzle.grown(by: 2.4, seed: 0))
        scribble(.init(angle: angles.1, gap: 4.6, slip: 2), above, width: 5.5, pressure: pressure, in: [CrayonDrawing.body], except: muzzle)
        var pen = above
        pen.seed = 12
        // A careful line along the white muzzle.
        stroke(CrayonLine(through: [
            (42, 103), (43.4, 97), (48.6, 90.6), (54, 85.4), (57.6, 78.6), (63.6, 73.6), (72, 72.2), (80.4, 73.2), (87, 78.4), (91, 85),
            (98.6, 90.4), (104.4, 97.6), (106, 104),
        ], step: 2), pen, width: 4.6, pressure: 0.9)
        let marks: [[(Float, Float)]] = [
            [(59.5, 31.6), (60.5, 37), (62, 43)], [(72.5, 31.6), (72.8, 40), (72.6, 49.5)], [(86, 32), (85, 37.5), (83, 43.5)],
            [(14.5, 66), (21, 67.5), (27, 70.4)], [(12, 78.4), (18, 78.8), (23.6, 80)],
            [(130.5, 64.5), (124, 66.6), (118, 70)], [(132.4, 77), (126.4, 77.8), (121, 79.6)],
        ]
        for (i, stripe) in marks.enumerated() {
            let pen = Pen(stripes, seed: Float(20 + i), shake: 0.8)
            stroke(CrayonLine(through: stripe, step: 1.6), pen, width: 7, pressure: 1.2, taper: 0.5)
        }
        shade(color, pressure: 0.46)
    }

    /// One long zigzag that follows the outline from the right cheek along the lower edge.
    private mutating func shade(_ color: Int, pressure: Float, to end: Float = 0.7) {
        let body = CrayonDrawing.body, count = Float(body.points.count)
        let first = Int((count * 0.475).rounded()), last = Int((count * end).rounded())
        var dice = CrayonDice(21 * 977), marks: [CrayonPoint] = [], i = first
        while i < last {
            let isOut = marks.count % 2 == 1, bulge = max(0, sin(.pi * min(1, 1.08 * Float(i - first) / Float(last - first))))
            let depth = isOut ? 1.6 + dice.roll() : 3 + (9 + 5 * dice.roll()) * bulge.squareRoot()
            let at = body.points[i].at - body.normal(at: i) * depth + SIMD2(isOut ? 0 : 2.4, 0)
            marks.append(CrayonPoint(at: at, pressure: 0.85 + 0.3 * dice.roll()))
            i += 2 + Int(dice.roll() * 1.6)
        }
        stroke(CrayonLine(through: marks, step: 2), Pen(color, seed: 21, shake: 0.55), width: 3.6, pressure: pressure)
    }
}
