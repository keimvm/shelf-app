import Dispatch
import Metal
import Synchronization

/// The programs that sew and draw the cat of wool. Made once, usually on a background thread.
struct WoolShaders: Sendable {
    static let shared = WoolShaders()

    let sewLoop, sewThread, stuff: any MTLComputePipelineState
    let loop, fuzz, thread, cloth, ring, label, blush, eye, mouth: any MTLRenderPipelineState
    /// Behind each other, through each other, and on top.
    let solid, sheer, flat: any MTLDepthStencilState

    private init?() {
        guard let device = CatStudio.device,
              let library = try? device.makeLibrary(source: Self.sewing + Self.material, options: nil) else { return nil }

        let sewn = Self.sideBySide(["sewLoop", "sewThread", "stuff"]) { kernel in
            library.makeFunction(name: kernel).flatMap { try? device.makeComputePipelineState(function: $0) }
        }
        let drawn = Self.sideBySide([
            ("loopVertex", "loopFragment", false), ("loopVertex", "loopFragment", true), ("threadVertex", "threadFragment", false),
            ("clothVertex", "clothFragment", false), ("ringVertex", "ringFragment", true), ("cardVertex", "labelFragment", true),
            ("cardVertex", "blushFragment", true), ("cardVertex", "eyeFragment", true), ("cardVertex", "mouthFragment", true),
        ]) { vertex, fragment, blends in
            let pipeline = MTLRenderPipelineDescriptor()
            pipeline.vertexFunction = library.makeFunction(name: vertex)
            pipeline.fragmentFunction = library.makeFunction(name: fragment)
            pipeline.rasterSampleCount = CatStudio.sampleCount
            pipeline.depthAttachmentPixelFormat = CatStudio.depthFormat
            let color = pipeline.colorAttachments[0]!
            color.pixelFormat = CatStudio.colorFormat
            color.isBlendingEnabled = blends
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: pipeline)
        }
        func depth(_ compare: MTLCompareFunction, writes: Bool) -> (any MTLDepthStencilState)? {
            let depth = MTLDepthStencilDescriptor()
            depth.depthCompareFunction = compare
            depth.isDepthWriteEnabled = writes
            return device.makeDepthStencilState(descriptor: depth)
        }
        guard let sewn, let drawn, let solid = depth(.lessEqual, writes: true), let sheer = depth(.lessEqual, writes: false),
              let flat = depth(.always, writes: false) else { return nil }
        (sewLoop, sewThread, stuff) = (sewn[0], sewn[1], sewn[2])
        (loop, fuzz, thread, cloth, ring) = (drawn[0], drawn[1], drawn[2], drawn[3], drawn[4])
        (label, blush, eye, mouth) = (drawn[5], drawn[6], drawn[7], drawn[8])
        (self.solid, self.sheer, self.flat) = (solid, sheer, flat)
    }

    /// Compiling takes most of the time, and one after another it would take three times as long.
    private static func sideBySide<Plan: Sendable, Pipeline: Sendable>(_ plans: [Plan],
                                                                       _ compile: @Sendable (Plan) -> Pipeline?) -> [Pipeline]? {
        let pipelines = Mutex([Int: Pipeline]())
        DispatchQueue.concurrentPerform(iterations: plans.count) { i in
            let pipeline = compile(plans[i])
            pipelines.withLock { $0[i] = pipeline }
        }
        let all = pipelines.withLock { ready in plans.indices.compactMap { ready[$0] } }
        return all.count == plans.count ? all : nil
    }

    // MARK: Drawing

    /// Draws the toy: how it moves, soft daylight, and the face as flat cards on its front. Follows `sewing` in the same library.
    static let material = """
        // As WoolFrame.
        struct Frame {
            float3x3 paws[2];
            float4 pawPlaces[2];
            float4 shoulders[2];
            float4 box, turn, squash, ears;
            float2 gaze, chalk;
            float density, fluff, dimple, pads, shut, wide, open, smile, glad;
        };

        constant float3 window = float3(-.5, -.64, .583);

        // From linear light to sRGB.
        float3 toned(float3 c) {
            c = max(c, 0.0);
            return saturate(pow(c * (1 + c * .12) / (1 + c * .4), 1 / 2.2));
        }

        // Soft daylight from the upper left, a bright room around and the desk below.
        float3 lit(float3 dye, float3 n, float open) {
            // Pale wool passes the light on, so its shade stays warm and clean.
            float pale = ramp(.12, .75, dot(dye, .34));
            open = mix(open, 1.0, .34 * pale);
            float k = saturate((dot(n, window) + .42) / 1.42), up = .5 - .5 * n.y, edge = 1 - saturate(n.z);
            float3 sun = float3(1.1, 1.03, .94) * mix(1.24, .96, pale) * k * k * (3 - 2 * k) * (.35 + .65 * open);
            float3 room = mix(mix(float3(.35, .26, .23), float3(.35, .31, .29), pale), float3(.32, .34, .41), up);
            room *= mix(.88, 1.7, pale) * open;
            float3 desk = mix(float3(.24, .19, .15), float3(.42, .38, .33), pale) * ramp(.05, .95, n.y) * open;
            // The pile shines where it is brushed towards the window, and down catches the light on the outline.
            float brushed = pow(max(0.0, dot(n, normalize(float3(-.42, -.6, 1)))), 5) * (1.35 - .9 * pale) * open;
            float3 down = mix(float3(.03, .027, .03), float3(.12, .12, .144), up) * mix(1.9, 1.0, pale) * open;
            return dye * (sun + room + desk) + pow(dye, .75) * float3(.22, .21, .2) * brushed + pow(dye, .6) * edge * edge * down;
        }

        // MARK: How the toy moves

        float3 turned(constant Frame& frame, float3 v) {
            float4 t = frame.turn;
            float depth = v.z * t.x - v.x * t.y;
            return float3(v.x * t.x + v.z * t.y, v.y * t.z - depth * t.w, depth * t.z + v.y * t.w);
        }

        float4 projected(constant Frame& frame, float3 p) {
            float2 at = (float2(72, 70) + p.xy - frame.box.xy) / frame.box.zw;
            return float4(at.x * 2 - 1, 1 - at.y * 2, .5 - p.z / 320, 1);
        }

        // The stuffing gives way and bulges low.
        float3 squashed(constant Frame& frame, float3 p) {
            float4 s = frame.squash;
            float above = max(0.0, 39 - p.y), waist = p.y - 15;
            float crown = ramp(4, -34, p.y);
            p.x *= 1 + s.x * mix(.35, 1.25, ramp(-34, 34, p.y)) + s.w * exp(-waist * waist / 170);
            p.y += s.z * exp(-p.x * p.x / 700) * crown + s.y * above * above / 76;
            return p;
        }

        // The thread of an eye pulls the stuffing in. Returns how deep.
        float dimple(constant Frame& frame, float3 p, thread float3& n) {
            if (p.z < 0) { return 0; }
            float2 away = float2(abs(p.x) - 28.5, p.y - 7);
            float depth = frame.dimple * exp(-dot(away, away) / 90);
            n = normalize(n - float3(sign(p.x) * away.x, away.y, 0) * depth / 45);
            return depth;
        }

        float2 earTurn(constant Frame& frame, int part) {
            float angle = part == 1 ? frame.ears.x : -frame.ears.z;
            return float2(cos(angle), sin(angle));
        }

        float3 posed(constant Frame& frame, int part, float3 p) {
            if (part > 2) {
                int i = part - 3;
                float3 place = frame.pawPlaces[i].xyz, wrist = place + frame.paws[i] * float3(0, 0, -7);
                // The sleeve reaches back to the shoulder.
                float back = saturate((-p.z - 7) / 14);
                p = place + frame.paws[i] * float3(p.xy, max(p.z, -7.0)) + (frame.shoulders[i].xyz - wrist) * back;
                p.z += frame.shoulders[i].w * 4 * back * (1 - back);
                return p;
            }
            if (part > 0) {
                float2 foot = float2(part == 1 ? -37 : 37, -26), away = p.xy - foot, turn = earTurn(frame, part);
                away.y *= 1 + (part == 1 ? frame.ears.y : frame.ears.w);
                p.xy = foot + float2(away.x * turn.x - away.y * turn.y, away.x * turn.y + away.y * turn.x);
            }
            return squashed(frame, p);
        }

        float3 facing(constant Frame& frame, int part, float3 n) {
            if (part > 2) { return turned(frame, frame.paws[part - 3] * n); }
            if (part > 0) {
                float2 turn = earTurn(frame, part);
                n.xy = float2(n.x * turn.x - n.y * turn.y, n.x * turn.y + n.y * turn.x);
            }
            return turned(frame, n);
        }

        // Soft shadows of the paws on the body.
        float shadow(constant Frame& frame, int part, float3 p) {
            if (part > 2) { return 1; }
            float light = 1;
            for (int i = 0; i < 2; i++) {
                float3 paw = frame.pawPlaces[i].xyz - frame.paws[i][2] * 3 - p;
                float along = dot(paw, window);
                light *= 1 - .34 * ramp(15, 6, length(paw - window * along)) * ramp(0, 8, along);
                light *= 1 - .34 * ramp(19, 10, length(paw));
            }
            return light;
        }

        // MARK: Wool and thread

        struct Fibre {
            float4 position [[position]];
            half3 normal, dye;
            half2 across; // on the screen
            half side;    // from -1 to 1
            half along;   // from 0 to 1 on a loop, in units on a thread
            half open;    // how much light gets there
        };

        // The pile is drawn twice. The second time it is a faint fuzz of longer, thinner hairs.
        struct Pile { float segments, fuzz; };

        float3 onLoop(Strand loop, float size, float t) {
            float3 n = float3(loop.normal.xyz), along = float3(loop.along.xyz), across = cross(n, along);
            float angle = 2 * M_PI_F * loop.along.w + t * 5, c = cos(angle), s = sin(angle);
            return size * (n * (.62 + .1 * s + .62 * s) + c * along + .55 * s * across);
        }

        vertex Fibre loopVertex(uint corner [[vertex_id]], uint i [[instance_id]], const device Strand* strands [[buffer(0)]],
                                constant Palette& coat [[buffer(1)]], constant Frame& frame [[buffer(2)]],
                                constant Pile& pile [[buffer(3)]]) {
            Strand loop = strands[i];
            float t = float(corner >> 1) / pile.segments;
            int part = int(loop.dye.w);
            float3 root = float3(loop.place.xyz), rest = float3(loop.normal.xyz);
            float size = loop.place.w * (1 + frame.fluff) * (1 + .55 * pile.fuzz) * (1 - 2 * fract(loop.dye.w) * frame.pads);
            float sunk = 0;
            if (part == 0) {
                sunk = dimple(frame, root, rest);
                root.z -= sunk;
                loop.normal.xyz = half3(rest);
            }
            float3 bend = onLoop(loop, size, t);
            float3 p = turned(frame, posed(frame, part, root + bend));
            float3 next = turned(frame, posed(frame, part, root + onLoop(loop, size, t + .05)));
            float2 direction = normalize(next.xy - p.xy + 1e-5);

            float2 across = float2(-direction.y, direction.x);
            float side = corner & 1 ? 1 : -1;
            float width = max(loop.normal.w * (1 - .52 * pile.fuzz), 1.1 / frame.density) * mix(.7, 1.0, sin(M_PI_F * t));
            p.xy += across * side * width / 2;

            float3 n = facing(frame, part, normalize(rest + .34 * (bend / size - rest * .62)));
            float3 dye = float3(loop.dye.rgb) * (1 - .05 * sunk);
            // The top of a dark paw stands out from the dark head.
            if (part > 2) { dye *= 1 + coat.pawEdge * ramp(.45, .9, -n.y); }
            // Less light gets to the roots, below the head and between the ears and the head.
            float high = saturate(dot(bend, rest) / (1.3 * size));
            float crease = part == 0 ? 1 - .16 * ramp(26, 40, root.y) : part < 3 ? 1 - .25 * ramp(-26, -16, root.y) : 1;
            float open = crease * mix(mix(.52, .8, sqrt(dot(dye, .33))), 1.06, high) * shadow(frame, part, posed(frame, part, root));
            return { projected(frame, p), half3(n), half3(dye), half2(across), half(side), half(t), half(open) };
        }

        fragment float4 loopFragment(Fibre in [[stage_in]], constant Pile& pile [[buffer(3)]]) {
            float x = clamp(float(in.side), -1.0, 1.0), alpha = mix(1.0, .15 * (1 - in.along * in.along) * (1 - .6 * x * x), pile.fuzz);
            float3 n = normalize(float3(in.normal) + float3(float2(in.across) * x * .55, .25 * (1 - x * x)));
            return float4(toned(lit(float3(in.dye), n, mix(in.open * (1 - .22 * x * x), 1.15, pile.fuzz))) * alpha, alpha);
        }

        vertex Fibre threadVertex(uint corner [[vertex_id]], uint i [[instance_id]], const device Strand* strands [[buffer(0)]],
                                  constant Frame& frame [[buffer(2)]]) {
            Strand stitch = strands[i];
            int part = int(stitch.dye.w);
            float t = float(corner >> 1) / 7;
            float3 start = float3(stitch.place.xyz), line = float3(stitch.along.xyz) - start, n = float3(stitch.normal.xyz);
            // A whisker moves with the cheek but does not get longer with it. Where the cheek bulges it is shorter, to stay in the picture.
            bool isWhisker = fract(stitch.dye.w) > 0;
            if (isWhisker) { line *= 1 - 3 * max(0.0, frame.squash.x); }
            float3 arch = n * stitch.along.w * length(line) * 4;
            float3 here = line * t + arch * t * (1 - t), there = line * (t + .05) + arch * (t + .05) * (.95 - t);
            float3 place = isWhisker ? posed(frame, part, start) + here : posed(frame, part, start + here), p = turned(frame, place);
            float3 next = turned(frame, isWhisker ? posed(frame, part, start) + there : posed(frame, part, start + there));
            float2 direction = normalize(next.xy - p.xy + 1e-5);

            float2 across = float2(-direction.y, direction.x);
            float side = corner & 1 ? 1 : -1;
            n = facing(frame, part, n);
            float round = sqrt(max(0.0, 1 - pow(abs(2 * t - 1), 5)));
            float width = stitch.place.w > 0 ? max(float(stitch.place.w), 1.3 / frame.density) * max(.12, round) : 0;
            // A paw that reaches out takes the place of the whiskers.
            if (isWhisker) { width *= ramp(.3, 0, frame.pads); }
            // The thread on a toe goes into the wool where the paw turns away.
            if (part > 2) { width *= ramp(.12, .42, n.z); }
            p += float3(across * side * width / 2, .6);
            return { projected(frame, p), half3(n), stitch.dye.rgb, half2(across), half(side), half(t * length(line)),
                     half(shadow(frame, part, place) * mix(.62, 1.0, round)) };
        }

        fragment float4 threadFragment(Fibre in [[stage_in]], constant Frame& frame [[buffer(2)]]) {
            float x = clamp(float(in.side), -1.0, 1.0);
            float3 dye = float3(in.dye);
            // Two plies, where there are enough pixels for them.
            float ply = sin(in.along * 4.2 + x * 2.2) * ramp(2.5, 5, frame.density);
            float3 n = normalize(float3(in.normal) * .8 + float3(float2(in.across) * x * .8, .5 * (1 - x * x)));
            float3 c = lit(dye, n, in.open * (1 - .35 * x * x) * (1 + .16 * ply));
            c += (.05 + .12 * dye) * pow(max(0.0, dot(n, normalize(window + float3(0, 0, 1)))), 14) * (1 + .5 * ply);
            return float4(toned(c), 1);
        }

        // MARK: The body below the wool, felt, and the line around the cat

        struct Cloth {
            float4 position [[position]];
            float3 normal, dye, place;
            float felt, edge, open;
            int part [[flat]];
        };

        Skin point(const device Skin* skin, constant Sheet& sheet, uint corner, uint row) {
            return skin[sheet.first + (row + (corner & 1)) * (sheet.columns + 1) + (corner >> 1)];
        }

        vertex Cloth clothVertex(uint corner [[vertex_id]], uint row [[instance_id]], const device Skin* skin [[buffer(0)]],
                                 constant Frame& frame [[buffer(2)]], constant Sheet& sheet [[buffer(3)]]) {
            Skin s = point(skin, sheet, corner, row);
            Cloth out;
            out.place = float3(s.place.xyz);
            float3 p = out.place, n = float3(s.normal.xyz);
            if (sheet.part == 0) { p.z -= dimple(frame, p, n); }
            if (s.dye.w > 1.5) { p *= mix(.72, 1.0, frame.pads); }
            p = posed(frame, sheet.part, p);
            out.position = projected(frame, turned(frame, p));
            out.normal = facing(frame, sheet.part, n);
            out.dye = float3(s.dye.rgb);
            out.felt = s.dye.w;
            out.edge = s.normal.w;
            out.open = shadow(frame, sheet.part, p);
            out.part = sheet.part;
            return out;
        }

        fragment float4 clothFragment(Cloth in [[stage_in]], constant Palette& coat [[buffer(1)]], constant Frame& frame [[buffer(2)]]) {
            float3 n = normalize(in.normal), dye = in.dye;
            float snout = in.part == 0 && in.place.z > 0 ? muzzle(in.place.xy) : 1, open = in.open;
            if (snout < 0) {
                dye = coat.muzzle;
                open *= mix(.8, 1.08, ramp(0, -1.6, snout));
                n = normalize(n + float3(0, -.18, .25));
            }
            if (in.felt > .5 || snout < 0) {
                // Pressed fibres in two directions.
                float2 at = in.place.xy + in.place.z;
                float fibres = noise(float3(rotated(at, -.64) * float2(.9, 3.4), 0));
                fibres += noise(float3(rotated(at, 1.04) * float2(1.1, 3.9), 9));
                dye *= 1 + .1 * fibres * ramp(1.2, 3, frame.density);
                if (snout >= 0) { open *= mix(.62, 1.0, ramp(0, .45, in.edge)); }
            } else {
                open *= mix(.58, .92, ramp(.12, .75, dot(dye, .34)));
            }
            return float4(toned(lit(dye, n, open)), 1);
        }

        // The body once more, larger by what the wool and the line need.
        vertex float4 ringVertex(uint corner [[vertex_id]], uint row [[instance_id]], const device Skin* skin [[buffer(0)]],
                                 constant Frame& frame [[buffer(2)]], constant Sheet& sheet [[buffer(3)]],
                                 constant float2& line [[buffer(5)]]) {
            Skin s = point(skin, sheet, corner, row);
            float pile = line.x * (1 + frame.fluff) * (sheet.part == 0 ? 2.0 : sheet.part > 2 ? 1.3 : .5);
            float3 p = turned(frame, posed(frame, sheet.part, float3(s.place.xyz)));
            p.xy += normalize(facing(frame, sheet.part, float3(s.normal.xyz)).xy + 1e-5) * (pile + line.y);
            return projected(frame, p);
        }

        fragment float4 ringFragment(constant float4& color [[buffer(4)]]) { return color; }

        // MARK: The face and the label, on flat cards

        // As WoolCard.
        struct Card {
            float3 middle, across, down;
            float2 extent;
            int isSewnOn;
        };
        struct Print {
            float4 position [[position]];
            float2 at;
        };

        vertex Print cardVertex(uint corner [[vertex_id]], constant Frame& frame [[buffer(2)]], constant Card& card [[buffer(3)]]) {
            float2 at = float2(corner & 1 ? 1 : -1, corner & 2 ? 1 : -1) * card.extent;
            float3 bend = card.across * at.x + card.down * at.y;
            return { projected(frame, card.isSewnOn ? turned(frame, squashed(frame, card.middle) + bend) : card.middle + bend), at };
        }

        // How much of a pixel lies within a shape, from the distance to its edge.
        float inside(float distance, float density) { return saturate(.5 - distance * density); }

        float4 over(float4 top, float4 below) { return top + below * (1 - top.a); }

        fragment float4 blushFragment(Print in [[stage_in]], constant Palette& coat [[buffer(1)]], constant Frame& frame [[buffer(2)]],
                                       constant Card& card [[buffer(3)]]) {
            float a = coat.blush.a * (card.middle.x < 0 ? frame.chalk.x : frame.chalk.y);
            a *= ramp(2, -3, (length(in.at / float2(7.5, 4.5)) - 1) * 5.4);
            return float4(coat.blush.rgb * a, a);
        }

        // A bead that is always round. It shrinks to a dot, and the dot grows into one stitched arc. There is never a lid.
        fragment float4 eyeFragment(Print in [[stage_in]], constant Palette& coat [[buffer(1)]], constant Frame& frame [[buffer(2)]]) {
            float px = frame.density, shut = frame.shut;
            float small = ramp(0, .3, shut), shrunk = ramp(.3, .38, shut), sewn = ramp(.32, .345, shut);

            float2 radii = mix(mix(float2(6.8, 7.5) * frame.wide, float2(5.2, 5.5), small), 1.1, shrunk);
            float2 q = (in.at + float2(0, 2.2) * shrunk) / radii;
            float l = length(q), d = (l - 1) * l / max(length(q / radii), 1e-3), r2 = min(1.0, l * l);
            // Glass: dark, but never dead. The window above, a warm desk below.
            float3 glass = float3(.009, .006, .009);
            glass += (float3(.075, .04, .034) * ramp(0, 1, q.y) + float3(.03, .034, .05) * ramp(-.1, -1, q.y)) * r2;
            float glint = 1 - ramp(.36, .38, shut);
            float2 look = frame.gaze * .1;
            float large = length((q - float2(-.33, -.38) - look) * float2(1, .94)) - .33 * glint;
            float little = length(q - float2(.36, .44) - look) - .14 * glint;
            glass = mix(glass, 1.9, inside(large * radii.x, px) * step(.05, glint));
            glass = mix(glass, float3(.75, .66, .62), inside(little * radii.x, px) * step(.05, glint) * .85);
            // A pale ring below it, and the hollow it sits in.
            float bead = inside(d, px), below = ramp(-.3, .1, in.at.y / max(length(in.at), .01));
            float ring = inside(d - .8, px) * below * (1 - small), hollow = .24 * (1 - .7 * shrunk) * exp(-max(d, 0.0) * .75);
            float a = max(bead, max(ring, hollow));
            float4 open = float4(toned(mix(mix(float3(.02, .01, .012), coat.eyeRing, ring), glass, bead)) * a, a);

            // Part of a circle, 12 wide and 3.5 deep. It bends up when the cat is glad and down when it sleeps.
            float2 v = float2(abs(in.at.x), (frame.glad > 0 ? 1.2 - in.at.y : in.at.y - .2) + 3.393);
            float radius = 6.893, reach = mix(.02, 1.056, ramp(.32, .42, shut)), angle = atan2(v.x, v.y);
            float away = angle < reach ? abs(length(v) - radius) : length(v - radius * float2(sin(reach), cos(reach)));
            float thick = max(.95, 1.4 / px), t = inside(away - thick, px);
            float twist = sin(angle * sign(in.at.x) * radius * 3.3 + (length(v) - radius) * 2) * ramp(2, 4, px);
            float3 yarn = coat.eyelid * (.8 + .28 * twist) * mix(.7, 1.1, ramp(thick, 0, away));
            float4 arc = float4(toned(yarn) * t, max(t, .2 * exp(-max(away - thick, 0.0) * 1.3)));
            return over(arc * sewn, open * (1 - ramp(.37, .4, shut)));
        }

        float awayFromNose(float2 p) {
            p.x = abs(p.x);
            float2 tip = float2(0, .55), edge = float2(1.9, -1.7);
            float side = length(p - tip - edge * saturate(dot(p - tip, edge) / dot(edge, edge)));
            bool isIn = p.x * 1.7 < (.55 - p.y) * 1.9 && p.y > -1.15;
            return isIn ? -min(side, p.y + 1.15) : min(side, length(p - float2(min(p.x, 1.9), -1.15)));
        }

        fragment float4 mouthFragment(Print in [[stage_in]], constant Palette& coat [[buffer(1)]], constant Frame& frame [[buffer(2)]]) {
            float2 w = in.at;
            float px = frame.density, fine = ramp(2, 4, px), open = frame.open, isOpen = step(.05, open);
            float4 color = 0;

            // Two arcs of thick thread side by side, and the open mouth below them.
            float radius = 3.75 + .35 * frame.smile;
            float2 q = float2(abs(w.x) - radius, w.y - 5 + .5 * open);
            float angle = clamp(atan2(q.y, q.x), .25 - .45 * frame.smile, 3.02);
            float line = length(q - radius * float2(cos(angle), sin(angle))), thick = max(.8, .95 / px);
            float hole = (length((w - float2(0, 6.6 + .9 * open)) / float2(3.4 + 1.1 * frame.glad, 4.7)) - open) * 3.4;
            hole = max(hole, sqrt(max(0.0, radius * radius - q.x * q.x)) - q.y);
            float3 tongue = mix(float3(.16, .035, .035), float3(.8, .22, .2), ramp(8.3, 9.9, w.y + .1 * w.x * w.x));
            tongue *= mix(.6, 1.0, ramp(0, -1, hole));
            float hollow = .3 * exp(-max(line - thick, 0.0) * 1.6);
            color = float4(float3(.03, .012, .01) * hollow, hollow);
            color = mix(color, float4(toned(coat.line * .9), 1), inside(hole - .8 * open, px) * isOpen);
            color = mix(color, float4(toned(tongue), 1), inside(hole, px) * isOpen);
            float3 yarn = coat.line * (1 + .35 * sin((abs(w.x) - w.y) * 4.4) * fine) * mix(.75, 1.3, ramp(thick, -.2, line));
            color = mix(color, float4(toned(yarn), 1), inside(line - thick, px));

            // The nose is satin stitch.
            float n = awayFromNose(w) - 1.75, nose = inside(n, px), fan = w.x * (1 - .1 * (w.y + 1)) * 6.6;
            color = mix(color, float4(0, 0, 0, 1), .21 * exp(-max(n, 0.0) * 1.1) * (1 - nose));
            float3 bulge = normalize(float3(w.x * .18 + cos(fan) * .28 * fine, (w.y + .4) * .42, 1));
            float2 shine = (w + float2(1.3, 1.4)) * float2(.7, 1.5);
            float3 satin = coat.nose * (.42 + .85 * clamp(dot(bulge, window) * .6 + .5, 0.0, 1.2)) * (1 + .16 * sin(fan) * fine);
            satin = satin * mix(.72, 1.0, ramp(0, -.9, n)) + float3(1, .9, .85) * .22 * exp(-dot(shine, shine));
            return mix(color, float4(toned(satin), 1), nose);
        }

        // A small woven label in the side seam, with a heart.
        fragment float4 labelFragment(Print in [[stage_in]], constant Palette& coat [[buffer(1)]], constant Frame& frame [[buffer(2)]]) {
            float2 w = in.at;
            float px = frame.density, t = saturate(dot(w - float2(-5.75, -5), float2(14, 11)) / 317);
            float3 color = pow(coat.label * (t < .35 ? mix(.55, 1.15, t / .35) : mix(1.15, .85, (t - .35) / .65)), 1 / 2.2);
            color = mix(color, 1, .1 * step(fract((w.y + 4.4) / 1.1), .45));
            float seam = inside(abs(w.x + 2.15) - .3, px) * step(fract((w.y + 4) / 2.2), .59) * step(abs(w.y), 4);
            color = mix(color, float3(1, .98, .94), .9 * seam);
            float2 h = float2(abs(w.x - 3.7), 2.4 - w.y) / 4.3;
            float heart = h.x + h.y > 1 ? length(h - float2(.25, .75)) - .3536
                : min(length(h - float2(0, 1)), length(h - .5 * max(h.x + h.y, 0.0))) * sign(h.x - h.y);
            color = mix(color, float3(1, .973, .925), inside(heart * 4.3, px));
            float2 corner = abs(w) - float2(5.75, 3.8);
            float a = inside(length(max(corner, 0.0)) + min(max(corner.x, corner.y), 0.0) - 1, px);
            return float4(color, 1) * a;
        }
        """
}
