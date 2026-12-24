import AppKit

final class ShelfViewController: NSViewController, NSCollectionViewDataSource {
    static let footerHeight: CGFloat = 46
    /// From the lower edge to the middle of the buttons there.
    private static let footerCenter: CGFloat = 28
    private static let topInset: CGFloat = 12
    private static let footerInset: CGFloat = 17
    private static let footerGap: CGFloat = 6
    private static let hideButtonWidth: CGFloat = 30
    private static let keepButtonWidth: CGFloat = 32
    private static let keepTitle = "渡しても残す"
    private static let noticeInset = ShelfLayout.inset + 8

    /// Called when the hide button is clicked.
    var onHide: (() -> Void)?
    /// Called when the cat is clicked.
    var onPocketPress: (() -> Void)?
    /// Called when there is something to read that only the open shelf can show.
    var onNeedsRoom: (() -> Void)?
    /// Starts tracking file use for a drag that will remove its cards.
    var onOffer: (([ShelfItem]) -> Void)?
    /// Called with the items of an accepted drag that stay on the shelf.
    var onKeep: (([ShelfItem]) -> Void)?
    var onTakeOut: (([ShelfItem.ID]) -> Void)?
    var onRemove: (([ShelfItem.ID]) -> Void)?
    /// Called when the user empties the shelf through a menu (F14).
    var onClear: (() -> Void)?
    var onUndo: (() -> Void)?
    /// Called when a drop arrives, before it is read.
    var onDrop: (() -> Void)?
    /// Called after a successful drop, including the start of a File Promise.
    var onAcceptedDrop: (() -> Void)?
    /// Whether the items of another cat can come here, and what takes them (F37).
    var acceptsItems: ([ShelfItem.ID]) -> Bool = { _ in false }
    var onItems: (([ShelfItem]) -> Bool)?
    /// The cats that items can go to, by their names.
    var otherCats: () -> [(name: String, take: ([ShelfItem]) -> Void)] = { [] }
    /// Called when a drag of items has begun.
    var onGrab: (() -> Void)?
    /// Called with the next (1) or the previous (-1) cat to use (F33).
    var onSwitch: ((Int) -> Void)?
    /// Called with what was done, to show it on the cat beside the one in use as well.
    var onConfirm: ((String) -> Void)?
    /// Called after `hasProblem` or the reception may have changed.
    var onStatus: (() -> Void)?
    /// Called after `cover` has changed.
    var onCover: (() -> Void)?
    /// How many items the undo button puts back. 0 hides it (F14).
    var undoCount = 0 {
        didSet {
            guard isViewLoaded else { return }
            // Items can also be taken off from the menu bar.
            if undoCount > 0 { beginOperation() }
            updateUndoButton()
        }
    }
    /// Items stay on the shelf when a drag delivers them, so that they can go to several places. It ends with the app.
    var keepsItems = false {
        didSet {
            guard keepsItems != oldValue, isViewLoaded else { return }
            updateToolbar()
        }
    }
    /// The items of a workspace always stay, so it has no switch for that (F33).
    let isWorkspace: Bool
    /// What the menus have for a workspace.
    var workspaceMenuItems: () -> [NSMenuItem] = { [] }
    var onSizeChange: (() -> Void)?
    var startDragging: (NSView, [NSDraggingItem], NSEvent, ShelfDragSource) -> Void = { view, items, event, source in
        view.beginDraggingSession(with: items, event: event, source: source)
    }
    var openFile: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var makeQuickLook: (ShelfItem, NSWindow) -> ShelfQuickLookPanel? = { ShelfQuickLookPanel(item: $0, near: $1) }
    /// Shows the menu of a card for the keys.
    var popUpMenu: (NSMenu, NSView) -> Void = { menu, card in
        menu.popUp(positioning: nil, at: NSPoint(x: card.bounds.midX, y: card.bounds.midY), in: card)
    }
    /// Where the pointer is on the screen (bottom-left origin).
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    private(set) var quickLookPanel: ShelfQuickLookPanel?

    var makeArchive: @Sendable ([ShelfItem]) throws -> ZIPArchive = ZIPArchive.make

    var toolSettings = ToolSettings() {
        didSet {
            guard let selection, toolSettings != oldValue else { return }
            switch selection.body {
            case .idle, .failed: updateTools()
            case .text, .html, .markdown, .zip, .creatingZIP: break
            }
        }
    }

    private var selection: ShelfSelection? {
        willSet { zipTask?.cancel() }
        didSet {
            updateNotices()
            if oldValue?.ids != selection?.ids {
                updateToolbar()
                for case let cell as ShelfItemView in collectionView.visibleItems() {
                    showSelection(in: cell)
                }
            }
            updateTools()
        }
    }
    var selectedIDs: [ShelfItem.ID] { selection?.ids ?? [] }

    var zipTask: Task<Void, Never>? {
        if case .creatingZIP(let task) = selection?.body { task } else { nil }
    }

    func cancelZIPCreation() {
        if zipTask != nil { selection?.body = .idle }
    }

    isolated deinit {
        zipTask?.cancel()
        quickLookPanel?.close()
    }

    /// What a drag from the card of `id` takes: the selection in its order, or only a card outside it.
    private func dragTarget(from id: ShelfItem.ID) -> (ids: [ShelfItem.ID], scope: ShelfDragPreview.Scope) {
        guard selectedIDs.count > 1, selectedIDs.contains(id) else { return ([id], .single) }
        return (selectedIDs, .selection)
    }

    private func showSelection(in cell: ShelfItemView) {
        guard let item = cell.item else { return }
        cell.selectionNumber = selectedIDs.firstIndex(of: item.id).map { $0 + 1 }
        cell.isMarked = item.id == markedCard
        let scope = dragTarget(from: item.id).scope
        let count = if scope == .selection, let selection { selection.availableCount } else { item.isAvailable ? 1 : 0 }
        let drag = count == 0 ? "ドラッグできません" : "ドラッグで\(scope.title(count: count))"
        cell.view.setAccessibilityHelp([item.problem?.advice, drag].compactMap(\.self).joined(separator: " "))
    }

    var focus = ShelfFocus() { didSet { showFocus() } }
    weak var focusedButton: ShelfButton? {
        didSet {
            guard oldValue !== focusedButton else { return }
            oldValue?.isFocused = false
            focusedButton?.isFocused = true
        }
    }

    let shelf: Shelf
    private let reader: InboundReader
    private let transfers: ResultTransfers
    private let suppliedClipboard: (any ShelfClipboard)?
    private var clipboard: any ShelfClipboard { suppliedClipboard ?? NSPasteboard.general }
    private let log = DiagnosticLog("shelf")
    /// The cat, which has a window of its own. It shows the same items while the shelf is folded.
    let pocket: PocketView
    /// Where the cat is, from the left edge of the shelf. The shelf unfolds from there.
    var pocketX: CGFloat = 0
    private let footer = ShelfFooterView()
    // Hiding keeps the items, so the button does not look like closing for good.
    private(set) lazy var hideButton = ShelfButton("", symbol: "minus", radius: 15, target: self, action: #selector(hide(_:)))
    private(set) lazy var undoButton = ShelfButton("", symbol: "arrow.uturn.backward", radius: 16,
                                                   target: self, action: #selector(undo(_:)))
    private var foreground: [NSView] = []
    private(set) lazy var strip = CardStrip(cardSize: shelfLayout.cardSize.size)
    private var cardHints: [ShelfItem.ID: String] = [:]
    var collectionView: NSCollectionView { strip.cards }
    var shelfLayout = ShelfLayout() {
        didSet {
            guard shelfLayout != oldValue, isViewLoaded else { return }
            tools.keepingScroll {
                strip.resize(to: shelfLayout) {
                    updateToolbar()
                    updatePager()
                    renderTools()
                    updateNotices()
                    onSizeChange?()
                    view.layoutSubtreeIfNeeded()
                }
            }
        }
    }
    private lazy var pagerHeight = strip.pager.heightAnchor.constraint(equalToConstant: 0)
    private let notices = ShelfNotices()
    private var noticeOverflow: CGFloat = 0
    /// There is something to read about what did not work.
    private(set) var hasProblem = false
    /// Why the last operation did not work. The failures of the tools are shown with them.
    var failure: ShelfNotice? {
        didSet {
            guard failure != oldValue else { return }
            updateNotices()
            if failure != nil { onNeedsRoom?() }
            if let failure { announce([failure.title, failure.message].compactMap(\.self).joined(separator: "、")) }
        }
    }
    private var transferFailures: [ResultTransfers.Failure] = [] { didSet { updateNotices() } }
    var panelSize: CGSize {
        var size = shelfLayout.size
        size.height += toolsHeight + pagerHeight.constant + noticeOverflow
        return size
    }
    private let dropView = ShelfDropView()
    /// The shelf is empty and has nothing to tell.
    var isUnused: Bool { dropView.showsHint }
    func resetDrag() {
        dropView.resetDrag()
        pocket.resetDrag()
    }
    private let emptyState = EmptyStateView()
    private(set) lazy var pasteButton = ShelfButton("ペースト", symbol: "list.clipboard", radius: 16,
                                                    target: self, action: #selector(pasteItem(_:)))
    private(set) lazy var keepButton = ShelfButton("", symbol: "pin", radius: 16, target: self, action: #selector(toggleKeep(_:)))
    private lazy var footerStartsAtKeep = footer.content.leadingAnchor.constraint(
        greaterThanOrEqualTo: keepButton.trailingAnchor, constant: Self.footerGap)
    private(set) lazy var selectAllButton = ShelfButton("全選択", radius: 16, target: self, action: #selector(toggleSelectAll(_:)))
    private lazy var footerEndsAtSelectAll = footer.content.trailingAnchor.constraint(
        lessThanOrEqualTo: selectAllButton.leadingAnchor, constant: -Self.footerGap)
    let tools = ToolPane()
    private let toolScroll = NSScrollView()
    private lazy var toolHeight = toolScroll.heightAnchor.constraint(equalToConstant: 0)
    var toolsHeight: CGFloat { toolHeight.constant }
    private var pickingOriginal = false
    private var pendingExpansion: DispatchWorkItem? {
        willSet { pendingExpansion?.cancel() }
    }

    var preferredPanelHeight: CGFloat { panelSize.height - toolsHeight + tools.fittingSize.height }

    /// If even the smallest cards leave too little room, scroll just the tools, keeping the pager above the cat.
    func fitTools(in height: CGFloat) {
        let fixed = panelSize.height - toolsHeight
        toolHeight.constant = min(tools.fittingSize.height, max(0, height - fixed))
    }

    /// The drag in progress, kept alive until it ends.
    private var dragSource: ShelfDragSource?
    /// A promised file can arrive long after its drop. Another word keeps it from looking like the result of what was
    /// done since.
    private var isDropping = false

    init(
        shelf: Shelf, reader: InboundReader, transfers: ResultTransfers = ResultTransfers(),
        clipboard: (any ShelfClipboard)? = nil, workspace coat: Coat? = nil
    ) {
        isWorkspace = coat != nil
        keepsItems = coat != nil
        pocket = PocketView(coat: coat ?? .kuro)
        pocket.showsPin = coat == nil
        self.shelf = shelf
        self.reader = reader
        self.transfers = transfers
        suppliedClipboard = clipboard
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func loadView() {
        updatePager()
        let background = NSView(frame: NSRect(origin: .zero, size: panelSize))
        background.wantsLayer = true
        background.layer?.cornerRadius = 28
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 28
            background.embed(glass)
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            background.embed(material)
        }

        takeDrops(on: dropView)
        takeDrops(on: pocket)
        pocket.onPress = { [weak self] in self?.onPocketPress?() }
        pocket.onUndo = { [weak self] in self?.onUndo?() }
        pocket.papers.onDragOut = { [weak self] event in
            guard let self else { return }
            dragEverything(from: pocket, event: event)
        }
        pocket.menu = makePocketMenu()

        dropView.onPaste = { [weak self] in self?.paste() }
        dropView.onSelectAll = { [weak self] in self?.toggleAll() }

        collectionView.dataSource = self
        strip.onBackgroundPress = { [weak self] in self?.takeKeyboard() }
        strip.onScroll = { [weak self] in self?.updateHover() }
        let pager = strip.pager

        tools.onAction = { [weak self] in self?.perform($0) }
        tools.onDragResult = { [weak self] result, preview, event in
            guard let self else { return }
            beginOperation()
            // A drag that writes the file replaces the failures it was meant to make up for.
            let earlier = Set(transferFailures.filter { $0.resultID == result.id }.map(\.id))
            let offer = transfers.offer(result) { [weak self] failure in
                guard let self else { return }
                transferFailures = transferFailures.filter { !earlier.contains($0.id) } + [failure].compactMap { $0 }
            }
            let item = NSDraggingItem(pasteboardWriter: offer.provider)
            beginDrag([item], preview: preview, from: view, event: event, onEnd: offer.end)
        }

        hideButton.setAccessibilityLabel("隠す")
        hideButton.toolTip = "隠す（項目は残ります）"

        pasteButton.toolTip = "テキストか Web リンクを1件追加（⌘V）"

        keepButton.isSwitch = true
        keepButton.setAccessibilityLabel(Self.keepTitle)

        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 6
        let tray = settingsIcon("tray.and.arrow.down", color: .controlAccentColor, size: 34)
        tray.unregisterDraggedTypes()
        emptyState.addArrangedSubview(tray)
        let hint = settingsLabel("ここにドロップ", size: 15, weight: .semibold)
        hint.alignment = .center
        emptyState.addArrangedSubview(hint)
        emptyState.addArrangedSubview(settingsLabel("ファイル、テキスト、Web リンク", size: 12, color: .shelfSecondary))

        footer.addUndo(undoButton)

        foreground = [dropView, footer, hideButton, pasteButton, keepButton, selectAllButton]
        for subview in foreground {
            subview.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(subview)
        }
        toolScroll.drawsBackground = false
        toolScroll.hasVerticalScroller = true
        toolScroll.autohidesScrollers = true
        tools.translatesAutoresizingMaskIntoConstraints = false
        toolScroll.documentView = tools
        for subview in [notices, strip, emptyState, pager, toolScroll] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            dropView.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            dropView.topAnchor.constraint(equalTo: background.topAnchor),
            dropView.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            dropView.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            dropView.trailingAnchor.constraint(equalTo: background.trailingAnchor),

            footer.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight),
            footer.content.centerYAnchor.constraint(equalTo: footer.bottomAnchor, constant: -Self.footerCenter),
            footer.content.leadingAnchor.constraint(greaterThanOrEqualTo: pasteButton.trailingAnchor, constant: Self.footerGap),
            footer.content.trailingAnchor.constraint(lessThanOrEqualTo: background.trailingAnchor, constant: -Self.footerInset),

            hideButton.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: Self.footerInset),
            hideButton.widthAnchor.constraint(equalToConstant: Self.hideButtonWidth),
            hideButton.heightAnchor.constraint(equalToConstant: 30),
            hideButton.centerYAnchor.constraint(equalTo: footer.bottomAnchor, constant: -Self.footerCenter),

            pasteButton.leadingAnchor.constraint(equalTo: hideButton.trailingAnchor, constant: 6),
            pasteButton.centerYAnchor.constraint(equalTo: hideButton.centerYAnchor),

            keepButton.leadingAnchor.constraint(equalTo: pasteButton.trailingAnchor, constant: 6),
            keepButton.widthAnchor.constraint(equalToConstant: Self.keepButtonWidth),
            keepButton.heightAnchor.constraint(equalToConstant: 32),
            keepButton.centerYAnchor.constraint(equalTo: hideButton.centerYAnchor),

            selectAllButton.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -Self.footerInset),
            selectAllButton.centerYAnchor.constraint(equalTo: hideButton.centerYAnchor),

            toolHeight,
            toolScroll.topAnchor.constraint(equalTo: dropView.topAnchor),
            toolScroll.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            toolScroll.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            tools.topAnchor.constraint(equalTo: toolScroll.contentView.topAnchor),
            tools.leadingAnchor.constraint(equalTo: toolScroll.contentView.leadingAnchor),
            tools.widthAnchor.constraint(equalTo: toolScroll.contentView.widthAnchor),

            notices.topAnchor.constraint(equalTo: toolScroll.bottomAnchor, constant: Self.topInset),
            notices.leadingAnchor.constraint(equalTo: dropView.leadingAnchor, constant: Self.noticeInset),
            notices.trailingAnchor.constraint(equalTo: dropView.trailingAnchor, constant: -Self.noticeInset),

            strip.topAnchor.constraint(equalTo: notices.bottomAnchor),
            strip.bottomAnchor.constraint(equalTo: pager.topAnchor),
            pager.centerXAnchor.constraint(equalTo: dropView.centerXAnchor),
            pager.bottomAnchor.constraint(equalTo: dropView.bottomAnchor, constant: -Self.footerHeight),
            pagerHeight,
            strip.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),

            emptyState.centerXAnchor.constraint(equalTo: strip.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
        ])
        // Secondary clicks outside the items come up to here.
        background.menu = makeShelfMenu()
        view = background
        // Originals may have moved since the last look; check when the pointer comes over the shelf (F10).
        // Moves show the × of the item under the pointer.
        for view in [background, pocket] {
            view.addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(redraw), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)

        reload()
    }

    private func takeDrops(on target: DropTargetView) {
        target.onDrop = { [weak self] in self?.receive($0) ?? false }
        target.acceptsItems = { [weak self] in self?.acceptsItems($0) ?? false }
        target.onItems = { [weak self] in self?.onItems?($0) ?? false }
    }

    /// Takes a drop on the shelf or on a picture of its cat.
    func receive(_ pasteboard: NSPasteboard) -> Bool {
        onDrop?()
        beginOperation()
        isDropping = true
        defer { isDropping = false }
        let accepted = reader.read(pasteboard, onSaveFailure: { failure = ShelfNotice(refusedDrop: $0) }) { [weak self, shelf, log] items in
            log.info("Received", items.map(\.logName))
            let result = shelf.append(items)
            self?.confirm(result, done: self?.isDropping == true ? "追加" : "受信")
        }
        if accepted { onAcceptedDrop?() }
        return accepted
    }

    /// Drags all that can be handed over out of a picture of the cat (F6).
    func dragEverything(from pocket: PocketView, event: NSEvent) {
        beginDragOut(shelf.items.map(\.id), scope: .all, from: pocket, event: event)
    }

    /// Something over the cards until the next operation. They stay as they are under it.
    var cover: DropTargetView? {
        didSet {
            guard cover !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let cover {
                endInteraction()
                // An external drop can close the box. A move must land on a visible cat.
                cover.onDrop = { [weak self] in self?.receive($0) ?? false }
                view.embed(cover)
            }
            onCover?()
        }
    }

    /// The shelf grows out of the cat, from its lower edge.
    func draw(openness: CGFloat) {
        let scale = 0.3 + 0.7 * openness
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // AppKit still accepts drops across the full view during a layer transform (verification.md §30).
        view.layer?.setAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: pocketX * (1 - scale), ty: 0))
        view.layer?.opacity = Float(min(1, openness * 2.5))
        // Squeezed together the contents could not be read yet.
        for subview in foreground where subview !== dropView {
            subview.layer?.opacity = Float(max(0, (openness - 0.4) / 0.6))
        }
        CATransaction.commit()
    }

    override func mouseEntered(with event: NSEvent) {
        shelf.refreshFiles()
        updateHover()
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        updateHover()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateHover()
    }

    /// The colors depend on the display options in System Settings, which can change without a new appearance.
    @objc private func redraw() {
        func redraw(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(redraw)
        }
        redraw(view)
        redraw(pocket)
    }

    /// Closing can reverse before AppKit orders the window out. End the interaction as soon as the shelf folds.
    func prepareToFold() {
        endInteraction()
        beginOperation()
    }

    private func endInteraction() {
        pendingExpansion = nil
        tools.resultOrigin?.cancelPress()
        for case let card as ShelfItemView in collectionView.visibleItems() { card.cancelPress() }
        quickLookPanel?.close()
        pointed = nil
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        endInteraction()
        let shown = selection?.body.result?.id
        transferFailures.removeAll { $0.resultID != shown }
    }

    @objc private func pasteItem(_ sender: NSButton) {
        paste()
    }

    private func paste() {
        beginOperation()
        let front = NSWorkspace.shared.frontmostApplication
        let hadKeyboard = view.window?.isKeyWindow == true
        let panel = view.window as? ShelfPanel
        panel?.canTakeKeyboard = hadKeyboard
        switch reader.readPaste(clipboard) {
        case .success(let item):
            confirm(shelf.append([item]), done: "追加")
        case .failure(let error):
            failure = ShelfNotice(error)
        }
        // When the system asks whether to allow a paste, the question is a window of this app and brings the app to
        // the front. Afterwards the next key would no longer reach the app the user works in (P2, verification.md 47.4).
        // `NSApp.isActive` does not tell: it is also true while the shelf takes keys behind another app.
        if let front, front != .current, NSWorkspace.shared.frontmostApplication == .current {
            giveFrontBack(to: front, keepingKeyboard: hadKeyboard)
        } else {
            panel?.canTakeKeyboard = true
        }
    }

    /// Without `keepingKeyboard`, the shelf cannot take the keyboard until the next click. Closing the question makes
    /// the shelf the key window, and after Esc that happens once more when the other app is already in front.
    private func giveFrontBack(to front: NSRunningApplication, keepingKeyboard: Bool) {
        NSApp.yieldActivation(to: front)
        guard front.activate(from: .current), keepingKeyboard else { return }
        // The shelf loses the keyboard along with the front.
        NotificationCenter.default.addObserver(self, selector: #selector(takeKeyboardBack),
                                               name: NSApplication.didResignActiveNotification, object: nil)
    }

    @objc private func takeKeyboardBack() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
        takeKeyboard()
    }

    func updateNotices() {
        guard isViewLoaded else { return }
        let status = reader.promiseStatus
        let reception = switch (status.pending, status.failed) {
        case (0, 0): ""
        case (0, let failed): "受信完了・失敗 \(failed)件"
        case (let pending, 0): "受信待ち \(pending)件"
        case (let pending, let failed): "受信待ち \(pending)件・失敗 \(failed)件"
        }
        let shown = selection?.body.result?.id
        let failures = transferFailures.map { ShelfNotice($0, canRetry: $0.resultID == shown) }
        // The same result can fail in the same way at several places.
        let distinct = failures.enumerated().filter { failures.firstIndex(of: $1) == $0 }.map(\.element)
        notices.show(reception: reception, isReceiving: status.pending > 0,
                     notices: status.failures.map(ShelfNotice.init) + [failure].compactMap { $0 } + distinct,
                     width: shelfLayout.size.width - Self.noticeInset * 2)
        dropView.showsHint = shelf.items.isEmpty && notices.isHidden
        emptyState.isHidden = !dropView.showsHint
        hasProblem = !status.failures.isEmpty || failure != nil || !distinct.isEmpty
        pocket.show(shelf.items, available: availableIDs.count, reception: status.pending > 0 ? "受信待ち \(status.pending)件" : "",
                    hasProblem: hasProblem)
        onStatus?()
        let overflow = notices.overflow(besides: strip)
        if noticeOverflow != overflow {
            noticeOverflow = overflow
            onSizeChange?()
        }
    }

    private func updatePager() {
        strip.pager.isHidden = shelf.items.count <= shelfLayout.columns
        pagerHeight.constant = strip.pager.isHidden ? 0 : 34
    }

    private func updateToolbar() {
        pasteButton.imagePosition = shelfLayout.narrowTools ? .imageOnly : .imageLeading
        // The menu and the pin on the bell work even where the button will not fit.
        keepButton.isHidden = shelfLayout.compactTools || isWorkspace
        footerStartsAtKeep.isActive = !keepButton.isHidden
        keepButton.isOn = keepsItems
        keepButton.image = NSImage(systemSymbolName: keepsItems ? "pin.fill" : "pin", accessibilityDescription: nil)
        keepButton.toolTip = keepsItems ? "渡しても残す：オン（渡した項目はシェルフに残ります）" : "渡しても残す：オフ（渡した項目は外れます）"
        pocket.keepsItems = keepsItems
        let ids = availableIDs
        selectAllButton.isHidden = ids.isEmpty
        let clear = Set(selectedIDs).isSuperset(of: ids)
        selectAllButton.title = clear ? "全解除" : "全選択"
        selectAllButton.toolTip = clear ? "選択をすべて解除（⌘A）" : "渡せる全\(ids.count)件を一覧順に選択（⌘A）"
        selectAllButton.setAccessibilityLabel(selectAllButton.title)
        footerEndsAtSelectAll.isActive = !selectAllButton.isHidden
        let keep = keepButton.isHidden ? 0 : 6 + Self.keepButtonWidth
        let start = Self.footerInset + Self.hideButtonWidth + 6 + pasteButton.intrinsicContentSize.width + keep + Self.footerGap
        let end = Self.footerInset + (selectAllButton.isHidden ? 0 : selectAllButton.intrinsicContentSize.width + Self.footerGap)
        footer.room = shelfLayout.size.width - start - end
        updateUndoButton()
    }

    private var availableIDs: [ShelfItem.ID] { shelf.items.compactMap { $0.isAvailable ? $0.id : nil } }

    @objc private func toggleSelectAll(_ sender: NSButton) { toggleAll() }

    private func toggleAll() {
        let ids = availableIDs
        guard !ids.isEmpty else { return }
        dismissNotices()
        let clear = Set(selectedIDs).isSuperset(of: ids)
        selection = clear ? nil : ShelfSelection(ids, in: shelf.items, showsOrder: selection?.showsOrder == true)
    }

    private func updateUndoButton() {
        footer.offersUndo = undoCount > 0
        pocket.offerUndo(of: undoCount)
        guard undoCount > 0 else { return }
        undoButton.title = "\(undoCount)件を元に戻す"
        undoButton.toolTip = "外した\(undoCount)件を元に戻す"
        undoButton.setAccessibilityLabel(undoButton.toolTip)
        undoButton.imagePosition = .imageLeading
        if undoButton.intrinsicContentSize.width > footer.room { undoButton.imagePosition = .imageOnly }
    }

    /// Shows the shelf's current items.
    func reload() {
        cardHints = ShelfItemView.duplicateHints(for: shelf.items)
        let shrinking = shelf.items.count < strip.count
        // Resizing the panel can request cells at the old indices before the next layout pass.
        if shrinking { strip.reload(count: shelf.items.count) }
        if let quickLookPanel, !shelf.items.contains(quickLookPanel.item) {
            quickLookPanel.close()
        }
        let oldPagerHeight = pagerHeight.constant
        updatePager()
        if let selection {
            var current = ShelfSelection(selection.ids, in: shelf.items, showsOrder: selection.showsOrder)
            if current?.items != selection.items {
                if current?.ids == selection.ids, case .markdown = selection.body {
                    current?.body = .failed("項目が変わりました。再度確認してください")
                }
                self.selection = current
            }
        }
        updateNotices()
        updateToolbar()
        if oldPagerHeight != pagerHeight.constant { onSizeChange?() }
        view.layoutSubtreeIfNeeded()
        if !shrinking { strip.reload(count: shelf.items.count) }
        settleFocus()
    }

    private func confirm(_ result: Shelf.AppendResult, done: String) {
        let added = result.addedCount
        if added > 0 {
            confirm("\(added)件\(done)しました", short: "\(added)件\n\(done)")
        } else if let id = result.firstDuplicateID, let index = shelf.items.firstIndex(where: { $0.id == id }) {
            footer.dismiss()
            strip.revealDuplicate(at: index)
            pocket.confirm("追加済み")
            onConfirm?("追加済み")
        }
    }

    /// Tells what has come from another cat (F37).
    func confirmMove(_ result: Shelf.AppendResult) {
        beginOperation()
        confirm(result, done: "移動")
    }

    func confirmUndo(count: Int, at index: Int) {
        guard isViewLoaded else { return }
        beginOperation()
        strip.reveal(at: index)
        confirm("\(count)件を戻しました", short: "\(count)件\n復元")
    }

    private func confirm(_ text: String, short: String) {
        footer.confirm(text, short: short)
        pocket.confirm(text)
        onConfirm?(short.replacingOccurrences(of: "\n", with: ""))
        announce(text)
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// Picks the card or leaves it out again (F15). A click with ⌘ leaves the keyboard to the other app.
    func select(_ id: ShelfItem.ID, command: Bool) {
        guard shelf.items.contains(where: { $0.id == id }) else { return }
        dismissNotices()
        let earlier = selectedIDs
        var ids = earlier
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
        } else {
            ids.append(id)
        }
        selection = ShelfSelection(ids, in: shelf.items, showsOrder: selection?.showsOrder == true)
        lastPick = (id, earlier, ids)
        if !command { takeKeyboard() }
    }

    override var acceptsFirstResponder: Bool { true }

    /// Lets the shelf receive keys without activating the app (P2). `ShelfKeyboard.swift` handles them.
    func takeKeyboard() {
        guard let window = view.window, window.isVisible, !window.ignoresMouseEvents else { return }
        (window as? ShelfPanel)?.canTakeKeyboard = true
        guard window.canBecomeKey, window.makeFirstResponder(self) else { return }
        // makeKey() alone can leave keyboard input in the other app even when isKeyWindow is true.
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
    }

    /// What the last click changed, for the case that a second one follows.
    private var lastPick: (id: ShelfItem.ID, from: [ShelfItem.ID], to: [ShelfItem.ID])?

    /// The second click of a double click. The first one has picked the card or left it out, which was not meant.
    private func openOriginal(_ id: ShelfItem.ID) {
        if let lastPick, lastPick.id == id, lastPick.to == selectedIDs {
            selection = ShelfSelection(lastPick.from, in: shelf.items, showsOrder: selection?.showsOrder == true)
        }
        lastPick = nil
        let ids = selectedIDs
        guard case .file = shelf.items.first(where: { $0.id == id }),
              case .file(let reference) = shelf.refreshedItem(id: id), reference.isAvailable, reference.identity != nil,
              selectedIDs == ids else { return }
        beginOperation()
        guard openFile(reference.url) else {
            failure = ShelfNotice(failedToOpen: reference.url.lastPathComponent)
            return
        }
        shelf.observeSaves(of: reference)
    }

    func toggleQuickLook(_ id: ShelfItem.ID) {
        guard let window = view.window, window.isVisible, !window.ignoresMouseEvents else { return }
        beginOperation()
        if let quickLookPanel, quickLookPanel.item.id == id {
            quickLookPanel.close()
            return
        }
        guard let item = shelf.refreshedItem(id: id), item.canQuickLook else { return }
        if let quickLookPanel {
            quickLookPanel.show(item)
        } else {
            guard let panel = makeQuickLook(item, window) else {
                failure = ShelfNotice(failedToPreview: item.name)
                return
            }
            panel.delegate = self
            quickLookPanel = panel
        }
        takeKeyboard()
    }

    /// What the shelf shows about the last operation ends where the next one starts. Arriving files are not one.
    private func beginOperation() {
        cover = nil
        footer.dismiss()
        pocket.dismiss()
        strip.dismissDuplicate()
        failure = nil
    }

    /// The next step on the selection also answers the transfers that failed.
    private func dismissNotices() {
        beginOperation()
        transferFailures = []
    }

    func perform(_ action: ToolPane.Action) {
        switch action {
        case .toggleContents, .toggleOrder, .copyPreview: beginOperation()
        case .tool, .cancel, .moveUp, .clearSelection: dismissNotices()
        }
        switch action {
        case .tool(.text): previewText()
        case .tool(.html): makeHTML()
        case .tool(.markdown): previewMarkdown()
        case .tool(.zip): makeZIP()
        case .tool(.copyLink), .tool(.copyName): copySelection()
        case .copyPreview: copyPreview()
        case .cancel: selection?.body = .idle
        case .toggleContents:
            guard case .zip(let archive, let expanded) = selection?.body else { return }
            selection?.body = .zip(archive, showsContents: !expanded)
        case .toggleOrder: selection?.showsOrder.toggle()
        case .moveUp(let index): moveSelectionUp(from: index)
        case .clearSelection: selection = nil
        }
    }

    private func moveSelectionUp(from index: Int) {
        guard index > 0 else { return }
        let followsItem = focus.button.flatMap(tools.action) == .moveUp(index)
        var ids = selectedIDs
        ids.swapAt(index, index - 1)
        selection = ShelfSelection(ids, in: shelf.items, showsOrder: true)
        if followsItem, let next = tools.button(for: .moveUp(index - 1)) { focus.mark(next) }
        view.layoutSubtreeIfNeeded()
        tools.revealMoveUp(to: index - 1)
        confirm("\(index)番目に移動しました", short: "\(index)番に\n移動")
    }

    private func readSelectedText() -> String? {
        let generation = tools.generation
        guard selection?.input == .text, let id = selectedIDs.first,
              case .generated(let file, .text) = shelf.refreshedItem(id: id),
              tools.generation == generation, file.isAvailable else { return nil }
        guard let text = try? file.readText() else {
            selection?.body = .failed("本文を読み込めません")
            return nil
        }
        return text
    }

    private func previewText() {
        guard let text = readSelectedText() else { return }
        selection?.body = .text(text)
    }

    private func makeHTML() {
        guard let text = readSelectedText() else { return }
        selection?.body = .html(.html(text, filename: toolSettings.htmlFilename))
    }

    private func makeZIP() {
        let ids = selectedIDs
        guard var current = ShelfSelection(ids, in: shelf.refreshedItems(ids), showsOrder: selection?.showsOrder == true),
              current.ids == ids, selectedIDs == ids else { return }
        let items = current.items
        let task = Task.detached(priority: .userInitiated) { [weak self, makeArchive] in
            let body: ShelfSelection.Body
            do {
                try Task.checkCancellation()
                body = .zip(try makeArchive(items))
            } catch is CancellationError {
                body = .idle
            } catch let failure as ZIPArchive.Failure {
                body = .failed(failure.reason, item: "\(failure.index + 1). \(items[failure.index].name)")
            } catch {
                body = .failed("ZIP を作成できませんでした")
            }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self?.selection?.body = body
                if case .zip = body { self?.animateArchive() }
            }
        }
        current.body = .creatingZIP(task)
        selection = current
    }

    private func previewMarkdown() {
        let preview = shelf.markdown(for: selectedIDs)
        guard preview.matchesSelection(selectedIDs, in: shelf) else { return }
        selection?.body = .markdown(preview)
    }

    private func copySelection() {
        guard let id = selectedIDs.first,
              let item = shelf.refreshedItem(id: id), selectedIDs == [id] else { return }
        switch item {
        case .file:
            // The tools already tell what to do about an original that cannot be used.
            guard let input = item.toolInput, toolSettings.visible(for: input).contains(.copyName) else { return }
            copyToClipboard(toolSettings.includesExtension ? item.name : item.url.deletingPathExtension().lastPathComponent)
        case .generated(_, .webURL):
            guard toolSettings.visible(for: .web).contains(.copyLink), let link = item.webLinkForCopy() else {
                selection?.body = .failed("リンクを読み込めません")
                return
            }
            copyToClipboard(link)
        case .generated:
            return
        }
    }

    private func copyPreview() {
        guard let body = selection?.body else { return }
        let text: String
        switch body {
        case .text(let preview):
            guard let current = readSelectedText() else { return }
            guard current.utf8.elementsEqual(preview.utf8) else {
                selection?.body = .failed("本文が変わりました。再度確認してください")
                return
            }
            text = preview
        case .markdown(let preview):
            let generation = tools.generation
            let refreshed = shelf.markdown(for: selectedIDs)
            guard tools.generation == generation else { return }
            guard preview.matchesSelection(selectedIDs, in: shelf), preview.hasSameResults(as: refreshed) else {
                selection?.body = .failed("項目が変わりました。再度確認してください")
                return
            }
            text = preview.body
        case .idle, .failed, .html, .zip, .creatingZIP:
            return
        }
        copyToClipboard(text)
    }

    private func copyToClipboard(_ text: String) {
        let pasteboard = clipboard
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            selection?.body = .failed("コピーできませんでした")
            return
        }
        selection?.body = .idle
        confirm("コピーしました", short: "コピー\n完了")
    }

    private func renderTools() {
        let focused = focus.button.flatMap(tools.action)
        pendingExpansion = nil
        tools.show(selection, settings: toolSettings, layout: shelfLayout)
        toolHeight.constant = tools.fittingSize.height
        if let focused, let button = tools.button(after: focused) { focus.mark(button) }
    }

    private func updateTools() {
        let oldHeight = toolsHeight
        renderTools()
        // The second click must still hit the same card. Only delay growth that would push the shelf down.
        if pickingOriginal, toolsHeight > oldHeight, let window = view.window, let screen = window.screen,
           window.frame.minY + panelSize.height > screen.visibleFrame.maxY {
            toolHeight.constant = oldHeight
            let expand = DispatchWorkItem { [weak self] in
                guard let self else { return }
                toolHeight.constant = tools.fittingSize.height
                onSizeChange?()
                updateHoverAfterLayout()
            }
            pendingExpansion = expand
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: expand)
        } else if toolsHeight != oldHeight {
            onSizeChange?()
        }
        updateHoverAfterLayout()
    }

    private func animateArchive() {
        guard let result = tools.resultOrigin, view.window?.isVisible == true, let layer = view.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        view.layoutSubtreeIfNeeded()
        let destination = result.convert(NSPoint(x: 32, y: result.bounds.midY), to: view)
        for case let card as ShelfItemView in collectionView.visibleItems() where card.showsSelection {
            guard let image = card.item?.icon else { continue }
            let icon = CALayer()
            icon.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            icon.bounds.size = CGSize(width: 36, height: 36)
            icon.position = card.view.convert(NSPoint(x: card.view.bounds.midX, y: card.view.bounds.midY), to: view)
            layer.addSublayer(icon)
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.32)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            CATransaction.setCompletionBlock { icon.removeFromSuperlayer() }
            icon.position = destination
            icon.transform = CATransform3DMakeScale(0.45, 0.45, 1)
            icon.opacity = 0
            CATransaction.commit()
        }
    }

    /// The control that looks pointed at. It is found anew instead of being told by each control, so none that was
    /// replaced, hidden or moved away under a resting pointer keeps the look.
    private weak var pointed: (any PointedView)? {
        didSet {
            guard oldValue !== pointed else { return }
            oldValue?.isPointed = false
            pointed?.isPointed = true
        }
    }
    private var updatesHoverLater = false

    private func updateHoverAfterLayout() {
        guard !updatesHoverLater, view.window?.isVisible == true else { return }
        updatesHoverLater = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updatesHoverLater = false
                self.view.layoutSubtreeIfNeeded()
                self.updateHover()
            }
        }
    }

    /// Marks what is under the pointer as such, and nothing else.
    private func updateHover() {
        guard let window = view.window, let superview = view.superview else { return }
        let location = window.convertPoint(fromScreen: pointer())
        defer { pointed = view.hitTest(superview.convert(location, from: nil)) as? any PointedView }
        let point = collectionView.convert(location, from: nil)
        let hovered = strip.interactiveCardArea.contains(point) ? collectionView.indexPathForItem(at: point) : nil
        for indexPath in collectionView.indexPathsForVisibleItems() {
            (collectionView.item(at: indexPath) as? ShelfItemView)?.isHovered = indexPath == hovered
        }
    }

    private func dragOut(_ id: ShelfItem.ID, event: NSEvent) {
        let (ids, scope) = dragTarget(from: id)
        beginDragOut(ids, scope: scope, from: view, event: event)
    }

    /// Both the menu and a drag offer the available cards in selection order.
    private func refreshedInOrder(_ ids: [ShelfItem.ID]) -> [ShelfItem] {
        let byID = shelf.refreshedItems(ids).byID
        return ids.compactMap { byID[$0] }
    }

    private func beginDragOut(_ idsAtDragStart: [ShelfItem.ID], scope: ShelfDragPreview.Scope, from source: NSView, event: NSEvent) {
        let available = refreshedInOrder(idsAtDragStart).filter(\.isAvailable)
        guard let first = available.first else { return }
        beginOperation()
        let cards = collectionView.visibleItems().compactMap { $0 as? ShelfItemView }
        let papers = available.prefix(3).map { item in
            cards.first { $0.item == item }?.paper ?? pocket.sheet(for: item.id)?.paper ?? CardPaper(icon: item.icon)
        }
        let preview = ShelfDragPreview(title: scope.title(count: available.count), detail: first.name.singleLineFilename, papers: papers)
        let draggingItems = available.map { NSDraggingItem(pasteboardWriter: $0.draggingURL) }
        // The setting at the start determines what happens when this drag ends.
        let keeps = keepsItems
        if !keeps { onOffer?(available) }
        beginDrag(draggingItems, carrying: available, preview: preview, from: source, event: event) { [weak self] operation in
            if !operation.isEmpty { self?.finishTakingOut(available, keeping: keeps) }
        }
        onGrab?()
        log.info("Drag out began", available.map(\.logName))
    }

    /// An original can be deleted, cut off or replaced by a save while it is dragged. The destination may then have got
    /// nothing, so it stays on the shelf.
    private func finishTakingOut(_ dragged: [ShelfItem], keeping keeps: Bool) {
        let byID = shelf.refreshedItems(dragged.map(\.id)).byID
        let remaining = dragged.filter { byID[$0.id] != nil }
        func isUnchanged(_ item: ShelfItem) -> Bool { byID[item.id]?.isAvailable == true && byID[item.id]?.identity == item.identity }
        let taken = remaining.filter(isUnchanged)
        let left = remaining.filter { !isUnchanged($0) }
        // Whatever became of an item that stays, its receiver can still be reading it.
        let kept = keeps ? remaining : left
        if !kept.isEmpty { onKeep?(kept) }
        if !keeps, !taken.isEmpty { onTakeOut?(taken.map(\.id)) }
        if !left.isEmpty { failure = ShelfNotice(unconfirmed: left.map(\.name)) }
    }

    private func beginDrag(_ items: [NSDraggingItem], carrying: [ShelfItem] = [], preview: ShelfDragPreview,
                           from sourceView: NSView, event: NSEvent, onEnd: @escaping (NSDragOperation) -> Void) {
        let image = preview.image()
        let point = sourceView.convert(event.locationInWindow, from: nil)
        let grip = ShelfDragPreview.grip(in: image.size)
        let frame = NSRect(origin: NSPoint(x: point.x - grip.x, y: point.y - grip.y), size: image.size)
        for (index, item) in items.enumerated() {
            item.setDraggingFrame(frame, contents: index == 0 ? image : nil)
        }
        let source = ShelfDragSource(announcement: preview.announcement, items: carrying) { [weak self] source, operation in
            if self?.dragSource === source { self?.dragSource = nil }
            self?.log.info("Drag out ended with operation", operation.rawValue)
            onEnd(operation)
        }
        dragSource = source
        startDragging(sourceView, items, event, source)
    }

    /// The menu of one item (F14). A missing original cannot be shown in Finder.
    func menu(for id: ShelfItem.ID) -> NSMenu? {
        let cats = otherCats()
        let items = refreshedInOrder(cats.isEmpty ? [id] : dragTarget(from: id).ids)
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        let reveal = ActionMenuItem(title: "Finder に表示") { [shelf] in
            guard let current = shelf.refreshedItem(id: id), current.isAvailable else { return }
            NSWorkspace.shared.activateFileViewerSelecting([current.url])
        }
        reveal.isEnabled = item.isAvailable
        menu.autoenablesItems = false
        if item.supportsQuickLook {
            let preview = ActionMenuItem(title: "クイックルック") { [weak self] in self?.toggleQuickLook(id) }
            preview.isEnabled = item.canQuickLook
            menu.addItem(preview)
        }
        menu.addItem(reveal)
        if !cats.isEmpty { menu.addItem(makeMoveItem(for: items.filter(\.isAvailable), to: cats)) }
        menu.addItem(ActionMenuItem(title: "シェルフから外す") { [weak self] in self?.onRemove?([id]) })
        menu.addItem(.separator())
        if !isWorkspace { menu.addItem(makeKeepItem()) }
        menu.addItem(makeClearItem())
        return menu
    }

    /// Moves what a drag from the card would take (F37). It is also the way without a pointer.
    private func makeMoveItem(for items: [ShelfItem], to cats: [(name: String, take: ([ShelfItem]) -> Void)]) -> NSMenuItem {
        let title = items.count > 1 ? "選択分\(items.count)件を別の作業場に移す" : "別の作業場に移す"
        let move = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for cat in cats {
            menu.addItem(ActionMenuItem(title: cat.name) { [weak self] in
                self?.dismissNotices()
                cat.take(items)
            })
        }
        move.submenu = menu
        move.isEnabled = !items.isEmpty
        return move
    }

    /// The menu of the shelf outside its items (F14).
    private func makeShelfMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        if !isWorkspace { menu.addItem(makeKeepItem()) }
        for item in workspaceMenuItems() { menu.addItem(item) }
        if isWorkspace { menu.addItem(.separator()) }
        menu.addItem(makeClearItem())
        return menu
    }

    /// The menu of the cat, with what the folded shelf has no buttons for.
    private func makePocketMenu() -> NSMenu {
        let menu = makeShelfMenu()
        menu.insertItem(ActionMenuItem(title: "ペースト") { [weak self] in self?.paste() }, at: 0)
        menu.insertItem(ActionMenuItem(title: "隠す") { [weak self] in self?.onHide?() }, at: 1)
        menu.insertItem(.separator(), at: 2)
        return menu
    }

    private func makeKeepItem() -> NSMenuItem {
        let item = ActionMenuItem(title: Self.keepTitle) { [weak self] in self?.keepsItems.toggle() }
        item.state = keepsItems ? .on : .off
        return item
    }

    private func makeClearItem() -> NSMenuItem {
        let item = ActionMenuItem(title: "シェルフを空にする") { [weak self] in self?.onClear?() }
        item.isEnabled = !shelf.items.isEmpty
        return item
    }

    @objc private func toggleKeep(_ sender: NSButton) {
        keepsItems.toggle()
    }

    @objc private func undo(_ sender: NSButton) {
        onUndo?()
    }

    @objc private func hide(_ sender: NSButton) {
        onHide?()
    }

    // MARK: NSCollectionViewDataSource

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        shelf.items.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let view = collectionView.makeItem(withIdentifier: ShelfItemView.identifier, for: indexPath)
        if let itemView = view as? ShelfItemView {
            let item = shelf.items[indexPath.item]
            itemView.show(item, hint: cardHints[item.id])
            showSelection(in: itemView)
            itemView.onSelect = { [weak self, weak itemView] id, command in
                guard let self else { return }
                focus.remember(id)
                pickingOriginal = itemView?.awaitsOpen == true
                defer { pickingOriginal = false }
                select(id, command: command)
            }
            itemView.onOpen = { [weak self] id in self?.openOriginal(id) }
            itemView.onQuickLook = { [weak self] id in self?.toggleQuickLook(id) }
            itemView.onDragOut = { [weak self] id, event in self?.dragOut(id, event: event) }
            itemView.onMenu = { [weak self] id in self?.menu(for: id) }
            itemView.onRemove = { [weak self] id in self?.onRemove?([id]) }
        }
        return view
    }
}

extension ShelfViewController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === quickLookPanel { quickLookPanel = nil }
    }
}

extension ShelfViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.item(withTitle: Self.keepTitle)?.state = keepsItems ? .on : .off
        for case let item as ActionMenuItem in menu.items { item.update() }
        menu.items.last?.isEnabled = !shelf.items.isEmpty
    }
}

/// Shown on an empty shelf. Clicks go through to the background.
private final class EmptyStateView: NSStackView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The middle of the lower edge, for a success or the undo button. The buttons at the sides are not part of it.
private final class ShelfFooterView: NSView {
    let content = NSStackView()
    /// The width between the buttons on both sides.
    var room: CGFloat = 0 { didSet { if room != oldValue { showText() } } }
    private let message = BackedStack()
    private let label = settingsLabel("", size: 11, weight: .semibold)
    private let symbol = settingsIcon("checkmark.circle.fill", color: .shelfSuccess, size: 11)
    private var text = (full: "", short: "")
    private var undoButton: NSView?
    private var dismissal: Task<Void, Never>?
    var offersUndo = false { didSet { update() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        symbol.unregisterDraggedTypes()
        label.alignment = .center
        message.radius = 10
        message.spacing = 3
        message.addArrangedSubview(symbol)
        message.addArrangedSubview(label)
        message.isHidden = true
        content.addArrangedSubview(message)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        let center = content.centerXAnchor.constraint(equalTo: centerXAnchor)
        center.priority = .defaultLow
        center.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func addUndo(_ button: NSView) {
        undoButton = button
        content.addArrangedSubview(button)
        update()
    }

    /// `short` has two lines, for a shelf without room for `text`.
    func confirm(_ text: String, short: String) {
        dismissal?.cancel()
        self.text = (text, short)
        showText()
        message.isHidden = false
        update()
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func showText() {
        func show(_ text: String, symbol showsSymbol: Bool, padding: CGFloat) {
            label.stringValue = text
            symbol.isHidden = !showsSymbol
            message.edgeInsets = NSEdgeInsets(top: 4, left: padding, bottom: 4, right: padding)
        }
        show(text.full, symbol: true, padding: 9)
        if message.fittingSize.width > room { show(text.short, symbol: false, padding: 4) }
        label.toolTip = text.full
        label.setAccessibilityLabel(text.full)
    }

    func dismiss() {
        dismissal?.cancel()
        message.isHidden = true
        update()
    }

    private func update() {
        undoButton?.isHidden = !offersUndo || !message.isHidden
    }

    /// Clicks beside the button go through to the background.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) as? NSButton }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void
    /// Asked again each time the menu opens.
    private let isAvailable: (() -> Bool)?

    init(title: String, isAvailable: (() -> Bool)? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        self.isAvailable = isAvailable
        super.init(title: title, action: #selector(run(_:)), keyEquivalent: "")
        target = self
        update()
    }

    func update() {
        if let isAvailable { isEnabled = isAvailable() }
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run(_ sender: NSMenuItem) {
        handler()
    }
}

/// For the menus that let AppKit ask.
extension ActionMenuItem: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        update()
        return isEnabled
    }
}
