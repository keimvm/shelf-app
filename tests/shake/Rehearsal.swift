import AppKit

/// Goes through all trials with synthetic mouse events, to find out whether the tool records what AppKit delivers.
/// The movements say nothing about the thresholds.
@MainActor
final class Rehearsal {
    private let measuring: MeasuringWindow

    init(_ measuring: MeasuringWindow) {
        self.measuring = measuring
    }

    func start() {
        guard CGPreflightPostEventAccess() else {
            print("ターミナルに「アクセシビリティ」の許可が必要です。")
            exit(1)
        }
        measuring.onStep = { [unowned self] operation in
            guard let operation else { return NSApp.terminate(nil) }
            // Leaves time to draw the trial, and for the previous drag to end.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                post(path(for: operation))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in measuring.begin(with: .mouse) }
    }

    /// In global coordinates from the top left, as Quartz events have them.
    private func path(for operation: Operation) -> [CGPoint] {
        let stage = measuring.stage
        let height = NSScreen.screens[0].frame.height
        func global(_ point: NSPoint) -> CGPoint {
            let point = measuring.window.convertPoint(toScreen: stage.convert(point, to: nil))
            return CGPoint(x: point.x, y: height - point.y)
        }
        let start = NSPoint(x: stage.card.midX, y: stage.card.midY)
        guard let end = stage.destination, operation != .shake else {
            return (0...64).map { global(NSPoint(x: start.x + 40 * (1 - cos(Double($0) / 8 * .pi)), y: start.y)) }
        }
        return (0...60).map { step in
            let part = (1 - cos(Double(step) / 60 * .pi)) / 2
            return global(NSPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
        }
    }

    private func post(_ path: [CGPoint]) {
        // The main thread follows the drag meanwhile.
        Thread.detachNewThread {
            func post(_ type: CGEventType, _ point: CGPoint) {
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                usleep(8000)
            }
            post(.mouseMoved, path[0])
            post(.leftMouseDown, path[0])
            path.forEach { post(.leftMouseDragged, $0) }
            // The drop target answers once more before the button comes up.
            for _ in 0..<10 { post(.leftMouseDragged, path[path.count - 1]) }
            post(.leftMouseUp, path[path.count - 1])
        }
    }
}
