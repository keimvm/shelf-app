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
