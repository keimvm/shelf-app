import CoreGraphics
import Foundation
import Testing
@testable import Shelf

/// Where the cats sit (F33).
@MainActor
struct CatRowTests {
    private let cats = (0..<4).map { _ in UUID() }

    private func order(_ row: CatRow, using current: UUID) -> [CatRow.Member] {
        var places = row.places
        places[.cat(current)] = 0
        return places.sorted { ($0.value, -$0.key.elevation) < ($1.value, -$1.key.elevation) }.map(\.key)
    }

    @Test(arguments: [false, true])
    func theOrderStaysWhicheverCatIsInUse(onLeft: Bool) {
        let column: [CatRow.Member] = [.newcomer, .box]
        let residents = cats.map(CatRow.Member.cat)
        let width = CatRow.bigWidth + CGFloat(cats.count) * CatRow.smallWidth
        for current in cats {
            let row = CatRow.open(cats, using: current, extras: column, onLeft: onLeft, width: width)
            #expect(order(row, using: current) == (onLeft ? column + residents : residents + column))
            #expect(row.places[.newcomer] == row.places[.box])
            #expect(row.step == CatRow.smallWidth && row.right - row.left == width)
            #expect(row.middle == (row.left + row.right) / 2)
        }
    }

    @Test func aCatAloneStandsInTheMiddleOfItsShelf() {
        #expect(CatRow.open([cats[0]], using: cats[0], extras: [], onLeft: false, width: 1600) == CatRow())
        let row = CatRow.open([cats[0]], using: cats[0], extras: [.newcomer], onLeft: false, width: 1600)
        #expect(row.middle == 0 && row.places == [.newcomer: 120])
    }

    @Test func manyCatsMoveTogetherButStayLargeEnoughToPress() {
        let many = (0..<12).map { _ in UUID() }
        let row = CatRow.open(many, using: many[5], extras: [.newcomer, .box], onLeft: false, width: 1000)
        #expect(row.step < CatRow.smallWidth && row.step >= CatRow.leastWidth)
        #expect(row.right - row.left <= 1000)
        #expect(CatRow.open(many, using: many[5], extras: [.newcomer, .box], onLeft: false, width: 400).step == CatRow.leastWidth)
    }

    /// Every cat looks out from behind the one before it, however many there are.
    @Test(arguments: [false, true])
    func theOthersAreBehindTheOneInUse(toRight: Bool) {
        let head = CGFloat(66), small = head * PocketView.smallScale
        for count in 1...12 {
            let others = (0..<count).map { _ in UUID() }
            let row = CatRow.stacked(others, toRight: toRight)
            let edges = [head] + others.map { abs(row.places[.cat($0)] ?? 0) + small }
            #expect(row.isStacked && row.places.count == count)
            #expect(zip(edges, edges.dropFirst()).allSatisfy { $1 - $0 >= 7 })
            #expect(others.allSatisfy { ((row.places[.cat($0)] ?? 0) > 0) == toRight })
            #expect((toRight ? row.right : -row.left) <= CatRow.stackReach(of: count))
            #expect(CatRow.stackReach(of: count) < 200)
        }
        #expect(CatRow.stackReach(of: 0) == CatRow.bigWidth / 2)
    }

    @Test(arguments: [false, true])
    func forADragTheOthersSitSideBySide(toRight: Bool) {
        let others = Array(cats.dropFirst())
        let row = CatRow.spread(others, toRight: toRight, room: 1000)
        let side: CGFloat = toRight ? 1 : -1
        #expect(others.map { row.places[.cat($0)] } == [120, 216, 312].map { $0 * side })
        #expect((toRight ? row.right : -row.left) == CatRow.reach(of: 3))
        #expect(!row.isStacked)
        let narrow = CatRow.spread(others, toRight: toRight, room: 280)
        #expect((toRight ? narrow.right : -narrow.left) <= 280)
    }

    @Test(arguments: [false, true])
    func theEnlargementPassesFromOneCatToTheNext(toRight: Bool) throws {
        let row = CatRow.spread(cats, toRight: toRight, room: 1000)
        let a = try #require(row.places[.cat(cats[0])])
        let b = try #require(row.places[.cat(cats[1])])
        #expect(row.emphasis(at: 0).isEmpty)
        let edge = a - (toRight ? 1 : -1) * CatRow.smallWidth / 2
        #expect(row.emphasis(at: edge).isEmpty)
        #expect(row.emphasis(at: (edge + a) / 2) == [cats[0]: 0.5])
        #expect(row.emphasis(at: a) == [cats[0]: 1])
        #expect(row.emphasis(at: (a + b) / 2) == [cats[0]: 0.5, cats[1]: 0.5])
        var previous: CGFloat = 0
        for step in 1...96 {
            let weights = row.emphasis(at: a + (b - a) * CGFloat(step) / 96)
            let next = weights[cats[1], default: 0]
            #expect(next > previous && next - previous < 0.02)
            #expect(abs(weights[cats[0], default: 0] + next - 1) < 0.0001)
            previous = next
        }
        #expect(row.emphasis(at: b) == [cats[1]: 1])
        let last = try #require(row.places[.cat(cats[3])])
        #expect(row.emphasis(at: last + b - a).isEmpty)
        let narrow = CatRow.spread(cats, toRight: toRight, room: 280)
        for id in cats {
            let x = try #require(narrow.places[.cat(id)])
            #expect(narrow.emphasis(at: x) == [id: 1])
        }
        #expect(CatRow.stacked(cats, toRight: toRight).emphasis(at: a).isEmpty)
        let open = CatRow.open(cats, using: cats[1], extras: [.newcomer, .box], onLeft: !toRight, width: 1600)
        for member in [CatRow.Member.newcomer, .box] {
            #expect(open.emphasis(at: try #require(open.places[member])).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func onlyTheOverlappingPartOfEachDropTargetIsDivided(toRight: Bool) throws {
        let row = CatRow.spread(cats, toRight: toRight, room: 280)
        let centers = row.places.values.sorted()
        #expect(row.dropSpace(at: try #require(centers.first)).left == CatRow.smallWidth / 2)
        #expect(row.dropSpace(at: try #require(centers.last)).right == CatRow.smallWidth / 2)
        for (a, b) in zip(centers, centers.dropFirst()) {
            #expect(a + row.dropSpace(at: a).right == (a + b) / 2)
            #expect(b - row.dropSpace(at: b).left == (a + b) / 2)
        }
        let open = CatRow.open(cats, using: cats[1], extras: [.newcomer, .box], onLeft: !toRight, width: 432)
        let x = try #require(open.places[.cat(toRight ? cats[3] : cats[0])])
        let plus = try #require(open.places[.newcomer])
        let room = open.dropSpace(at: x)
        #expect((toRight ? room.right : room.left) == abs(plus - x) - CatRow.smallWidth / 2)
    }

    @Test(arguments: [false, true])
    func gapsEndAtTheLastCat(onLeft: Bool) throws {
        let row = CatRow.open(cats, using: cats[1], extras: [.newcomer, .box], onLeft: onLeft, width: 1600)
        let left = try #require(row.places[.cat(cats[0])])
        let right = try #require(row.places[.cat(cats[3])])
        #expect(row.isBetweenCats(at: left / 2) && row.isBetweenCats(at: right - row.step / 2))
        #expect(!row.isBetweenCats(at: left - 1) && !row.isBetweenCats(at: right + 1))
        #expect(!CatRow.stacked(cats, toRight: true).isBetweenCats(at: 50))
    }

    /// The pointer has the cat in use beside it, and the others come on the side that has room for all of them.
    @Test func theCatsComeOnTheSideWithRoom() {
        let screen = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let start = ShelfController.frame(besides: 3, spread: true, at: CGPoint(x: 200, y: 450), in: screen)
        #expect(start.toRight && start.frame.minX == 200 + ShelfController.gap)
        // One cat has room on the right, but four side by side do not.
        let point = CGPoint(x: 1050, y: 450)
        let end = ShelfController.frame(besides: 3, spread: true, at: point, in: screen)
        #expect(!end.toRight && end.frame.maxX == point.x - ShelfController.gap)
        #expect(ShelfController.frame(besides: 0, spread: true, at: point, in: screen).frame.minX == point.x + ShelfController.gap)
        let stack = ShelfController.frame(besides: 3, spread: false, at: point, in: screen)
        #expect(stack.toRight && stack.frame.minX == point.x + ShelfController.gap)
        #expect(!ShelfController.frame(besides: 3, spread: false, at: CGPoint(x: 1300, y: 450), in: screen).toRight)
    }
}
