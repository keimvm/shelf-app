import AppKit

/// Shows the cat in use, unfolds and hides its shelf, and takes items off it or empties it (F4, F6, F7, F14, F31).
/// `ShelfController+Workspaces.swift` has the other cats.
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
        /// How long the other cats stay side by side after the pointer has left them (F33).
        var row: TimeInterval = 0.8
        /// How long a cat that got something shows it before the shaken row goes (F35).
        var delivered: TimeInterval = 1.6
    }

    /// The black cat. What it has goes as soon as it is handed over, and with the app.
    let hand: Cat
    /// All cats that are awake, in their order. The black one is the first.
    var cats: [Cat]
    /// The workspaces in the box, as they were when they went to sleep (F36).
    var sleeping: [Cat] = []
    var resting: [WorkspaceStore.Entry] { sleeping.compactMap(\.entry) }
    /// The cat that was used last. It is the big one, and the shelf shows what it has.
    var current: Cat
    /// Nil when there is no place for workspaces.
    let store: WorkspaceStore?

    var shelf: Shelf { current.shelf }
    var reader: InboundReader { current.reader }
    var viewController: ShelfViewController? { current.content }
    /// How many items `undoRemoval` puts back.
    var undoCount: Int { current.undoCount }

    private let transfers: ResultTransfers
    let waits: Waits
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
        didSet { for cat in cats { cat.content?.toolSettings = toolSettings } }
    }
    var hidesWhenEmpty = true
    /// Called after the items change or the shelf is shown or hidden.
    var onChange: (() -> Void)?

    private(set) var panel: ShelfPanel?
    private(set) var pocketPanel: PocketPanel?
    var rowPanel: CatRowPanel?
    let motion = PanelMotion()

    /// Which of the other cats can be seen.
    enum Company: Equatable {
        case none
        /// Behind the folded cat in use.
        case stacked(toRight: Bool)
        /// Side by side beside it, as a drag is looking for one of them.
        case spread(toRight: Bool)
        /// Under the open shelf.
        case open
    }
    var company = Company.none
    var row = CatRow()
    /// Only the current drag has called for the shelf, by a shake. It goes away with that drag unless it gets something.
    var isForDrag = false
    /// The same, until someone uses the shelf. A cat beside the one in use can get something after the drag.
    var cameForDrag = false
    /// Waits until the user has seen which cat got something.
    var delivery: Task<Void, Never>? { willSet { delivery?.cancel() } }
    /// Looks whether the pointer is still at the cats that sit side by side.
    var watch: Timer? { willSet { watch?.invalidate() } }
    /// When it was, last.
    var lastNear: TimeInterval = 0
    /// The cat on its way to the box.
    var carrying: CatDragSource?
    var savesLater = false
    var saveProblem: ShelfNotice?
    var hasToldSaveProblem = false
    /// An earlier undo expiring must not cut short the confirmation of a move.
    private var delayedHide: (work: DispatchWorkItem, forUndo: Bool)? {
        willSet { delayedHide?.work.cancel() }
    }

    init(storage: TemporaryStorage, transfers: ResultTransfers = ResultTransfers(), waits: Waits = Waits(),
         store: WorkspaceStore? = nil) {
        self.transfers = transfers
        self.waits = waits
        self.store = store
        hand = Cat(storage: storage, grace: waits.handedOut)
        current = hand
        cats = [hand]
        connect(hand)
        loadWorkspaces()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    isolated deinit {
        watch?.invalidate()
        delivery?.cancel()
    }

    /// Follows what a cat has, whether or not it is in use.
    func connect(_ cat: Cat) {
        cat.shelf.onChange = { [weak self, weak cat] in
            guard let self, let cat else { return }
            if cat.content?.isViewLoaded == true { cat.content?.reload() }
            cat.updateSmall()
            updateCompany()
            if cat.isWorkspace { saveLater() }
            onChange?()
        }
        cat.reader.onPendingFilesChanged = { [weak self, weak cat] in
            guard let self, let cat else { return }
            if cat.content?.isViewLoaded == true { cat.content?.updateNotices() }
            cat.updateSmall()
            updateCompany()
            if cat.emptiedWhileReceiving {
                hideIfEmpty(cat)
            } else if cat === hand, cat.reader.pendingFileCount > 0 {
                delayedHide = nil
            }
        }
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
    /// The cats of the workspaces come along, behind it (F33).
    func show(near point: CGPoint) {
        call(near: point, spread: false)
        showSaveProblem()
    }

    private func call(near point: CGPoint, spread: Bool) {
        delayedHide = nil
        resetDrag()
        cameForDrag = false
        if contains(point) { return }
        fold()
        dismissCompany()
        let pocketPanel = pocketPanel ?? makePanels()
        let bounds = screens().containing(point).map(usable) ?? CGRect(origin: .zero, size: ShelfLayout.defaultSize)
        let (frame, toRight) = Self.frame(besides: cats.count - 1, spread: spread, at: point, in: bounds)
        motion.place(pocketPanel, at: frame)
        if cats.count > 1 {
            company = spread ? .spread(toRight: toRight) : .stacked(toRight: toRight)
            placeCompany()
        }
        appear()
    }

    private func appear() {
        guard let pocketPanel, !isVisible else { return showCompany() }
        motion.open(pocketPanel)
        showCompany()
        onChange?()
    }

    func hide() {
        delayedHide = nil
        delivery = nil
        cameForDrag = false
        resetDrag()
        guard let pocketPanel, isVisible else { return }
        fold()
        dismissCompany()
        viewController?.pocket.cancelPress()
        motion.close(pocketPanel)
        onChange?()
    }

    /// Unfolds the shelf from the head of the cat (F31).
    func open() { open(from: spots) }

    private func open(from before: [CatRow.Member: CatSpot]) {
        guard let panel, let viewController, isVisible, !isOpen, let area else { return }
        // Opened by hand it is there to stay.
        isForDrag = false
        cameForDrag = false
        delivery = nil
        company = .open
        placedLayout = layout.fitting(width: area.width)
        viewController.pocket.isOpen = true
        fitCards(in: area.height)
        placeShelf(in: area)
        // Under the shelf, which comes after it.
        showCompany(from: before)
        motion.open(panel)
        showSaveProblem()
    }

    /// Puts the items back into the cat, which stays.
    func fold() {
        guard let panel, let pocketPanel, let viewController, isOpen else { return }
        let before = spots
        viewController.prepareToFold()
        finishNaming()
        // What is typed during the animation is not meant for the shelf any more, and neither are clicks.
        panel.releaseKeyboard()
        panel.ignoresMouseEvents = true
        viewController.pocket.isOpen = false
        let frame = CGRect(origin: pocketPanel.frame.origin, size: PocketView.size)
        motion.place(pocketPanel, at: area.map(frame.fitted) ?? frame)
        motion.close(panel)
        stackCompany(from: before)
    }

    func resetDrag() {
        isForDrag = false
        viewController?.resetDrag()
        resetCompanyDrag()
    }

    /// Shows the shelf for a shaken drag, which ends with `dragEnded(at:)` (F3). All cats can take it.
    func showForDrag(near point: CGPoint) {
        let opens = !isVisible
        call(near: point, spread: true)
        isForDrag = opens
        cameForDrag = opens
    }

    /// Hides the shelf that only this drag brought up, unless it has something to show (F7).
    func dragEnded(at point: CGPoint) {
        guard isForDrag else { return }
        isForDrag = false
        guard hasNothingToShow else { return }
        guard contains(point) else { return hide() }
        // Over a cat, the drop can still be on its way. Only a cancelled drag brings none.
        target(at: point)?.ifDragCancelled { [weak self] in
            if self?.hasNothingToShow == true { self?.hide() }
        }
    }

    /// What is at hand is easily forgotten, so it stays in view. A workspace is there again whenever it is called (F35).
    var hasNothingToShow: Bool {
        current.isWorkspace || hidesWhenEmpty && viewController?.isUnused == true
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
    func takeOut(_ ids: [ShelfItem.ID]) { takeOut(ids, from: current) }

    private func takeOut(_ ids: [ShelfItem.ID], from cat: Cat) {
        delayedHide = nil
        cat.handedOut.release(cat.shelf.remove(ids).compactMap(\.generatedFile))
        hideIfEmpty(cat)
        if cat === current, viewController?.focus.isShown != true { fold() }
    }

    /// Takes off items at the user's request. `undoRemoval` can put them back until the next one (F14).
    func remove(_ ids: [ShelfItem.ID]) { remove(ids, from: current) }

    private func remove(_ ids: [ShelfItem.ID], from cat: Cat) {
        if let next = cat.shelf.removeForUndo(ids) {
            delayedHide = nil
            finishRemoval(of: cat)
            cat.removal = next
            DispatchQueue.main.asyncAfter(deadline: .now() + waits.undo) { [weak self, weak cat, weak next] in
                if let next, let cat, cat.removal === next { self?.finishRemoval(of: cat) }
            }
            if next.items.contains(where: { $0.generatedFile != nil }) { hideLaterIfEmpty(cat, forUndo: true) }
        }
        hideIfEmpty(cat)
    }

    /// Hides an emptied shelf after a while, as there is something to see or to press on it.
    func hideLaterIfEmpty(_ cat: Cat, forUndo: Bool) {
        if hidesWhenEmpty, cat === hand, cat === current, cat.shelf.items.isEmpty, isVisible { hideLater(forUndo: forUndo) }
    }

    func clear() { clear(current) }
    func clear(_ cat: Cat) { remove(cat.shelf.items.map(\.id), from: cat) }

    func undoRemoval() { undoRemoval(on: current) }

    func undoRemoval(on cat: Cat) {
        guard let removal = cat.removal else { return }
        if cat === current { delayedHide = nil }
        cat.removal = nil
        let index = cat.shelf.restore(removal)
        cat.content?.confirmUndo(count: removal.items.count, at: index)
    }

    /// Gives up the undo and releases files that were kept only for it.
    func finishRemoval() { finishRemoval(of: current) }

    func finishRemoval(of cat: Cat) {
        if let removal = cat.removal { cat.handedOut.discard(removal.items.compactMap(\.generatedFile)) }
        cat.removal = nil
        if cat === hand, delayedHide?.forUndo == true {
            delayedHide = nil
            hideIfEmpty(cat)
        }
    }

    private func hideLater(forUndo: Bool) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Hidden under someone's hands, the shelf would leave the next click or key to the app behind it (P2).
            if contains(pointer()) || viewController?.focus.isShown == true { return hideLater(forUndo: forUndo) }
            delayedHide = nil
            hideIfEmpty(hand)
        }
        delayedHide = (work, forUndo)
        DispatchQueue.main.asyncAfter(deadline: .now() + waits.emptied, execute: work)
    }

    /// Whether `point` (global, bottom-left origin) is over the shelf or a cat. Used to keep shakes over it from
    /// moving it (F3).
    func contains(_ point: CGPoint) -> Bool {
        let shown = [isVisible ? pocketPanel?.frame : nil, isOpen ? panel?.frame : nil]
        return shown.contains { $0.map { NSMouseInRect(point, $0, false) } == true } || isCompany(at: point)
    }

    /// Hides an empty shelf, waiting for promised files that are still arriving (F7). A workspace stays when it is empty.
    private func hideIfEmpty(_ cat: Cat) {
        guard cat === hand else { return }
        cat.emptiedWhileReceiving = cat.shelf.items.isEmpty && cat.reader.pendingFileCount > 0
        guard cat === current else { return }
        if hidesWhenEmpty && cat.shelf.items.isEmpty && !cat.emptiedWhileReceiving && delayedHide == nil { hide() }
    }

    /// Makes the shelf of a cat, which reports what is done on it.
    @discardableResult
    func content(of cat: Cat) -> ShelfViewController {
        if let content = cat.content { return content }
        let content = ShelfViewController(shelf: cat.shelf, reader: cat.reader, transfers: transfers, workspace: cat.workspace?.coat)
        content.shelfLayout = layout
        content.toolSettings = toolSettings
        content.undoCount = cat.undoCount
        content.onPocketPress = { [weak self] in
            guard let self else { return }
            isOpen ? fold() : open()
        }
        content.onNeedsRoom = { [weak self, weak cat] in
            guard let self, let cat, isVisible else { return }
            use(cat)
        }
        content.onHide = { [weak self] in self?.hide() }
        content.onOffer = { [weak cat] items in cat?.handedOut.offer(items.compactMap(\.generatedFile)) }
        content.onKeep = { [weak cat] items in cat?.handedOut.keep(items.compactMap(\.generatedFile)) }
        content.onTakeOut = { [weak self, weak cat] ids in if let cat { self?.takeOut(ids, from: cat) } }
        content.onRemove = { [weak self, weak cat] ids in if let cat { self?.remove(ids, from: cat) } }
        content.onClear = { [weak self, weak cat] in if let cat { self?.clear(cat) } }
        content.onUndo = { [weak self, weak cat] in if let cat { self?.undoRemoval(on: cat) } }
        // A drop can still arrive after its drag has ended and the shelf has begun to close.
        content.onDrop = { [weak self] in self?.appear() }
        content.onAcceptedDrop = { [weak self, weak cat] in
            if let cat { self?.didReceive(on: cat) }
        }
        content.onGrab = { [weak self] in self?.spreadCompany() }
        content.onSizeChange = { [weak self, weak cat] in
            guard let self, let cat, cat === current, let area else { return }
            if isOpen { fitCards(in: area.height) }
            placeShelf(in: area)
        }
        connect(content, of: cat)
        cat.content = content
        // Its cat shows the items, too.
        content.loadViewIfNeeded()
        return content
    }

    private func makePanels() -> PocketPanel {
        let content = content(of: current)
        let pocketPanel = PocketPanel(content.pocket)
        let panel = ShelfPanel(contentRect: content.view.frame, pocket: pocketPanel)
        panel.contentViewController = content
        panel.delegate = content
        self.panel = panel
        self.pocketPanel = pocketPanel
        return pocketPanel
    }

    /// Makes `cat` the big one and shows what it has on the open shelf (F33). `before` tells where the cats were.
    func use(_ cat: Cat, opening: Bool = true, from before: [CatRow.Member: CatSpot]? = nil) {
        finishNaming()
        guard cat !== current else { return opening ? open() : () }
        let before = before ?? spots
        let earlier = current
        current = cat
        defer {
            saveLater()
            onChange?()
        }
        guard let panel, let pocketPanel else { return }
        delayedHide = nil
        delivery = nil
        let wasOpen = isOpen
        let middle = pocketPanel.frame.midX + row.middle
        let hadKeys = panel.isKeyWindow
        let marked = earlier.content?.focus.isShown == true
        if let left = earlier.content {
            left.prepareToFold()
            left.focus.hide()
            left.pocket.cancelPress()
            left.pocket.isOpen = false
            // An animation goes on with the other cat.
            left.draw(openness: 1)
            left.pocket.draw(openness: 1)
        }
        let content = content(of: cat)
        pocketPanel.pocket = content.pocket
        content.pocket.isOpen = wasOpen
        panel.contentViewController = content
        panel.delegate = content
        guard isVisible, let area else { return }
        if wasOpen {
            // The shelf stays where it is, and the cats keep their order under it.
            placePocket(around: middle - openRow(onLeft: false, width: area.width).middle)
            placedLayout = layout.fitting(width: area.width)
            fitCards(in: area.height)
            placeShelf(in: area)
            showCompany(from: before)
            if hadKeys { marked ? content.startKeyboard() : content.takeKeyboard() }
        } else if opening {
            // The cat that was clicked grows where it is.
            if let spot = before[.cat(cat.id)] { placePocket(around: spot.x) }
            open(from: before)
        } else {
            placeCompany()
            showCompany(from: before)
        }
    }

    private func placePocket(around x: CGFloat) {
        guard let pocketPanel else { return }
        var frame = pocketPanel.frame
        frame.origin.x = (x - frame.width / 2).rounded()
        motion.place(pocketPanel, at: frame)
    }

    /// The part of the screen for the cat and its shelf. The names of the cats need some room below.
    private func usable(_ screen: ScreenArea) -> CGRect {
        guard store != nil else { return screen.visibleFrame }
        return screen.visibleFrame.divided(atDistance: CatRowView.below, from: .minYEdge).remainder
    }

    /// The usable part of the screen that the cat is on.
    var area: CGRect? {
        pocketPanel.flatMap { screens().showing($0.frame).map(usable) }
    }

    /// Keeps the shelf usable when a screen is removed or resized or the Dock moves. It gets smaller where it has to,
    /// but its full size comes back only when it is opened the next time (F4).
    @objc private func screensChanged() {
        // The display that drives the motion may be gone.
        motion.finish()
        guard let panel, let pocketPanel, isVisible, let area else { return }
        guard isOpen else {
            motion.place(pocketPanel, at: pocketPanel.frame.fitted(in: area))
            // There may be room only on the other side now.
            return stackCompany()
        }
        placedLayout = placedLayout.fitting(width: area.width)
        fitCards(in: area.height, allowGrowth: false)
        placeShelf(in: area)
        viewController?.quickLookPanel?.follow(panel, in: area)
    }

    /// Puts the shelf on the heads of the cats. It grows upwards, so the cards stay where they are when tools open above
    /// them. Where the screen ends, the cats make room.
    func placeShelf(in area: CGRect) {
        guard let panel, let pocketPanel, let viewController else { return }
        let size = viewController.panelSize
        var cat = pocketPanel.frame
        var middle: CGFloat = 0
        // Cards are still being tried, or the cat has the items itself.
        if viewController.pocket.isOpen, !isFittingCards {
            cat.size.height = PocketView.openHeight
            cat.origin.y = min(cat.minY, area.maxY - size.height - PocketView.shelfLine)
            cat = cat.fitted(in: area)
            let row = openRow(around: &cat, in: area)
            middle = row.middle
            motion.place(pocketPanel, at: cat)
            placeCompany(row)
        }
        let origin = CGPoint(x: round(cat.midX + middle - size.width / 2), y: cat.minY + PocketView.shelfLine)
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
