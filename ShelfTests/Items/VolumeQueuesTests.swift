import Foundation
import Testing
@testable import Shelf

@MainActor
struct VolumeQueuesTests {
    private let time = TestClock()
    private let volumes: VolumeQueues

    init() {
        volumes = VolumeQueues(clock: time.clock)
    }

    private func run(on volume: String, for wait: DispatchTimeInterval = .seconds(5), late: @escaping @MainActor (Int) -> Void = { _ in },
                     _ work: @escaping @Sendable () -> Int) -> Int? {
        guard let started = volumes.start(on: volume, work) else { return nil }
        return volumes.finish(started, by: .now() + wait, otherwise: late)
    }

    @Test func aVolumeThatDoesNotAnswerHoldsUpOnlyItsOwnWork() async throws {
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        var received: [Int] = []
        let start = ContinuousClock.now
        let result = run(on: "/Volumes/A", for: .milliseconds(20), late: {
            #expect(!volumes.hasPendingAnswer("/Volumes/A"))
            received.append($0)
        }) {
            answer.wait()
            return 1
        }
        #expect(result == nil)
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(volumes.hasPendingAnswer("/Volumes/A"))
        #expect(run(on: "/Volumes/B") { 2 } == 2)
        #expect(!volumes.hasPendingAnswer("/Volumes/B") && received.isEmpty)
        answer.signal()
        try await waitUntil { !volumes.hasPendingAnswers }
        #expect(received == [1])
        #expect(run(on: "/Volumes/A") { 3 } == 3)
    }

    @Test func theWarningDeadlineRunsFromTheStartOfTheWork() async throws {
        var warnings: [String] = []
        volumes.onUnresponsive = { warnings.append($0) }
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        let work = try #require(volumes.start(on: "/Volumes/A") { answer.wait(); return 1 })
        time.advance(by: 0.75)
        let result = volumes.finish(work, by: .now()) { #expect($0 == 1) }
        #expect(result == nil)
        time.advance(by: 0.125)
        #expect(warnings.isEmpty)
        #expect(volumes.start(on: "/Volumes/A") { 2 } != nil)
        time.advance(by: 0.125)
        #expect(warnings == ["/Volumes/A"])
        #expect(volumes.start(on: "/Volumes/A") { 3 } == nil)
        answer.signal()
        try await waitUntil { !volumes.hasPendingAnswers }
        time.advance(by: 1)
        #expect(warnings == ["/Volumes/A"])
        #expect(run(on: "/Volumes/A") { 4 } == 4)
    }

    @Test func theVolumeComesFromTheMountTable() {
        #expect(VolumeQueues.mountPoint(of: URL(fileURLWithPath: "/dev/null")) == "/dev")
        #expect(VolumeQueues.mountPoint(of: URL(fileURLWithPath: "/devices/a.txt")) == "/")
        #expect(VolumeQueues.mountPoint(of: URL(fileURLWithPath: "/nonexistent/a.txt")) == "/")
    }
}
