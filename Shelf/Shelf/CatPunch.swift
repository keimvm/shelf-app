import AppKit

enum CatPunch {
    case opening, closing

    var duration: TimeInterval {
        switch self {
        case .opening: 0.32
        case .closing: 0.25
        }
    }

    func frame(at progress: CGFloat) -> Frame {
        switch self {
        case .opening:
            let hit = hump(progress, 0.26, 0.39, 0.56)
            let remaining = 1 - ramp(progress, 0.05, 0.56)
            let up = 1 - remaining * remaining * remaining
            let settle = hump(progress, 0.39, 0.58, 0.82)
            return Frame(up: up, tap: hump(progress, 0.03, 0.34, 0.72), hit: hit, settle: settle,
                         inset: max(0, 13 * (1 - up) + 11 * hit - 5 * settle), lift: 0, marks: hit)
        case .closing:
            let hit = hump(progress, 0.21, 0.33, 0.60)
            let up = 1 - ease(progress, 0.28, 0.88)
            let top = 4 * hit - 24 * (1 - up)
            return Frame(up: up, tap: hump(progress, 0, 0.30, 0.87), hit: hit, settle: 0,
                         inset: max(0, top), lift: max(0, -top), marks: 0)
        }
    }

    /// How far this punch has come when the shelf is as open as in `frame`, to go on from there.
    func progress(at frame: Frame) -> CGFloat {
        stride(from: 0, through: 1, by: 0.01).first { progress in
            let up = self.frame(at: progress).up
            return self == .opening ? up >= frame.up : up <= frame.up
        } ?? 0
    }

    /// The frame at `progress` when the punch cut in on another one at `start`. It begins with `shown`, the frame on
    /// screen at that time, so that neither the shelf nor the paw jumps.
    func frame(at progress: CGFloat, from shown: Frame, since start: CGFloat) -> Frame {
        shown.blended(with: frame(at: progress), by: ramp(progress, start, (start + 1) / 2))
    }

    struct Frame {
        /// How open the shelf is, from 0 to 1.
        fileprivate let up: CGFloat
        fileprivate let tap, hit, settle, inset: CGFloat
        /// How far the shelf is pulled up from its place.
        let lift: CGFloat
        fileprivate let marks: CGFloat

        var scaleX: CGFloat { 0.32 + 0.68 * up + 0.026 * hit }
        var scaleY: CGFloat { 0.16 + 0.84 * up - 0.063 * hit + 0.018 * settle }
        var opacity: CGFloat { min(1, up * 2.5) }
        var content: CGFloat { ease(up, 0.24, 0.92) }
        var grip: CGFloat { 1 - 0.94 * tap }

        @MainActor private static let pads = NSImage(named: "CatPaw")!

        fileprivate func blended(with other: Frame, by share: CGFloat) -> Frame {
            func blend(_ value: KeyPath<Frame, CGFloat>) -> CGFloat {
                self[keyPath: value] + (other[keyPath: value] - self[keyPath: value]) * share
            }
            return Frame(up: blend(\.up), tap: blend(\.tap), hit: blend(\.hit), settle: blend(\.settle),
                         inset: blend(\.inset), lift: blend(\.lift), marks: blend(\.marks))
        }

        func transform(aboutTopCenterOf size: CGSize) -> CGAffineTransform {
            let sx = min(1, scaleX)
            let sy = min(1 - inset / size.height, scaleY)
            return CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                     tx: size.width * (1 - sx) / 2, ty: size.height * (1 - sy) - inset)
        }

        @MainActor func drawPaw(in context: CGContext, at topCenter: CGPoint, mirrored: Bool) {
            guard tap > 0 else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: topCenter.x, y: topCenter.y + inset)
            context.scaleBy(x: mirrored ? -1 : 1, y: 1)
            context.setLineCap(.round)
            context.setLineJoin(.round)

            let groupOpacity = ease(tap, 0, 0.32)
            if groupOpacity < 1 {
                context.setAlpha(groupOpacity)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            let x = -39 + 39 * tap
            let y = -44 + 48 * tap + 3 * hit
            context.saveGState()
            context.clip(to: CGRect(x: -400, y: -200, width: 800, height: 200))
            context.setStrokeColor(NSColor(srgbRed: 0.125, green: 0.125, blue: 0.20, alpha: 1).cgColor)
            context.setLineWidth(29)
            context.beginPath()
            context.move(to: CGPoint(x: -61, y: 1))
            context.addCurve(to: CGPoint(x: x - 5, y: y - 6),
                             control1: CGPoint(x: -65, y: -25 * tap),
                             control2: CGPoint(x: -44, y: -47 * tap))
            context.strokePath()
            context.restoreGState()

            context.saveGState()
            context.translateBy(x: x, y: y)
            context.rotate(by: (-55 + 45 * tap) * .pi / 180)
            let scale = 0.71 + 0.22 * tap
            context.scaleBy(x: scale, y: scale - 0.10 * hit)
            Self.pads.draw(in: CGRect(x: -32, y: -32, width: 64, height: 64),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            context.restoreGState()
            if groupOpacity < 1 { context.endTransparencyLayer() }

            if marks > 0 {
                context.setAlpha(marks)
                context.setStrokeColor(NSColor(srgbRed: 1, green: 0.70, blue: 0.345, alpha: 1).cgColor)
                context.setLineWidth(3.5)
                context.strokeLineSegments(between: [
                    CGPoint(x: 34, y: 9), CGPoint(x: 43, y: 2),
                    CGPoint(x: 39, y: 19), CGPoint(x: 53, y: 20),
                    CGPoint(x: 35, y: 29), CGPoint(x: 44, y: 36),
                ])
            }
        }
    }
}

private func ramp(_ x: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
    min(1, max(0, (x - start) / (end - start)))
}

private func ease(_ x: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
    let p = ramp(x, start, end)
    return p * p * (3 - 2 * p)
}

private func hump(_ x: CGFloat, _ start: CGFloat, _ peak: CGFloat, _ end: CGFloat) -> CGFloat {
    ease(x, start, peak) * (1 - ease(x, peak, end))
}
