extension WoolShaders {
    /// Makes the toy once on the GPU: its stuffed body, the loops of wool on it and the threads of the embroidery.
    ///
    /// The model has x to the right, y down and z towards the viewer. Its origin is the point (72, 70) of the head.
    /// Parts: 0 the head, 1 and 2 the ears, 3 and 4 the paws. The left one comes first.
    static let sewing = """
        #include <metal_stdlib>
        using namespace metal;

        // The colors of a coat in linear light, as in WoolPalette.
        struct Palette {
            float3 main, second, third, muzzle, paw, felt, nose, line, hem, mark, whisker, toe, eyelid, eyeRing, label;
            float4 blush;
            int pattern;
            float pawEdge;
        };
        constant int hachiware = 1, mike = 2;

        // As in WoolCat, and so are the sheets.
        struct Batch {
            int kind;
            uint count;
            float size, width;
        };

        // A loop of wool, or a thread from one place to another.
        struct Strand {
            half4 place;   // and the size of the loop, or the width of the thread
            half4 normal;  // and the width of the loop
            half4 along;   // which way the loop lies and where it begins, or the end of the thread and its arch
            half4 dye;     // and the part, plus a half for wool that gives way to a pad, and for a whisker
        };

        // A grid of points on the body. The points of a pad of felt lie on a paw.
        struct Sheet {
            uint columns, rows, first;
            int part, pad;
        };
        struct Skin {
            half4 place;
            half4 normal;  // and how far it is from the edge of the felt
            half4 dye;     // and 1 for felt, 2 for a pad
        };

        float ramp(float from, float to, float x) {
            x = saturate((x - from) / (to - from));
            return x * x * (3 - 2 * x);
        }

        struct Dice {
            uint state;
            Dice(uint i, uint kind) thread : state((i + (kind << 20)) * 2654435769u ^ 23u) { next(); }
            float next() thread {
                state = state * 747796405u + 2891336453u;
                uint word = ((state >> ((state >> 28) + 4)) ^ state) * 277803737u;
                return float((word >> 22) ^ word) * 0x1p-32f;
            }
            float between(float a, float b) thread { return mix(a, b, next()); }
            float3 direction() thread {
                float z = between(-1, 1), angle = between(0, 2 * M_PI_F);
                return float3(sqrt(1 - z * z) * float2(cos(angle), sin(angle)), z);
            }
        };

        float grain(int3 p) {
            uint h = uint(p.x) * 374761393u + uint(p.y) * 668265263u + uint(p.z) * 1274126177u;
            h = (h ^ h >> 13) * 1103515245u;
            return float(h ^ h >> 16) * 0x1p-32f;
        }

        // From -1 to 1.
        float noise(float3 p) {
            int3 cell = int3(floor(p));
            float3 f = fract(p);
            f = f * f * (3 - 2 * f);
            float sum = 0;
            for (int i = 0; i < 8; i++) {
                int3 corner = int3(i & 1, i >> 1 & 1, i >> 2);
                float3 weight = select(1 - f, f, corner == 1);
                sum += grain(cell + corner) * weight.x * weight.y * weight.z;
            }
            return sum * 2 - 1;
        }

        // The body. Distances are negative inside.

        float ball(float3 p, float3 r) {
            float a = length(p / r), b = length(p / (r * r));
            return a * (a - 1) / max(b, 1e-6);
        }

        float joined(float a, float b, float softness) {
            float h = max(softness - abs(a - b), 0.0) / softness;
            return min(a, b) - h * h * softness / 4;
        }

        float body(int part, float3 p) {
            if (part > 2) {
                // The toes point forward and the pads down. Behind them is a short sleeve.
                float back = saturate(-p.z / 17);
                return joined(ball(p, float3(11.6, 9.4, 11.5)), length(p - float3(0, .5, -17 * back)) - 8.2, 7);
            }
            p.x = abs(p.x);
            float d = ball(p, float3(55, 42, 41));
            d = joined(d, ball(p - float3(24, -10, -2), float3(38.5, 30.5, 33)), 14);
            d = joined(d, ball(p - float3(32, 13, 3), float3(32, 25.5, 32)), 14);
            return joined(d, ball(p - float3(6, 16.6, 32), float3(8.6, 7.4, 10)), 6);
        }

        struct Spot { float3 place, normal; };

        // Where a line from the inside to the outside comes out.
        Spot surface(int part, float3 inside, float3 outside) {
            for (int i = 0; i < 18; i++) {
                float3 middle = (inside + outside) / 2;
                if (body(part, middle) < 0) { inside = middle; } else { outside = middle; }
            }
            float2 e = float2(.4, 0);
            float3 normal = float3(body(part, inside + e.xyy) - body(part, inside - e.xyy),
                                   body(part, inside + e.yxy) - body(part, inside - e.yxy),
                                   body(part, inside + e.yyx) - body(part, inside - e.yyx));
            return { inside, normalize(normal) };
        }

        Spot towards(int part, float3 direction) {
            float3 core = float3(0, part > 2 ? 0 : 2, 0);
            return surface(part, core, core + direction * (part > 2 ? 50 : 90));
        }

        Spot front(float2 p) { return surface(0, float3(p, 0), float3(p, 60)); }

        // An ear is a padded sheet: a triangle with round corners, a rim, and a hollow lined with felt. This is the left one.

        constant float2 corners[3] = { float2(-27.5, -33.5), float2(-49, -21.5), float2(-44, -54) };
        constant float rim = 3.7;

        float ear(float2 p) {
            float away = 1e9, side = 0;
            for (int i = 0; i < 3; i++) {
                float2 a = p - corners[i], edge = corners[(i + 1) % 3] - corners[i];
                away = min(away, length(a - edge * saturate(dot(a, edge) / dot(edge, edge))));
                side += sign(a.x * edge.y - a.y * edge.x);
            }
            return (abs(side) == 3 ? -away : away) - 6.6;
        }

        float2 outwards(float2 p) {
            float2 e = float2(.3, 0);
            return normalize(float2(ear(p + e.xy) - ear(p - e.xy), ear(p + e.yx) - ear(p - e.yx)) + 1e-6);
        }

        Spot onEar(float2 p, float d) {
            float2 out = outwards(p);
            if (d < -rim) {
                return { float3(p, -3 - 2.6 * ramp(-rim, -rim - 5, d)), normalize(float3(-.35 * ramp(-rim - 6, -rim, d) * out, 1)) };
            }
            float k = clamp((d + rim / 2) / (rim / 2), -1.0, 1.0), height = sqrt(1 - k * k);
            return { float3(p, -3 + rim / 2 * height * 1.25), normalize(float3(out * k * (k < 0 ? .45 : 1), height + .12)) };
        }

        // The markings, as distances on the front of the head.

        float oval(float2 p, float2 r) { return (length(p / r) - 1) * min(r.x, r.y); }

        float muzzle(float2 p) {
            float cheeks = oval(float2(abs(p.x) - 6.1, p.y - 16.7), float2(7.4, 7));
            return joined(joined(cheeks, oval(p - float2(0, 11.6), float2(5.8, 3.9)), 3), oval(p - float2(0, 19.6), float2(6, 3.6)), 3);
        }

        struct Patch { float2 middle, radii; float angle, seed; };
        constant Patch patches[2] = { { { -36, -30 }, { 31, 21 }, .35, 3 }, { { 46, -27 }, { 25, 25 }, .5, 7 } };

        float2 rotated(float2 v, float angle) {
            float c = cos(angle), s = sin(angle);
            return float2(c * v.x - s * v.y, s * v.x + c * v.y);
        }

        float patch(int i, float2 p) {
            return oval(rotated(p - patches[i].middle, -patches[i].angle), patches[i].radii)
                + 1.1 * noise(float3(p * .12, patches[i].seed));
        }

        // The white wedge of the hachiware: how wide it is at some heights.
        constant float2 wedge[10] = { { -28, 0 }, { -26.5, 2.2 }, { -22, 3.8 }, { -10, 7 }, { 0, 11 },
                                      { 8, 16.5 }, { 14, 21.5 }, { 21, 25.5 }, { 30, 26.5 }, { 45, 25 } };

        bool isInWedge(float2 p) {
            float width = -20;
            for (int i = 0; i < 9; i++) {
                float2 a = wedge[i], b = wedge[i + 1];
                if (p.y >= a.x) { width = mix(a.y, b.y, saturate((p.y - a.x) / (b.x - a.x))); }
            }
            return abs(p.x) < width;
        }

        float3 dyed(constant Palette& coat, int part, float3 p) {
            bool isCalico = coat.pattern == mike;
            float3 own = !isCalico || part == 0 ? coat.main : part & 1 ? coat.second : coat.third;
            if (part > 2) { return mix(own, coat.paw, ramp(-9, -5, p.z)); } // a mitten on a sleeve
            if (part > 0 || (p.z <= 0 && coat.pattern == 0)) { return own; }
            if (coat.pattern == hachiware) { return isInWedge(p.xy) ? coat.second : own; }
            if (isCalico) {
                float left = patch(0, p.xy), right = patch(1, p.xy), edge = min(left, right);
                if (edge < 0) { return left < 0 ? coat.second : coat.third; }
                if (p.z <= 0) { return own; }
                if (edge < 1.6) { return own * mix(.62, 1.0, edge / 1.6); } // the patch lies on top
            }
            return muzzle(p.xy) < 0 ? coat.muzzle : own;
        }

        // Stripes are embroidered. Each has 3 points and a width, and all but the first are on both sides.
        constant float2 stripes[4][3] = { { { 0, -31 }, { 0, -24 }, { 0, -17 } }, { { 14.5, -29.5 }, { 13.4, -24 }, { 11.6, -18.5 } },
                                          { { 60, -5 }, { 54.5, -3.4 }, { 49, -1.4 } }, { { 62.5, 6 }, { 57, 6.8 }, { 51.5, 7.6 } } };
        constant float stripeWidths[4] = { 2.6, 2.4, 2.1, 2.1 };

        // How much of the wool is left beside the threads of a stripe.
        float besideStripes(float2 p) {
            p.x = abs(p.x);
            float left = 1;
            for (int i = 0; i < 8; i++) {
                float2 start = stripes[i / 2][i & 1], line = stripes[i / 2][(i & 1) + 1] - start;
                float away = length(p - start - line * saturate(dot(p - start, line) / dot(line, line)));
                left = min(left, ramp(stripeWidths[i / 2] - .6, stripeWidths[i / 2] + 1.6, away));
            }
            return left;
        }

        // Pads of felt under a paw: a big one and three toes.
        constant float3 padMiddles[4] = { { 0, 9.6, -1.2 }, { -5.9, 7.4, 5.2 }, { 0, 8, 7.6 }, { 5.9, 7.4, 5.2 } };
        constant float3 padRadii[4] = { { 5.4, 2, 4.3 }, { 2.3, 1.9, 2.8 }, { 2.4, 1.9, 2.8 }, { 2.3, 1.9, 2.8 } };

        // Where a loop is rooted. False when the dice have to be thrown again.
        struct Root {
            Spot spot;
            float size, width, gives;
        };

        bool rootOnHead(thread Dice& dice, bool isStriped, thread Root& root) {
            float3 direction = dice.direction();
            if (direction.z < -.45) { return false; }
            Spot spot = towards(0, direction);
            // As many on a far part of the surface as on a near one.
            if (dice.next() > length_squared(spot.place - float3(0, 2, 0)) / 4600 || spot.normal.z < -.45) { return false; }
            root = { spot, 1, 1, 0 };
            if (spot.place.z <= 0) { return true; }
            float2 p = float2(abs(spot.place.x), spot.place.y);
            float snout = muzzle(p), left = isStriped ? besideStripes(p) : 1;
            if (snout < -1.2 || left < .15) { return false; }
            // The pile is short on the face and shorter still around the muzzle.
            float middle = .55 * ramp(40, 20, length(float2(p.x * .8, p.y - 12)));
            float calm = max3(ramp(17, 8, length(p - float2(28.5, 7))), ramp(4, 0, snout), middle);
            float neat = ramp(3, 1, abs(snout));
            root.size = mix(1, .66, calm) * mix(.55, 1.0, left) * (1 - .3 * neat);
            root.width = mix(1, .75, calm) * (1 - .2 * neat);
            return true;
        }

        bool rootOnEar(thread Dice& dice, bool isRight, thread Root& root) {
            float2 p = float2(dice.between(-64, -20), dice.between(-60, -10));
            float d = ear(p);
            if (d > 0 || d < .3 - rim) { return false; }
            root = { onEar(p, d), .8, .85, 0 };
            if (dice.next() < .35) {
                root.spot.normal = normalize(float3(outwards(p), .15));
                root.spot.place.z -= 2;
            }
            if (isRight) {
                root.spot.place.x *= -1;
                root.spot.normal.x *= -1;
            }
            return true;
        }

        bool rootOnPaw(thread Dice& dice, thread Root& root) {
            float3 direction = dice.direction();
            Spot spot = towards(3, direction);
            if (spot.place.z > -7 && dice.next() < .35) { return false; }
            if (dice.next() > length_squared(spot.place) / max(.22, dot(spot.normal, direction)) / 1700) { return false; }
            root = { spot, .72, .8, 0 };
            for (int i = 0; i < 4; i++) {
                float2 away = (spot.place.xz - padMiddles[i].xz) / (padRadii[i].xz + .8);
                if (length(away) < 1 && spot.place.y > 3) { root.gives = .5; }
            }
            return true;
        }

        kernel void sewLoop(device Strand* strands [[buffer(0)]], constant Palette& coat [[buffer(1)]],
                            constant Batch& batch [[buffer(2)]], uint i [[thread_position_in_grid]]) {
            Dice dice(i, batch.kind);
            int part = batch.kind + (batch.kind > 0 ? i & 1 : 0);
            Root root;
            for (int tries = 0; tries < 400; tries++) {
                if (part == 0 ? rootOnHead(dice, any(coat.mark > 0), root)
                    : part < 3 ? rootOnEar(dice, part == 2, root) : rootOnPaw(dice, root)) { break; }
            }
            float3 p = root.spot.place, n = root.spot.normal, along = dice.direction();
            float shade = dice.between(-.5, .5) + .6 * noise(float3(p.xy, p.z + part * 56) * .16);
            strands[i].place = half4(half3(p), batch.size * root.size * dice.between(.82, 1.2));
            strands[i].normal = half4(half3(n), batch.width * root.width * dice.between(.85, 1.15));
            strands[i].along = half4(half3(normalize(along - n * dot(along, n))), dice.next());
            strands[i].dye = half4(half3(dyed(coat, part, p) * (1 + .13 * shade)), part + root.gives);
        }

        // The kinds of thread, as in WoolCat.
        constant int hem = 0, whisker = 1, stripe = 2, seam = 3, toe = 4;

        kernel void sewThread(device Strand* strands [[buffer(0)]], constant Palette& coat [[buffer(1)]],
                              constant Batch& batch [[buffer(2)]], uint i [[thread_position_in_grid]]) {
            Spot a, b;
            float3 dye;
            float width = 1.15, height = 1.7, arch = .16, part = 0;
            if (batch.kind == hem) {
                // A running stitch below the crown closes the pocket.
                float2 x = -26 + 5.8 * float(i) + float2(0, 3.7);
                float2 y = -36.5 + .0035 * x * x + 6e-7 * x * x * x * x + .25 * sin(x * .9);
                a = front(float2(x[0], y[0]));
                b = front(float2(x[1], y[1]));
                dye = coat.hem;
                width = 1.35;
                height = 2.5;
            } else if (batch.kind == whisker) {
                float side = i & 1 ? 1 : -1, y = i & 2 ? 19 : 13;
                a = front(float2(side * 48.5, y));
                b = { float3(side * 69.5, y + (i & 2 ? .7 : -2.7), 14), normalize(float3(side * .5, .6, .6)) };
                dye = coat.whisker;
                width = .9;
                height = 2.2;
                arch = .1;
                part = .5;
            } else if (batch.kind == stripe) {
                // Satin stitch: threads side by side across the stripe.
                const uint each = 16;
                uint which = (i / each + 1) / 2;
                float side = i / each & 1 ? 1 : -1, t = float(i % each) / (each - 1), u = t * 2;
                constant float2* points = stripes[which];
                float2 along = normalize(mix(points[1] - points[0], points[2] - points[1], ramp(.3, .7, t)));
                float2 middle = u < 1 ? mix(points[0], points[1], u) : mix(points[1], points[2], u - 1);
                float2 across = (float2(-along.y, along.x) + .35 * along) * stripeWidths[which] * pow(sin(M_PI_F * mix(.1, .9, t)), .55);
                across *= .95 + .1 * Dice(i, 9).next();
                a = front((middle - across) * float2(side, 1));
                b = front((middle + across) * float2(side, 1));
                dye = coat.mark;
                width = 1.12;
                arch = .22;
            } else if (batch.kind == seam) {
                // Whip stitches around a patch, at even distances.
                const uint each = 36;
                Patch around = patches[i / each];
                float angle = 0;
                for (uint k = 0; k < i % each; k++) { angle += 4.4 / length(around.radii * float2(sin(angle), cos(angle))); }
                float2 out = normalize(rotated(around.radii * float2(cos(angle), sin(angle)), around.angle));
                float near = 5, far = 60;
                for (int k = 0; k < 12; k++) {
                    float middle = (near + far) / 2;
                    if (patch(i / each, around.middle + out * middle) < 0) { near = middle; } else { far = middle; }
                }
                float2 edge = around.middle + out * near;
                a = front(edge - out * 1.9);
                b = front(edge + out * 1.9);
                dye = i / each ? float3(.875, .701, .517) : float3(.470, .139, .038);
                width = angle < 6.15 && body(0, float3(edge, 6)) < -1.5 ? 1.1 : 0;
                height = 1.8;
            } else {
                float2 ends = i & 1 ? float2(-.44, -.1) : float2(-.8, -.44);
                float x = (i & 2 ? 3.5 : -3.5) / 11;
                part = 3 + (i >> 2);
                a = towards(part, normalize(float3(x, ends[0], 1)));
                b = towards(part, normalize(float3(x, ends[1], 1)));
                dye = coat.toe;
                height = 1.6;
                arch = .05;
            }
            strands[i].place = half4(half3(a.place + a.normal * height), width);
            strands[i].normal = half4(half3(normalize(a.normal + b.normal)), 0);
            strands[i].along = half4(half3(b.place + b.normal * height), arch);
            strands[i].dye = half4(half3(dye * (1 + .12 * Dice(i, 8).between(-1, 1))), part);
        }

        kernel void stuff(device Skin* skin [[buffer(0)]], constant Palette& coat [[buffer(1)]], constant Sheet& sheet [[buffer(2)]],
                          uint2 at [[thread_position_in_grid]]) {
            float2 uv = float2(at) / float2(sheet.columns, sheet.rows);
            float a = uv.x * 2 * M_PI_F, b = uv.y * M_PI_F;
            Spot spot;
            float felt = 0, edge = 0;
            if (sheet.pad >= 0) {
                float3 out = float3(sin(b) * cos(a), cos(b), -sin(b) * sin(a)), radii = padRadii[sheet.pad];
                spot = { padMiddles[sheet.pad] + out * radii, normalize(out / radii) };
                felt = 2;
                edge = 1;
            } else if (sheet.part == 1 || sheet.part == 2) {
                float2 middle = float2(-38.5, -36.5), out = float2(cos(a), sin(a));
                float near = 0, far = 40;
                for (int i = 0; i < 12; i++) {
                    float r = (near + far) / 2;
                    if (ear(middle + out * r) < .7) { near = r; } else { far = r; }
                }
                float2 p = middle + out * near * pow(uv.y, .7);
                float d = ear(p);
                spot = onEar(p, d);
                spot.place.z -= at.y == sheet.rows ? 2.4 : .4;
                if (sheet.part == 2) {
                    spot.place.x *= -1;
                    spot.normal.x *= -1;
                }
                felt = d < 1.4 - rim;
                edge = saturate((-rim - d) / 8);
            } else {
                if (sheet.part == 0) { b *= .72; }
                spot = towards(sheet.part, float3(sin(b) * float2(cos(a), sin(a)), cos(b)));
                bool isMuzzle = sheet.part == 0 && spot.place.z > 0 && muzzle(spot.place.xy) < 1;
                spot.place += spot.normal * (isMuzzle ? .5 : -.5);
            }
            device Skin& point = skin[sheet.first + at.y * (sheet.columns + 1) + at.x];
            point.place = half4(half3(spot.place), 1);
            point.normal = half4(half3(spot.normal), edge);
            point.dye = half4(half3(felt > 0 ? coat.felt : dyed(coat, sheet.part, spot.place)), felt);
        }

        """
}
