import AppKit

/// The one shelf: shows, hides, and moves its panel, and takes items off it or empties it (F4, F6, F7, F14).
///
/// Hiding the shelf keeps its items; only taking them out or removing them does away with them.
@MainActor
final class ShelfController {
    /// Space between the cursor and the shelf shown beside it, so the item under the cursor stays in view.
    static let gap: CGFloat = 32

    struct Waits {
        /// How long a dragged out generated file stays after its receiver last used it (F9).
        var handedOut: TimeInterval = 30
        /// How long the last removal can be undone. Its generated files stay until then (F14).
        var undo: TimeInterval = 30
        /// How long a shelf emptied of generated files stays up to offer that (F7).
        var emptied: TimeInterval = 10
    }

    let shelf = Shelf()
    let reader: InboundReader
    private let transfers: ResultTransfers
    private let handedOut: HandedOutFiles
    private let waits: Waits
    /// Where the pointer is. A shelf under it does not hide by itself.
    var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    var layout = ShelfLayout() {
        didSet {
            guard layout != oldValue, let panel, isVisible, let screen = panel.screen else { return }
            viewController?.shelfLayout = layout.fitting(width: screen.visibleFrame.width)
        }
    }
    var toolSettings = ToolSettings() {
        didSet { viewController?.toolSettings = toolSettings }
    }
    var hidesWhenEmpty = true
    /// Called after the items change or the shelf is shown or hidden.
    var onChange: (() -> Void)?

    private var panel: ShelfPanel?
    private(set) lazy var motion = CatPunchPanel()
    private(set) var viewController: ShelfViewController?
    /// Only the current drag has called for the shelf, by a shake. It goes away with that drag unless it gets something.
    private var isForDrag = false
    /// The shelf was emptied while promised files were still arriving; hide it if they leave it empty.
    private var emptiedWhileReceiving = false
    private var removal: Shelf.Removal? {
        didSet { viewController?.undoCount = undoCount }
    }
    /// How many items `undoRemoval` puts back.
    var undoCount: Int { removal?.items.count ?? 0 }
    /// Hides a shelf that was emptied by hand and stayed up to offer the undo.
    private var delayedHide: DispatchWorkItem? {
        willSet { delayedHide?.cancel() }
    }

    init(storage: TemporaryStorage, transfers: ResultTransfers = ResultTransfers(), waits: Waits = Waits()) {
        reader = InboundReader(storage: storage)
        self.transfers = transfers
        self.waits = waits
        handedOut = HandedOutFiles(storage: storage, grace: waits.handedOut)
        shelf.onChange = { [weak self] in
            guard let self else { return }
            if viewController?.isViewLoaded == true { viewController?.reload() }
            onChange?()
        }
        reader.onPendingFilesChanged = { [weak self] in
            guard let self else { return }
            if viewController?.isViewLoaded == true { viewController?.updateNotices() }
            if emptiedWhileReceiving {
                hideIfEmpty()
            } else if reader.pendingFileCount > 0 {
                delayedHide = nil
            }
        }
    }

    var isVisible: Bool { panel?.isVisible == true && !motion.isClosing }

    /// Shows the shelf beside `point` (global, bottom-left origin), kept inside that screen. A shelf
    /// already on screen comes over to `point` unless it is under it. The app is not activated (F4).
    func show(near point: CGPoint) {
        delayedHide = nil
        isForDrag = false
        if contains(point) { return }
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? CGRect(origin: .zero, size: ShelfLayout.defaultSize)
        let room = max(visibleFrame.maxX - point.x, point.x - visibleFrame.minX) - Self.gap
        let fitted = layout.fitting(width: room)
        let panel = panel ?? makePanel(layout: fitted)
        viewController?.shelfLayout = fitted
        let size = viewController?.panelSize ?? fitted.size
        motion.place(panel, at: Self.frame(for: size, beside: point, gap: Self.gap, in: visibleFrame))
        motion.mirrored = point.x > panel.frame.midX
        open()
    }

    private func open() {
        guard let panel, !isVisible else { return }
        // A shelf that is still closing is shown again without the keyboard.
        if panel.isKeyWindow { panel.orderOut(nil) }
        motion.play(.opening, on: panel)
        onChange?()
    }

    func hide() {
        delayedHide = nil
        isForDrag = false
        guard let panel, isVisible else { return }
        viewController?.quickLookPanel?.close()
        motion.play(.closing, on: panel)
        onChange?()
    }

    /// Shows the shelf for a shaken drag, which ends with `dragEnded(at:)` (F3).
    func showForDrag(near point: CGPoint) {
        let opens = !isVisible
        show(near: point)
        isForDrag = opens
        viewController?.dragWasCancelled = false
    }

    /// Hides the shelf that only this drag brought up, unless it has something to show (F7).
    func dragEnded(at point: CGPoint) {
        guard isForDrag else { return }
        isForDrag = false
        // Over the shelf, the drop can still be on its way. Only a cancelled drag brings none.
        guard hidesWhenEmpty, let viewController, viewController.isUnused,
              !contains(point) || viewController.dragWasCancelled else { return }
        hide()
    }

    func toggle(near point: CGPoint) {
        isVisible ? hide() : show(near: point)
    }

    /// Takes off items that a drag delivered.
    func takeOut(_ ids: [ShelfItem.ID]) {
        delayedHide = nil
        handedOut.release(shelf.remove(ids).compactMap(\.generatedFile))
        hideIfEmpty()
    }

    /// Takes off items at the user's request. `undoRemoval` can put them back until the next one (F14).
    func remove(_ ids: [ShelfItem.ID]) {
        if let next = shelf.removeForUndo(ids) {
            delayedHide = nil
            finishRemoval()
            removal = next
            DispatchQueue.main.asyncAfter(deadline: .now() + waits.undo) { [weak self, weak next] in
                if let next, self?.removal === next { self?.finishRemoval() }
            }
            if hidesWhenEmpty, shelf.items.isEmpty, isVisible, next.items.contains(where: { $0.generatedFile != nil }) {
                hideLater()
            }
        }
        hideIfEmpty()
    }

    func clear() {
        remove(shelf.items.map(\.id))
    }

    func undoRemoval() {
        guard let removal else { return }
        delayedHide = nil
        self.removal = nil
        let index = shelf.restore(removal)
        viewController?.confirmUndo(count: removal.items.count, at: index)
    }

    /// Gives up the undo and deletes the generated files kept for it.
    func finishRemoval() {
        removal?.items.compactMap(\.generatedFile).forEach(reader.storage.discard)
        removal = nil
        if delayedHide != nil {
            delayedHide = nil
            hideIfEmpty()
        }
    }

    private func hideLater() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if contains(pointer()) { return hideLater() }
            delayedHide = nil
            hideIfEmpty()
        }
        delayedHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + waits.emptied, execute: work)
    }

    /// Whether `point` (global, bottom-left origin) is over the shelf. Used to keep shakes over it from
    /// moving it (F3).
    func contains(_ point: CGPoint) -> Bool {
        guard let panel, isVisible else { return false }
        return NSMouseInRect(point, panel.frame, false)
    }

    /// Hides an empty shelf, waiting for promised files that are still arriving (F7).
    private func hideIfEmpty() {
        emptiedWhileReceiving = shelf.items.isEmpty && reader.pendingFileCount > 0
        if hidesWhenEmpty && shelf.items.isEmpty && !emptiedWhileReceiving && delayedHide == nil { hide() }
    }

    private func makePanel(layout: ShelfLayout) -> ShelfPanel {
        let controller = ShelfViewController(shelf: shelf, reader: reader, transfers: transfers)
        controller.shelfLayout = layout
        controller.toolSettings = toolSettings
        controller.undoCount = undoCount
        controller.onHide = { [weak self] in self?.hide() }
        controller.onOffer = { [weak self] items in self?.handedOut.offer(items.compactMap(\.generatedFile)) }
        controller.onTakeOut = { [weak self] ids in self?.takeOut(ids) }
        controller.onRemove = { [weak self] ids in self?.remove(ids) }
        controller.onClear = { [weak self] in self?.clear() }
        controller.onUndo = { [weak self] in self?.undoRemoval() }
        // A drop can still arrive after its drag has ended and the shelf has begun to close.
        controller.onDrop = { [weak self] in self?.open() }
        let panel = ShelfPanel(contentRect: controller.view.frame)
        controller.onSizeChange = { [weak self, weak controller, weak panel] in
            guard let self, let controller, let panel, let screen = panel.screen else { return }
            let size = controller.panelSize
            let origin = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - motion.lift - size.height)
            motion.place(panel, at: Self.frame(for: size, at: origin, in: screen.visibleFrame))
        }
        panel.contentViewController = controller
        self.panel = panel
        viewController = controller
        return panel
    }

    /// A frame of `size` vertically centered on `point`, `gap` to its right, or to its left when the right
    /// side of `bounds` has no room. Shifted as little as needed to fit in `bounds`.
    nonisolated static func frame(for size: CGSize, beside point: CGPoint, gap: CGFloat, in bounds: CGRect) -> CGRect {
        var origin = CGPoint(x: point.x + gap, y: point.y - size.height / 2)
        if origin.x + size.width > bounds.maxX { origin.x = point.x - gap - size.width }
        return frame(for: size, at: origin, in: bounds)
    }

    private nonisolated static func frame(for size: CGSize, at point: CGPoint, in bounds: CGRect) -> CGRect {
        let size = CGSize(width: min(size.width, bounds.width), height: min(size.height, bounds.height))
        var origin = point
        origin.x = min(max(origin.x, bounds.minX), bounds.maxX - size.width)
        origin.y = min(max(origin.y, bounds.minY), bounds.maxY - size.height)
        return CGRect(origin: origin, size: size)
    }
}
