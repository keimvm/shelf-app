import CoreGraphics
import Foundation

/// Where the cats sit beside the one in use, as distances from its middle (F33). Plain values, so that tests can try any row.
struct CatRow: Equatable {
    enum Member: Hashable {
        case cat(UUID)
        /// The outline of a cat that is not there yet.
        case newcomer
        /// Where the cats of finished work sleep.
        case box

        /// Height above the cats' chins. The outline and box share one column.
        var elevation: CGFloat {
            switch self {
            case .cat: 0
            case .newcomer: 34
            case .box: -24
            }
        }
    }

    /// The room for a cat and what is around it.
    static let bigWidth: CGFloat = 152
    static let smallWidth: CGFloat = 88
    /// Closer together, too little of a cat would be left to press.
    static let leastWidth: CGFloat = 44

    private(set) var places: [Member: CGFloat] = [:]
    /// Where the open shelf stands: over the middle of the row, or over the only cat.
    private(set) var middle: CGFloat = 0
    private(set) var left = -bigWidth / 2
    private(set) var right = bigWidth / 2
    var width: CGFloat { right - left }
    /// The room that a small cat has.
    private(set) var step = smallWidth
    /// The cats cover each other, and the one in use covers them all.
    private(set) var isStacked = false

    /// Divide overlapping drop targets halfway between their actual (rounded) centers.
    /// The outermost cheek still takes the full width, and the box and outline keep theirs.
    func dropSpace(at x: CGFloat) -> (left: CGFloat, right: CGFloat) {
        let half = Self.smallWidth / 2
        var space = (left: half, right: half)
        guard step < Self.smallWidth else { return space }
        for (member, other) in places where other != x {
            let distance = abs(other - x)
            let room = switch member {
            case .cat: distance / 2
            case .box, .newcomer: distance - half
            }
            if other < x { space.left = min(space.left, room) }
            else { space.right = min(space.right, room) }
        }
        return space
    }

    /// The cat in use sits at zero. Neither the box nor the newcomer extends the row of drop targets.
    func isBetweenCats(at x: CGFloat) -> Bool {
        guard !isStacked, x != 0 else { return false }
        for case (.cat, let center) in places where x.sign == center.sign && abs(x) < abs(center) { return true }
        return false
    }

    /// Between two cats the enlargement passes smoothly from one to the other, even when space is tight.
    /// Zero is the cat in use. Beyond the last cat the effect fades over one more step.
    func emphasis(at x: CGFloat) -> [UUID: CGFloat] {
        guard !isStacked, x != 0 else { return [:] }
        let distance = abs(x)
        var inner: (id: UUID?, x: CGFloat) = (nil, 0)
        var outer: (id: UUID?, x: CGFloat) = (nil, .infinity)
        for case (.cat(let id), let center) in places where center.sign == x.sign {
            let place = abs(center)
            if place <= distance, place > inner.x { inner = (id, place) }
            if place > distance, place < outer.x { outer = (id, place) }
        }
        // Shrinking the cat in use while the pointer is still on its cheek or ear lets the drag fall
        // through the window. Start the transition at the near edge of the first small cat instead.
        if inner.id == nil {
            inner.x = outer.x - Self.smallWidth / 2
            guard distance > inner.x else { return [:] }
        }
        let span = outer.id == nil ? step : outer.x - inner.x
        let t = min(1, (distance - inner.x) / span)
        let share = t * t * (3 - 2 * t)
        var weights: [UUID: CGFloat] = [:]
        if let id = inner.id, share < 1 { weights[id] = 1 - share }
        if let id = outer.id, share > 0 { weights[id] = share }
        return weights
    }

    private mutating func put(_ member: Member, at x: CGFloat) {
        places[member] = x.rounded()
        left = min(left, x - Self.smallWidth / 2)
        right = max(right, x + Self.smallWidth / 2)
    }

    /// Under the open shelf the cats keep their order, whichever is in use. The extras share one place at either end.
    static func open(_ cats: [UUID], using current: UUID, extras: [Member], onLeft: Bool, width: CGFloat) -> CatRow {
        var row = CatRow()
        let index = cats.firstIndex(of: current) ?? 0
        // The one at the end is not covered, so it takes the whole width.
        let covered = max(1, cats.count - 2)
        let room = width - bigWidth - smallWidth - (extras.isEmpty ? 0 : smallWidth)
        row.step = min(smallWidth, max(leastWidth, (room / CGFloat(covered)).rounded(.down)))
        func x(_ distance: Int) -> CGFloat {
            (distance < 0 ? -1 : 1) * (bigWidth / 2 + (CGFloat(abs(distance)) - 0.5) * row.step)
        }
        for (place, cat) in cats.enumerated() where place != index { row.put(.cat(cat), at: x(place - index)) }
        let (before, after) = (CGFloat(index) * row.step, CGFloat(cats.count - 1 - index) * row.step)
        let edge = bigWidth / 2 + (onLeft ? before : after)
        for extra in extras { row.put(extra, at: (onLeft ? -1 : 1) * (edge + smallWidth / 2)) }
        if extras.contains(.box) { row.middle = ((row.left + row.right) / 2).rounded() }
        return row
    }

    /// The first cat behind the one in use looks out with about half of its face. The next ones show an edge each, and
    /// however many there are, together they stay within `stackWidth`.
    private static let stackStart: CGFloat = 58
    private static let stackStep: CGFloat = 22
    private static let stackWidth: CGFloat = 88

    /// How far the last of `count` cats behind the one in use looks out from its middle.
    static func stackReach(of count: Int) -> CGFloat {
        count == 0 ? bigWidth / 2 : stackStart + min(stackWidth, CGFloat(count - 1) * stackStep) + smallWidth / 2
    }

    /// While the shelf is folded, the others are behind the one in use and hardly take any room.
    static func stacked(_ others: [UUID], toRight: Bool) -> CatRow {
        var row = CatRow()
        row.isStacked = true
        let step = min(stackStep, stackWidth / CGFloat(max(1, others.count - 1)))
        for (place, cat) in others.enumerated() {
            row.put(.cat(cat), at: (toRight ? 1 : -1) * (stackStart + CGFloat(place) * step))
        }
        return row
    }

    /// How far the last of `count` cats side by side reaches from the middle of the cat in use, if there is room.
    static func reach(of count: Int) -> CGFloat { count == 0 ? bigWidth / 2 : 120 + CGFloat(count - 1) * 96 + smallWidth / 2 }

    /// Side by side to take a drop, the others sit beside the folded cat in use, within `room` of its middle.
    static func spread(_ others: [UUID], toRight: Bool, room: CGFloat) -> CatRow {
        var row = CatRow()
        let wanted = reach(of: others.count) - smallWidth / 2
        let share = min(1, max(0.5, (room - smallWidth / 2) / wanted))
        row.step = 96 * share
        for (place, cat) in others.enumerated() {
            row.put(.cat(cat), at: (toRight ? 1 : -1) * (120 + CGFloat(place) * 96) * share)
        }
        return row
    }
}
