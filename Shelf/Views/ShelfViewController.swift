import AppKit

final class ShelfViewController: NSViewController, NSCollectionViewDataSource {
    private static let topInset: CGFloat = 12
    private static let noticeInset = ShelfLayout.inset + 8

    /// The hide button and the menu put the cat away as well.
    var onHide: (() -> Void)?
    /// Esc on the open shelf leaves the cat in place.
    var onFold: (() -> Void)?
    /// The cats that items can go to, by their names.
    typealias OtherCat = (name: String, take: (CatTransfer) -> Void)
    var otherCats: () -> [OtherCat] = { [] }
    /// Called with the next (1) or the previous (-1) cat to use (F33).
    var onSwitch: ((Int) -> Void)?
    /// Called after `cover` has changed.
    var onCover: (() -> Void)?
    var workspaceMenuItems: () -> [NSMenuItem] = { [] }
    var onSizeChange: (() -> Void)?
    /// Tells later whether the file was opened. macOS waits for the server of the file, and for the app to start (verification.md §66).
    var openFile: OpeningOriginals.Open = { url, finish in
        let configuration = NSWorkspace.OpenConfiguration()
        // The shelf says what to do about a file that no app opens.
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.open(url, configuration: configuration) { app, _ in
            let isOpen = app != nil
            DispatchQueue.main.async { finish(isOpen) }
        }
    }
    /// Use the browser for the scheme, even if a particular site also has an installed app.
    var openLink: OpeningOriginals.Open = { url, finish in
        let workspace = NSWorkspace.shared
        guard let scheme = url.scheme, let base = URL(string: scheme + ":"),
              let browser = workspace.urlForApplication(toOpen: base) else { return finish(false) }
        workspace.open([url], withApplicationAt: browser, configuration: .init()) { app, _ in
            let isOpen = app != nil
            DispatchQueue.main.async { finish(isOpen) }
        }
    }
    var makeQuickLook: (ShelfItem, NSWindow) -> ShelfQuickLookPanel?
    /// Shows the menu of a card for the keys.
    var popUpMenu: (NSMenu, NSView) -> Void = { menu, card in
        menu.popUp(positioning: nil, at: NSPoint(x: card.bounds.midX, y: card.bounds.midY), in: card)
    }
    /// Where the pointer is on the screen (bottom-left origin).
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    /// The preview of one card. `ShelfOpening.swift` opens it and forgets it once it is closed.
    var quickLookPanel: ShelfQuickLookPanel?

    var toolSettings = ToolSettings() {
        didSet {
            guard isViewLoaded, oldValue.showsScriptedPDFButton != toolSettings.showsScriptedPDFButton,
                  let selection, !selection.body.canGoBack,
                  selection.items.contains(where: { $0.isAvailable && $0.material == .html }) else { return }
            updateTools()
        }
    }

    let cat: Cat
    let dragSession: ShelfDragSession
    private var workbench: Workbench { cat.workbench }
    var selection: ShelfSelection? { workbench.selection }
    var selectedIDs: [ShelfItem.ID] { workbench.selectedIDs }

    isolated deinit { quickLookPanel?.close() }

    private func selectionChanged(from previous: ShelfSelection?) {
        guard isViewLoaded else { return }
        // A removal can change the selection before the list has had its turn to reload.
        if strip.count > shelf.items.count { strip.reload(count: shelf.items.count) }
        updateNotices()
        if previous?.ids != selection?.ids {
            updateFooter()
            for case let cell as ShelfItemView in collectionView.visibleItems() {
                showSelection(in: cell)
            }
        }
        updateTools()
        if case .making = previous?.body, selection?.body.result != nil { animateFile() }
        if case .making(.text) = previous?.body, focus.button === tools.button(for: .cancel),
           focus.button != nil, let copy = tools.button(for: .copyPreview) { focus.mark(copy) }
        if case .making(.text) = selection?.body {
            for case let cell as ShelfItemView in collectionView.visibleItems() where cell.showsSelection {
                cell.scan()
            }
        } else {
            for case let cell as ShelfItemView in collectionView.visibleItems() { cell.stopScan() }
        }
    }

    /// What a drag from the card of `id` takes: the selection in its order, or only a card outside it.
    func dragTarget(from id: ShelfItem.ID) -> (ids: [ShelfItem.ID], scope: ShelfDragPreview.Scope) {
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

    var shelf: Shelf { cat.shelf }
    private let transfers: ResultTransfers
    let opening: OpeningOriginals
    /// Get the board only when the user pastes or copies.
    private let clipboard: () -> any ShelfClipboard
    /// The cat, which has a window of its own. It shows the same items while the shelf is folded.
    let pocket: PocketView
    /// Where the cat is, from the left edge of the shelf. The shelf unfolds from there.
    var pocketX: CGFloat = 0
    let footer = ShelfFooter()
    private(set) lazy var strip = CardStrip(cardSize: shelfLayout.cardSize.size)
    private var cardHints: [ShelfItem.ID: String] = [:]
    var collectionView: NSCollectionView { strip.cards }
    var shelfLayout = ShelfLayout() {
        didSet {
            guard shelfLayout != oldValue, isViewLoaded else { return }
            let card = cat.status.result?.card.flatMap(index)
            let wasInView = card.map(strip.isInView) == true
            tools.keepingScroll {
                strip.resize(to: shelfLayout) {
                    updateFooter()
                    updatePager()
                    renderTools()
                    updateNotices()
                    onSizeChange?()
                    view.layoutSubtreeIfNeeded()
                }
                // The shelf gets the size that the screen has room for only when it opens. The strip keeps its first or
                // last card then, which can push out the one that the result is about.
                if wasInView, let card, !strip.isInView(card) { strip.reveal(at: card) }
                markDuplicate()
            }
        }
    }
    private lazy var pagerHeight = strip.pager.heightAnchor.constraint(equalToConstant: 0)
    private let notices = ShelfNotices()
    private var noticeOverflow: CGFloat = 0
    var panelSize: CGSize {
        var size = shelfLayout.size
        size.height += toolsHeight + pagerHeight.constant + noticeOverflow
        return size
    }
    private let dropView = ShelfDropView()
    /// Both a drop from another app and a move from another cat can land here.
    var dropTargets: [DropTargetView] { [dropView, pocket] }

    func resetDrag() { dropTargets.forEach { $0.resetDrag() } }

    private let emptyState = EmptyStateView()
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

    init(cat: Cat, transfers: ResultTransfers = ResultTransfers(), opening: OpeningOriginals? = nil,
         clipboard: @escaping () -> any ShelfClipboard, dragSession: ShelfDragSession = ShelfDragSession(),
         previewFolders: PreviewFolders = PreviewFolders()) {
        makeQuickLook = { ShelfQuickLookPanel(item: $0, near: $1, folders: previewFolders) }
        self.cat = cat
        self.transfers = transfers
        self.opening = opening ?? OpeningOriginals { [cat] }
        self.dragSession = dragSession
        self.clipboard = clipboard
        pocket = PocketView(coat: cat.coat)
        super.init(nibName: nil, bundle: nil)
        workbench.previewFolders = previewFolders
        workbench.onChange = { [weak self] in self?.selectionChanged(from: $0) }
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
        let glass = NSGlassEffectView()
        glass.cornerRadius = 28
        background.embed(glass)

        pocket.onUndo = { [weak cat] in cat?.undoRemoval() }
        pocket.onHide = { [weak self] in self?.onHide?() }
        pocket.papers.onDragOut = { [weak self] event in
            guard let self else { return }
            takeOut(shelf.items.map(\.id), scope: .all, from: pocket, event: event)
        }
        pocket.menu = makePocketMenu()

        dropView.onCatDropChanged = { [weak pocket] in pocket?.shelfDrop = $0 }
        dropView.onPaste = { [weak self] in self?.paste() }
        dropView.onSelectAll = { [weak self] in self?.toggleAll() }
        dropView.onOpen = { [weak self] in self?.openWithKeys() }

        collectionView.dataSource = self
        strip.onBackgroundPress = { [weak self] in self?.takeKeyboard() }
        strip.onScroll = { [weak self] in
            self?.clearOffscreenMark()
            self?.updateHover()
        }
        let pager = strip.pager

        tools.onAction = { [weak self] in self?.perform($0) }
        tools.pdfMenu = { [weak self] in self?.pdfMenu(for: $0) }
        tools.onDragResult = { [weak self] result, preview, event in
            guard let self else { return }
            beginOperation()
            let offer = cat.offer(result, via: transfers)
            let item = NSDraggingItem(pasteboardWriter: offer.provider)
            let local: ShelfDragSource.LocalDrop? = result.type == .pdf ? (cat, .pdf(result)) : nil
            dragSession.begin([item], carrying: local, preview: preview, from: view, event: event, onEnd: offer.end)
        }

        footer.onHide = { [weak self] in self?.onHide?() }
        footer.onPaste = { [weak self] in self?.paste() }
        footer.onKeep = { [weak cat] in cat?.keepsItems.toggle() }
        footer.onUndo = { [weak cat] in cat?.undoRemoval() }
        footer.onSelectAll = { [weak self] in self?.toggleAll() }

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

        for subview in [dropView, footer] {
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
            pager.bottomAnchor.constraint(equalTo: dropView.bottomAnchor, constant: -ShelfFooter.height),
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

        if !shelf.items.isEmpty {
            renderTools()
            // Before the panel exists the view itself must leave room for the tools. The first layout
            // already places the cards and any duplicate badge in the clip view's coordinates.
            background.setFrameSize(panelSize)
        }
        reload()
        // The result can be older than the view, whose cards nobody has scrolled yet.
        if let card = cat.status.result?.card {
            reveal(card)
            markDuplicate()
        }
    }

    /// Something over the cards until the next operation. They stay as they are under it.
    var cover: DropTargetView? {
        didSet {
            guard cover !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let cover {
                endInteraction()
                // An external drop can close the box. A move must land on a visible cat.
                cover.onDrop = dropView.onDrop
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
        footer.layer?.opacity = Float(max(0, (openness - 0.4) / 0.6))
        CATransaction.commit()
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover()
        shelf.refreshFiles()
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
        view.redrawAll()
        pocket.redrawAll()
    }

    /// Closing can reverse before AppKit orders the window out. End the interaction as soon as the shelf folds.
    func prepareToFold() {
        endInteraction()
        beginOperation()
    }

    /// Another cat takes the place of this one, which is not an operation on it. A success goes on beside the shelf.
    func prepareToLeave() {
        endInteraction()
        cover = nil
        cat.failure = nil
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
        cat.dismissTransferFailures(keepingResult: true)
    }

    func paste() {
        cover = nil
        let front = NSWorkspace.shared.frontmostApplication
        let hadKeyboard = view.window?.isKeyWindow == true
        let panel = view.window as? ShelfPanel
        panel?.canTakeKeyboard = hadKeyboard
        cat.paste(from: clipboard())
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

    /// Render a change from the cat, including actions started outside this window.
    func update(_ change: Cat.Change) {
        guard isViewLoaded else { return }
        switch change {
        case .items: reload()
        case .rewritten:
            updateVisibleCards(previousHints: cardHints)
            pocket.show(cat.status)
        case .reception, .name, .notices: updateNotices()
        case .keeping, .withdrawn, .expired:
            pocket.show(cat.status)
            updateFooter()
        case .result(let result):
            pocket.show(cat.status)
            updateFooter()
            if let card = result?.card { reveal(card) }
            markDuplicate()
        case .removed, .restored:
            // The menu bar can do this while something is over the cards.
            cover = nil
            pocket.show(cat.status)
            updateFooter()
        case .handedOut: break
        }
    }

    private func updateNotices() {
        guard isViewLoaded else { return }
        let status = cat.status
        notices.show(reception: status.reception, isReceiving: status.pending > 0,
                     notices: status.notices, width: shelfLayout.size.width - Self.noticeInset * 2)
        dropView.showsHint = status.isUnused
        emptyState.isHidden = !status.isUnused
        pocket.show(status)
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

    private func updateFooter() {
        let ids = workbench.availableIDs
        footer.show(cat.status, allSelected: Set(selectedIDs).isSuperset(of: ids), layout: shelfLayout)
    }

    private func toggleAll() {
        guard !workbench.availableIDs.isEmpty else { return }
        dismissNotices()
        workbench.toggleAll()
    }

    func reload() {
        let previousHints = cardHints
        cardHints = ShelfItemView.duplicateHints(for: shelf.items)
        let shrinking = shelf.items.count < strip.count
        // Resizing the panel can request cells at the old indices before the next layout pass.
        if shrinking { strip.reload(count: shelf.items.count) }
        if tools.arrangedSubviews.isEmpty != shelf.items.isEmpty { updateTools() }
        if let quickLookPanel, !shelf.items.contains(quickLookPanel.item) {
            quickLookPanel.close()
        }
        let oldPagerHeight = pagerHeight.constant
        updatePager()
        updateNotices()
        updateFooter()
        if oldPagerHeight != pagerHeight.constant { onSizeChange?() }
        view.layoutSubtreeIfNeeded()
        if strip.count != shelf.items.count {
            strip.reload(count: shelf.items.count)
        } else if !shrinking {
            updateVisibleCards(previousHints: previousHints)
            // A Quick Look button can appear under a stationary pointer when a file becomes available again.
            updateHover()
        }
        markDuplicate()
        settleFocus()
    }

    /// A check can finish after a press. Reloading the collection would cancel the drag or double click.
    private func updateVisibleCards(previousHints: [ShelfItem.ID: String]) {
        for path in collectionView.indexPathsForVisibleItems() {
            guard let card = collectionView.item(at: path) as? ShelfItemView else { continue }
            let item = shelf.items[path.item]
            if card.item?.looksLike(item) != true || previousHints[item.id] != cardHints[item.id] {
                card.show(item, hint: cardHints[item.id])
            }
            showSelection(in: card)
        }
    }

    private func index(of id: ShelfItem.ID) -> Int? { shelf.items.firstIndex { $0.id == id } }

    private func markDuplicate() {
        strip.markDuplicate(at: cat.status.result.flatMap { $0.isDuplicate ? $0.card : nil }.flatMap(index))
    }

    private func reveal(_ id: ShelfItem.ID) {
        if let index = index(of: id) { strip.reveal(at: index) }
    }

    /// Picks the card or leaves it out again (F15). A click with ⌘ leaves the keyboard to the other app.
    func select(_ id: ShelfItem.ID, command: Bool) {
        guard shelf.items.contains(where: { $0.id == id }) else { return }
        dismissNotices()
        let earlier = selectedIDs
        workbench.toggle(id)
        lastPick = (id, earlier, selectedIDs)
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
    var lastPick: (id: ShelfItem.ID, from: [ShelfItem.ID], to: [ShelfItem.ID])?

    /// Whatever is over the cards and what is told about the last operation end where the next one starts.
    func beginOperation() {
        cover = nil
        cat.beginOperation()
    }

    /// The next step on the selection also answers the transfers that failed.
    func dismissNotices() {
        beginOperation()
        cat.dismissTransferFailures()
    }

    func perform(_ action: ToolPane.Action) {
        if action == .scriptedPDF && !toolSettings.showsScriptedPDFButton { return }
        switch action {
        case .toggleContents, .copyPreview, .format: beginOperation()
        case .tool, .scriptedPDF, .html, .cancel, .clearSelection: dismissNotices()
        }
        switch action {
        case .tool(let form): workbench.make(form)
        case .scriptedPDF: workbench.make(.pdf, runsScripts: true)
        case .format(let format): workbench.show(format)
        case .html: workbench.makeHTML(filename: toolSettings.htmlFilename)
        case .copyPreview:
            if workbench.copyText(to: clipboard()) { cat.confirm(.copied) }
        case .cancel: workbench.cancel()
        case .toggleContents: workbench.toggleContents()
        case .clearSelection: workbench.clear()
        }
    }

    /// A result can stay on screen while the last other cat goes to sleep.
    func updatePDFHelp() {
        guard case .pdf = selection?.body, let origin = tools.resultOrigin else { return }
        let help = otherCats().isEmpty ? nil : "別の猫にドラッグすると、PDF をその猫に追加できます"
        guard origin.toolTip != help else { return }
        origin.toolTip = help
        origin.setAccessibilityHelp(help)
    }

    private func renderTools() {
        let focused = focus.button.flatMap(tools.action)
        pendingExpansion = nil
        tools.show(selection, hasCards: !shelf.items.isEmpty, layout: shelfLayout,
                   showsScriptedPDFButton: toolSettings.showsScriptedPDFButton)
        updatePDFHelp()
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
            pendingExpansion = cat.clock.after(NSEvent.doubleClickInterval) { [weak self] in
                guard let self else { return }
                toolHeight.constant = tools.fittingSize.height
                onSizeChange?()
                updateHoverAfterLayout()
            }
        } else if toolsHeight != oldHeight {
            onSizeChange?()
        }
        updateHoverAfterLayout()
    }

    func copyName(_ id: ShelfItem.ID) {
        beginOperation()
        if workbench.copyName(id, to: clipboard(), settings: toolSettings) {
            cat.confirm(.copied)
        } else {
            cat.failure = ShelfNotice(source: "ファイル名", message: "コピーできませんでした")
        }
    }

    private func animateFile() {
        guard let result = tools.resultOrigin, view.window?.isVisible == true, let layer = view.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        view.layoutSubtreeIfNeeded()
        let destination = result.convert(NSPoint(x: 32, y: result.bounds.midY), to: view)
        for case let card as ShelfItemView in collectionView.visibleItems() where card.showsSelection {
            guard let item = card.item else { continue }
            let image = item.icon
            let page = tools.pageStrip?.position(for: item.id, in: view)
            if tools.pageStrip != nil && page == nil { continue }
            let icon = CALayer()
            icon.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            icon.bounds.size = CGSize(width: 36, height: 36)
            icon.position = card.view.convert(NSPoint(x: card.view.bounds.midX, y: card.view.bounds.midY), to: view)
            layer.addSublayer(icon)
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.32)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            CATransaction.setCompletionBlock { icon.removeFromSuperlayer() }
            icon.position = page ?? destination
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
        let pointer = pointer()
        let location = window.convertPoint(fromScreen: pointer)
        // The cat is in front of the shelf.
        let onCat = pocket.updateHover(at: pointer)
        defer { pointed = (onCat ?? view.hitTest(superview.convert(location, from: nil))) as? any PointedView }
        let point = collectionView.convert(location, from: nil)
        let hovered = strip.interactiveCardArea.contains(point) ? collectionView.indexPathForItem(at: point) : nil
        for indexPath in collectionView.indexPathsForVisibleItems() {
            (collectionView.item(at: indexPath) as? ShelfItemView)?.isHovered = indexPath == hovered
        }
    }

    private func dragOut(_ id: ShelfItem.ID, event: NSEvent) {
        let (ids, scope) = dragTarget(from: id)
        takeOut(ids, scope: scope, from: view, event: event)
    }

    private func takeOut(_ ids: [ShelfItem.ID], scope: ShelfDragPreview.Scope, from source: NSView, event: NSEvent) {
        dragSession.takeOut(ids, of: cat, scope: scope, from: source, event: event) { item in
            // Looking at the files can have replaced the cards.
            let cards = collectionView.visibleItems().lazy.compactMap { $0 as? ShelfItemView }
            return cards.first { $0.item == item }?.paper ?? pocket.sheet(for: item.id)?.paper
        }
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
            itemView.onOpen = { [weak self] id in self?.openAfterDoubleClick(id) }
            itemView.onQuickLook = { [weak self] id in self?.toggleQuickLook(id) }
            itemView.onDragOut = { [weak self] id, event in self?.dragOut(id, event: event) }
            itemView.onMenu = { [weak self] id in self?.menu(for: id) }
            itemView.onRemove = { [weak cat] id in cat?.remove([id]) }
        }
        return view
    }
}

/// Shown on an empty shelf. Clicks go through to the background.
private final class EmptyStateView: NSStackView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
