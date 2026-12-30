import AppKit

/// The open shelf (F4), a child window of the cat, which moves it.
final class ShelfPanel: OverlayPanel, FoldingPanel {
    private weak var pocket: PocketPanel?

    init(contentRect: NSRect, pocket: PocketPanel? = nil) {
        self.pocket = pocket
        super.init(contentRect: contentRect)
        hasShadow = true
        canTakeKeyboard = true
        // Another app is usually active, and only the tooltip says why a form cannot be made (verification.md §82).
        allowsToolTipsWhenApplicationIsInactive = true
    }

    /// Under the cat, whose ears reach over the edge.
    func appear() {
        ignoresMouseEvents = false
        guard parent == nil else { return }
        if let pocket { pocket.addChildWindow(self, ordered: .below) } else { orderFrontRegardless() }
    }

    func disappear() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    func draw(openness: CGFloat) {
        (contentViewController as? ShelfViewController)?.draw(openness: openness)
    }

    override var accessibilityFocusedUIElement: Any? {
        MainActor.assumeIsolated { (contentViewController as? ShelfViewController)?.focusedElement }
            ?? super.accessibilityFocusedUIElement
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, (contentViewController as? ShelfViewController)?.switchCat(with: event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            canTakeKeyboard = true
            (contentViewController as? ShelfViewController)?.focus.hide()
        }
        super.sendEvent(event)
    }
}
