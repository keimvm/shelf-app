import AppKit

/// Drop target covering a shelf (F5). Highlights while a drop is over it.
final class ShelfDropView: NSView {
    /// Handles a drop. Returns whether anything was accepted.
    var onDrop: ((NSPasteboard) -> Bool)?
    /// Called once for each ⌘V, which arrives only while the shelf is the key window.
    var onPaste: (() -> Void)?
    /// The same for ⌘A.
    var onSelectAll: (() -> Void)?

    var showsHint = false { didSet { needsDisplay = true } }
    private var target: Int? {
        didSet { if target != oldValue { needsDisplay = true } }
    }
    private var onCancel: (() -> Void)?
    private var dragWasCancelled = false

    /// The monitor can see the button come up even before draggingEntered (verification.md §50).
    func ifDragCancelled(_ action: @escaping () -> Void) {
        if dragWasCancelled { action() } else { onCancel = action }
    }

    func resetDrag() {
        target = nil
        onCancel = nil
        dragWasCancelled = false
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(InboundReader.readableTypes)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Layouts such as Kana and Russian report the Latin letter only in `characters` (verification.md §42).
        let action = switch event.characters {
        case "v": onPaste
        case "a": onSelectAll
        default: nil as (() -> Void)?
        }
        guard let action, event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        if !event.isARepeat { action() }
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = Self.operation(for: sender)
        guard !operation.isEmpty else {
            resetDrag()
            return []
        }
        if let target, target != sender.draggingSequenceNumber { onCancel = nil }
        target = sender.draggingSequenceNumber
        dragWasCancelled = false
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.operation(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        noteEnd(of: sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        noteEnd(of: sender)
    }

    private func noteEnd(of drag: NSDraggingInfo?) {
        guard let target else { return }
        guard let drag else { return resetDrag() }
        guard target == drag.draggingSequenceNumber else { return }
        self.target = nil
        let action = onCancel
        onCancel = nil
        dragWasCancelled = bounds.contains(convert(drag.draggingLocation, from: nil))
        if dragWasCancelled { action?() }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        resetDrag()
        return onDrop?(sender.draggingPasteboard) ?? false
    }

    /// `.copy` when offered, else `.generic` (Finder offers only that; verification.md K4). Drags that
    /// start in this app are refused (verification.md K3).
    private static func operation(for info: NSDraggingInfo) -> NSDragOperation {
        guard info.draggingSource == nil else { return [] }
        let mask = info.draggingSourceOperationMask
        if mask.contains(.copy) { return .copy }
        if mask.contains(.generic) { return .generic }
        return []
    }

    /// The colors over the glass. With reduced transparency or increased contrast nothing shows through.
    static func tint(for appearance: NSAppearance) -> [NSColor] {
        let colors: [NSColor] = appearance.isDark
            ? [.init(srgbRed: 0.04, green: 0.08, blue: 0.18, alpha: 0.74),
               .init(srgbRed: 0.09, green: 0.14, blue: 0.29, alpha: 0.64)]
            : [.init(srgbRed: 0.51, green: 0.65, blue: 0.92, alpha: 0.33),
               .init(srgbRed: 0.81, green: 0.82, blue: 0.98, alpha: 0.26),
               .init(srgbRed: 1, green: 0.94, blue: 0.85, alpha: 0.28)]
        guard NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || increasesContrast else { return colors }
        let paper = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        return colors.map { color in
            appearance.isDark ? color.withAlphaComponent(1)
                : paper.blended(withFraction: color.alphaComponent, of: color.withAlphaComponent(1)) ?? paper
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(colors: Self.tint(for: effectiveAppearance))?.draw(in: bounds, angle: 65)
        if showsHint {
            let area = bounds.insetBy(dx: 16, dy: 16)
            let rect = NSRect(x: area.minX, y: area.minY, width: area.width, height: max(0, area.height - 42))
            let dash = NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18)
            dash.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.shelfBacking.setFill()
            dash.fill()
            NSColor.labelColor.withAlphaComponent(increasesContrast ? 0.8 : 0.4).setStroke()
            dash.stroke()
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 29, yRadius: 29)
        (increasesContrast ? NSColor.shelfLine : .white.withAlphaComponent(effectiveAppearance.isDark ? 0.25 : 0.7)).setStroke()
        path.stroke()
        guard target != nil else { return }
        path.lineWidth = increasesContrast ? 4 : 2
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}
