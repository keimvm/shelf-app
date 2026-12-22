import AppKit

extension NSColor {
    static let shelfPlate = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.13) : NSColor(white: 1, alpha: 0.66)
    }
}

/// The panel is usually not key while another app is active; take the first click anyway (verification.md K2).
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class ShelfButton: NSButton {
    private let radius: CGFloat
    var isPrimary = false { didSet { contentTintColor = isPrimary ? .white : .labelColor } }
    private var drawsContent = false
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ title: String, symbol: String? = nil, radius: CGFloat = 10, target: AnyObject, action: Selector) {
        self.radius = radius
        super.init(frame: .zero)
        isBordered = false
        contentTintColor = .labelColor
        self.title = title
        if !title.isEmpty { setAccessibilityLabel(title) }
        self.target = target
        self.action = action
        font = .systemFont(ofSize: 12, weight: .semibold)
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            imageHugsTitle = true
            symbolConfiguration = .init(pointSize: 13, weight: .medium)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    convenience init(tool: ShelfTool, detail: String, target: AnyObject, action: Selector) {
        self.init(tool.title, radius: 17, target: target, action: action)
        drawsContent = true
        let name = settingsLabel(tool.title, weight: .semibold)
        let hint = settingsLabel(detail, size: 11, color: .secondaryLabelColor)
        setAccessibilityHelp(detail)
        let badge = tool.badge(color: tool == .zip ? .systemOrange : nil)
        badge.contentView?.unregisterDraggedTypes()
        embed(NSStackView.row([badge, NSStackView.column([name, hint], spacing: 2), NSView()]), horizontal: 12)
        heightAnchor.constraint(equalToConstant: 57).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize {
        if drawsContent { return NSSize(width: NSView.noIntrinsicMetric, height: 57) }
        return NSSize(width: title.isEmpty ? 28 : super.intrinsicContentSize.width + 20, height: title.isEmpty ? 26 : 32)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        (isPrimary ? ShelfCardPreview.blue : NSColor.shelfPlate).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        path.stroke()
        if isHighlighted || state == .on || (isEnabled && hovering) {
            NSColor.controlAccentColor.withAlphaComponent(isHighlighted ? 0.24 : 0.12).setFill()
            path.fill()
        }
        if !drawsContent { super.draw(dirtyRect) }
    }
}
