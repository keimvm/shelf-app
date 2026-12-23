import AppKit

struct Display: Codable {
    var builtin: Bool
    /// x, y, width and height in points. The origin is the bottom left of the main display.
    var frame: [Double]
    var scale: Double
}

/// One press during which a drag began, as other apps such as Okineko see it. Nothing about the dragged contents.
struct Movement: Codable {
    /// Global positions and event times: x, y, seconds.
    var points: [[Double]] = []
    /// The first point after the drag pasteboard had changed. The product counts from here.
    var began: Int?
    /// The point at which the product reported a shake, for each sensitivity that did.
    var shakes: [String: Int] = [:]
    var displays: [Display] = []
}

/// Follows drags of other apps with the product's own monitor, one for each sensitivity.
@MainActor
final class Observer {
    var onMovement: ((Movement) -> Void)?
    private let readChangeCount: () -> Int
    /// Read once per event, so that all monitors see the drag begin at the same point.
    private var changeCount = 0
    private var movement = Movement()
    private var monitors: [GlobalDragMonitor] = []

    init(changeCount: @escaping () -> Int) {
        readChangeCount = changeCount
        monitors = ShakeSensitivity.allCases.map { sensitivity in
            let monitor = GlobalDragMonitor(sensitivity: { sensitivity }, dragChangeCount: { [unowned self] in self.changeCount })
            // Asked only about the points that count toward a shake.
            monitor.isOverShelf = { [unowned self] _ in
                if movement.began == nil { movement.began = movement.points.count - 1 }
                return false
            }
            monitor.onShake = { [unowned self] _ in movement.shakes[sensitivity.rawValue] = movement.points.count - 1 }
            return monitor
        }
    }

    /// Like the product, watches other apps only. The card to drag therefore belongs to another process.
    func start() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                let phase: GlobalDragMonitor.Phase = switch event.type {
                case .leftMouseDown: .down
                case .leftMouseUp: .up
                default: .dragged
                }
                self?.handle(phase, at: event.locationInWindow, time: event.timestamp)
            }
        }
    }

    func handle(_ phase: GlobalDragMonitor.Phase, at point: CGPoint, time: TimeInterval) {
        changeCount = readChangeCount()
        switch phase {
        case .down: movement = Movement()
        case .dragged: movement.points.append([point.x, point.y, time])
        case .up: break
        }
        for monitor in monitors { monitor.handle(phase, at: point, time: time, inThisApp: false) }
        guard phase == .up else { return }
        // Moving a window or selecting text ends here without a trace.
        if movement.began != nil {
            movement.displays = NSScreen.screens.map(Display.init)
            onMovement?(movement)
        }
        movement = Movement()
    }
}

extension Display {
    @MainActor
    init(_ screen: NSScreen) {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        self.init(builtin: CGDisplayIsBuiltin(number) != 0,
                  frame: [screen.frame.minX, screen.frame.minY, screen.frame.width, screen.frame.height],
                  scale: screen.backingScaleFactor)
    }

    var title: String {
        "\(builtin ? "内蔵" : "外部") \(Int(frame[2])) × \(Int(frame[3])) pt（\(scale.formatted()) 倍）"
    }
}
