import simd

/// A point of a line, and how hard the hand presses there.
struct CrayonPoint {
    var at: SIMD2<Float>
    var pressure: Float = 1
}

private func direction(_ way: SIMD2<Float>) -> SIMD2<Float> { way / max(simd_length(way), 1e-6) }

/// A line in the space of the head (`CatShape`), with a point every unit or two.
struct CrayonLine {
    var points: [CrayonPoint]

    init(_ points: [CrayonPoint]) { self.points = points }

    init(_ marks: [(Float, Float)]) { points = marks.map { CrayonPoint(at: SIMD2($0.0, $0.1)) } }

    /// A smooth line through a few points (centripetal Catmull-Rom), with a new point about every `step` units.
    init(through marks: [CrayonPoint], step: Float, closed: Bool = false) {
        let count = marks.count
        points = []
        // Beyond its ends an open line goes straight on.
        func mark(_ i: Int) -> SIMD2<Float> {
            if closed { return marks[(i + count) % count].at }
            if i < 0 { return 2 * marks[0].at - marks[1].at }
            return i < count ? marks[i].at : 2 * marks[count - 1].at - marks[count - 2].at
        }
        func pace(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { max(0.03, distance(a, b).squareRoot()) }
        for i in 0..<(closed ? count : count - 1) {
            let a = mark(i - 1), b = mark(i), c = mark(i + 1), d = mark(i + 2)
            let atB = pace(a, b), atC = atB + pace(b, c), atD = atC + pace(c, d)
            let steps = max(1, Int((distance(b, c) / step).rounded())), next = marks[(i + 1) % count].pressure
            for k in 0..<steps {
                let part = Float(k) / Float(steps), time = atB + (atC - atB) * part
                func between(_ from: SIMD2<Float>, _ to: SIMD2<Float>, _ start: Float, _ end: Float) -> SIMD2<Float> {
                    (from * (end - time) + to * (time - start)) / (end - start)
                }
                let ab = between(a, b, 0, atB), bc = between(b, c, atB, atC), cd = between(c, d, atC, atD)
                points.append(CrayonPoint(at: between(between(ab, bc, 0, atC), between(bc, cd, atB, atD), atB, atC),
                                          pressure: marks[i].pressure + (next - marks[i].pressure) * part))
            }
        }
        if !closed { points.append(marks[count - 1]) }
    }

    init(through marks: [(Float, Float)], step: Float, closed: Bool = false) {
        self.init(through: CrayonLine(marks).points, step: step, closed: closed)
    }

    var length: Float { zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0.at, $1.1.at) } }

    func placed(_ place: (SIMD2<Float>) -> SIMD2<Float>) -> CrayonLine {
        CrayonLine(points.map { CrayonPoint(at: place($0.at), pressure: $0.pressure) })
    }

    /// What there is of the line while it is drawn or taken back, between two parts of its length.
    func part(from start: Float, to end: Float) -> CrayonLine {
        guard end > start else { return CrayonLine([CrayonPoint]()) }
        let whole = length, start = start * whole, end = end * whole
        var part: [CrayonPoint] = [], passed: Float = 0
        for (a, b) in zip(points, points.dropFirst()) {
            let step = distance(a.at, b.at)
            func point(at length: Float) -> CrayonPoint {
                let k = min(1, max(0, (length - passed) / step))
                return CrayonPoint(at: a.at + (b.at - a.at) * k, pressure: a.pressure + (b.pressure - a.pressure) * k)
            }
            if step > 0, passed + step >= start, passed <= end {
                if part.isEmpty { part.append(point(at: start)) }
                part.append(point(at: end))
            }
            passed += step
        }
        return CrayonLine(part)
    }

    // MARK: Closed lines, clockwise

    /// Points out of a closed line. It looks a little further than the next points, which keeps the direction calm.
    func normal(at i: Int) -> SIMD2<Float> {
        let count = points.count, ahead = direction(points[(i + 2) % count].at - points[(i + count - 2) % count].at)
        return SIMD2(ahead.y, -ahead.x)
    }

    /// Cut out by hand at some distance. Large shapes get an uneven rim.
    func grown(by distance: Float, seed: Float) -> CrayonLine {
        let count = points.count
        return CrayonLine(points.indices.map { i in
            let angle = Float(i) / Float(count) * 2 * .pi
            let slip = count > 90 ? 0.55 * sin(angle * 5 + seed) + 0.4 * sin(angle * 11 + seed * 3) : 0
            return CrayonPoint(at: points[i].at + normal(at: i) * (distance + slip))
        }.filter { new in
            // No folds where the ears meet the head.
            points.allSatisfy { simd.distance(new.at, $0.at) > distance - 1.1 }
        })
    }

    typealias Span = (from: Float, to: Float)

    /// Where a level line runs inside the shape.
    func spans(at y: Float) -> [Span] {
        var crossings: [Float] = [], last = points[points.count - 1].at
        for point in points {
            let next = point.at
            if (last.y > y) != (next.y > y) { crossings.append(last.x + (y - last.y) / (next.y - last.y) * (next.x - last.x)) }
            last = next
        }
        crossings.sort()
        return stride(from: 0, to: crossings.count - 1, by: 2).map { (crossings[$0], crossings[$0 + 1]) }
    }
}

/// The same numbers in every run, so a drawing always looks the same.
struct CrayonDice {
    private var seed: Int
    init(_ seed: Float) { self.seed = Int(seed) }

    mutating func roll() -> Float {
        seed = seed * 16807 % 2147483647
        return Float(Double(seed) / 2147483647)
    }
}

/// What the GPU draws. Every mark is a row of ribs, and wax, paint or paper is spread between them (`CrayonShaders`).
struct CrayonSketch {
    struct Rib {
        var at: SIMD2<Float>
        /// From the middle of a stroke to its edge. For the rim of cut paper, of length 1.
        var out: SIMD2<Float16>
        /// -1 and 1 at the round ends of a stroke, 0 between them.
        var end: Float16 = 0
        /// How hard the crayon presses. For the rim of paper, how much it lies in the shade.
        var pressure: Float16 = 1
        var along: Float = 0
        var pen: UInt32
    }

    /// There is one for each mark, so the GPU can tell where a mark ends.
    struct Pen {
        // As in the shaders.
        static let crayon: UInt32 = 0, paint: UInt32 = 1, sheet: UInt32 = 2, rim: UInt32 = 3, shadow: UInt32 = 4
        /// Where a mark is. The parts between these two are the left and the right paw.
        static let head: UInt32 = 0, desk: UInt32 = 3

        var color: SIMD3<Float>
        var seed: Float
        /// How much the mark moves when it is drawn again. From 1 on it is also pressed differently.
        var shake: Float
        /// How far it is in front of the head, which counts when the head turns.
        var height: Float
        var kind: UInt32
        var part: UInt32

        init(_ rgb: Int, _ kind: UInt32 = crayon, seed: Float = 1, shake: Float = 1, on part: UInt32 = head, height: Float = 0) {
            color = SIMD3(Float(rgb >> 16), Float(rgb >> 8 & 255), Float(rgb & 255)) / 255
            (self.kind, self.seed, self.shake, self.part, self.height) = (kind, seed, shake, part, height)
        }
    }

    private(set) var ribs: [Rib] = []
    private(set) var pens: [Pen] = []

    private mutating func take(_ pen: Pen) -> UInt32 {
        pens.append(pen)
        return UInt32(pens.count - 1)
    }

    /// `taper` makes both ends thinner. An even line is as wide as told, where a hand would press more and less.
    mutating func stroke(_ line: CrayonLine, _ pen: Pen, width: Float, pressure: Float, taper: Float = 0, isEven: Bool = false) {
        let points = line.points, last = points.count - 1
        guard last > 0 else { return }
        let index = take(pen), length = line.length
        var along: Float = 0
        for i in 0...last {
            let point = points[i], ahead = direction(points[min(last, i + 1)].at - points[max(0, i - 1)].at)
            if i > 0 { along += distance(points[i - 1].at, point.at) }
            var radius = width / 2
            if !isEven {
                radius *= (0.35 + 0.65 * point.pressure)
                    * (1 + 0.10 * sin(along * 0.19 + pen.seed * 5.1) + 0.07 * sin(along * 0.47 + pen.seed * 2.3))
            }
            if taper > 0 { radius *= 1 - taper * (1 - min(1, along / 9, (length - along) / 9)) }
            let rib = Rib(at: point.at, out: SIMD2(SIMD2(-ahead.y, ahead.x) * radius), pressure: Float16(pressure * point.pressure),
                          along: along, pen: index)
            func cap(_ end: Float) -> Rib {
                var cap = rib
                cap.at += end * radius * ahead
                cap.end = Float16(end)
                return cap
            }
            if i == 0 { ribs.append(cap(-1)) }
            ribs.append(rib)
            if i == last { ribs.append(cap(1)) }
        }
    }

    /// One fat dab of paint.
    mutating func dab(at middle: SIMD2<Float>, radius: SIMD2<Float>, _ pen: Pen) {
        let first = ribs.count
        stroke(CrayonLine([(middle.x - 0.2, middle.y), (middle.x + 0.2, middle.y)]), pen, width: 2 * radius.x, pressure: 1.5, isEven: true)
        for i in first..<ribs.count { ribs[i].out.y *= Float16(radius.y / radius.x) }
    }

    /// An even color inside a closed line.
    mutating func fill(_ shape: CrayonLine, _ pen: Pen) {
        let index = take(pen), points = shape.points
        let middle = points.reduce(.zero) { $0 + $1.at } / Float(points.count)
        for point in points + points.prefix(1) {
            ribs.append(Rib(at: (point.at + middle) / 2, out: SIMD2((point.at - middle) / 2), pen: index))
        }
    }

    /// Cut paper. Its lower right rim lies in the shade.
    mutating func paper(_ shape: CrayonLine, _ pen: Pen) {
        let normals = shape.points.indices.map(shape.normal)
        var pen = pen
        pen.shake = 0
        pen.kind = Pen.sheet
        fill(CrayonLine(zip(shape.points, normals).map { CrayonPoint(at: $0.at - 0.9 * $1) }), pen)
        pen.kind = Pen.rim
        let index = take(pen)
        for i in Array(normals.indices) + [0] {
            let shade = min(1, max(0, normals[i].x * 0.5 + normals[i].y * 0.85))
            ribs.append(Rib(at: shape.points[i].at, out: SIMD2(normals[i]), pressure: Float16(shade), pen: index))
        }
    }

    /// The soft shadow around cut paper.
    mutating func shadow(of shape: CrayonLine, on part: UInt32 = Pen.head, height: Float = 0) {
        let index = take(Pen(0x1a122e, Pen.shadow, shake: 0, on: part, height: height))
        for i in Array(shape.points.indices) + [0] {
            let normal = shape.normal(at: i)
            ribs.append(Rib(at: shape.points[i].at + 0.8 * normal + SIMD2(0.8, 1.8),
                            out: SIMD2(3.8 * normal + SIMD2(0.1, 0.2)), pen: index))
        }
    }

    /// How a shape is colored in: with a zigzag that goes on for as long as it can.
    struct Scribble {
        /// The direction of the rows, and what lies between them.
        let angle, gap: Float
        /// How far from the edge a row ends, and how much it misses that place at most.
        var inset: Float = 1
        var slip: Float = 1.6
        /// How much a row is bent: in percent of its length, and by chance in units.
        var bow: Float = 0
        var sway: Float = 4.4
    }

    /// Colors in what all `shapes` have in common, without the `hole`.
    mutating func scribble(_ way: Scribble, _ pen: Pen, width: Float, pressure: Float,
                           in shapes: [CrayonLine], except hole: CrayonLine? = nil) {
        // The shapes are turned, so that the rows are level.
        let angle = way.angle * .pi / 180, across = SIMD2(cos(angle), sin(angle)), down = SIMD2(-sin(angle), cos(angle))
        func turned(_ line: CrayonLine) -> CrayonLine { line.placed { SIMD2(dot($0, across), dot($0, down)) } }
        let shapes = shapes.map(turned), hole = hole.map(turned)
        let top = shapes.map { $0.points.reduce(.infinity) { min($0, $1.at.y) } }.max()!
        let bottom = shapes.map { $0.points.reduce(-.infinity) { max($0, $1.at.y) } }.min()!

        func spans(at y: Float) -> [CrayonLine.Span] {
            var spans = shapes[0].spans(at: y)
            for shape in shapes.dropFirst() {
                let others = shape.spans(at: y)
                spans = spans.flatMap { span in others.map { (max(span.from, $0.from), min(span.to, $0.to)) } }
            }
            for gap in hole?.spans(at: y) ?? [] {
                spans = spans.flatMap { span in
                    [(span.from, min(span.to, gap.from)), (max(span.from, gap.to), span.to)] as [CrayonLine.Span]
                }
            }
            return spans.filter { $0.to - $0.from > width / 2 }
        }

        struct Zigzag {
            var points: [CrayonPoint] = []
            var rows = 0
            var goesRight: Bool
            var span: CrayonLine.Span = (0, 0)
        }
        var zigzags: [Zigzag] = [], open: [Int] = [], dice = CrayonDice(pen.seed * 7919 + 13)
        let margin = pen.kind == Pen.paint ? width * 0.62 : way.gap * 0.5
        var y = top + margin
        while y < bottom - margin * 0.8 {
            var next: [Int] = []
            for span in spans(at: y) {
                let left = span.from + way.inset + (dice.roll() - 0.5) * 2 * way.slip
                let right = max(left + 1, span.to - way.inset + (dice.roll() - 0.5) * 2 * way.slip)
                let bow = (dice.roll() - 0.4) * min(way.sway, (right - left) * 0.06) + way.bow * (right - left) / 100
                // The hand goes on from the row above, unless it is tired.
                let index: Int
                if let above = open.firstIndex(where: {
                    zigzags[$0].span.from < span.to && zigzags[$0].span.to > span.from && zigzags[$0].rows < 14
                }) {
                    index = open.remove(at: above)
                } else {
                    index = zigzags.count
                    zigzags.append(Zigzag(goesRight: dice.roll() < 0.5))
                }
                let (start, end) = zigzags[index].goesRight ? (left, right) : (right, left)
                let middle = y + (dice.roll() - 0.5) * way.gap * 0.35 - bow
                func add(_ part: Float, _ y: Float, _ pressure: Float) {
                    zigzags[index].points.append(CrayonPoint(at: (start + (end - start) * part) * across + y * down, pressure: pressure))
                }
                add(0, y, 1.1)
                add(0.33, middle, 0.9 + 0.15 * dice.roll())
                add(0.68, middle, 0.88 + 0.2 * dice.roll())
                add(1, y + way.gap * 0.2, 1.1)
                zigzags[index].goesRight.toggle()
                zigzags[index].span = span
                zigzags[index].rows += 1
                next.append(index)
            }
            open = next
            y += way.gap * (0.78 + 0.44 * dice.roll())
        }
        for (i, zigzag) in zigzags.enumerated() {
            var pen = pen
            pen.seed += Float(i) * 0.37
            stroke(CrayonLine(through: zigzag.points, step: 3), pen, width: width, pressure: pressure)
        }
    }
}
