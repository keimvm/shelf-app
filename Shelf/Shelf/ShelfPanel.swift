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

    /// Turned off until the next click or shortcut when the keyboard was given back, or when the system has asked about a
    /// paste (verification.md 47.4).
    var canTakeKeyboard = true

    // Lets controls in the panel take clicks; the app still does not activate (verification.md K5).
    override var canBecomeKey: Bool { canTakeKeyboard }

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

    override var accessibilityFocusedUIElement: Any? {
        MainActor.assumeIsolated { (contentViewController as? ShelfViewController)?.focusedElement }
            ?? super.accessibilityFocusedUIElement
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            canTakeKeyboard = true
            (contentViewController as? ShelfViewController)?.focus.hide()
        }
        super.sendEvent(event)
    }
}
