import AppKit

/// A window of the cats and their shelf.
///
/// Non-activating, so showing or clicking it leaves the drag source app frontmost. It floats above
/// normal windows on every Space, including full-screen ones (verification.md U4).
class OverlayPanel: NSPanel {
    /// Turned off until the next click or shortcut when the keyboard was given back, or when the system has asked about a
    /// paste (verification.md 47.4).
    var canTakeKeyboard = false

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    // Lets controls in the panel take clicks; the app still does not activate (verification.md K5).
    override var canBecomeKey: Bool { canTakeKeyboard }
    override var canBecomeMain: Bool { false }

    /// Lets the keys go to the app in front again. Nothing on the screen changes (verification.md §53).
    func releaseKeyboard() {
        canTakeKeyboard = false
        if isKeyWindow { NSApp.deactivate() }
    }

    /// AppKit passes the keyboard on from a panel that had it once, even some time later, to another window of the app such
    /// as the settings (verification.md §53).
    override func orderOut(_ sender: Any?) {
        let isElsewhere = NSApp.keyWindow.map { $0 !== self } ?? false
        super.orderOut(sender)
        if !isElsewhere, NSApp.keyWindow != nil { NSApp.deactivate() }
    }
}

/// A stationary external drag can activate even a nonactivating panel with no key window.
/// Suppress activation only while hovering. Restore it before processing the drop (§80).
@MainActor
final class DragHover {
    private let clock: MainClock
    private let pressed: () -> Int
    private var pending: DispatchWorkItem?
    private var suppressed = false

    init(clock: MainClock, pressed: @escaping () -> Int) {
        self.clock = clock
        self.pressed = pressed
        // Most crossings end immediately and need no change to the app's policy.
        pending = clock.after(0.15) { [weak self] in
            guard let self, self.pressed() & 1 != 0, NSApp.activationPolicy() == .accessory,
                  NSApp.keyWindow == nil, NSWorkspace.shared.frontmostApplication != .current else { return }
            suppressed = NSApp.setActivationPolicy(.prohibited)
            if suppressed { watchRelease() }
        }
    }

    /// A missing exit or end must not leave the whole app unable to activate.
    private func watchRelease() {
        pending = clock.after(0.2) { [weak self] in
            guard let self else { return }
            if pressed() & 1 != 0 { return watchRelease() }
            suppressed = !NSApp.setActivationPolicy(.accessory)
        }
    }

    isolated deinit {
        pending?.cancel()
        if suppressed { NSApp.setActivationPolicy(.accessory) }
    }
}
