import Foundation
@testable import Shelf

/// Time that passes only when a test says so. What waits for it happens in the order in which it is due.
@MainActor
final class TestClock {
    private(set) var now: TimeInterval = 1000
    private var waiting: [(due: TimeInterval, work: DispatchWorkItem)] = []

    var clock: MainClock {
        MainClock(now: { self.now }, schedule: { self.waiting.append((self.now + $0, $1)) })
    }

    func advance(by wait: TimeInterval) {
        // Steps of 0.2 seconds do not add up exactly.
        let end = now + wait
        while let next = waiting.indices.min(by: { waiting[$0].due < waiting[$1].due }), waiting[next].due <= end + 1e-6 {
            let (due, work) = waiting.remove(at: next)
            now = max(now, due)
            work.perform()
        }
        now = max(now, end)
    }
}
