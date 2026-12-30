import AppKit
import Metal
import simd

/// A hand-sewn toy that keeps the files in the pocket of its head: loops of wool on a stuffed body, embroidery, felt and beads for eyes.
@MainActor
final class WoolCat: CatFigure {
    static let shared = WoolCat()
    nonisolated static let settling = WoolStory.end
    static func lift(after landed: Double) -> CGFloat { CGFloat(WoolStory.lift(after: landed)) }

    let box = CGRect(x: -6, y: -6, width: 156, height: 128)

    private let studio: CatStudio
    private let shaders: WoolShaders

    private init?() {
        guard let studio = CatStudio.shared, let shaders = WoolShaders.shared else { return nil }
        self.studio = studio
        self.shaders = shaders
    }

    // MARK: Sewing

    /// Small pictures have fewer and thicker loops.
    private struct Level {
        /// The least density it is for, after small pictures have been made larger.
        let density: CGFloat
        let ears, head, paws: Int
        let size, width: Float
        let segments: Int
    }
    private static let levels = [
        Level(density: 2.4, ears: 2200, head: 13270, paws: 2300, size: 1.62, width: 1.05, segments: 9),
        Level(density: 1.5, ears: 1400, head: 8400, paws: 1500, size: 1.95, width: 1.35, segments: 8),
        Level(density: 0.9, ears: 800, head: 4560, paws: 850, size: 2.5, width: 1.9, segments: 7),
        Level(density: 0, ears: 320, head: 2290, paws: 360, size: 3.2, width: 2.7, segments: 6),
    ]

    /// As `Batch` in the shaders. The kind is the part of the body, or one of these threads.
    private struct Batch {
        let kind: Int32
        let count: UInt32
        var size: Float = 0, width: Float = 0
    }
    private static let hem: Int32 = 0, whisker: Int32 = 1, stripe: Int32 = 2, seam: Int32 = 3, toe: Int32 = 4
    /// The threads on the toes come last. The others are drawn before the face.
    private static let toes = 8

    /// As `Sheet` in the shaders.
    private struct Sheet {
        let columns, rows, first: UInt32
        let part, pad: Int32
        var points: UInt32 { (columns + 1) * (rows + 1) }
    }
    private static let sheets: [Sheet] = {
        var sheets: [Sheet] = []
        func add(_ columns: UInt32, _ rows: UInt32, part: Int32, pad: Int32 = -1) {
            sheets.append(Sheet(columns: columns, rows: rows, first: sheets.last.map { $0.first + $0.points } ?? 0, part: part, pad: pad))
        }
        add(72, 48, part: 0)
        for ear in Int32(1)...2 { add(72, 14, part: ear) }
        for paw in Int32(3)...4 {
            add(28, 22, part: paw)
            for pad in Int32(0)..<4 { add(14, 8, part: paw, pad: pad) }
        }
        return sheets
    }()

    /// 32 bytes for a loop or a thread and 24 for a point of the body, as `Strand` and `Skin` in the shaders.
    private static let strand = 32, skin = 24

    private struct Toy {
        let palette: WoolPalette
        let body, threads: any MTLBuffer
        let threadCount: Int
    }
    private var toys: [Coat: Toy] = [:]
    private var piles: [Coat: [Int: any MTLBuffer]] = [:]

    /// True once the GPU has done it. What is kept must be whole.
    private func runOnGPU(_ work: (any MTLComputeCommandEncoder) -> Void) -> Bool {
        guard let commands = studio.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return false }
        work(encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return commands.status == .completed
    }

    private func buffer(_ length: Int) -> (any MTLBuffer)? { studio.queue.device.makeBuffer(length: length, options: .storageModePrivate) }

    private func toy(_ coat: Coat) -> Toy? {
        if let ready = toys[coat] { return ready }
        let palette = WoolPalette(coat)
        var batches = [Batch(kind: Self.hem, count: 9), Batch(kind: Self.whisker, count: 4)]
        if palette.mark != .zero { batches.append(Batch(kind: Self.stripe, count: 7 * 16)) }
        if coat == .mike { batches.append(Batch(kind: Self.seam, count: 2 * 36)) }
        batches.append(Batch(kind: Self.toe, count: UInt32(Self.toes)))
        let count = batches.reduce(0) { $0 + Int($1.count) }
        let sheets = Self.sheets, points = sheets.last.map { Int($0.first + $0.points) } ?? 0
        guard let body = buffer(points * Self.skin), let threads = buffer(count * Self.strand) else { return nil }
        let isSewn = runOnGPU { encoder in
            encoder.set(palette, at: 1)
            encoder.setComputePipelineState(shaders.stuff)
            encoder.setBuffer(body, offset: 0, index: 0)
            for sheet in sheets {
                encoder.set(sheet, at: 2)
                encoder.dispatchThreads(MTLSize(width: Int(sheet.columns) + 1, height: Int(sheet.rows) + 1, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 1))
            }
            encoder.setComputePipelineState(shaders.sewThread)
            sewStrands(batches, into: threads, by: encoder)
        }
        guard isSewn else { return nil }
        let toy = Toy(palette: palette, body: body, threads: threads, threadCount: count)
        toys[coat] = toy
        return toy
    }

    private func loops(_ level: Int, for coat: Coat, _ palette: WoolPalette) -> (any MTLBuffer)? {
        if let ready = piles[coat]?[level] { return ready }
        let wool = Self.levels[level]
        guard let loops = buffer((wool.ears + wool.head + wool.paws) * Self.strand) else { return nil }
        let isSewn = runOnGPU { encoder in
            encoder.set(palette, at: 1)
            encoder.setComputePipelineState(shaders.sewLoop)
            sewStrands([(Int32(1), wool.ears), (0, wool.head), (3, wool.paws)].map {
                Batch(kind: $0, count: UInt32($1), size: wool.size, width: wool.width)
            }, into: loops, by: encoder)
        }
        guard isSewn else { return nil }
        piles[coat, default: [:]][level] = loops
        return loops
    }

    private func sewStrands(_ batches: [Batch], into strands: any MTLBuffer, by encoder: any MTLComputeCommandEncoder) {
        var first = 0
        for batch in batches {
            encoder.setBuffer(strands, offset: first * Self.strand, index: 0)
            encoder.set(batch, at: 2)
            encoder.dispatchThreads(MTLSize(width: Int(batch.count), height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
            first += Int(batch.count)
        }
    }

    // MARK: Pictures

    func picture(of cat: CatHead, density: CGFloat, width: Int, height: Int, ring: (rgb: Int, width: CGFloat)?) -> CGImage? {
        // Threads are thinner than a pixel, so small pictures are made larger first.
        let sampling: CGFloat = density < 1.3 ? 2 : density < 3 ? 1.5 : 1, fine = density * sampling
        let level = Self.levels.firstIndex { fine >= $0.density } ?? Self.levels.count - 1
        guard let toy = toy(cat.coat), let loops = loops(level, for: cat.coat, toy.palette) else { return nil }
        func covered(_ pixels: Int) -> Float { Float((CGFloat(pixels) * sampling).rounded(.up) / fine) }
        let frame = WoolFrame(cat, box: SIMD4(Float(box.minX), Float(box.minY), covered(width), covered(height)), density: Float(fine))
        let wool = Self.levels[level]

        return studio.image(width: width, height: height, sampling: sampling) { encoder in
            encoder.set(toy.palette, at: 1)
            encoder.set(frame, at: 2)
            encoder.setDepthStencilState(shaders.flat)
            if let ring { drawRing(ring.rgb, width: Float(ring.width), around: toy, woolSize: wool.size, by: encoder) }
            drawLabel(cat, by: encoder)
            encoder.setDepthStencilState(shaders.solid)
            let body = wool.ears + wool.head, embroidery = toy.threadCount - Self.toes
            drawSheets(Self.sheets.prefix(3), of: toy, shaders.cloth, by: encoder)
            drawLoops(0..<body, of: loops, wool, by: encoder)
            drawThreads(0..<embroidery, of: toy, by: encoder)
            encoder.setDepthStencilState(shaders.flat)
            drawFace(cat.pose, by: encoder)
            encoder.setDepthStencilState(shaders.solid)
            drawSheets(Self.sheets.dropFirst(3), of: toy, shaders.cloth, by: encoder)
            drawLoops(body..<body + wool.paws, of: loops, wool, by: encoder)
            drawThreads(embroidery..<toy.threadCount, of: toy, by: encoder)
        }
    }

    private func drawLoops(_ range: Range<Int>, of loops: any MTLBuffer, _ wool: Level, by encoder: any MTLRenderCommandEncoder) {
        func draw(_ count: Int, fuzz: Float) {
            encoder.set(SIMD2(Float(wool.segments), fuzz), at: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * wool.segments + 2, instanceCount: count)
        }
        encoder.setRenderPipelineState(shaders.loop)
        encoder.setVertexBuffer(loops, offset: range.lowerBound * Self.strand, index: 0)
        draw(range.count, fuzz: 0)
        if wool.density > 0 {
            encoder.setDepthStencilState(shaders.sheer)
            encoder.setRenderPipelineState(shaders.fuzz)
            draw(range.count * 36 / 100, fuzz: 1)
            encoder.setDepthStencilState(shaders.solid)
        }
    }

    private func drawThreads(_ range: Range<Int>, of toy: Toy, by encoder: any MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(shaders.thread)
        encoder.setVertexBuffer(toy.threads, offset: range.lowerBound * Self.strand, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 16, instanceCount: range.count)
    }

    private func drawSheets(_ sheets: some Sequence<Sheet>, of toy: Toy, _ pipeline: any MTLRenderPipelineState,
                            by encoder: any MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(toy.body, offset: 0, index: 0)
        for sheet in sheets {
            encoder.set(sheet, at: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * Int(sheet.columns) + 2,
                                   instanceCount: Int(sheet.rows))
        }
    }

    /// The line goes around whatever the outline is now, behind the cat.
    private func drawRing(_ rgb: Int, width: Float, around toy: Toy, woolSize: Float, by encoder: any MTLRenderCommandEncoder) {
        encoder.set(SIMD4(Float(rgb >> 16 & 0xff), Float(rgb >> 8 & 0xff), Float(rgb & 0xff), 255) / 255, at: 4)
        encoder.set(SIMD2(woolSize, width), at: 5)
        drawSheets(Self.sheets.filter { $0.pad < 0 }, of: toy, shaders.ring, by: encoder)
    }

    private func drawCard(_ card: WoolCard, _ pipeline: any MTLRenderPipelineState, by encoder: any MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(pipeline)
        encoder.set(card, at: 3)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func drawLabel(_ cat: CatHead, by encoder: any MTLRenderCommandEncoder) {
        let seam = cat.pose.point(133, cat.isAsleep ? 66 : 68), across = SIMD3<Float>(cos(0.16), sin(0.16), 0)
        let middle = SIMD3(Float(seam.x) - 72, Float(seam.y) - 70, 0) + across * 3.75
        drawCard(WoolCard(middle: middle, across: across, down: SIMD3(-across.y, across.x, 0), size: SIMD2(7.5, 5.5), isSewnOn: 0),
                 shaders.label, by: encoder)
    }

    /// The depths are those of the wool at each place.
    private func drawFace(_ pose: CatPose, by encoder: any MTLRenderCommandEncoder) {
        for side in [Float(-1), 1] {
            drawCard(WoolCard(middle: SIMD3(side * 44.5, 17, 33.75), across: SIMD3(0.903, 0, side * -0.43), size: SIMD2(10, 7)),
                     shaders.blush, by: encoder)
        }
        for side in [Float(-1), 1] {
            let middle = SIMD3(side * 28.5 + Float(pose.gaze.x) * 0.9, 7 + Float(pose.gaze.y) * 0.8, 37.25)
            drawCard(WoolCard(middle: middle, size: SIMD2(14, 14)), shaders.eye, by: encoder)
        }
        drawCard(WoolCard(middle: SIMD3(0, 11.4, 42), size: SIMD2(12, 14)), shaders.mouth, by: encoder)
    }
}

// An array also holds the padding after the value, which the shaders count as part of it.

private extension MTLComputeCommandEncoder {
    func set<Value: BitwiseCopyable>(_ value: Value, at index: Int) {
        [value].withUnsafeBytes { setBytes($0.baseAddress!, length: $0.count, index: index) }
    }
}

private extension MTLRenderCommandEncoder {
    /// For both kinds of shaders.
    func set<Value: BitwiseCopyable>(_ value: Value, at index: Int) {
        [value].withUnsafeBytes {
            setVertexBytes($0.baseAddress!, length: $0.count, index: index)
            setFragmentBytes($0.baseAddress!, length: $0.count, index: index)
        }
    }
}
