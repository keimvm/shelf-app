import AppKit

/// Something that takes drops (F5): the cat and the open shelf.
class DropTargetView: NSView {
    /// Handles a drop. Returns whether anything was accepted.
    var onDrop: ((NSPasteboard) -> Bool)?
    /// Whether items of another shelf of this app can come here (F37).
    var acceptsItems: ([ShelfItem.ID]) -> Bool = { _ in false }
    /// Takes them. Returns whether any came.
    var onItems: (([ShelfItem.ID]) -> Bool)?
    /// Called once for each ⌘V, which arrives only while the shelf is the key window.
    var onPaste: (() -> Void)?
    /// The same for ⌘A.
    var onSelectAll: (() -> Void)?

    /// A drop is over the view.
    var isTargeted = false
    private var target: Int? { didSet { if (target != nil) != isTargeted { isTargeted = target != nil } } }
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
        let operation = operation(for: sender)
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
        operation(for: sender)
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
        guard let source = sender.draggingSource as? ShelfDragSource else { return onDrop?(sender.draggingPasteboard) ?? false }
        source.wentToCat = onItems?(source.ids) ?? false
        return source.wentToCat
    }

    /// `.copy` when offered, else `.generic` (Finder offers only that; verification.md K4). Of the drags that start in this
    /// app (verification.md K3), only items of another cat are taken.
    private func operation(for info: NSDraggingInfo) -> NSDragOperation {
        guard info.draggingSource == nil else {
            guard let ids = (info.draggingSource as? ShelfDragSource)?.ids, !ids.isEmpty, acceptsItems(ids) else { return [] }
            return .private
        }
        let mask = info.draggingSourceOperationMask
        if mask.contains(.copy) { return .copy }
        if mask.contains(.generic) { return .generic }
        return []
    }
}

/// The ground of the open shelf. It highlights while a drop is over it.
final class ShelfDropView: DropTargetView {
    var showsHint = false { didSet { needsDisplay = true } }
    override var isTargeted: Bool { didSet { needsDisplay = true } }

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
            let bottom = ShelfViewController.footerHeight + 4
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
