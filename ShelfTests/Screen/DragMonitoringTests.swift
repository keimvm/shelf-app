import AppKit
import Testing
@testable import Shelf

@MainActor
final class DragMonitoringTests: DragMonitorFixture {
    @Test func turningTheShakeOffStopsWatchingAndOnTakesTheNextDrag() throws {
        var presses = 0
        let (monitor, shakes) = makeMonitor {
            presses += 1
            return .standard
        }
        defer { monitor.stop() }
        func pressInThisApp() throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                NSApp.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
        }
        struct Observer { weak var object: AnyObject? }
        // AppKit keeps an observer alive until it is removed, also when the monitor has forgotten it.
        func observers() -> [Observer] { monitor.monitors.map { Observer(object: $0 as AnyObject) } }

        try pressInThisApp()
        #expect(presses == 0)
        for round in 1...2 {
            let installed = try autoreleasepool {
                monitor.start()
                monitor.start()
                try pressInThisApp()
                return observers()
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
        press(monitor)
        #expect(shakes().count == 1)
    }
}
