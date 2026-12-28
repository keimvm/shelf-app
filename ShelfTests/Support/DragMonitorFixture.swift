import AppKit
import Testing
@testable import Shelf

@MainActor
class DragMonitorFixture {
    final class FakeDragPasteboard {
        var changeCount = 10
    }

    let pasteboard = FakeDragPasteboard()

    func makeMonitor(
        sensitivity: @escaping () -> ShakeSensitivity = { .standard }
    ) -> (GlobalDragMonitor, shakes: () -> [CGPoint]) {
        let pasteboard = pasteboard
        let monitor = GlobalDragMonitor(sensitivity: sensitivity, dragChangeCount: { pasteboard.changeCount })
        var shakes: [CGPoint] = []
        monitor.onShake = { shakes.append($0) }
        return (monitor, { shakes })
    }

    /// Mouse-down, then a horizontal zigzag with enough reversals for the standard sensitivity.
    /// `changePasteboardAfter` drag samples into the press, the drag pasteboard changes.
    func press(
        _ monitor: GlobalDragMonitor,
        inThisApp: Bool = false,
        changePasteboardAfter: Int? = 2
    ) {
        monitor.handle(.down, at: CGPoint(x: 500, y: 500), time: 0, inThisApp: inThisApp)
        var x: CGFloat = 500
        var time: TimeInterval = 0
        var sample = 0
        for stroke in 0..<8 {
            let sign: CGFloat = stroke.isMultiple(of: 2) ? 1 : -1
            for _ in 0..<8 {
                if sample == changePasteboardAfter { pasteboard.changeCount += 1 }
                sample += 1
                x += sign * 10
                time += 0.01
                monitor.handle(.dragged, at: CGPoint(x: x, y: 500), time: time, inThisApp: inThisApp)
            }
        }
        monitor.handle(.up, at: CGPoint(x: x, y: 500), time: time, inThisApp: inThisApp)
    }
}
