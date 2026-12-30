import AppKit
import simd

private func ramp(_ from: Double, _ to: Double, _ x: Double) -> Float { simd_smoothstep(Float(from), Float(to), Float(x)) }
private func mix(_ a: Float, _ b: Float, _ amount: Float) -> Float { a + (b - a) * amount }

/// A landing is a small story: the stuffing pushes the paper up again, two paws pull it in, pat the bell or the message in
/// its place, and rest.
struct WoolStory {
    static let end = 1.4

    /// How far the paws reach out for a file, hold the rim of the pocket, and lie at the bell.
    let reach, hold, pat: Float
    /// How far they swing out on their way to the rim and back, and how far they lift off the bell between two pats.
    let swing, clap: Float
    /// How much the eyes and the mouth are glad, and how wide the mouth is open then.
    let joy, glad, laugh: Float
    /// How flat the stuffing is, and how much the ears flap.
    let squash, flop: Float

    init(_ act: CatAct, isAsleep: Bool, isUnderShelf: Bool) {
        let t = isAsleep ? Self.end : act.landed ?? Self.end, isOn = t < Self.end
        func during(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Float { isOn ? ramp(a, b, t) * (1 - ramp(c, d, t)) : 0 }
        func rocking(period: Double, half: Double) -> Float {
            isOn ? Float(sin(2 * .pi * t / period) * pow(0.5, t / half) * (1 - pow(t / Self.end, 4))) : 0
        }
        let attention = isAsleep ? 0 : Float(act.attention)
        // The attention fades from the landing on. What is above that is for another file, and the paws let go for it.
        let next = isOn ? max(0, attention - Float(exp(-t / CatAct.calming))) : attention, free = 1 - next
        // This is what it was at the landing: a pasted file comes without a drag.
        let known = isOn && t < 0.14 ? ramp(0, 0.06, act.attention * exp(t / CatAct.calming)) : 0
        reach = act.isReceiving && !isAsleep ? 1 : max(next, known * (1 - ramp(0.06, 0.15, t)))
        // The papers are on the open shelf then, and there is nothing to pull in.
        let arms: Float = isUnderShelf ? 0 : free
        hold = arms * during(0.02, 0.14, 0.35, 0.47)
        pat = free * during(0.35, 0.47, 0.94, 1.2)
        swing = 4 * hold * (1 - hold) * (t < 0.3 ? mix(30, 5, known) : 35)
        clap = t > 0.5 && t < 0.69 ? Float(pow(sin((t - 0.5) * .pi / 0.19), 2)) : 0
        joy = isOn ? free * Float(min(1, t / 0.03) * (1 - min(1, max(0, (t - 0.9) / 0.06)))) : 0
        glad = free * during(0, 0.05, 0.86, 1)
        laugh = glad * (0.45 + 0.5 * during(0.33, 0.46, 0.86, 1))
        squash = rocking(period: 0.4, half: 0.13) + 0.55 * arms * during(0.2, 0.32, 0.33, 0.46)
        flop = rocking(period: 0.3, half: 0.16)
    }

    /// How far the newest paper is pushed up. The paws take hold of it at the top.
    static func lift(after t: Double) -> Float { 5.5 * ramp(0, 0.1, t) * (1 - ramp(0.17, 0.33, t)) }
}

/// Everything the toy does in one picture, as `Frame` in the shaders. Lengths are units of the head.
struct WoolFrame {
    private(set) var paws = (matrix_identity_float3x3, matrix_identity_float3x3)
    private(set) var pawPlaces = (SIMD4<Float>.zero, SIMD4<Float>.zero)
    /// Where the sleeves begin, and how far they bend forward.
    private(set) var shoulders = (SIMD4<Float>.zero, SIMD4<Float>.zero)
    /// The upper left corner and the size of the picture.
    let box: SIMD4<Float>
    /// The cosine and sine of the turn, then of the nod.
    let turn: SIMD4<Float>
    /// How much the stuffing gets wider and sinks, how much the crown sinks, and how much the paws press it together.
    let squash: SIMD4<Float>
    /// The angle and the stretch of the left ear, then of the right one.
    let ears: SIMD4<Float>
    let gaze: SIMD2<Float>
    /// How much of the blush on each cheek shows.
    private(set) var chalk = SIMD2<Float>.zero
    /// Pixels for one unit.
    let density: Float
    /// How much the loops stand up, how deep the eyes sit, and how much of the pads shows.
    let fluff, dimple, pads: Float
    /// From 0 for an eye that is a bead to 1 for an arc of thread, and how wide the bead is.
    let shut, wide: Float
    /// The mouth.
    let open, smile, glad: Float

    private struct Paw {
        /// The angles are how far the toes are up, the turn in the plane of the face, and the one about the arm.
        var place, angles: SIMD3<Float>
        var shoulder: SIMD4<Float>

        func toward(_ other: Self, by amount: Float) -> Self {
            Self(place: place + (other.place - place) * amount, angles: angles + (other.angles - angles) * amount,
                 shoulder: shoulder + (other.shoulder - shoulder) * amount)
        }
    }

    init(_ cat: CatHead, box: SIMD4<Float>, density: Float) {
        let pose = cat.pose, asleep: Float = cat.isAsleep ? 1 : 0, awake = 1 - asleep
        let story = WoolStory(cat.act, isAsleep: cat.isAsleep, isUnderShelf: cat.isUnderShelf)
        let a = Float(pose.turn) * .pi / 9, b = (Float(pose.roundNod) + 0.35 * asleep) * .pi * 14 / 180
        let alert = Float(pose.alert), tilt = Float(pose.tilt)
        self.box = box
        self.density = density
        turn = SIMD4(cos(a), sin(a), cos(b), sin(b))
        gaze = SIMD2(Float(pose.gaze.x), Float(pose.gaze.y))
        squash = SIMD4(0.067 * story.squash + 0.045 * asleep - 0.012 * story.reach,
                       0.15 * story.squash + 0.1 * asleep - 0.022 * story.reach,
                       -0.8 * awake + 6 * max(0, story.squash) + 2 * story.reach,
                       0.035 * story.hold)
        let ear = -0.1 * alert + 0.4 * asleep + 0.22 * story.flop + 0.16 * story.hold
        let stretch = 0.1 * alert - 0.06 * asleep - 0.1 * story.squash
        ears = SIMD4(ear + 0.006 * tilt, stretch, ear + 0.06 - 0.006 * tilt, stretch)
        fluff = 0.1 * abs(story.squash)
        pads = simd_smoothstep(0.1, 0.7, story.reach * (1 - story.hold))
        shut = max(0.55 * story.joy, asleep)
        dimple = mix(2.6, 0.65, simd_smoothstep(0.1, 0.42, shut))
        wide = 1 + 0.1 * story.reach
        open = max(0.8 * story.reach * (1 - story.glad), story.laugh)
        smile = max(story.glad, asleep)
        glad = story.glad
        for side in [Float(-1), 1] { placePaw(side, story, landed: cat.act.landed ?? 0, asleep: asleep) }
    }

    private mutating func placePaw(_ side: Float, _ story: WoolStory, landed: Double, asleep: Float) {
        let near = max(0, min(1, 0.5 + 0.5 * side * gaze.x))
        // The pads stay beside the cheeks when the head turns.
        let beside = side * (53 + 3 * near + 1.5 * max(0, side * gaze.x))
        let height = WoolStory.lift(after: max(0.1, landed))
        var paw = Paw(place: SIMD3(side * 31, 33.5, 27), angles: SIMD3(-0.22, side * -0.06, 0), shoulder: SIMD4(side * 32, 28, 0, 0))
        paw = paw.toward(Paw(place: SIMD3((beside - 33 * turn.y) / turn.x, 23 - 4 * near + 3 * gaze.y, 33),
                             angles: SIMD3(1.25, side * (0.46 + 0.1 * near), 0), shoulder: SIMD4(side * 46, 21, 0, 0)), by: story.reach)
        paw = paw.toward(Paw(place: SIMD3(side * 25, -38.5 - height, 24), angles: SIMD3(1.35, side * -0.35, side * 2.75),
                             shoulder: SIMD4(side * 51, 0, 6, 12)), by: story.hold)
        paw = paw.toward(Paw(place: SIMD3(side * (18 + 7 * story.clap), 34 - 8 * story.clap, 38), angles: SIMD3(-0.1, side * -0.55, 0),
                             shoulder: SIMD4(side * 22, 28, 0, 0)), by: story.pat)
        paw = paw.toward(Paw(place: SIMD3(side * 29, 35.5, 20), angles: SIMD3(-0.3, 0, 0),
                             shoulder: SIMD4(side * 32, 29, 0, 0)), by: asleep)
        paw.place.x += side * story.swing

        let turning = simd_quatf(angle: paw.angles.y, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: paw.angles.x, axis: SIMD3(1, 0, 0))
            * simd_quatf(angle: paw.angles.z, axis: SIMD3(0, 0, 1))
        let matrix = simd_float3x3(turning) * (1 - 0.06 * asleep)

        // The chalk on a cheek is gone where the paw or its sleeve lies on it.
        let start = SIMD2(paw.place.x, paw.place.y), cheek = SIMD2(side * 44.5, 17) - start
        let sleeve = (SIMD2(paw.shoulder.x, paw.shoulder.y) - start) * max(story.reach, story.hold)
        let nearest = sleeve * max(0, min(1, simd_dot(sleeve, cheek) / (simd_length_squared(sleeve) + 1)))
        let blush = 0.5 + 0.17 * story.glad + 0.06 * story.reach + 0.03 * asleep
        let visible = blush * simd_smoothstep(16, 20.5, simd_distance(cheek, nearest))
        if side < 0 {
            (paws.0, pawPlaces.0, shoulders.0, chalk.x) = (matrix, SIMD4(paw.place, 0), paw.shoulder, visible)
        } else {
            (paws.1, pawPlaces.1, shoulders.1, chalk.y) = (matrix, SIMD4(paw.place, 0), paw.shoulder, visible)
        }
    }
}

/// A flat part of the face, or the label, as `Card` in the shaders.
struct WoolCard {
    var middle: SIMD3<Float>
    var across = SIMD3<Float>(1, 0, 0), down = SIMD3<Float>(0, 1, 0)
    var size: SIMD2<Float>
    /// It moves with the head. The label only follows from its side.
    var isSewnOn: Int32 = 1
}

/// The colors of the wool, felt and thread of a coat, as `Palette` in the shaders. In linear light, except for the blush.
struct WoolPalette {
    /// The second and third wool belong to the wedge or the patches of a pattern.
    let main, second, third, muzzle, paw, felt, nose, line, hem, mark, whisker, toe, eyelid, eyeRing, label: SIMD3<Float>
    /// And how strong the chalk is.
    let blush: SIMD4<Float>
    /// 1 for the white wedge of a hachiware, 2 for the patches of a mike.
    let pattern: Int32
    /// How much lighter the top of a paw is, so it stands out from a dark head.
    let pawEdge: Float

    init(_ coat: Coat) {
        switch coat {
        case .kuro:
            self.init(main: 0x554c5c, muzzle: 0xe6d7c3, paw: 0x756a7c, felt: 0xe0a49c, nose: 0xd4776f, line: 0x5a3a38,
                      thread: 0xe9d3b4, eyeRing: 0x8f8290, label: 0xe2674a, blush: 0xfb9790, chalk: 1.16, isDark: true, pawEdge: 0.9)
        case .hachiware:
            self.init(main: 0x6b636e, second: 0xf4eadb, muzzle: 0xf4eadb, paw: 0xf4eadb, felt: 0xeab0a8, nose: 0xdd827b, line: 0x6a4440,
                      thread: 0xe8dcc8, eyeRing: 0x9a8f9c, label: 0x4f86c4, blush: 0xf09a96, chalk: 1.1, pattern: 1, isDark: true)
        case .chatora:
            self.init(main: 0xeeac6b, muzzle: 0xfbead0, paw: 0xf9e2c4, felt: 0xf3bfae, nose: 0xcf6a5c, line: 0x7a4430,
                      thread: 0xfff0d8, eyeRing: 0xf3cf9f, mark: 0xb5652f, label: 0x4a9a86, blush: 0xf07f72)
        case .mike:
            self.init(main: 0xf7eddd, second: 0xeaa25a, third: 0x7a594a, muzzle: 0xfbf4e8, paw: 0xf7eddd, felt: 0xf2b9ae, nose: 0xdc786e,
                      line: 0x7a4a40, thread: 0xc9836a, eyeRing: 0xeadbc6, label: 0xd9574a, blush: 0xee8f86, pattern: 2)
        case .shiro:
            self.init(main: 0xf3ece0, muzzle: 0xfaf5ec, paw: 0xf3ece0, felt: 0xf3b1ae, nose: 0xdf8584, line: 0x8a5a54,
                      thread: 0xe2a3a0, eyeRing: 0xddd0c2, label: 0x6aa9d8, blush: 0xee9a98)
        case .saba:
            self.init(main: 0xb2b8c1, muzzle: 0xf1eeea, paw: 0xe8e6e3, felt: 0xe9b5af, nose: 0xd5807b, line: 0x5a4a50,
                      thread: 0xf4f1ec, eyeRing: 0xd6d6d8, mark: 0x6b7280, label: 0xe0a13a, blush: 0xe58f90)
        }
    }

    private init(main: Int, second: Int = 0, third: Int = 0, muzzle: Int, paw: Int, felt: Int, nose: Int, line: Int, thread: Int,
                 eyeRing: Int, mark: Int = 0, label: Int, blush: Int, chalk: Float = 1, pattern: Int32 = 0, isDark: Bool = false,
                 pawEdge: Float = 0) {
        func channels(_ rgb: Int) -> SIMD3<Float> { SIMD3(Float(rgb >> 16 & 0xff), Float(rgb >> 8 & 0xff), Float(rgb & 0xff)) / 255 }
        func light(_ rgb: Int) -> SIMD3<Float> { simd.pow(channels(rgb), SIMD3(repeating: 2.2)) }
        let thread = light(thread)
        self.main = light(main)
        self.second = light(second)
        self.third = light(third)
        self.muzzle = light(muzzle)
        self.paw = light(paw)
        self.felt = light(felt)
        self.nose = light(nose)
        self.line = light(line)
        self.mark = light(mark)
        self.eyeRing = light(eyeRing)
        self.label = light(label)
        self.blush = SIMD4(channels(blush), chalk)
        self.pattern = pattern
        self.pawEdge = pawEdge
        hem = thread * 0.85
        // Dark wool needs light threads.
        whisker = isDark ? thread * 0.8 : self.line * 0.85 + self.main * 0.15
        toe = pawEdge > 0 ? thread * 0.62 : self.paw * 0.125 + self.line * 0.4
        eyelid = isDark ? thread : light(0x3a2320)
    }
}
