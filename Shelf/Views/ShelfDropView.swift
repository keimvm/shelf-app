import AppKit

/// The ground of the open shelf. It highlights while a drop is over it.
final class ShelfDropView: DropTargetView {
    var showsHint = false { didSet { needsDisplay = true } }
    override var isTargeted: Bool { didSet { needsDisplay = true } }
    var onCatDropChanged: ((CatDrop?) -> Void)?
    override var catDrop: CatDrop? {
        didSet { if catDrop != oldValue { onCatDropChanged?(catDrop) } }
    }

    /// The colors over the glass. So little shows through that text can be put on them. With reduced transparency or
    /// increased contrast nothing does.
    static func tint(for appearance: NSAppearance) -> [NSColor] {
        let alpha: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || increasesContrast ? 1 : 0.94
        return appearance.isDark
            ? [.init(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: alpha),
               .init(srgbRed: 0.1, green: 0.13, blue: 0.22, alpha: alpha)]
            : [.init(srgbRed: 0.94, green: 0.96, blue: 1, alpha: alpha),
               .init(srgbRed: 0.98, green: 0.99, blue: 1, alpha: alpha)]
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(colors: Self.tint(for: effectiveAppearance))?.draw(in: bounds, angle: 90)
        if showsHint {
            let bottom = ShelfFooter.height + 4
            let rect = NSRect(x: 16, y: bottom, width: bounds.width - 32, height: max(0, bounds.height - bottom - 16))
            let dash = NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18)
            dash.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.shelfBacking.setFill()
            dash.fill()
            NSColor.labelColor.withAlphaComponent(increasesContrast ? 0.8 : 0.4).setStroke()
            dash.stroke()
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 27, yRadius: 27)
        (increasesContrast ? NSColor.shelfLine : .white.withAlphaComponent(effectiveAppearance.isDark ? 0.25 : 0.7)).setStroke()
        path.stroke()
        guard isTargeted else { return }
        path.lineWidth = increasesContrast ? 4 : 2
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}
