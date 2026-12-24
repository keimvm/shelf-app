import AppKit
import Testing
@testable import Shelf

@MainActor
struct GlobalDragMonitorTests {
    private final class FakeDragPasteboard {
        var changeCount = 10
    }

    private let pasteboard = FakeDragPasteboard()

    private func makeMonitor(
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
    private func press(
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

    @Test func turningTheShakeOffStopsWatchingAndOnTakesTheNextDrag() throws {
        var presses = 0
        let (monitor, shakes) = makeMonitor {
            presses += 1
            return .standard
        }
        func pressInThisApp() throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                NSApp.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
        }
        struct Observer { weak var object: AnyObject? }
        // AppKit keeps an observer alive until it is removed, also when the monitor has forgotten it.
        func observers() throws -> [Observer] {
            let monitors = Mirror(reflecting: monitor).children.first { $0.label == "monitors" }
            return try #require(monitors?.value as? [Any]).map { Observer(object: $0 as AnyObject) }
        }

        try pressInThisApp()
        #expect(presses == 0)
        for round in 1...2 {
            let installed = try autoreleasepool {
                monitor.start()
                monitor.start()
                try pressInThisApp()
                return try observers()
            }
            #expect(presses == round)
            // One for other apps and one for this app.
            #expect(installed.count == 2)
            #expect(installed.allSatisfy { $0.object != nil })

            autoreleasepool { monitor.stop() }
            #expect(installed.allSatisfy { $0.object == nil })
            try pressInThisApp()
            #expect(presses == round)
        }

        autoreleasepool { monitor.start() }
        defer { monitor.stop() }
        press(monitor)
        #expect(shakes().count == 1)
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
