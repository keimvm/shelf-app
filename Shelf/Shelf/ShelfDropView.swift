import AppKit

/// Drop target covering a shelf (F5). Highlights while a drop is over it.
final class ShelfDropView: NSView {
    /// Handles a drop. Returns whether anything was accepted.
    var onDrop: ((NSPasteboard) -> Bool)?
    /// Called once for each ⌘V, which arrives only while the shelf is the key window.
    var onPaste: (() -> Void)?

    var showsHint = false { didSet { needsDisplay = true } }
    private var isTargeted = false {
        didSet { needsDisplay = true }
    }
    /// The last drag over the shelf ended or left while the pointer was still over it and without a drop, as with Esc.
    var dragWasCancelled = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(InboundReader.readableTypes)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Layouts such as Kana and Russian report the Latin letter only in `characters` (verification.md §42).
        guard event.characters == "v",
              event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        if !event.isARepeat { onPaste?() }
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = Self.operation(for: sender)
        isTargeted = !operation.isEmpty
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
        if isTargeted, let drag { dragWasCancelled = bounds.contains(convert(drag.draggingLocation, from: nil)) }
        isTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        dragWasCancelled = false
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

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let colors: [NSColor] = dark
            ? [.init(srgbRed: 0.04, green: 0.08, blue: 0.18, alpha: 0.74),
               .init(srgbRed: 0.09, green: 0.14, blue: 0.29, alpha: 0.64)]
            : [.init(srgbRed: 0.51, green: 0.65, blue: 0.92, alpha: 0.33),
               .init(srgbRed: 0.81, green: 0.82, blue: 0.98, alpha: 0.26),
               .init(srgbRed: 1, green: 0.94, blue: 0.85, alpha: 0.28)]
        NSGradient(colors: colors)?.draw(in: bounds, angle: 65)
        if showsHint {
            let area = bounds.insetBy(dx: 16, dy: 16)
            let rect = NSRect(x: area.minX, y: area.minY, width: area.width, height: max(0, area.height - 42))
            let dash = NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18)
            dash.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.labelColor.withAlphaComponent(0.25).setStroke()
            dash.stroke()
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 29, yRadius: 29)
        NSColor.white.withAlphaComponent(dark ? 0.25 : 0.7).setStroke()
        path.stroke()
        guard isTargeted else { return }
        path.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}
