import CoreGraphics

/// Points on a 144 pt head, measured down from its top. The pivot is 44 pt above the chin.
struct CatPose: Equatable {
    var tilt: CGFloat = 0
    var drop: CGFloat = 0
    var turn: CGFloat = 0
    var nod: CGFloat = 0
    var alert: CGFloat = 0
    var gaze = CGPoint.zero
    var bell: CGFloat = 0

    static let still = CatPose()
    static let chin: CGFloat = 53.475
    static let pivotHeight: CGFloat = 44
    static let pivot = CGPoint(x: 0, y: pivotHeight - chin)

    func transform(around pivot: CGPoint, scale: CGFloat) -> CGAffineTransform {
        CGAffineTransform(translationX: pivot.x, y: pivot.y - drop * scale)
            .rotated(by: -tilt * .pi / 180)
            .translatedBy(x: -pivot.x, y: -pivot.y)
    }

    /// Project a point on the figurine. The nose comes further forward than the ears.
    func point(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat = 0) -> CGPoint {
        let a = turn * .pi / 9, b = nod * .pi * 14 / 180
        let depth = z * cos(a) - (x - 72) * sin(a)
        return CGPoint(x: 72 + (x - 72) * cos(a) + z * sin(a),
                       y: 70 + (y - 70) * cos(b) - depth * sin(b))
    }
}

extension CatPose {
    /// Drag location relative to the middle of the head, in points on a full-size cat (y up).
    static func watching(_ point: CGPoint) -> Self {
        func soft(_ distance: CGFloat) -> CGFloat { sin(max(-1, min(1, distance / 60)) * .pi / 2) }
        let x = soft(point.x), y = soft(-point.y)
        // A file right over the nose still gets a slight inquisitive tilt.
        let lean = soft(point.x - 15.6)
        return Self(tilt: 7.5 * lean * 1.162 / sqrt(lean * lean + 0.35), drop: 1,
                    turn: 0.62 * x, nod: -0.1 - 0.9 * y, alert: 0.85, gaze: CGPoint(x: x, y: y))
    }

    /// Looking down, a cat of wool or crayon turns its head less than one of clay. The bell must not cover its mouth.
    var roundNod: CGFloat { nod < 0 ? -0.34 * (1 - exp(nod / 0.34)) : nod }

    func toward(_ other: Self, by amount: CGFloat) -> Self {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * amount }
        return Self(tilt: mix(tilt, other.tilt), drop: mix(drop, other.drop),
                    turn: mix(turn, other.turn), nod: mix(nod, other.nod), alert: mix(alert, other.alert),
                    gaze: CGPoint(x: mix(gaze.x, other.gaze.x), y: mix(gaze.y, other.gaze.y)), bell: mix(bell, other.bell))
    }
}

/// What a cat of wool or crayon does besides turning its head. At rest there is nothing of it.
struct CatAct: Hashable {
    enum Gift { case page, photo, folder }

    /// From 0 to 1, how much the cat is waiting for what is held over it.
    var attention: CGFloat = 0
    /// A paper is on its way into the pocket.
    var isReceiving = false
    /// Seconds since a paper landed. Nil once the cat has settled.
    var landed: Double?
    /// What landed, and from which side.
    var gift = Gift.page
    var isFromLeft = false
    /// Which of the 4 versions of its lines a drawing shows.
    var version = 0

    static let rest = CatAct()

    /// Seconds until 1/e of the way to the goal is left.
    static let calming = 0.11

    static func attention(from start: CGFloat, to goal: CGFloat, after time: Double) -> CGFloat {
        let value = goal + (start - goal) * exp(-max(0, time) / calming)
        return abs(value - goal) < 0.004 ? goal : value
    }

    /// Eight drawings a second, as in a flip book.
    static func version(at time: Double) -> Int { Int(time * 8) % 4 }
}

/// One drop. Release the lean, then let the paper's weight rock the head about its pivot.
/// All times are in seconds. At rest there is no display link.
struct CatLanding {
    static let duration = 0.54
    let initial: CatPose
    let from: CGPoint?
    let to: CGPoint
    let tilt: CGFloat

    private var rise: Double {
        guard let from else { return 0 }
        return 0.08 + 0.078 * min(1, hypot(from.x - to.x, from.y - 60) / 110)
    }
    var impact: Double { rise + 0.08 }

    private var side: CGFloat {
        let weight = to.x / 18 + (from?.x ?? 0) / 70
        if abs(weight) < 0.15 { return initial.tilt > 0 ? -0.65 : 0.65 }
        return (weight < 0 ? -1 : 1) * max(0.65, min(1, abs(weight)))
    }

    func pose(at time: Double) -> CatPose {
        guard time > 0 else { return initial }
        guard time < Self.duration else { return .still }
        let hit = time - impact
        func swing(_ t: Double, period: Double, halfLife: Double, end: Double) -> Double {
            guard t > 0, t < end else { return 0 }
            let w = 2 * Double.pi / period, decay = log(2) / halfLife
            let peak = atan(w / decay) / w
            return (1 - exp(-t / 0.015)) * sin(w * t) / sin(w * peak) * exp((peak - t) * decay) * (1 - pow(t / end, 4))
        }
        func released(_ t: Double) -> Double {
            guard t > 0 else { return 1 }
            guard t < 0.43 else { return 0 }
            let w = 2 * Double.pi / 0.34, decay = log(2) / 0.11
            return exp(-decay * t) * (cos(w * t) + decay / w * sin(w * t)) * (1 - pow(t / 0.43, 3))
        }
        let remaining = Self.duration - impact
        func angle(_ t: Double) -> CGFloat {
            initial.tilt * released(t) + 7.5 * side * swing(t - impact, period: 0.26, halfLife: 0.08, end: remaining)
        }
        var pose = CatPose.still.toward(initial, by: released(time))
        pose.tilt = angle(time)
        pose.drop += 4.2 * swing(hit, period: 0.24, halfLife: 0.055, end: remaining)
        pose.turn += 0.5 * side * swing(hit - 0.045, period: 0.27, halfLife: 0.08, end: remaining - 0.045)
        pose.nod -= 0.75 * swing(hit, period: 0.23, halfLife: 0.075, end: remaining)
        pose.alert = initial.alert * min(1, max(0, (0.08 - hit) / 0.12))
        let follow = max(0, 1 - time / impact)
        pose.gaze = CGPoint(x: initial.gaze.x * follow, y: initial.gaze.y * follow)
        if time < impact { pose.gaze.y -= 0.85 * sin(.pi * time / impact) }
        pose.bell -= 2.2 * (pose.tilt - angle(time - 0.044)) * (1 - pow(time / Self.duration, 6))
        return pose
    }

    struct Paper {
        let center: CGPoint
        let angle: CGFloat
        let width, height: CGFloat
        let inFront: Bool
    }

    /// Pass over the rim, change sides there, and meet the actual preview in its final position.
    func paper(at time: Double, pose: CatPose) -> Paper? {
        guard let from, time < impact else { return nil }
        let t = max(0, time)
        let across = 1 - pow(1 - pow(t / impact, 1.3), 2.1)
        let up = 1 - pow(1 - pow(min(1, t / rise), 1.3), 1.8)
        let down = max(0, (t - rise) / (impact - rise))
        let over = sin(.pi / 2 * (min(1, t / rise) + down))
        // The drag is in window space but the paper is drawn inside the rotating head.
        let local = from.applying(pose.transform(around: CatPose.pivot, scale: 1).inverted())
        let x = local.x + (to.x - local.x) * across - to.x * 0.35 * over
        let y = local.y + (60 - local.y) * up + (to.y - 60) * pow(down, 1.55)
        let turn = -pose.tilt * (1 - up) + 8 * max(-1, min(1, (to.x - from.x) / 50)) * over + tilt * down
        let width = 0.8 + 0.2 * across
        return Paper(center: CGPoint(x: x, y: y), angle: turn, width: width, height: width * (1 - 0.32 * over), inFront: t < rise)
    }
}
