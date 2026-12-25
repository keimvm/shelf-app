import Foundation

/// The time, and what the main thread does when it has come. Tests move it on themselves.
@MainActor
struct MainClock {
    /// Stops while the Mac sleeps, as the receivers of files do (F9).
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var schedule: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }

    /// Does `work` after `wait`, unless what this returns is cancelled before.
    @discardableResult
    func after(_ wait: TimeInterval, _ work: @escaping () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: work)
        schedule(wait, item)
        return item
    }
}
