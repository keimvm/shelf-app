import AppKit
import Metal

/// A cat of a material that Core Graphics cannot draw.
@MainActor
protocol CatFigure: AnyObject {
    /// What a picture covers, in the space of the head (`CatShape`).
    var box: CGRect { get }
    /// `width` by `height` pixels from the upper left corner of the box, `density` of them for one unit.
    func picture(of cat: CatHead, density: CGFloat, width: Int, height: Int, ring: (rgb: Int, width: CGFloat)?) -> CGImage?
}

/// Has the GPU draw a cat and hands over an image, so the shelf, a drag and the settings show it in the same way as clay.
@MainActor
final class CatStudio {
    nonisolated static let device = MTLCreateSystemDefaultDevice()
    nonisolated static let colorFormat = MTLPixelFormat.bgra8Unorm
    nonisolated static let depthFormat = MTLPixelFormat.depth32Float
    nonisolated static let sampleCount = 4

    // MARK: Pictures

    private struct Still: Hashable {
        let coat: Coat
        let design: CatDesign
        let isAsleep: Bool
        let ring: Int?
        let width, height: Int
    }
    private static var stills: [Still: CGImage] = [:]

    /// Draws into the current context, with the same space and scale as clay. False when there is no picture.
    static func draw(_ cat: CatHead, by figure: any CatFigure, at chin: NSPoint, scale: CGFloat, contrast: Bool) -> Bool {
        guard let g = NSGraphicsContext.current?.cgContext else { return false }
        let place = g.userSpaceToDeviceSpaceTransform, box = figure.box
        let density = hypot(place.a, place.b) * scale
        let width = Int((box.width * density).rounded(.up)), height = Int((box.height * density).rounded(.up))
        guard width > 0, height > 0 else { return false }
        let ring = cat.ring(contrast: contrast)
        /// Once more if the GPU has dropped it.
        func make() -> CGImage? {
            func once() -> CGImage? { figure.picture(of: cat, density: density, width: width, height: height, ring: ring) }
            return once() ?? once()
        }

        let picture: CGImage
        if cat.pose == .still, cat.act == .rest {
            // Most cats sit still. The number on the bell or the size in the row can change without the GPU.
            let key = Still(coat: cat.coat, design: cat.design, isAsleep: cat.isAsleep, ring: ring?.rgb, width: width, height: height)
            if let ready = stills[key] {
                picture = ready
            } else {
                guard let new = make() else { return false }
                if stills.count >= 48 { stills.removeAll() }
                stills[key] = new
                picture = new
            }
        } else {
            guard let new = make() else { return false }
            picture = new
        }

        let size = CGSize(width: CGFloat(width) / density * scale, height: CGFloat(height) / density * scale)
        var origin = CGPoint(x: chin.x + (box.minX - CatShape.chin.x) * scale,
                             y: chin.y + (CatShape.chin.y - box.minY) * scale - size.height)
        if place.b == 0, place.c == 0 {
            // On whole pixels nothing is blurred.
            let pixel = origin.applying(place)
            origin = CGPoint(x: pixel.x.rounded(), y: pixel.y.rounded()).applying(place.inverted())
        }
        g.saveGState()
        g.interpolationQuality = .high
        g.draw(picture, in: CGRect(origin: origin, size: size))
        g.restoreGState()
        return true
    }

    // MARK: The GPU

    static let shared = CatStudio()

    /// Can be made on any thread.
    private struct Tools: Sendable {
        let queue: any MTLCommandQueue
        let shrink: any MTLRenderPipelineState
    }
    nonisolated private static let tools: Tools? = {
        guard let device, let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: source, options: nil) else { return nil }
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = library.makeFunction(name: "whole")
        pipeline.fragmentFunction = library.makeFunction(name: "shrink")
        pipeline.colorAttachments[0].pixelFormat = colorFormat
        guard let shrink = try? device.makeRenderPipelineState(descriptor: pipeline) else { return nil }
        return Tools(queue: queue, shrink: shrink)
    }()

    nonisolated static func prepare() { _ = tools }

    let queue: any MTLCommandQueue
    private let shrink: any MTLRenderPipelineState
    /// The textures of the last sizes. An animation needs the same ones for every frame.
    private var canvases: [Canvas] = []

    private struct Canvas {
        let width, height: Int
        let color, depth, resolved: any MTLTexture
    }

    private struct Paper {
        let texture: any MTLTexture
        let pixels: any MTLBuffer
        let stride: Int
    }
    private var papers: [Paper] = []

    private init?() {
        guard let tools = Self.tools else { return nil }
        (queue, shrink) = (tools.queue, tools.shrink)
    }

    nonisolated private static let source = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 whole(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }
        fragment float4 shrink(float4 at [[position]], texture2d<float> picture [[texture(0)]], constant float& factor [[buffer(0)]]) {
            constexpr sampler smooth(coord::pixel, filter::linear, address::clamp_to_zero);
            float2 middle = at.xy * factor;
            float side = (factor - 1) * .5;
            float4 sum = 0;
            for (int i = 0; i < 4; i++) sum += picture.sample(smooth, middle + side * float2(i & 1 ? .5 : -.5, i & 2 ? .5 : -.5));
            return sum * .25;
        }
        """

    /// One render pass with depth, `sampling` times as fine as the picture. Colors are sRGB with the alpha multiplied in.
    func image(width: Int, height: Int, sampling: CGFloat = 1, draw: (any MTLRenderCommandEncoder) -> Void) -> CGImage? {
        let fine = (width: Int((CGFloat(width) * sampling).rounded(.up)), height: Int((CGFloat(height) * sampling).rounded(.up)))
        guard let canvas = canvas(width: fine.width, height: fine.height), let paper = paper(width: width, height: height),
              let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = canvas.color
        pass.colorAttachments[0].resolveTexture = canvas.resolved
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = canvas.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        draw(encoder)
        encoder.endEncoding()

        let output = MTLRenderPassDescriptor()
        output.colorAttachments[0].texture = paper.texture
        output.colorAttachments[0].loadAction = .dontCare
        output.colorAttachments[0].storeAction = .store
        guard let copy = commands.makeRenderCommandEncoder(descriptor: output) else { return nil }
        var factor = Float(sampling)
        copy.setRenderPipelineState(shrink)
        copy.setFragmentTexture(canvas.resolved, index: 0)
        copy.setFragmentBytes(&factor, length: 4, index: 0)
        copy.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        copy.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: paper.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: paper.pixels, destinationOffset: 0, destinationBytesPerRow: paper.stride, destinationBytesPerImage: paper.stride * height)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }

        let data = Data(bytes: paper.pixels.contents(), count: paper.stride * height)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: paper.stride,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: layout, provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func canvas(width: Int, height: Int) -> Canvas? {
        if let ready = canvases.first(where: { $0.width == width && $0.height == height }) { return ready }
        func texture(_ format: MTLPixelFormat, samples: Int) -> (any MTLTexture)? {
            let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            shape.usage = samples == 1 ? [.renderTarget, .shaderRead] : .renderTarget
            shape.textureType = samples == 1 ? .type2D : .type2DMultisample
            shape.sampleCount = samples
            // Neither leaves the tiles of the GPU.
            shape.storageMode = samples > 1 && queue.device.supportsFamily(.apple7) ? .memoryless : .private
            return queue.device.makeTexture(descriptor: shape)
        }
        guard let color = texture(Self.colorFormat, samples: Self.sampleCount), let depth = texture(Self.depthFormat, samples: Self.sampleCount),
              let resolved = texture(Self.colorFormat, samples: 1) else { return nil }
        if canvases.count >= 4 { canvases.removeFirst() }
        let canvas = Canvas(width: width, height: height, color: color, depth: depth, resolved: resolved)
        canvases.append(canvas)
        return canvas
    }

    private func paper(width: Int, height: Int) -> Paper? {
        if let ready = papers.first(where: { $0.texture.width == width && $0.texture.height == height }) { return ready }
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.colorFormat, width: width, height: height, mipmapped: false)
        shape.usage = .renderTarget
        shape.storageMode = .private
        let stride = (width * 4 + 255) & ~255
        guard let texture = queue.device.makeTexture(descriptor: shape),
              let pixels = queue.device.makeBuffer(length: stride * height, options: .storageModeShared) else { return nil }
        if papers.count >= 4 { papers.removeFirst() }
        let paper = Paper(texture: texture, pixels: pixels, stride: stride)
        papers.append(paper)
        return paper
    }
}
