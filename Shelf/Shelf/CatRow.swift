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
    /// The room that a small cat has.
    private(set) var step = smallWidth

    private mutating func put(_ member: Member, at x: CGFloat) {
        places[member] = x.rounded()
        left = min(left, x - Self.smallWidth / 2)
        right = max(right, x + Self.smallWidth / 2)
    }

    /// Under the open shelf the cats keep their order, whichever is in use. `extras` follow at one end.
    static func open(_ cats: [UUID], using current: UUID, extras: [Member], onLeft: Bool, width: CGFloat) -> CatRow {
        var row = CatRow()
        let index = cats.firstIndex(of: current) ?? 0
        // The one at the end is not covered, so it takes the whole width.
        let covered = max(1, cats.count - 2)
        let room = width - bigWidth - CGFloat(extras.count + 1) * smallWidth
        row.step = min(smallWidth, max(leastWidth, (room / CGFloat(covered)).rounded(.down)))
        func x(_ distance: Int) -> CGFloat {
            (distance < 0 ? -1 : 1) * (bigWidth / 2 + (CGFloat(abs(distance)) - 0.5) * row.step)
        }
        for (place, cat) in cats.enumerated() where place != index { row.put(.cat(cat), at: x(place - index)) }
        let (before, after) = (CGFloat(index) * row.step, CGFloat(cats.count - 1 - index) * row.step)
        let edge = bigWidth / 2 + (onLeft ? before : after)
        for (place, extra) in extras.enumerated() {
            row.put(extra, at: (onLeft ? -1 : 1) * (edge + (CGFloat(place) + 0.5) * smallWidth))
        }
        if extras.contains(.box) { row.middle = ((row.left + row.right) / 2).rounded() }
        return row
    }

    /// How far the last of `count` cats called along reaches from the middle of the cat in use, if there is room.
    static func reach(of count: Int) -> CGFloat { count == 0 ? bigWidth / 2 : 120 + CGFloat(count - 1) * 96 + smallWidth / 2 }

    /// Called up beside the pointer, the cat in use is the nearest one. The others sit behind it, within `room` of its middle.
    static func called(_ others: [UUID], toRight: Bool, room: CGFloat) -> CatRow {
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
