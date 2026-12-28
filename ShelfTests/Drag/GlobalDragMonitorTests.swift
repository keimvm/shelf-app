import AppKit
import Testing
@testable import Shelf

@MainActor
final class GlobalDragMonitorTests: DragMonitorFixture {
    @Test func firesOncePerExternalDrag() {
        let (monitor, shakes) = makeMonitor()
        press(monitor)
        #expect(shakes().count == 1)
        press(monitor)
        #expect(shakes().count == 2)
    }

    @Test func restartingDuringAPressRequiresANewDragAndShake() {
        let (monitor, shakes) = makeMonitor()
        var time: TimeInterval = 0
        func drag() {
            for i in 0..<8 {
                let point = CGPoint(x: i.isMultiple(of: 2) ? 500 : 580, y: 500)
                time += 0.05
                monitor.handle(.dragged, at: point, time: time, inThisApp: false)
            }
        }
        monitor.handle(.down, at: .zero, time: 0, inThisApp: false)
        pasteboard.changeCount += 1
        drag()
        #expect(shakes().count == 1)
        monitor.stop()
        drag()
        #expect(shakes().count == 1)
        pasteboard.changeCount += 1
        drag()
        #expect(shakes().count == 2)
    }

    @Test(arguments: ShakeSensitivity.allCases)
    func repeatedShakesInOneDragOpenTheShelfOnce(sensitivity: ShakeSensitivity) {
        let (monitor, shakes) = makeMonitor { sensitivity }
        var isOverShelf = false
        monitor.isOverShelf = { _ in isOverShelf }
        var time: TimeInterval = 0
        func shake() {
            for i in 0..<20 {
                time += 0.05
                monitor.handle(.dragged, at: CGPoint(x: i.isMultiple(of: 2) ? 500 : 580, y: 500), time: time, inThisApp: false)
            }
            time += 5
        }
        for drag in 1...2 {
            monitor.handle(.down, at: .zero, time: time, inThisApp: false)
            pasteboard.changeCount += 1
            shake()
            isOverShelf = true
            shake()
            isOverShelf = false
            shake()
            monitor.handle(.up, at: .zero, time: time, inThisApp: false)
            #expect(shakes().count == drag)
        }
    }

    @Test func shakeWithoutDragPasteboardChangeIsIgnored() {
        // e.g. moving a window or selecting a range
        let (monitor, shakes) = makeMonitor()
        press(monitor, changePasteboardAfter: nil)
        #expect(shakes().isEmpty)
    }

    @Test func dragStartedInThisAppIsIgnored() {
        let (monitor, shakes) = makeMonitor()
        press(monitor, inThisApp: true)
        #expect(shakes().isEmpty)
    }

    @Test func pasteboardChangeBeforeMouseDownDoesNotCount() {
        let (monitor, shakes) = makeMonitor()
        pasteboard.changeCount += 5
        press(monitor, changePasteboardAfter: nil)
        #expect(shakes().isEmpty)
    }

    @Test func shakeOverExistingShelfIsIgnored() {
        let (monitor, shakes) = makeMonitor()
        monitor.isOverShelf = { _ in true }
        press(monitor)
        #expect(shakes().isEmpty)
    }

    /// It does not take a shake to tell the cats that something is on its way.
    @Test func reportsOnceThatSomethingWasPickedUpElsewhere() {
        let (monitor, _) = makeMonitor()
        var count = 0
        monitor.onExternalDrag = { count += 1 }
        press(monitor, changePasteboardAfter: nil)
        press(monitor, inThisApp: true)
        #expect(count == 0)
        press(monitor)
        #expect(count == 1)
        press(monitor)
        #expect(count == 2)
    }

    @Test func onlyExternalDragsTellTheCatsWhereToGrow() {
        let (monitor, _) = makeMonitor()
        var positions: [CGPoint?] = []
        monitor.onDragLocation = { positions.append($0) }
        press(monitor, changePasteboardAfter: nil)
        press(monitor, inThisApp: true)
        #expect(positions.isEmpty)

        monitor.isOverShelf = { _ in true }
        monitor.handle(.down, at: .zero, time: 0, inThisApp: false)
        monitor.handle(.dragged, at: .zero, time: 0.1, inThisApp: false)
        pasteboard.changeCount += 1
        let a = CGPoint(x: 100, y: 200), b = CGPoint(x: 180, y: 200)
        monitor.handle(.dragged, at: a, time: 0.2, inThisApp: false)
        monitor.handle(.dragged, at: b, time: 0.3, inThisApp: false)
        monitor.handle(.up, at: b, time: 0.4, inThisApp: false)
        #expect(positions == [a, b, nil])
    }

    @Test func reportsWhereAShakenDragEnds() {
        let (monitor, shakes) = makeMonitor()
        var ends: [CGPoint] = []
        monitor.onShakenDragEnd = { ends.append($0) }
        press(monitor)
        #expect(ends == [CGPoint(x: 500, y: 500)] && shakes().count == 1)
        // The release after Esc reports the end once.
        monitor.handle(.up, at: .zero, time: 2, inThisApp: false)
        press(monitor, changePasteboardAfter: nil)
        press(monitor, inThisApp: true)
        #expect(ends.count == 1)
        monitor.isOverShelf = { _ in true }
        press(monitor)
        #expect(ends.count == 1)
    }

    @Test func sensitivityIsReadAtMouseDown() {
        // Three short reversals fire at the highest sensitivity but not at the standard one.
        var sensitivity = ShakeSensitivity.standard
        let (monitor, shakes) = makeMonitor { sensitivity }
        sensitivity = .highest
        monitor.handle(.down, at: CGPoint(x: 500, y: 500), time: 0, inThisApp: false)
        sensitivity = .standard
        pasteboard.changeCount += 1
        let xs: [CGFloat] = [520, 540, 560, 540, 520, 500, 520, 540, 520]
        for (i, x) in xs.enumerated() {
            monitor.handle(.dragged, at: CGPoint(x: x, y: 500), time: Double(i + 1) * 0.02, inThisApp: false)
        }
        #expect(shakes().count == 1)
    }
}
