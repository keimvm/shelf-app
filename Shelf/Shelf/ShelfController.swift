import AppKit

/// The one shelf: shows it as a cat, unfolds and hides it, and takes items off it or empties it (F4, F6, F7, F14, F31).
///
/// Hiding the shelf keeps its items; only taking them out or removing them does away with them.
@MainActor
final class ShelfController {
    /// Space between the cursor and the cat shown beside it, so the item under the cursor stays in view.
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
    var screens: () -> [ScreenArea] = { ScreenArea.current }
    var layout = ShelfLayout() {
        didSet {
            guard layout != oldValue, isOpen, let area else { return }
            placedLayout = layout.fitting(width: area.width)
            fitCards(in: area.height)
            placeShelf(in: area)
        }
    }
    /// The part of `layout` that fits where the shelf was last opened. Cards can be smaller still while tools are open.
    private var placedLayout = ShelfLayout()
    private var isFittingCards = false
    var toolSettings = ToolSettings() {
        didSet { viewController?.toolSettings = toolSettings }
    }
    var hidesWhenEmpty = true
    /// Called after the items change or the shelf is shown or hidden.
    var onChange: (() -> Void)?

    private var panel: ShelfPanel?
    private var pocketPanel: PocketPanel?
    let motion = PanelMotion()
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
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// The cat is there, with or without the open shelf.
    var isVisible: Bool {
        guard let pocketPanel else { return false }
        return pocketPanel.isVisible && !motion.isClosing(pocketPanel)
    }

    var isOpen: Bool {
        guard let panel else { return false }
        return panel.isVisible && !motion.isClosing(panel)
    }

    /// Shows the cat beside `point` (global, bottom-left origin), kept inside that screen. One that is already on the
    /// screen comes over to `point`, folded, unless it or its open shelf is under it. The app is not activated (F4).
    func show(near point: CGPoint) {
        delayedHide = nil
        resetDrag()
        if contains(point) { return }
        fold()
        let pocketPanel = pocketPanel ?? makePanels()
        let visibleFrame = screens().containing(point)?.visibleFrame ?? CGRect(origin: .zero, size: ShelfLayout.defaultSize)
        motion.place(pocketPanel, at: Self.frame(for: PocketView.size, beside: point, gap: Self.gap, in: visibleFrame))
        appear()
    }

    private func appear() {
        guard let pocketPanel, !isVisible else { return }
        motion.open(pocketPanel)
        onChange?()
    }

    func hide() {
        delayedHide = nil
        resetDrag()
        guard let pocketPanel, isVisible else { return }
        fold()
        viewController?.pocket.cancelPress()
        motion.close(pocketPanel)
        onChange?()
    }

    /// Unfolds the shelf from the head of the cat (F31).
    func open() {
        guard let panel, let viewController, isVisible, !isOpen, let area else { return }
        // Opened by hand it is there to stay.
        isForDrag = false
        placedLayout = layout.fitting(width: area.width)
        viewController.pocket.isOpen = true
        fitCards(in: area.height)
        placeShelf(in: area)
        motion.open(panel)
    }

    /// Puts the items back into the cat, which stays.
    func fold() {
        guard let panel, let pocketPanel, let viewController, isOpen else { return }
        viewController.prepareToFold()
        // What is typed during the animation is not meant for the shelf any more, and neither are clicks.
        panel.releaseKeyboard()
        panel.ignoresMouseEvents = true
        viewController.pocket.isOpen = false
        let frame = CGRect(origin: pocketPanel.frame.origin, size: PocketView.size)
        motion.place(pocketPanel, at: area.map(frame.fitted) ?? frame)
        motion.close(panel)
    }

    func resetDrag() {
        isForDrag = false
        viewController?.resetDrag()
    }

    /// Shows the shelf for a shaken drag, which ends with `dragEnded(at:)` (F3).
    func showForDrag(near point: CGPoint) {
        let opens = !isVisible
        show(near: point)
        isForDrag = opens
    }

    /// Hides the shelf that only this drag brought up, unless it has something to show (F7).
    func dragEnded(at point: CGPoint) {
        guard isForDrag else { return }
        isForDrag = false
        guard hidesWhenEmpty, let viewController, viewController.isUnused else { return }
        guard contains(point) else { return hide() }
        // Over the cat, the drop can still be on its way. Only a cancelled drag brings none.
        viewController.pocket.ifDragCancelled { [weak self] in
            guard let self, hidesWhenEmpty, self.viewController?.isUnused == true else { return }
            hide()
        }
    }

    func toggle(near point: CGPoint) {
        isVisible ? hide() : show(near: point)
    }

    /// Starts or ends the work with the keys (F30). Ending it leaves the shelf where it is.
    func toggleKeyboard(near point: CGPoint) {
        if isVisible, let panel, panel.isKeyWindow { return panel.releaseKeyboard() }
        if !isVisible { show(near: point) }
        open()
        viewController?.startKeyboard()
    }

    /// Takes off items that a drag delivered. The shelf folds, as they were what it was opened for, unless the keys are
    /// in use on it.
    func takeOut(_ ids: [ShelfItem.ID]) {
        delayedHide = nil
        handedOut.release(shelf.remove(ids).compactMap(\.generatedFile))
        hideIfEmpty()
        if viewController?.focus.isShown != true { fold() }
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

    /// Gives up the undo and releases files that were kept only for it.
    func finishRemoval() {
        if let removal { handedOut.discard(removal.items.compactMap(\.generatedFile)) }
        removal = nil
        if delayedHide != nil {
            delayedHide = nil
            hideIfEmpty()
        }
    }

    private func hideLater() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Hidden under someone's hands, the shelf would leave the next click or key to the app behind it (P2).
            if contains(pointer()) || viewController?.focus.isShown == true { return hideLater() }
            delayedHide = nil
            hideIfEmpty()
        }
        delayedHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + waits.emptied, execute: work)
    }

    /// Whether `point` (global, bottom-left origin) is over the shelf. Used to keep shakes over it from
    /// moving it (F3).
    func contains(_ point: CGPoint) -> Bool {
        let shown = [isVisible ? pocketPanel?.frame : nil, isOpen ? panel?.frame : nil]
        return shown.contains { $0.map { NSMouseInRect(point, $0, false) } == true }
    }

    /// Hides an empty shelf, waiting for promised files that are still arriving (F7).
    private func hideIfEmpty() {
        emptiedWhileReceiving = shelf.items.isEmpty && reader.pendingFileCount > 0
        if hidesWhenEmpty && shelf.items.isEmpty && !emptiedWhileReceiving && delayedHide == nil { hide() }
    }

    private func makePanels() -> PocketPanel {
        let controller = ShelfViewController(shelf: shelf, reader: reader, transfers: transfers)
        controller.shelfLayout = layout
        controller.toolSettings = toolSettings
        controller.undoCount = undoCount
        controller.onPocketPress = { [weak self] in
            guard let self else { return }
            isOpen ? fold() : open()
        }
        controller.onNeedsRoom = { [weak self] in self?.open() }
        controller.onHide = { [weak self] in self?.hide() }
        controller.onOffer = { [weak self] items in self?.handedOut.offer(items.compactMap(\.generatedFile)) }
        controller.onKeep = { [weak self] items in self?.handedOut.keep(items.compactMap(\.generatedFile)) }
        controller.onTakeOut = { [weak self] ids in self?.takeOut(ids) }
        controller.onRemove = { [weak self] ids in self?.remove(ids) }
        controller.onClear = { [weak self] in self?.clear() }
        controller.onUndo = { [weak self] in self?.undoRemoval() }
        // A drop can still arrive after its drag has ended and the shelf has begun to close.
        controller.onDrop = { [weak self] in self?.appear() }
        let pocketPanel = PocketPanel(controller.pocket)
        let panel = ShelfPanel(contentRect: controller.view.frame, pocket: pocketPanel)
        controller.onSizeChange = { [weak self] in
            guard let self, let area else { return }
            if isOpen { fitCards(in: area.height) }
            placeShelf(in: area)
        }
        panel.contentViewController = controller
        panel.delegate = controller
        self.panel = panel
        self.pocketPanel = pocketPanel
        viewController = controller
        return pocketPanel
    }

    /// The visible frame of the screen that the cat is on.
    private var area: CGRect? {
        pocketPanel.flatMap { screens().showing($0.frame)?.visibleFrame }
    }

    /// Keeps the shelf usable when a screen is removed or resized or the Dock moves. It gets smaller where it has to,
    /// but its full size comes back only when it is opened the next time (F4).
    @objc private func screensChanged() {
        // The display that drives the motion may be gone.
        motion.finish()
        guard let panel, let pocketPanel, isVisible, let area else { return }
        guard isOpen else { return motion.place(pocketPanel, at: pocketPanel.frame.fitted(in: area)) }
        placedLayout = placedLayout.fitting(width: area.width)
        fitCards(in: area.height, allowGrowth: false)
        placeShelf(in: area)
        viewController?.quickLookPanel?.follow(panel, in: area)
    }

    /// Puts the shelf on the head of the cat. It grows upwards, so the cards stay where they are when tools open above
    /// them. Where the screen ends, the cat makes room.
    private func placeShelf(in area: CGRect) {
        guard let panel, let pocketPanel, let viewController else { return }
        let size = viewController.panelSize
        var cat = pocketPanel.frame
        // Cards are still being tried, or the cat has the items itself.
        if viewController.pocket.isOpen, !isFittingCards {
            cat.size.height = PocketView.openHeight
            cat.origin.y = min(cat.minY, area.maxY - size.height - PocketView.shelfLine)
            cat = cat.fitted(in: area)
            motion.place(pocketPanel, at: cat)
        }
        let origin = CGPoint(x: round(cat.midX - size.width / 2), y: cat.minY + PocketView.shelfLine)
        let frame = CGRect(origin: origin, size: size).fitted(in: area)
        viewController.pocketX = cat.midX - frame.minX
        motion.place(panel, at: frame)
    }

    /// Uses the largest cards with which the shelf and the cat are no taller than `height`. Open tools can need more than a small
    /// screen has, and the cards would be cut off. Narrower tools can also be taller, so smaller cards do not always help.
    private func fitCards(in height: CGFloat, allowGrowth: Bool = true) {
        guard !isFittingCards, let viewController else { return }
        isFittingCards = true
        defer { isFittingCards = false }
        let current = viewController.shelfLayout.cardSize
        var best = placedLayout
        var least = CGFloat.infinity
        for cardSize in ShelfLayout.CardSize.allCases.reversed().drop(while: { $0 != placedLayout.cardSize }) {
            if !allowGrowth, cardSize.size.height > current.size.height { continue }
            let candidate = ShelfLayout(columns: placedLayout.columns, cardSize: cardSize)
            viewController.shelfLayout = candidate
            let excess = viewController.preferredPanelHeight + PocketView.shelfLine - height
            if excess < least { (best, least) = (candidate, excess) }
            if excess <= 0 { break }
        }
        viewController.shelfLayout = best
        viewController.fitTools(in: height - PocketView.shelfLine)
    }

    /// A frame of `size` vertically centered on `point`, `gap` to its right, or to its left when the right
    /// side of `bounds` has no room. Shifted as little as needed to fit in `bounds`.
    nonisolated static func frame(for size: CGSize, beside point: CGPoint, gap: CGFloat, in bounds: CGRect) -> CGRect {
        var origin = CGPoint(x: point.x + gap, y: point.y - size.height / 2)
        if origin.x + size.width > bounds.maxX { origin.x = point.x - gap - size.width }
        return CGRect(origin: origin, size: size).fitted(in: bounds)
    }
}
