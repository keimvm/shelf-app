import AppKit
import os

/// Watches mouse drags in all apps and reports a shake during an external drag (F2, F3).
///
/// A press counts as an external drag once the drag pasteboard's `changeCount` differs from its
/// value at mouse-down. Presses that begin in this app (our own drags) are ignored. The pasteboard
/// contents are never read here. The mouse is watched only between `start()` and `stop()`, which the
/// app ties to the shake setting (N4).
@MainActor
final class GlobalDragMonitor {
    enum Phase {
        case down, dragged, up
    }

    /// Called with the cursor position (global, bottom-left origin) when a shake completes.
    var onShake: ((CGPoint) -> Void)?

    /// Called with the cursor position when the button is released after a shake. That ends the drag, unless Esc did
    /// before. It can come before or after the drop. If the release is not reported, neither is the end.
    var onShakenDragEnd: ((CGPoint) -> Void)?

    /// A new press or stopping the monitor ends any wait for the previous drag's destination events.
    var onReset: (() -> Void)?

    /// Whether a point is over an existing shelf. Movement there is not counted toward a shake.
    var isOverShelf: ((CGPoint) -> Bool)?

    private enum Source {
        case local, waiting(changeCount: Int), external
    }

    private let sensitivity: () -> ShakeSensitivity
    private let dragChangeCount: () -> Int
    private let log = Logger(subsystem: "dev.keimvm.Shelf", category: "drag")
    private var monitors: [Any] = []
    private var press: (source: Source, detector: ShakeDetector)?

    init(sensitivity: @escaping () -> ShakeSensitivity, dragChangeCount: (() -> Int)? = nil) {
        self.sensitivity = sensitivity
        if let dragChangeCount {
            self.dragChangeCount = dragChangeCount
        } else {
            let pasteboard = NSPasteboard(name: .drag)
            self.dragChangeCount = { pasteboard.changeCount }
        }
    }

    func start() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, inThisApp: false) }
        }) {
            monitors.append(global)
        } else {
            log.error("Global mouse monitor could not be installed")
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, inThisApp: true) }
            return event
        }) {
            monitors.append(local)
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        press = nil
        onReset?()
    }

    private func handle(_ event: NSEvent, inThisApp: Bool) {
        let phase: Phase
        switch event.type {
        case .leftMouseDown: phase = .down
        case .leftMouseDragged: phase = .dragged
        case .leftMouseUp: phase = .up
        default: return
        }
        // Global events carry screen coordinates; local ones are relative to their window.
        let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? event.locationInWindow
        handle(phase, at: point, time: event.timestamp, inThisApp: inThisApp)
    }

    /// Event handling without `NSEvent`, so it can be driven from tests.
    func handle(_ phase: Phase, at point: CGPoint, time: TimeInterval, inThisApp: Bool) {
        switch phase {
        case .down:
            begin(inThisApp: inThisApp)
        case .dragged:
            // The monitor may have started while the button was already held.
            if press == nil { begin(inThisApp: inThisApp) }
            drag(to: point, time: time)
        case .up:
            if case .external = press?.source { log.debug("External drag ended") }
            let shaken = press?.detector.hasFired == true
            press = nil
            if shaken { onShakenDragEnd?(point) }
        }
    }

    private func begin(inThisApp: Bool) {
        onReset?()
        let source: Source = inThisApp ? .local : .waiting(changeCount: dragChangeCount())
        press = (source, ShakeDetector(sensitivity: sensitivity()))
    }

    private func drag(to point: CGPoint, time: TimeInterval) {
        switch press?.source {
        case .local, nil: return
        case .waiting(let count):
            guard dragChangeCount() != count else { return }
            press?.source = .external
            log.debug("External drag began")
        case .external: break
        }
        guard isOverShelf?(point) != true, press?.detector.add(point, at: time) == true,
              let detector = press?.detector else { return }
        log.notice("Shake at (\(point.x, privacy: .public), \(point.y, privacy: .public)) sensitivity=\(detector.sensitivity.rawValue, privacy: .public)")
        onShake?(point)
    }
}
