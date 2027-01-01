import AppKit

/// Owns the windows and the pictures of awake cats. A cat needs no window to receive or keep its items.
@MainActor
final class ShelfController {
    /// Space between the cursor and the cat shown beside it, so the item under the cursor stays in view.
    static let gap: CGFloat = 32

    /// How long a shelf stays up after its last item was moved to another cat, so that it can be seen there (F7).
    static let emptied: TimeInterval = 10

    let workspaces: WorkspaceController
    var hand: Cat { workspaces.hand }
    var cats: [Cat] { workspaces.cats }
    var current: Cat { workspaces.current }

    struct CatViews {
        var small: PocketView?
        var tag: NameTag?
        var content: ShelfViewController?
    }
    var views: [UUID: CatViews] = [:]
    var viewController: ShelfViewController? { views[current.id]?.content }
    let dragSession = ShelfDragSession()
    let previewFolders: PreviewFolders
    private let transfers: ResultTransfers
    private(set) lazy var opening = OpeningOriginals { [weak self] in self?.cats ?? [] }
    private let clipboard: () -> any ShelfClipboard
    let clock: MainClock
    /// Where the pointer is. A shelf under it does not hide by itself.
    var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    var pressedMouseButtons: () -> Int = { NSEvent.pressedMouseButtons }
    var screens: () -> [ScreenArea] = { ScreenArea.current }
    var catDesign = CatDesign.classic {
        didSet {
            guard catDesign != oldValue else { return }
            catDesign.prepare()
            for view in views.values {
                view.content?.pocket.design = catDesign
                view.small?.design = catDesign
                (view.content?.cover as? SleepingCatsView)?.setDesign(catDesign)
            }
            rowPanel?.row.design = catDesign
            onChange?()
        }
    }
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
        didSet {
            guard oldValue != toolSettings else { return }
            for view in views.values { view.content?.toolSettings = toolSettings }
        }
    }
    var hidesWhenEmpty = true
    /// Called after the items or cat design change, or the shelf is shown or hidden.
    var onChange: (() -> Void)?
    var announce: (String) -> Void = { text in
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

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
    /// The drag monitor or our own drag source reports positions even in the gaps between cats.
    var followsDrag = false
    /// An accepted drag either hovers over a destination or crosses a gap on the way to another one.
    struct ExternalDrag {
        let sequence: Int
        var hover: DragHover?
        weak var exitedPaper: PocketView?
    }
    var externalDrag: ExternalDrag?
    /// While waiting for a possible entry, in a gap or just after an external mouse-up.
    var endMagnification: DispatchWorkItem? { willSet { endMagnification?.cancel() } }
    /// Only the current drag has called for the shelf, by a shake. It goes away with that drag unless it gets something.
    var isForDrag = false
    /// The same, until someone uses the shelf. Any cat can get a drop after the drag ends.
    var cameForDrag = false
    /// Waits until the user has seen which cat got something.
    var delivery: DispatchWorkItem? { willSet { delivery?.cancel() } }
    /// Looks whether the pointer is still at the cats that sit side by side.
    var watch: DispatchWorkItem? { willSet { watch?.cancel() } }
    /// When it was, last.
    var lastNear: TimeInterval = 0
    /// The cat on its way to the box.
    var carrying: CatDragSource? { didSet { rowPanel?.row.box.awaitsCat = carrying != nil } }
    /// Promised files may still arrive after the hand is emptied.
    private var emptiedWhileReceiving = false
    /// An earlier undo expiring must not cut short the confirmation of a move.
    private var delayedHide: (work: DispatchWorkItem, forUndo: Bool)? {
        willSet { delayedHide?.work.cancel() }
    }

    init(storage: TemporaryStorage, transfers: ResultTransfers = ResultTransfers(), store: WorkspaceStore? = nil,
         clock: MainClock = MainClock(), previewFolders: PreviewFolders = PreviewFolders(),
         clipboard: @escaping () -> any ShelfClipboard) {
        self.previewFolders = previewFolders
        self.transfers = transfers
        self.clipboard = clipboard
        self.clock = clock
        workspaces = WorkspaceController(storage: storage, store: store, clock: clock)
        workspaces.onSaveFailure = { [weak self] in self?.showSaveProblem() }
        dragSession.onTakeOut = { [weak self] in self?.spreadCompany() }
        dragSession.onDragLocation = { [weak self] in self?.followDrag(at: $0, fromSource: true) }
        cats.forEach(connect)
        CardCover.Store.shared.heldItems = { [weak self] in self?.cats.flatMap(\.heldItems) ?? [] }
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    isolated deinit {
        watch?.cancel()
        delivery?.cancel()
    }

    /// Follows what a cat has, whether or not it is in use.
    func connect(_ cat: Cat) {
        cat.onChange = { [weak self, weak cat] change in
            guard let self, let cat else { return }
            let view = views[cat.id]
            view?.content?.update(change)
            view?.small?.show(cat.status)
            switch change {
            case .items:
                updateCompany()
                onChange?()
            case .name: view?.tag?.text = cat.name
            case .keeping, .withdrawn: break
            case .rewritten: forgetCovers()
            case .reception:
                updateCompany()
                guard cat === hand else { return }
                if emptiedWhileReceiving { hideIfEmpty(cat) }
                else if cat.reader.pendingFileCount > 0 { delayedHide = nil }
            case .notices(let failure, let isLate):
                guard let failure, !isLate || cat === current else { return }
                if let content = view?.content {
                    content.cover = nil
                    announce(failure)
                }
                if isVisible { use(cat) }
            case .result(let result): if let result { announce(result.text) }
            case .removed:
                forgetCovers()
                guard cat === hand else { return }
                delayedHide = nil
                if cat.canRestoreFiles { hideLaterIfEmpty(cat, forUndo: true) }
                hideIfEmpty(cat)
            case .expired:
                forgetCovers()
                if cat === hand, delayedHide?.forUndo == true {
                    delayedHide = nil
                    hideIfEmpty(cat)
                }
            case .restored:
                if cat === current { delayedHide = nil }
            case .handedOut:
                forgetCovers()
                delayedHide = nil
                hideIfEmpty(cat)
                if cat === current, viewController?.focus.isShown != true { fold() }
            }
        }
    }

    /// Nothing of an item stays once it cannot come back (P4), nor of what its file held before a write.
    func forgetCovers() { CardCover.Store.shared.forgetUnheld() }

    private func announce(_ failure: ShelfNotice) {
        announce([failure.title, failure.message].compactMap(\.self).joined(separator: "、"))
    }

    private func showSaveProblem() {
        guard isVisible, let viewController, viewController === panel?.contentViewController else { return }
        workspaces.showSaveProblem()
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

    func appear() {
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
        // A late drop may have restored the row without showing it.
        guard let pocketPanel, isVisible else { return dismissCompany() }
        fold()
        // Folding does so for an open shelf only.
        current.endResult()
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
        followsDrag = false
        externalDrag = nil
        resetMagnification()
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

    /// Without a drop, the hide setting applies even when the big cat is a workspace (F7).
    func dragEnded(at point: CGPoint) {
        guard isForDrag else { return }
        isForDrag = false
        guard hidesWhenEmpty, hasNothingToShow else { return }
        // A name tag is part of the row for clicks, but gets no drop or cancellation callback.
        guard let target = target(at: point) else { return hide() }
        // Over a cat, the drop can still be on its way.
        target.ifDragCancelled { [weak self] in
            guard let self, canHideAfterEmptyDrop else { return nil }
            defer { hide() }
            // A late drop needs the whole row to show the result and hide again (F35).
            guard case .spread = company else { return nil }
            return { [weak self, company, cameForDrag] in
                self?.company = company
                self?.cameForDrag = cameForDrag
            }
        }
    }

    /// What is at hand is easily forgotten, so it stays in view. A workspace is there again whenever it is called (F35).
    var hasNothingToShow: Bool {
        current.isWorkspace || hidesWhenEmpty && current.status.isUnused
    }

    /// A drop that brought nothing must not cut short another cat's reception or confirmation (F7).
    var canHideAfterEmptyDrop: Bool {
        hidesWhenEmpty && hasNothingToShow && delivery == nil && cats.allSatisfy { $0.reader.pendingFileCount == 0 }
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

    /// Hides an emptied shelf after a while, as there is something to see or to press on it.
    func hideLaterIfEmpty(_ cat: Cat, forUndo: Bool) {
        if hidesWhenEmpty, cat === hand, cat === current, cat.shelf.items.isEmpty, isVisible { hideLater(forUndo: forUndo) }
    }

    private func hideLater(forUndo: Bool) {
        // Without the button there is nothing left to press.
        let work = clock.after(forUndo ? Cat.undoOffer : Self.emptied) { [weak self] in
            guard let self else { return }
            // Hidden under someone's hands, the shelf would leave the next click or key to the app behind it (P2).
            if contains(pointer()) || viewController?.focus.isShown == true { return hideLater(forUndo: forUndo) }
            delayedHide = nil
            hideIfEmpty(hand)
        }
        delayedHide = (work, forUndo)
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
        emptiedWhileReceiving = cat.shelf.items.isEmpty && cat.reader.pendingFileCount > 0
        guard cat === current else { return }
        if hidesWhenEmpty && cat.shelf.items.isEmpty && !emptiedWhileReceiving && delayedHide == nil { hide() }
    }

    /// Makes the shelf of a cat, which reports what is done on it.
    @discardableResult
    func content(of cat: Cat) -> ShelfViewController {
        if let content = views[cat.id]?.content { return content }
        let content = ShelfViewController(cat: cat, transfers: transfers, opening: opening, clipboard: clipboard,
                                          dragSession: dragSession, previewFolders: previewFolders)
        content.shelfLayout = layout
        content.toolSettings = toolSettings
        content.pocket.design = catDesign
        content.pocket.onPress = { [weak self] in
            guard let self else { return }
            isOpen ? fold() : open()
        }
        content.onFold = { [weak self] in self?.fold() }
        content.onHide = { [weak self] in self?.hide() }
        content.onSizeChange = { [weak self, weak cat] in
            guard let self, let cat, cat === current, let area else { return }
            if isOpen { fitCards(in: area.height) }
            placeShelf(in: area)
        }
        connect(content, of: cat)
        views[cat.id, default: CatViews()].content = content
        // Its cat shows the items, too.
        content.loadViewIfNeeded()
        // A refused drop or an unread workspace list can precede the first view of this cat.
        if let failure = cat.failure { announce(failure) }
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
        let earlier = current
        let before = before ?? spots
        guard workspaces.use(cat) else {
            if cat === current, opening { open() }
            return
        }
        showCurrent(insteadOf: earlier, opening: opening, from: before)
    }

    func showCurrent(insteadOf earlier: Cat, opening: Bool, from before: [CatRow.Member: CatSpot]) {
        let cat = current
        defer {
            onChange?()
            showSaveProblem()
        }
        guard let panel, let pocketPanel else { return }
        resetMagnification()
        delayedHide = nil
        delivery = nil
        let wasOpen = isOpen
        let middle = pocketPanel.frame.midX + row.middle
        let hadKeys = panel.isKeyWindow
        let marked = views[earlier.id]?.content?.focus.isShown == true
        if let left = views[earlier.id]?.content {
            left.prepareToLeave()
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
        guard workspaces.store != nil else { return screen.visibleFrame }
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
