import AppKit
import Testing
@testable import Shelf

struct CatPoseTests {
    @Test(arguments: [CGFloat(-54), 0, 54])
    func landingStartsAtTheDragAndSettlesInThePocket(x: CGFloat) throws {
        let point = CGPoint(x: x, y: -8)
        let look = CatPose.watching(point)
        #expect(look.alert > 0 && (look.tilt > 0) == (x > 0))
        let arrival = CatLanding(initial: look, from: point, to: CGPoint(x: -7, y: 38), tilt: -4)
        #expect(arrival.pose(at: 0) == look)
        let start = try #require(arrival.paper(at: 0, pose: look))
        let screen = start.center.applying(look.transform(around: CatPose.pivot, scale: 1))
        #expect(abs(screen.x - point.x) < 0.01 && abs(screen.y - point.y) < 0.01)
        #expect(start.inFront && start.angle == -look.tilt)
        let end = try #require(arrival.paper(at: arrival.impact - 0.00001, pose: arrival.pose(at: arrival.impact)))
        #expect(!end.inFront && abs(end.center.y - 38) < 0.01 && abs(end.center.x + 7) < 0.01)
        #expect(abs(end.angle + 4) < 0.01)
        #expect(arrival.paper(at: arrival.impact, pose: .still) == nil)
        let first = arrival.pose(at: arrival.impact + 0.05)
        let second = arrival.pose(at: arrival.impact + 0.18)
        #expect(first.drop > 2 && first.tilt * second.tilt < 0 && abs(first.tilt) > abs(second.tilt))
        #expect(arrival.pose(at: 0.54) == .still)
    }

    @Test func aLaterDeliveryRocksWithoutReplayingTheDrag() {
        let arrival = CatLanding(initial: .still, from: nil, to: CGPoint(x: 0, y: 47), tilt: -4)
        #expect(arrival.paper(at: 0, pose: .still) == nil)
        #expect(arrival.pose(at: 0.13).drop > 2)
        #expect(arrival.pose(at: 0.54) == .still)
    }
}
