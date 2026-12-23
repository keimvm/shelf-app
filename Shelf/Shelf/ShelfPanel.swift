import AppKit

/// Floating panel for one shelf (F4).
///
/// Non-activating, so showing or clicking it leaves the drag source app frontmost. It floats above
/// normal windows on every Space, including full-screen ones (verification.md U4). The top handle
/// moves the panel (verification.md K1, K7).
final class ShelfPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    /// Turned off until the next click when the system has asked about a paste (verification.md 47.4).
    var canTakeKeyboard = true

    // Lets controls in the panel take clicks; the app still does not activate (verification.md K5).
    override var canBecomeKey: Bool { canTakeKeyboard }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown { canTakeKeyboard = true }
        super.sendEvent(event)
    }
}
