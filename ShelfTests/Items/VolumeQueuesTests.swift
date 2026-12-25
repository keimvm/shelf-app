import Foundation
import Testing
@testable import Shelf

@MainActor
struct VolumeQueuesTests {
    private let volumes = VolumeQueues()

    private func run(on volume: String, for wait: DispatchTimeInterval = .seconds(5), late: @escaping @MainActor (Int) -> Void = { _ in },
                     _ work: @escaping @Sendable () -> Int) -> Int? {
        guard let started = volumes.start(on: volume, work) else { return nil }
        return volumes.finish(started, by: .now() + wait, otherwise: late)
    }

    @Test func aVolumeThatDoesNotAnswerHoldsUpOnlyItsOwnWork() async throws {
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        await confirmation { arrived in
            await withCheckedContinuation { continuation in
                let start = ContinuousClock.now
                let result = run(on: "/Volumes/A", for: .milliseconds(20), late: {
                    #expect($0 == 1)
                    #expect(!volumes.isLate("/Volumes/A"))
                    arrived()
                    continuation.resume()
                }) {
                    answer.wait()
                    return 1
                }
                #expect(result == nil)
                #expect(ContinuousClock.now - start < .seconds(1))
                #expect(volumes.isLate("/Volumes/A"))
                #expect(run(on: "/Volumes/B") { 2 } == 2)
                #expect(!volumes.isLate("/Volumes/B"))
                answer.signal()
            }
        }
        #expect(run(on: "/Volumes/A") { 3 } == 3)
    }

    @Test func aSlowVolumeGetsMoreWorkButOneThatStaysSilentDoesNot() async throws {
        let answer = DispatchSemaphore(value: 0)
        #expect(run(on: "/Volumes/A", for: .milliseconds(1)) { answer.wait(); return 1 } == nil)
        #expect(volumes.start(on: "/Volumes/A") { 2 } != nil)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(volumes.start(on: "/Volumes/A") { 3 } == nil)
        answer.signal()
    }

    @Test func theVolumeComesFromTheMountTable() {
        #expect(VolumeQueues.mountPoint(of: URL(fileURLWithPath: "/dev/null")) == "/dev")
        #expect(VolumeQueues.mountPoint(of: URL(fileURLWithPath: "/devices/a.txt")) == "/")
        #expect(VolumeQueues.mountPoint(of: URL(fileURLWithPath: "/nonexistent/a.txt")) == "/")
    }
}
