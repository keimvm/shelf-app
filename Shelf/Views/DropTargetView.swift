import AppKit

/// Something that takes drops (F5): the cat and the open shelf.
class DropTargetView: NSView {
    /// Handles a drop. Returns whether anything was accepted.
    var onDrop: ((NSPasteboard) -> Bool)?
    /// Whether items of another shelf of this app can come here (F37).
    var acceptsItems: ([ShelfItem.ID]) -> Bool = { _ in false }
    /// Takes them. Returns whether any came.
    var onItems: (([ShelfItem]) -> Bool)?
    /// Called once for each ⌘V, which arrives only while the shelf is the key window.
    var onPaste: (() -> Void)?
    /// The same for ⌘A.
    var onSelectAll: (() -> Void)?
    /// The same for ⌘O.
    var onOpen: (() -> Void)?

    /// A drop is over the view.
    var isTargeted = false
    /// Where an accepted drag is on the screen, even when the monitor for shakes is off.
    var onDragLocation: ((CGPoint?) -> Void)?
    private var target: Int? {
        didSet {
            if (target != nil) != isTargeted {
                isTargeted = target != nil
                if !isTargeted { onDragLocation?(nil) }
            }
        }
    }

    typealias UndoCancellation = () -> Void
    private var onCancel: (() -> UndoCancellation?)?
    private var cancelled: (sequence: Int, undo: UndoCancellation?)?

    /// The monitor can see the button come up even before draggingEntered (verification.md §50).
    /// The action can return a way to undo the cancellation if the same drag is dropped here after all.
    func ifDragCancelled(_ action: @escaping () -> UndoCancellation?) {
        onCancel = action
        if let cancelled { cancel(cancelled.sequence) }
    }

    func resetDrag() {
        target = nil
        onCancel = nil
        cancelled = nil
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
        case "o": onOpen
        default: nil as (() -> Void)?
        }
        guard let action, event.modifierFlags.intersection([.command, .shift, .control, .option, .function]) == .command else {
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
        cancelled = nil
        onDragLocation?(window?.convertPoint(toScreen: sender.draggingLocation))
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = operation(for: sender)
        if target == sender.draggingSequenceNumber {
            onDragLocation?(operation.isEmpty ? nil : window?.convertPoint(toScreen: sender.draggingLocation))
        }
        return operation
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
        guard bounds.contains(convert(drag.draggingLocation, from: nil)) else { return onCancel = nil }
        cancel(target)
    }

    private func cancel(_ sequence: Int) {
        // Hiding the shelf resets all drop targets. Remember the cancellation after that reset.
        let undo = onCancel?()
        onCancel = nil
        cancelled = (sequence, undo)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let undo = cancelled?.sequence == sender.draggingSequenceNumber ? cancelled?.undo : nil
        resetDrag()
        guard let source = sender.draggingSource as? ShelfDragSource else {
            undo?()
            return onDrop?(sender.draggingPasteboard) ?? false
        }
        source.wentToCat = onItems?(source.items) ?? false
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
