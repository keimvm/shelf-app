import AppKit

/// The window of the cat. The shelf hangs on it as a child window, so that both move together (F4).
///
/// It never takes the keyboard. `ignoresMouseEvents` is never set, as macOS lets clicks through the transparent parts of a
/// window only as long as nothing has set it.
final class PocketPanel: NSPanel, FoldingPanel {
    let pocket: PocketView

    init(_ pocket: PocketView) {
        self.pocket = pocket
        super.init(contentRect: NSRect(origin: .zero, size: PocketView.size),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // The shadow of the window would lag behind the papers. The cat draws its own.
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        contentView = pocket
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func appear() { orderFrontRegardless() }
    func disappear() { orderOut(nil) }
    func draw(openness: CGFloat) { pocket.draw(openness: openness) }
}
