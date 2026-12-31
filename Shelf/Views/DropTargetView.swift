import AppKit

/// Something that takes drops (F5): the cat and the open shelf.
class DropTargetView: NSView {
    /// Handles a drop. Returns whether anything was accepted.
    var onDrop: ((NSPasteboard) -> Bool)?
    /// Only the identity of the cat is needed before the drop.
    var acceptsFromCat: (Cat) -> Bool = { _ in false }
    var onCatDrop: ((CatTransfer, Cat) -> Bool)?
    /// The last draggingUpdated can arrive after both mouse-up and Option-up. Use the event being handled (§90).
    var optionIsDown: () -> Bool = { (NSApp?.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option) }
    /// A local drag can change from a move to a copy while the pointer stays over the same cat.
    enum CatDrop: String {
        case move = "移動"
        case copy = "両方に置く"
        case pdf = "PDFを追加"
    }
    var catDrop: CatDrop?
    /// Called once for each ⌘V, which arrives only while the shelf is the key window.
    var onPaste: (() -> Void)?
    /// The same for ⌘A.
    var onSelectAll: (() -> Void)?
    /// The same for ⌘O.
    var onOpen: (() -> Void)?

    /// A drop is over the view.
    var isTargeted = false {
        didSet {
            if !isTargeted { catDrop = nil }
            if oldValue && !isTargeted { onDragLocation?(nil) }
        }
    }
    /// Where an accepted drag is on the screen, even when the monitor for shakes is off.
    var onDragLocation: ((CGPoint?) -> Void)?
    /// An external drag can cross a gap without entering its next destination until mouse-up.
    enum ExternalDragPhase { case entered, exited(DropTargetView, from: CGPoint?), ended }
    var onExternalDrag: ((Int, ExternalDragPhase) -> Void)?
    /// Keep tracking cancellation even while a modifier makes the drop unavailable.
    private var target: Int?
    var isTrackingDrag: Bool { target != nil }
    private var lastLocation: CGPoint?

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
        if let target { onExternalDrag?(target, .ended) }
        target = nil
        lastLocation = nil
        isTargeted = false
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
        if let target, target != sender.draggingSequenceNumber { onCancel = nil }
        target = sender.draggingSequenceNumber
        cancelled = nil
        return updateOffer(sender, entering: true)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard target == sender.draggingSequenceNumber else { return [] }
        return updateOffer(sender, entering: false)
    }

    private func updateOffer(_ sender: NSDraggingInfo, entering: Bool) -> NSDragOperation {
        let operation = operation(for: sender)
        let accepted = !operation.isEmpty
        if accepted, let local = (sender.draggingSource as? ShelfDragSource)?.local {
            catDrop = switch local.transfer {
            case .move: optionIsDown() ? .copy : .move
            case .copy: .copy
            case .pdf: .pdf
            }
        } else {
            catDrop = nil
        }
        if entering || accepted != isTargeted {
            if sender.draggingSource == nil { onExternalDrag?(sender.draggingSequenceNumber, accepted ? .entered : .ended) }
            isTargeted = accepted
        }
        lastLocation = accepted ? window?.convertPoint(toScreen: sender.draggingLocation) : nil
        if accepted { onDragLocation?(lastLocation) }
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        let accepted = isTargeted && target == sender?.draggingSequenceNumber
        let previous = lastLocation
        noteEnd(of: sender)
        guard accepted, let sender, sender.draggingSource == nil else { return }
        onExternalDrag?(sender.draggingSequenceNumber, operation(for: sender).isEmpty ? .ended : .exited(self, from: previous))
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onExternalDrag?(sender.draggingSequenceNumber, .ended)
        noteEnd(of: sender)
    }

    private func noteEnd(of drag: NSDraggingInfo?) {
        guard let target else { return }
        guard let drag else { return resetDrag() }
        guard target == drag.draggingSequenceNumber else { return }
        self.target = nil
        lastLocation = nil
        isTargeted = false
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
        // The user can let go of Option after mouse-up and before this callback (verification.md §90).
        let offered = target == sender.draggingSequenceNumber ? catDrop : nil
        resetDrag()
        guard let localSource = sender.draggingSource else {
            undo?()
            return onDrop?(sender.draggingPasteboard) ?? false
        }
        guard let offered, let source = localSource as? ShelfDragSource, let local = source.local,
              acceptsFromCat(local.source) else { return false }
        let transfer: CatTransfer
        if case .move(let items) = local.transfer, offered == .copy {
            transfer = .copy(items)
        } else {
            transfer = local.transfer
        }
        source.wentToCat = onCatDrop?(transfer, local.source) ?? false
        return source.wentToCat
    }

    /// `.copy` when offered, else `.generic` (Finder offers only that; verification.md K4). Of the drags that start in this
    /// app (verification.md K3), only cards and finished PDFs from another cat are taken.
    private func operation(for info: NSDraggingInfo) -> NSDragOperation {
        guard info.draggingSource == nil else {
            guard let cat = (info.draggingSource as? ShelfDragSource)?.local?.source, acceptsFromCat(cat) else { return [] }
            return .private
        }
        let mask = info.draggingSourceOperationMask
        if mask.contains(.copy) { return .copy }
        if mask.contains(.generic) { return .generic }
        return []
    }
}
