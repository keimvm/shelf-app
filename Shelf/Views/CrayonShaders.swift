import Metal
import simd

/// What the GPU needs for the crayon cat. It is made once, on any thread.
struct CrayonShaders: Sendable {
    static let shared = CrayonShaders()

    /// A sketch where the GPU can read it.
    struct Buffers: Sendable {
        // Written once, before anybody else knows them.
        nonisolated(unsafe) let ribs, pens: any MTLBuffer

        init?(_ sketch: CrayonSketch, on device: any MTLDevice) {
            func buffer<Element: BitwiseCopyable>(_ elements: [Element]) -> (any MTLBuffer)? {
                device.makeBuffer(bytes: elements, length: elements.count * MemoryLayout<Element>.stride)
            }
            guard let ribs = buffer(sketch.ribs), let pens = buffer(sketch.pens) else { return nil }
            (self.ribs, self.pens) = (ribs, pens)
        }
    }

    struct Fur: Sendable {
        let buffers: Buffers
        let shadows, papers, head, paws: Range<Int>
    }

    let device: any MTLDevice
    let pipeline: any MTLRenderPipelineState
    /// The height of the paper in red, and how it differs from place to place in green.
    nonisolated(unsafe) let relief: any MTLTexture
    let furs: [Coat: Fur]

    private init?() {
        guard let device = CatStudio.device, let library = try? device.makeLibrary(source: Self.source, options: nil),
              let relief = Self.makeRelief(on: device, from: library) else { return nil }
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = library.makeFunction(name: "crayonRib")
        pipeline.fragmentFunction = library.makeFunction(name: "crayonWax")
        pipeline.rasterSampleCount = CatStudio.sampleCount
        pipeline.depthAttachmentPixelFormat = CatStudio.depthFormat
        let color = pipeline.colorAttachments[0]!
        color.pixelFormat = CatStudio.colorFormat
        color.isBlendingEnabled = true
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: pipeline) else { return nil }
        (self.device, self.pipeline, self.relief) = (device, pipeline, relief)

        var furs: [Coat: Fur] = [:]
        for coat in Coat.allCases {
            let drawing = CrayonDrawing(coat)
            guard let buffers = Buffers(drawing.sketch, on: device) else { return nil }
            furs[coat] = Fur(buffers: buffers, shadows: drawing.shadows, papers: drawing.papers, head: drawing.head, paws: drawing.paws)
        }
        self.furs = furs
    }

    private static func makeRelief(on device: any MTLDevice, from library: any MTLLibrary) -> (any MTLTexture)? {
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: 512, height: 512, mipmapped: true)
        shape.usage = [.shaderRead, .shaderWrite]
        shape.storageMode = .private
        guard let relief = device.makeTexture(descriptor: shape), let function = library.makeFunction(name: "crayonRelief"),
              let pipeline = try? device.makeComputePipelineState(function: function),
              let commands = device.makeCommandQueue()?.makeCommandBuffer(),
              let compute = commands.makeComputeCommandEncoder() else { return nil }
        compute.setComputePipelineState(pipeline)
        compute.setTexture(relief, index: 0)
        compute.dispatchThreadgroups(MTLSize(width: 64, height: 64, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        compute.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: relief)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return commands.status == .completed ? relief : nil
    }

    /// What changes from picture to picture. The shaders and the sketch have the same layout for this, a rib and a pen.
    struct Frame {
        /// Origin and size of the picture, in the space of the head.
        var box: SIMD4<Float>
        /// For each paw: where it goes, its turn and its size.
        var leftPaw, rightPaw: SIMD4<Float>
        /// Where the tips of the left and the right ear go.
        var ears: SIMD4<Float>
        /// Width and flare to the bottom, height, and hop of the whole cat.
        var form: SIMD4<Float>
        /// Color and width of a line around the paper. With a width only this line is drawn.
        var ring = SIMD4<Float>.zero
        var density, turn, nod: Float
        /// How much the strokes move, and in which of the versions.
        var shake, version: Float
    }

    private static let source = """
        #include <metal_stdlib>
        using namespace metal;

        // MARK: Paper

        /// A random number for a place on the paper.
        static float grain(int2 at, uint seed) {
            uint x = uint(at.x) * 0x9e3779b1u ^ uint(at.y) * 0x85ebca77u ^ seed * 0xc2b2ae3du;
            x = (x ^ x >> 15) * 0x2c1b3c6du;
            x = (x ^ x >> 12) * 0x297a2d39u;
            return float((x ^ x >> 15) >> 8) / 16777216;
        }

        /// A pile of tents that are `reach` wide, one every `gap` texels and each of another height. The sum has a normal distribution.
        /// It goes on over the edges of the texture.
        static float heap(int2 at, float2 reach, int gap, uint seed) {
            int2 count = int2(reach) / gap + 1;
            float sum = 0, squares = 0;
            for (int y = -count.y; y <= count.y; y++) for (int x = -count.x; x <= count.x; x++) {
                int2 place = at / gap + int2(x, y);
                float2 near = max(0, reach - abs(float2(place * gap - at)));
                float weight = near.x * near.y;
                sum += weight * (grain(place & (512 / gap - 1), seed) - .5);
                squares += weight * weight;
            }
            return sum / sqrt(squares / 12);
        }

        /// Spreads the heights evenly over 0...1, so that a pressure of .6 covers 60 % of the paper.
        static float even(float height) { return 1 / (1 + exp(-height * (1.5976 + .07056 * height * height))); }

        kernel void crayonRelief(uint2 at [[thread_position_in_grid]], texture2d<float, access::write> relief) {
            int2 place = int2(at);
            float tooth = heap(place, 3, 1, 1) + .22 * heap(place, float2(7, 5), 1, 2);
            relief.write(float4(even(tooth / 1.024), even(heap(place, 29, 4, 3)), 0, 0), at);
        }

        // MARK: Strokes

        struct Rib { float2 at; half2 out; half end, pressure; float along; uint pen; };
        struct Pen { float3 color; float seed, shake, height; uint kind, part; };
        enum { crayon, paint, sheet, rim, shadow };
        enum { head, leftPaw, rightPaw, desk };
        struct Frame { float4 box, paws[2], ears, form, ring; float density, turn, nod, shake, version; };

        struct Wax {
            float4 position [[position]];
            float2 paper;
            /// From -1 to 1 over the stroke and past its ends. For a rim, how far outside of the edge.
            float2 stroke;
            float along, pressure, radius;
            float seed [[flat]];
            float3 color [[flat]];
            uint kind [[flat]];
        };

        static float2 shaken(float2 at, float seed) {
            return float2(sin(at.y * .115 + seed) + .6 * sin(at.x * .23 + at.y * .08 + seed * 1.9),
                          sin(at.x * .105 + seed * 1.3) + .6 * sin(at.y * .21 - at.x * .07 + seed * 2.3));
        }

        static float2 turned(float2 at, float angle) {
            return float2(at.x * cos(angle) - at.y * sin(angle), at.x * sin(angle) + at.y * cos(angle));
        }

        /// Bends the flat drawing around a cat that raises its paws, moves its ears, turns, nods and hops.
        static float2 posed(float2 at, Pen pen, constant Frame& frame) {
            if (pen.part == desk) return at;
            if (pen.part != head) {
                float4 paw = frame.paws[pen.part - 1];
                float2 middle = float2(pen.part == leftPaw ? 41 : 103, 102);
                at = turned((at - middle) * paw.w, paw.z) + middle + paw.xy;
            }
            float ear = (1 - smoothstep(12, 33, at.y)) * smoothstep(16, 30, abs(at.x - 72));
            at += ear * (at.x < 72 ? frame.ears.xy : frame.ears.zw);
            float2 middle = (at - 72) / float2(66, 47);
            // Nearly half a ball, without a sudden bend where it begins.
            float ball = max(0.0, 1 - dot(middle, middle));
            float height = pen.height + 30.7 * ball / sqrt(ball + .05) - 5 * ear;
            // As in CatPose.point.
            float a = frame.turn * M_PI_F / 9, b = frame.nod * M_PI_F * 14 / 180;
            float depth = height * cos(a) - (at.x - 72) * sin(a);
            at = float2(72 + (at.x - 72) * cos(a) + height * sin(a), 70 + (at.y - 70) * cos(b) - depth * sin(b));
            float width = frame.form.x * (1 + frame.form.y * smoothstep(40, 104, at.y));
            return float2(72 + (at.x - 72) * width, 109 + (at.y - 109) * frame.form.z - frame.form.w);
        }

        /// Between two ribs there are four corners.
        vertex Wax crayonRib(uint index [[instance_id]], uint corner [[vertex_id]], const device Rib* ribs [[buffer(0)]],
                             const device Pen* pens [[buffer(1)]], constant Frame& frame [[buffer(2)]]) {
            Rib rib = ribs[index + corner / 2];
            Pen pen = pens[rib.pen];
            Wax wax = {};
            wax.position = float4(0, 0, 0, 1);
            bool isRing = frame.ring.w > 0;
            // Nothing between two marks.
            if (ribs[index].pen != ribs[index + 1].pen || (isRing && pen.kind != rim)) return wax;

            float2 out = float2(rib.out);
            float across = corner % 2 ? 1 : -1;
            // The edge of paper gets soft over a little more than a pixel. On the inside it lies over the sheet, which ends at -.9.
            if (pen.kind == rim) across = across < 0 ? -1.3 : frame.ring.w + .65 / frame.density;
            wax.paper = rib.at + out * across;
            wax.stroke = float2(across - (pen.kind == rim ? frame.ring.w : 0), rib.end);
            wax.along = rib.along;
            wax.pressure = isRing ? 0 : float(rib.pressure);
            wax.radius = length(out);
            wax.color = isRing ? frame.ring.rgb : pen.color;
            wax.kind = pen.kind;
            // The outline is pressed differently each time it is drawn.
            wax.seed = pen.seed + (frame.shake > 0 && pen.shake > .9 ? .13 * frame.version : 0);

            float2 at;
            if (pen.kind == rim && across > 0) {
                // This width is the same all around, however the head is turned.
                float2 side = .5 * float2(-out.y, out.x), way = posed(rib.at + side, pen, frame) - posed(rib.at - side, pen, frame);
                at = posed(rib.at, pen, frame) + across * normalize(float2(way.y, -way.x));
            } else {
                at = posed(wax.paper + frame.shake * pen.shake * shaken(rib.at, pen.seed * 7.3 + frame.version * 2.7), pen, frame);
            }
            float2 place = (at - frame.box.xy) / frame.box.zw;
            wax.position = float4(place.x * 2 - 1, 1 - place.y * 2, 0, 1);
            return wax;
        }

        fragment float4 crayonWax(Wax wax [[stage_in]], texture2d<float> relief [[texture(0)]], constant Frame& frame [[buffer(2)]]) {
            constexpr sampler tiles(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
            if (wax.kind == shadow) {
                float fade = (1 - wax.stroke.x) / 2;
                return float4(wax.color, 1) * .34 * fade * fade;
            }
            // The paper gets coarser in small pictures, or nothing would be left of it.
            float2 paper = relief.sample(tiles, wax.paper * min(1.0 / 96, 1.6 / 512 * frame.density)).rg;
            if (wax.kind == sheet || wax.kind == rim) {
                float shade = wax.kind == rim ? .1 * wax.pressure * saturate(1 + wax.stroke.x / .9) : 0;
                float alpha = wax.kind == rim ? saturate(.5 - wax.stroke.x * frame.density / 1.3) : 1;
                return float4(saturate(wax.color * (1 - .026 * (paper.r - .35)) - shade), 1) * alpha;
            }
            float middle = length(wax.stroke);
            // Streaks along the stroke.
            float2 streak = relief.sample(tiles, float2(wax.along * .0009 + wax.seed * .37,
                                                        wax.stroke.x * wax.radius * .0075 + wax.seed * .61)).rg;
            if (wax.kind == paint) {
                float edge = .95 + .09 * (paper.g - .5) + .05 * (paper.r - .5);
                float alpha = saturate((edge - middle) * wax.radius * frame.density + .5) * mix(1, smoothstep(-.1, .1, 1.12 - paper.r), .7);
                return float4(saturate(wax.color * (1 + .1 * (streak.g - .5))), 1) * alpha * min(1.0, wax.pressure * 1.1);
            }
            // Wax: how hard the crayon presses here, against how deep the paper is here.
            float pressure = wax.pressure * (.86 + .26 * (streak.r - .5) + .22 * (paper.g - .5)) * (1 - smoothstep(.7, 1.03, middle));
            float soft = .09 + .34 * saturate(1.5 - frame.density), over = pressure - paper.r * .94;
            float thick = saturate(over * 1.35);
            float3 color = mix(mix(wax.color, float3(1, .97, .92), .07), wax.color * .94, thick) * (1 + .16 * (streak.r - .5));
            return float4(saturate(color), 1) * smoothstep(-soft, soft, over) * mix(.72, .96, thick);
        }
        """
}
