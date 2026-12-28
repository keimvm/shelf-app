import AppKit

/// The window of the cat in use. The shelf and the other cats hang on it as child windows, so that all move together (F4).
///
/// It never takes the keyboard. `ignoresMouseEvents` is never set, as macOS lets clicks through the transparent parts of a
/// window only as long as nothing has set it.
final class PocketPanel: OverlayPanel, FoldingPanel {
    var pocket: PocketView {
        didSet {
            oldValue.isHovered = false
            contentView = pocket
        }
    }

    init(_ pocket: PocketView) {
        self.pocket = pocket
        // The shadow of the window would lag behind the papers. The cat draws its own.
        super.init(contentRect: NSRect(origin: .zero, size: PocketView.size))
        contentView = pocket
    }

    func appear() { orderFrontRegardless() }
    func disappear() {
        pocket.stopMotion()
        orderOut(nil)
        // It comes back somewhere else.
        pocket.isHovered = false
    }
    func draw(openness: CGFloat) { pocket.draw(openness: openness) }
}
