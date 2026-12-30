import AppKit
import Metal
import simd

/// A crayon drawing, cut out of its sheet, that opened its eyes. It is drawn again and again while something happens.
@MainActor
final class CrayonCat: CatFigure {
    static let shared = CrayonCat()
    /// Until the doodles beside a cat that got something are gone.
    nonisolated static let settling = 1.4

    /// With room for doodles that stay where they are while the head tilts.
    let box = CGRect(x: -12, y: -45, width: 170, height: 168)
    private let studio: CatStudio
    private let shaders: CrayonShaders

    private init?() {
        guard let studio = CatStudio.shared, let shaders = CrayonShaders.shared else { return nil }
        (self.studio, self.shaders) = (studio, shaders)
    }

    func picture(of cat: CatHead, density: CGFloat, width: Int, height: Int, ring: (rgb: Int, width: CGFloat)?) -> CGImage? {
        let mood = CrayonMood(cat)
        var face = CrayonFace(cat.coat, mood)
        face.drawUnderPaws()
        let under = 0..<face.sketch.ribs.count
        face.drawOverPaws(isTiny: density < 0.55)
        let over = under.upperBound..<face.sketch.ribs.count
        guard let fur = shaders.furs[cat.coat], let live = CrayonShaders.Buffers(face.sketch, on: shaders.device) else { return nil }
        let size = SIMD2(Float(width), Float(height)) / Float(density)
        // Very small faces are drawn twice as fine and then shrunk, or their thin lines break into dots.
        let sampling: CGFloat = density < 0.7 ? 2 : 1
        var frame = mood.frame(box: SIMD4(Float(box.minX), Float(box.minY), size.x, size.y), density: Float(density * sampling))

        return studio.image(width: width, height: height, sampling: sampling) { encoder in
            encoder.setRenderPipelineState(shaders.pipeline)
            encoder.setFragmentTexture(shaders.relief, index: 0)
            func set(_ ring: SIMD4<Float>) {
                frame.ring = ring
                encoder.setVertexBytes(&frame, length: MemoryLayout<CrayonShaders.Frame>.stride, index: 2)
                encoder.setFragmentBytes(&frame, length: MemoryLayout<CrayonShaders.Frame>.stride, index: 2)
            }
            func draw(_ sketch: CrayonShaders.Buffers, _ ribs: Range<Int>) {
                encoder.setVertexBuffer(sketch.ribs, offset: ribs.lowerBound * MemoryLayout<CrayonSketch.Rib>.stride, index: 0)
                encoder.setVertexBuffer(sketch.pens, offset: 0, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: ribs.count - 1)
            }
            set(.zero)
            draw(fur.buffers, fur.shadows)
            if let ring {
                set(SIMD4(CrayonSketch.Pen(ring.rgb).color, Float(ring.width)))
                draw(fur.buffers, fur.papers)
                set(.zero)
            }
            draw(fur.buffers, fur.papers)
            draw(fur.buffers, fur.head)
            draw(live, under)
            draw(fur.buffers, fur.paws)
            draw(live, over)
        }
    }
}

private func turned(_ at: SIMD2<Float>, by angle: Float) -> SIMD2<Float> {
    SIMD2(at.x * cos(angle) - at.y * sin(angle), at.x * sin(angle) + at.y * cos(angle))
}

// MARK: - What the cat does

/// All of it is 0 at rest.
struct CrayonMood {
    let pose: CatPose
    let act: CatAct
    /// The open shelf leaves no room above the ears.
    let isUnderShelf: Bool
    /// 0 or 1.
    let sleep: Float
    /// Seconds since a paper landed.
    let landed: Float?
    /// How much the cat waits for a paper.
    let waiting: Float
    /// How far the paws are up.
    let paws: Float

    init(_ cat: CatHead) {
        (pose, act, isUnderShelf, sleep) = (cat.pose, cat.act, cat.isUnderShelf, cat.isAsleep ? 1 : 0)
        landed = act.landed.map { Float($0) }
        waiting = Float(act.attention)
        paws = max(waiting, landed.map { simd_smoothstep(0.1, 0.22, $0) * (1 - simd_smoothstep(0.72, 0.92, $0)) } ?? 0)
    }

    /// Squashed (above 0) or stretched (below 0) by what has landed, and how high the cat hops.
    private var bounce: (squash: Float, hop: Float) {
        guard let landed else { return (0, 0) }
        func arc(_ start: Float, _ end: Float) -> Float {
            landed > start && landed < end ? sin(.pi * (landed - start) / (end - start)) : 0
        }
        let squash = 0.2 * arc(0, 0.17) + 0.08 * arc(0.4, 0.56)
        if isUnderShelf { return (squash, 0) }
        return (squash - 0.075 * arc(0.17, 0.4) - 0.025 * arc(0.56, 0.8), 5.5 * arc(0.17, 0.42))
    }

    func frame(box: SIMD4<Float>, density: Float) -> CrayonShaders.Frame {
        let (squash, hop) = bounce, flat = max(0, squash), lean = Float(pose.gaze.x) * waiting
        let perk = (isUnderShelf ? waiting : paws) - 3 * flat
        // The paw on the side of the paper reaches out for it.
        func paw(_ side: Float) -> SIMD4<Float> {
            SIMD4(side * 21.5 * paws + 1.5 * lean, -4 * paws - 2.5 * max(0, side * lean), side * 0.34 * paws, 1 + 0.1 * paws)
        }
        return .init(
            box: box, leftPaw: paw(-1), rightPaw: paw(1),
            ears: SIMD4(0.4 * perk - 2.4 * sleep, 3.2 * sleep - 2 * perk, 1.6 * sleep - 5 * perk, 2 * sleep - 4 * perk),
            // There is little room beside the cheeks, so the forehead gets wider than they do.
            form: SIMD4(1 + 0.42 * squash + 0.012 * sleep, 0.03 * sleep - 0.4 * flat, 1 - squash - 0.05 * sleep, hop),
            density: density, turn: Float(pose.turn), nod: Float(pose.roundNod),
            shake: 0.8 * max(waiting, landed.map { 1 - simd_smoothstep(1.1, 1.36, $0) } ?? 0), version: Float(act.version))
    }
}

// MARK: - The face

/// The marks that change with the mood. The eyes change at once, like the pages of a flip book.
struct CrayonFace {
    private typealias Pen = CrayonSketch.Pen
    private(set) var sketch = CrayonSketch()
    private let coat: Coat
    private let mood: CrayonMood
    private let joy: Float
    private var isDark: Bool { coat == .kuro }
    private var ink: Int { isDark ? 0x1a1420 : 0x2a1e24 }
    /// For lines on the fur.
    private var lineColor: Int { isDark ? 0xfff6e6 : ink }

    init(_ coat: Coat, _ mood: CrayonMood) {
        (self.coat, self.mood) = (coat, mood)
        joy = max(mood.waiting, mood.landed.map { simd_smoothstep(0.1, 0.2, $0) * (1 - simd_smoothstep(0.96, 1.1, $0)) } ?? 0)
    }

    mutating func drawUnderPaws() {
        if let landed = mood.landed { drawRainbow(landed) }
        drawCheeks()
    }

    mutating func drawOverPaws(isTiny: Bool) {
        drawToes()
        drawEyes()
        drawMouth()
        if let landed = mood.landed { drawDoodles(landed) }
        guard mood.sleep > 0 else { return }
        if isTiny {
            // In the box the next cat sits close by.
            draw(Self.snore, at: SIMD2(122, -7), size: 1, turn: -0.06, color: 0x6f74cf, seed: 120)
        } else {
            draw(Self.snore, at: SIMD2(136.6, 8), size: 0.8, turn: -0.12, color: 0x6f74cf, seed: 120)
            draw(Self.snore, at: SIMD2(139.2, -6.7), size: 0.55, turn: 0.1, color: 0x8f93dd, seed: 121)
        }
    }

    /// Somebody went on coloring: three strokes over the forehead, for as long as the doodles are there.
    private mutating func drawRainbow(_ landed: Float) {
        for (i, color) in [0xf27c86, coat == .chatora ? 0xfff0a6 : 0xf9c04a, 0x5bb9ad].enumerated() {
            let k = Float(i), radius = 53 - k * 6.2
            var bow = CrayonLine((0...30).map { j in
                let j = Float(j), angle = simd_mix(-0.86 + 0.13 * k, 0.82 - 0.11 * k, j / 30)
                return CrayonPoint(at: SIMD2(71 + k + sin(angle) * radius * 1.02, 93 - cos(angle) * radius + 0.8 * sin(j * 0.5 + k * 2)),
                                   pressure: 0.9 + 0.2 * sin(j * 0.4 + k))
            })
            if i == 1 { bow.points.reverse() }
            let line = bow.part(from: simd_smoothstep(0.68 + k * 0.02, 0.87 + k * 0.02, landed),
                                to: simd_smoothstep(0.12 + k * 0.07, 0.34 + k * 0.07, landed))
            var pen = Pen(CrayonDrawing.white, Pen.paint, seed: Float(110 + i), shake: 0.8)
            sketch.stroke(line, pen, width: 5, pressure: 0.85, taper: 0.3)
            pen = Pen(color, seed: pen.seed, shake: 0.8)
            sketch.stroke(line, pen, width: 5.6, pressure: 1.12, taper: 0.3)
        }
    }

    /// A scribbled whirl on each cheek. They go up when the cat smiles.
    private mutating func drawCheeks() {
        for (i, x, y, side, radius) in [(0, 28.6, 88.6, 1, 7.2), (1, 115.4, 88, -1, 6.6)] as [(Int, Float, Float, Float, Float)] {
            let middle = SIMD2(x - 1.4 * side * joy, y - 4 * joy), size = radius * (1 + 0.1 * joy)
            sketch.stroke(CrayonLine([(middle.x - 4.5, middle.y), (middle.x + 4.5, middle.y + 0.2)]),
                          Pen(isDark ? 0xe8788c : 0xf58c93, seed: Float(70 + i), shake: 0, height: 1),
                          width: 11, pressure: 0.46 + 0.24 * joy)
            let whirl = CrayonLine((0...34).map { j in
                let part = Float(j) / 34, angle = part * 3.8 * .pi * side + (i == 0 ? 2.6 : 0.6)
                return CrayonPoint(at: middle + SIMD2(cos(angle), sin(angle) * 0.72) * size * (0.12 + 0.88 * part))
            })
            sketch.stroke(whirl, Pen(isDark ? 0xf08a9b : 0xee7480, Pen.paint, seed: Float(72 + i), shake: 0, height: 1),
                          width: 1.9, pressure: 1.5)
        }
    }

    /// Toes when the paws rest, pads when they are up.
    private mutating func drawToes() {
        let look = CrayonDrawing.Look.of(coat)
        for (i, place) in CrayonDrawing.pawPlaces.enumerated() {
            func pen(_ color: Int, _ kind: UInt32) -> Pen { Pen(color, kind, seed: Float(60 + i), shake: 0, on: UInt32(i + 1), height: 4) }
            if mood.paws > 0.5 {
                let pink = pen(look.pad, Pen.paint)
                sketch.stroke(CrayonLine([(place.x - 1.3, place.y + 0.9), (place.x + 1.3, place.y + 0.8)]), pink,
                              width: 5.2, pressure: 1.5)
                for toe in [SIMD2(-4.7, -2.9), SIMD2(0.2, -4.9), SIMD2(4.9, -2.6)] as [SIMD2<Float>] {
                    sketch.dab(at: place + toe, radius: SIMD2(1.5, 1.7), pink)
                }
            } else {
                for x in [place.x - 2.9, place.x + 3.1] {
                    sketch.stroke(CrayonLine([(x, place.y - 0.4), (x + 0.1, place.y + 2.8)]), pen(look.toe ?? look.line, Pen.crayon),
                                  width: 1.7, pressure: 1.3)
                }
            }
        }
    }

    private mutating func drawEyes() {
        let landed = mood.landed ?? .infinity
        for (i, middle, radius) in [(0, SIMD2(45, 76.3), 5.9), (1, SIMD2(99.2, 75.7), 5.6)] as [(Int, SIMD2<Float>, Float)] {
            func pen(_ color: Int, seed: Int) -> Pen { Pen(color, Pen.paint, seed: Float(seed), shake: 0, height: 3) }
            if landed < 0.2 {
                // Pressed together: > <
                let line = CrayonLine([(6.5, -5.4), (0.6, -2.8), (-5, -0.3), (-5.6, 0.2), (-5, 0.7), (0.6, 2.8), (6.6, 5)])
                sketch.stroke(line.placed { middle + SIMD2(i == 0 ? -$0.x : $0.x, $0.y) }, pen(lineColor, seed: 80 + i),
                              width: 3.6, pressure: 1.5, isEven: true)
            } else if landed < 1 || mood.sleep > 0 {
                let bend: Float = landed < 1 ? -5 : 4
                let line = CrayonLine((-8...8).map { j in
                    let part = Float(j) / 8
                    return CrayonPoint(at: middle + SIMD2(6.4 * part, 1 + bend * (0.55 - pow(abs(part), 2.2))))
                })
                sketch.stroke(line, pen(lineColor, seed: 80 + i), width: 2.5, pressure: 1.5, isEven: true)
            } else {
                let gaze = SIMD2(Float(mood.pose.gaze.x) * 1.9, Float(mood.pose.gaze.y) * 1.6)
                let size = SIMD2(1, 1.15) * radius * (1 + 0.13 * mood.waiting), pupil = middle + gaze, white = pen(0xffffff, seed: 1)
                if isDark {
                    sketch.dab(at: middle + 0.6 * gaze + SIMD2(0.15, 0.25), radius: size + SIMD2(1, 1.05), pen(lineColor, seed: 82 + i))
                }
                sketch.dab(at: pupil, radius: size, pen(ink, seed: 84 + i))
                sketch.dab(at: pupil - size * SIMD2(0.36, 0.4), radius: SIMD2(repeating: size.x * 0.37), white)
                sketch.dab(at: pupil + size * 0.42, radius: SIMD2(repeating: size.x * 0.15), white)
            }
        }
    }

    /// Two half circles. A laugh is the same line, flatter, with a bowl below it.
    private mutating func drawMouth() {
        let laugh = mood.landed.map { $0 < 0.2 ? 0 : 1 - simd_smoothstep(0.7, 0.8, $0) } ?? 0, wish = max(mood.waiting, laugh)
        let open = wish < 0.4 ? 0 : simd_mix(0.6, 1, simd_smoothstep(0.4, 0.9, wish)), middle = SIMD2<Float>(72.2, 84.9)
        func pen(_ color: Int) -> Pen { Pen(color, Pen.paint, seed: 92, shake: 0, height: 4) }
        let shut: [(Float, Float)] = [
            (-5.6, 0.3), (-5.1, 1.9), (-3.6, 3.1), (-1.9, 2.7), (-0.1, 1.6), (1.8, 2.8), (3.6, 3.2), (5.2, 1.9), (5.7, 0.1),
        ]
        let wide: [(Float, Float)] = [
            (-6.3, 1), (-5, 1.8), (-3.6, 2.2), (-1.8, 2.1), (0, 1.5), (1.8, 2.1), (3.6, 2.2), (5.1, 1.7), (6.4, 0.8),
        ]
        let lip = CrayonLine(through: zip(shut, wide).map { shut, wide in
            (middle.x + simd_mix(shut.0, wide.0, open), middle.y + simd_mix(shut.1, wide.1, open))
        }, step: 0.8)
        if open > 0 {
            let bowl = CrayonLine(through: [(6.4, 0.8), (5.9, 4.4), (3.5, 7.9), (0.1, 9.1), (-3.4, 8.1), (-5.8, 4.7), (-6.3, 1)], step: 0.8)
                .placed { middle + SIMD2($0.x, 2 + ($0.y - 2) * open) }
            sketch.fill(CrayonLine(lip.points + bowl.points), Pen(0x9a3445, Pen.sheet, shake: 0, height: 4))
            sketch.dab(at: middle + SIMD2(0, 2 + 5 * open), radius: SIMD2(3.7, 2.3) * open, pen(0xf58f92))
            sketch.stroke(bowl, pen(lineColor), width: 1.95, pressure: 1.5, isEven: true)
        }
        sketch.stroke(lip, pen(lineColor), width: 1.95, pressure: 1.5, isEven: true)
        sketch.stroke(CrayonLine([(middle.x - 1.7, 80.2), (middle.x, 81.1), (middle.x + 1.8, 80.1)]),
                      Pen(isDark ? 0xf39aa0 : 0xd9606c, Pen.paint, seed: 93, shake: 0, height: 6), width: 4.3, pressure: 1.5)
    }
}

// MARK: - Doodles

private extension CrayonFace {
    /// Lines within about 16 units. Those without a color get one when they are drawn.
    typealias Doodle = [(color: Int?, line: CrayonLine)]

    static let heart: Doodle = [
        (nil, smooth([(0, 7.5), (-6.6, 0.6), (-7.2, -4.4), (-3.4, -6.4), (0, -2.6), (3.8, -6.8), (7.6, -4.2), (6.4, 1.2), (0.6, 7.7)])),
        (nil, smooth([(-4.4, -3), (-1.8, 1.8), (-1, -1), (1.2, 2.8), (2.2, -2.4), (4.4, -1.6)])),
    ]
    static let whirl: Doodle = [(nil, CrayonLine((0..<40).map { i in
        let part = Float(i) / 39
        return CrayonPoint(at: SIMD2(cos(part * 10) * 8.4, sin(part * 10) * 7.8) * (0.1 + 0.9 * part))
    }))]
    static let star: Doodle = [
        (nil, smooth([(-0.4, -8), (0.3, 8)])), (nil, smooth([(-7.6, 0.6), (7.8, -0.5)])),
        (nil, smooth([(-3.8, -4), (3.9, 4.2)])), (nil, smooth([(4, -4.2), (-3.9, 3.9)])),
    ]
    static let note: Doodle = [
        (nil, smooth([(-3.2, 6), (-5.6, 5.2), (-5.8, 7.4), (-3.4, 8), (-1.6, 6), (-1.2, -0.6), (-0.6, -8)])),
        (nil, smooth([(-0.6, -8), (2, -5), (5.6, -4.4), (5.4, -0.6)])),
    ]
    static let snore: Doodle = [
        (nil, smooth([(-5.4, -5.6), (0, -5.8), (5.2, -5.6), (5.3, -5.2), (0, 0.2), (-5.4, 5.4), (-5.2, 5.8), (0, 5.5), (5.8, 5.6)])),
    ]
    // What the cat was given, as the cat would draw it.
    static let page: Doodle = [
        (0x5b62b8, straight([(-6.6, -8.6), (6.4, -9), (6.9, 8.4), (-6.9, 8.8), (-6.7, -8.2)])),
        (0x2f3a78, straight([(-3.4, -4.6), (2.8, -4.8)])),
        (0x9aa3cf, straight([(-3.6, -0.4), (3.6, -0.6)])),
        (0x9aa3cf, straight([(-3.6, 3.8), (1.6, 3.7)])),
    ]
    static let photo: Doodle = [
        (0xf4895f, straight([(-8.2, -7), (8, -7.4), (8.4, 7), (-8.4, 7.3), (-8.3, -6.6)])),
        (0x6a4fa3, straight([(-5.4, 4), (-2, -1.4), (1, 2.6), (3.2, 0.4), (5.4, 3.8)])),
        (0xf6b32e, smooth([(3, -3.6), (4.2, -4.4), (4.4, -3.2), (3.2, -3.3)])),
    ]
    static let folder: Doodle = [
        (0x2f8fd0, straight([(-8.4, 6.6), (-8.6, -6.4), (-3.4, -6.8), (-1.2, -4), (8.2, -4.2), (8.5, 6.4), (-8, 6.8)])),
        (0x6fc0f0, smooth([
            (-5.6, -0.8), (-5.4, 3.6), (-3.4, -0.9), (-2.6, 3.8), (-0.8, -1), (0.2, 3.8), (1.8, -1), (2.8, 3.6), (4.4, -1), (5.4, 3.4),
        ])),
    ]

    static func smooth(_ marks: [(Float, Float)]) -> CrayonLine { CrayonLine(through: marks, step: 0.8) }

    /// Slightly bent, as a quick hand draws straight lines.
    static func straight(_ marks: [(Float, Float)]) -> CrayonLine {
        let marks = CrayonLine(marks).points
        return CrayonLine(marks.indices.dropLast().flatMap { i in
            (0..<8).map { j in
                let part = Float(j) / 8, bend = 0.35 * sin(.pi * part) * (i.isMultiple(of: 2) ? -1 : 1)
                return CrayonPoint(at: marks[i].at + (marks[i + 1].at - marks[i].at) * part + SIMD2(0.7, 1) * bend)
            }
        } + marks.suffix(1))
    }

    /// They pop out beside the ears, one after the other, and go in the same way. What the cat was given is on the side it came from.
    /// Only the first two are low enough for the open shelf.
    mutating func drawDoodles(_ landed: Float) {
        let gift = switch mood.act.gift {
        case .page: Self.page
        case .photo: Self.photo
        case .folder: Self.folder
        }
        let side: Float = mood.act.isFromLeft ? -1 : 1
        for (i, (doodle, x, y, size, turn, color, start)) in ([
            (gift, 63.3, 14, 0.67, 0.12, 0, 0.05), (Self.heart, -63, 14, 0.74, -0.22, 0xee5a5f, 0.1),
            (Self.star, 59, -7, 0.68, -0.1, 0xf6b32e, 0.16), (Self.whirl, -59.5, -6.5, 0.74, -0.12, 0x3fa7a0, 0.2),
            (Self.heart, -63, -25.5, 0.62, -0.3, 0xf58c93, 0.26), (Self.note, 63, -25.5, 0.68, 0.12, 0x6f74cf, 0.3),
        ] as [(Doodle, Float, Float, Float, Float, Int, Float)]).prefix(mood.isUnderShelf ? 2 : 6).enumerated() where landed > start {
            let out = 1 - exp(-7 * (landed - start)), end = start + 0.62 + (i == 0 ? 0.27 : Float(i) * 0.04)
            draw(doodle, at: SIMD2(72 + x * side * (0.94 + 0.06 * out), y + 4 * (1 - out)), size: size, turn: turn * side, color: color,
                 from: simd_smoothstep(end, end + 0.24, landed), to: simd_smoothstep(start, start + 0.24, landed), seed: Float(100 + i))
        }
    }

    /// Stroke by stroke, on a piece of the same paper. It does not rock with the cat.
    mutating func draw(_ doodle: Doodle, at middle: SIMD2<Float>, size: Float, turn: Float, color: Int,
                       from start: Float = 0, to end: Float = 1, seed: Float) {
        let tilt = Float(mood.pose.tilt) * .pi / 180, pivot = SIMD2<Float>(72, 68), count = Float(doodle.count)
        let place = pivot + turned(middle - pivot - SIMD2(0, Float(mood.pose.drop)), by: -tilt)
        let marks = doodle.enumerated().map { i, mark in
            let part = mark.line.part(from: min(1, max(0, start * count - Float(i))), to: min(1, max(0, end * count - Float(i))))
            return (color: mark.color ?? color, line: part.placed { place + turned($0 * size, by: turn - tilt) })
        }.filter { !$0.line.points.isEmpty }
        func pen(_ color: Int, _ kind: UInt32) -> Pen { Pen(color, kind, seed: seed, on: Pen.desk) }
        let width = size.squareRoot(), hasColors = doodle[0].color != nil
        for (_, line) in marks {
            sketch.stroke(line.placed { $0 + SIMD2(0.8, 1.6) }, pen(0x1a122e, Pen.paint), width: 8.4 * width, pressure: 0.1)
        }
        for (_, line) in marks { sketch.stroke(line, pen(CrayonDrawing.white, Pen.paint), width: 7.4 * width, pressure: 1.5) }
        if hasColors, let edge = marks.first { sketch.fill(edge.line, pen(CrayonDrawing.white, Pen.sheet)) }
        for (color, line) in marks { sketch.stroke(line, pen(color, Pen.crayon), width: (hasColors ? 2.5 : 3.1) * width, pressure: 1.2) }
    }
}
