import AppKit

extension Shelf.AppendResult {
    func confirmation(done: String) -> (text: String, short: String)? {
        if addedCount > 0 { return ("\(addedCount)件\(done)しました", "\(addedCount)件\n\(done)") }
        return firstDuplicateID == nil ? nil : ("追加済み", "追加済み")
    }
}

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

    /// Called when the hide button is clicked, or when Esc has nothing else to close.
    var onHide: (() -> Void)?
    /// Called when the cat is clicked.
    var onPocketPress: (() -> Void)?
    /// Called when a drop arrives, before it is read.
    var onDrop: (() -> Void)?
    /// Called after a successful drop, including the start of a File Promise.
    var onAcceptedDrop: (() -> Void)?
    /// The cats that items can go to, by their names.
    var otherCats: () -> [(name: String, take: ([ShelfItem]) -> Void)] = { [] }
    /// Called when a drag of items has begun.
    var onGrab: (() -> Void)?
    /// Called with the next (1) or the previous (-1) cat to use (F33).
    var onSwitch: ((Int) -> Void)?
    /// The full announcement and the short text for a small cat.
    var onConfirm: ((String, String) -> Void)?
    /// Called after `cover` has changed.
    var onCover: (() -> Void)?
    /// What the menus have for a workspace.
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
    var makeQuickLook: (ShelfItem, NSWindow) -> ShelfQuickLookPanel? = { ShelfQuickLookPanel(item: $0, near: $1) }
    /// Shows the menu of a card for the keys.
    var popUpMenu: (NSMenu, NSView) -> Void = { menu, card in
        menu.popUp(positioning: nil, at: NSPoint(x: card.bounds.midX, y: card.bounds.midY), in: card)
    }
    /// Where the pointer is on the screen (bottom-left origin).
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    private(set) var quickLookPanel: ShelfQuickLookPanel?

    var toolSettings = ToolSettings() {
        didSet {
            guard isViewLoaded, let selection, toolSettings != oldValue else { return }
            switch selection.body {
            case .idle, .failed: updateTools()
            case .text, .html, .markdown, .zip, .creatingZIP: break
            }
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
            updateToolbar()
            for case let cell as ShelfItemView in collectionView.visibleItems() {
                showSelection(in: cell)
            }
        }
        updateTools()
        if case .creatingZIP = previous?.body, case .zip = selection?.body { animateArchive() }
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

    var shelf: Shelf { cat.shelf }
    private let transfers: ResultTransfers
    private let opening: OpeningOriginals
    /// Get the board only when the user pastes or copies.
    private let clipboard: () -> any ShelfClipboard
    /// The cat, which has a window of its own. It shows the same items while the shelf is folded.
    let pocket: PocketView
    /// Where the cat is, from the left edge of the shelf. The shelf unfolds from there.
    var pocketX: CGFloat = 0
    private lazy var footer = ShelfFooterView(clock: cat.clock)
    // Hiding keeps the items, so the button does not look like closing for good.
    private(set) lazy var hideButton = ShelfButton("", symbol: "minus", radius: 15, target: self, action: #selector(hide(_:)))
    private(set) lazy var undoButton = ShelfButton("", symbol: "arrow.uturn.backward", radius: 16,
                                                   target: self, action: #selector(undo(_:)))
    private var foreground: [NSView] = []
    private(set) lazy var strip = CardStrip(cardSize: shelfLayout.cardSize.size, clock: cat.clock)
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

    init(cat: Cat, transfers: ResultTransfers = ResultTransfers(), opening: OpeningOriginals? = nil,
         clipboard: @escaping () -> any ShelfClipboard, dragSession: ShelfDragSession = ShelfDragSession()) {
        self.cat = cat
        self.transfers = transfers
        self.opening = opening ?? OpeningOriginals { [cat] }
        self.dragSession = dragSession
        self.clipboard = clipboard
        pocket = PocketView(coat: cat.coat, clock: cat.clock)
        super.init(nibName: nil, bundle: nil)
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

        for target in dropTargets {
            target.onDrop = { [weak self] in self?.receive($0) ?? false }
        }
        pocket.onPress = { [weak self] in self?.onPocketPress?() }
        pocket.onUndo = { [weak cat] in cat?.undoRemoval() }
        pocket.onHide = { [weak self] in self?.onHide?() }
        pocket.papers.onDragOut = { [weak self] event in
            guard let self else { return }
            beginDragOut(shelf.items.map(\.id), scope: .all, from: pocket, event: event)
        }
        pocket.menu = makePocketMenu()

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
        tools.onDragResult = { [weak self] result, preview, event in
            guard let self else { return }
            beginOperation()
            let offer = cat.offer(result, via: transfers)
            let item = NSDraggingItem(pasteboardWriter: offer.provider)
            dragSession.begin([item], preview: preview, from: view, event: event, onEnd: offer.end)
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

        if selection != nil { renderTools() }
        reload()
    }

    /// Takes a drop on the shelf or on a picture of its cat.
    private func receive(_ pasteboard: NSPasteboard) -> Bool {
        onDrop?()
        beginOperation()
        let accepted = cat.receive(pasteboard) { [weak self] result, done in
            self?.confirm(result, done: done)
        }
        if accepted { onAcceptedDrop?() }
        return accepted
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
        cat.dismissTransferFailures(keepingResult: true)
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
        if let result = cat.paste(from: clipboard()) { confirm(result, done: "追加") }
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
        case .rewritten(let items):
            // Making the cards anew would end a press on one of them. After another change they already are.
            for id in items.map(\.id) {
                guard let index = shelf.items.firstIndex(where: { $0.id == id }),
                      let card = collectionView.item(at: IndexPath(item: index, section: 0)) as? ShelfItemView,
                      card.item?.looksLike(shelf.items[index]) != true else { continue }
                card.show(shelf.items[index], hint: cardHints[id])
            }
            pocket.show(cat.status)
        case .reception, .name, .notices: updateNotices()
        case .keeping, .removed, .expired:
            if case .removed = change { beginOperation() }
            pocket.show(cat.status)
            updateToolbar()
        case .restored(let count, let index): confirmUndo(count: count, at: index)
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

    private func updateToolbar() {
        pasteButton.imagePosition = shelfLayout.narrowTools ? .imageOnly : .imageLeading
        // The menu and the pin on the bell work even where the button will not fit.
        keepButton.isHidden = shelfLayout.compactTools || cat.isWorkspace
        footerStartsAtKeep.isActive = !keepButton.isHidden
        let keepsItems = cat.keepsItems
        keepButton.isOn = keepsItems
        keepButton.image = NSImage(systemSymbolName: keepsItems ? "pin.fill" : "pin", accessibilityDescription: nil)
        keepButton.toolTip = keepsItems ? "渡しても残す：オン（渡した項目はシェルフに残ります）" : "渡しても残す：オフ（渡した項目は外れます）"
        let ids = workbench.availableIDs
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

    @objc private func toggleSelectAll(_ sender: NSButton) { toggleAll() }

    private func toggleAll() {
        guard !workbench.availableIDs.isEmpty else { return }
        dismissNotices()
        workbench.toggleAll()
    }

    private func updateUndoButton() {
        let undoCount = cat.undoCount
        footer.offersUndo = undoCount > 0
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
        updateNotices()
        updateToolbar()
        if oldPagerHeight != pagerHeight.constant { onSizeChange?() }
        view.layoutSubtreeIfNeeded()
        if !shrinking { strip.reload(count: shelf.items.count) }
        settleFocus()
    }

    func confirm(_ result: Shelf.AppendResult, done: String) {
        guard let message = result.confirmation(done: done) else { return }
        if result.addedCount > 0 {
            confirm(message.text, short: message.short)
        } else if let id = result.firstDuplicateID, let index = shelf.items.firstIndex(where: { $0.id == id }) {
            footer.dismiss()
            strip.revealDuplicate(at: index)
            pocket.confirm(message.text)
            onConfirm?(message.text, message.short)
        }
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
        onConfirm?(text, short)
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
    private var lastPick: (id: ShelfItem.ID, from: [ShelfItem.ID], to: [ShelfItem.ID])?

    /// The second click of a double click. The first one has picked the card or left it out, which was not meant.
    private func openAfterDoubleClick(_ id: ShelfItem.ID) {
        if let lastPick, lastPick.id == id, lastPick.to == selectedIDs {
            workbench.select(lastPick.from)
        }
        lastPick = nil
        openOriginal(id)
    }

    /// Opens the original of a card with its app (F28). Files that Okineko made or received are left alone.
    func openOriginal(_ id: ShelfItem.ID) {
        guard let original = shelf.items.first(where: { $0.id == id })?.original else { return }
        // Another request would open it twice.
        guard !opening.contains(original) else { return opening.showWait(for: original, on: cat) }
        let ids = selectedIDs
        guard case .file(let reference) = shelf.refreshedItem(id: id), reference.isAvailable, reference.identity != nil,
              selectedIDs == ids else { return }
        beginOperation()
        opening.open(reference, with: openFile, clock: cat.clock) { [weak self] in
            guard let self else { return }
            // The preview would float above the window that the app opens.
            if let quickLookPanel, quickLookPanel.item.id == id { quickLookPanel.close() }
            // An app that is in front already does not take the keys back by itself (verification.md §60).
            (view.window as? ShelfPanel)?.releaseKeyboard()
        }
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
                cat.failure = ShelfNotice(failedToPreview: item.name)
                return
            }
            panel.delegate = self
            panel.onOpen = { [weak self] in self?.openOriginal($0) }
            quickLookPanel = panel
        }
        takeKeyboard()
    }

    /// What the shelf shows about the last operation ends where the next one starts. Arriving files are not one.
    func beginOperation() {
        cover = nil
        footer.dismiss()
        pocket.dismiss()
        strip.dismissDuplicate()
        cat.failure = nil
    }

    /// The next step on the selection also answers the transfers that failed.
    private func dismissNotices() {
        beginOperation()
        cat.dismissTransferFailures()
    }

    func perform(_ action: ToolPane.Action) {
        switch action {
        case .toggleContents, .copyPreview: beginOperation()
        case .tool, .cancel, .clearSelection: dismissNotices()
        }
        switch action {
        case .tool(.text): workbench.previewText()
        case .tool(.html): workbench.makeHTML(filename: toolSettings.htmlFilename)
        case .tool(.markdown): workbench.previewMarkdown()
        case .tool(.zip): workbench.makeZIP()
        case .tool(.copyLink), .tool(.copyName):
            if workbench.copySelection(to: clipboard(), settings: toolSettings) { confirmCopy() }
        case .copyPreview:
            if workbench.copyPreview(to: clipboard()) { confirmCopy() }
        case .cancel: workbench.cancel()
        case .toggleContents: workbench.toggleContents()
        case .clearSelection: workbench.clear()
        }
    }

    private func confirmCopy() { confirm("コピーしました", short: "コピー\n完了") }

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
        beginDragOut(ids, scope: scope, from: view, event: event)
    }

    private func beginDragOut(_ ids: [ShelfItem.ID], scope: ShelfDragPreview.Scope, from source: NSView, event: NSEvent) {
        guard let handover = Handover(ids, from: cat) else { return }
        beginOperation()
        let cards = collectionView.visibleItems().compactMap { $0 as? ShelfItemView }
        dragSession.begin(handover, scope: scope, from: source, event: event) { item in
            cards.first { $0.item == item }?.paper ?? pocket.sheet(for: item.id)?.paper
        }
        onGrab?()
    }

    /// The menu of one item (F14). A missing original cannot be shown in Finder.
    func menu(for id: ShelfItem.ID) -> NSMenu? {
        let cats = otherCats()
        let items = shelf.refreshedInOrder(cats.isEmpty ? [id] : dragTarget(from: id).ids)
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        let reveal = ActionMenuItem(title: "Finder に表示") { [shelf] in
            guard let current = shelf.refreshedItem(id: id), current.isAvailable else { return }
            NSWorkspace.shared.activateFileViewerSelecting([current.url])
        }
        reveal.isEnabled = item.isAvailable
        menu.autoenablesItems = false
        if item.original != nil {
            let open = ActionMenuItem(title: "開く") { [weak self] in self?.openOriginal(id) }
            open.isEnabled = item.isAvailable && item.identity != nil
            menu.addItem(open)
        }
        if item.supportsQuickLook {
            let preview = ActionMenuItem(title: "クイックルック") { [weak self] in self?.toggleQuickLook(id) }
            preview.isEnabled = item.canQuickLook
            menu.addItem(preview)
        }
        menu.addItem(reveal)
        if !cats.isEmpty { menu.addItem(makeMoveItem(for: items.filter(\.isAvailable), to: cats)) }
        menu.addItem(ActionMenuItem(title: "シェルフから外す") { [weak cat] in cat?.remove([id]) })
        menu.addItem(.separator())
        if !cat.isWorkspace { menu.addItem(makeKeepItem()) }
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
        if !cat.isWorkspace { menu.addItem(makeKeepItem()) }
        for item in workspaceMenuItems() { menu.addItem(item) }
        if cat.isWorkspace { menu.addItem(.separator()) }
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
        let item = ActionMenuItem(title: Self.keepTitle) { [weak self] in self?.cat.keepsItems.toggle() }
        item.state = cat.keepsItems ? .on : .off
        return item
    }

    private func makeClearItem() -> NSMenuItem {
        let item = ActionMenuItem(title: "シェルフを空にする") { [weak cat] in cat?.clear() }
        item.isEnabled = !shelf.items.isEmpty
        return item
    }

    @objc private func toggleKeep(_ sender: NSButton) {
        cat.keepsItems.toggle()
    }

    @objc private func undo(_ sender: NSButton) {
        cat.undoRemoval()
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
            itemView.onOpen = { [weak self] id in self?.openAfterDoubleClick(id) }
            itemView.onQuickLook = { [weak self] id in self?.toggleQuickLook(id) }
            itemView.onDragOut = { [weak self] id, event in self?.dragOut(id, event: event) }
            itemView.onMenu = { [weak self] id in self?.menu(for: id) }
            itemView.onRemove = { [weak cat] id in cat?.remove([id]) }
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
        menu.item(withTitle: Self.keepTitle)?.state = cat.keepsItems ? .on : .off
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
    private let clock: MainClock
    private var dismissal: DispatchWorkItem?
    var offersUndo = false { didSet { update() } }

    init(clock: MainClock) {
        self.clock = clock
        super.init(frame: .zero)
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
        dismissal = clock.after(MainClock.confirmation) { [weak self] in self?.dismiss() }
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
