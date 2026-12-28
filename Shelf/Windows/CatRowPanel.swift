import AppKit

/// The window of the row, a child of the cat in use. It takes the keyboard only for a name.
final class CatRowPanel: OverlayPanel, FoldingPanel {
    let row = CatRowView()
    private weak var pocket: PocketPanel?

    init(pocket: PocketPanel) {
        self.pocket = pocket
        super.init(contentRect: NSRect(origin: .zero, size: CGSize(width: CatRow.bigWidth, height: CatRowView.height)))
        contentView = row
    }

    func appear() {
        guard parent == nil else { return }
        pocket?.addChildWindow(self, ordered: .below)
    }

    func disappear() {
        for case let cat as PocketView in row.subviews { cat.stopMotion() }
        parent?.removeChildWindow(self)
        orderOut(nil)
    }

    func draw(openness: CGFloat) { row.draw(openness: openness) }

    /// Called when the keys go somewhere else.
    var onResign: (() -> Void)?

    override func resignKey() {
        super.resignKey()
        onResign?()
    }
}
