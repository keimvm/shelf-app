import AppKit
import Carbon.HIToolbox
import os
import UniformTypeIdentifiers

final class ShelfViewController: NSViewController, NSCollectionViewDataSource {
    static let handleHeight: CGFloat = 55
    private static let toolbarInset: CGFloat = 17

    /// Called when the hide button is clicked.
    var onHide: (() -> Void)?
    var onTakeOut: (([ShelfItem.ID]) -> Void)?
    var onRemove: (([ShelfItem.ID]) -> Void)?
    /// Called when the user empties the shelf through a menu (F14).
    var onClear: (() -> Void)?
    var onSizeChange: (() -> Void)?
    var startDragging: (NSView, [NSDraggingItem], NSEvent, ShelfDragSource) -> Void = { view, items, event, source in
        view.beginDraggingSession(with: items, event: event, source: source)
    }
    var openFile: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    private(set) var quickLookPanel: ShelfQuickLookPanel?

    var makeArchive: @Sendable ([ShelfItem]) throws -> ZIPArchive = ZIPArchive.make

    private struct Selection {
        enum Body {
            case idle, text(String), markdown(MarkdownPreview)
            case creatingZIP(Task<Void, Never>), zip(ZIPArchive, showsContents: Bool = false)
            case html(FileResult)
            case failed(String, item: String? = nil)
        }

        let ids: [ShelfItem.ID]
        let items: [ShelfItem]
        let availableCount: Int
        let input: ToolInput?
        var body: Body = .idle
        var showsOrder = false

        init?(_ ids: [ShelfItem.ID], in source: [ShelfItem], showsOrder: Bool) {
            let byID = source.byID
            items = ids.compactMap { byID[$0] }
            guard let first = items.first else { return nil }
            self.ids = items.map(\.id)
            availableCount = items.count(where: \.isAvailable)
            if items.count > 1 {
                input = .multiple
                self.showsOrder = showsOrder
            } else {
                input = first.toolInput
                if case .generated(_, .text) = first, !first.isAvailable { body = .failed("本文を読み込めません") }
            }
        }
    }

    var toolSettings = ToolSettings() {
        didSet {
            guard let selection, toolSettings != oldValue else { return }
            switch selection.body {
            case .idle, .failed: updateTools()
            case .text, .html, .markdown, .zip, .creatingZIP: break
            }
        }
    }

    private var selection: Selection? {
        willSet { zipTask?.cancel() }
        didSet {
            showPasteError(nil)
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

    private func showSelection(in cell: ShelfItemView) {
        guard let item = cell.item else { return }
        let index = selectedIDs.firstIndex(of: item.id)
        cell.selectionNumber = index.map { $0 + 1 }
        let scope: ShelfDragPreview.Scope
        let count: Int
        if let selection, index != nil, selection.ids.count > 1 {
            scope = .selection
            count = selection.availableCount
        } else {
            scope = .single
            count = item.isAvailable ? 1 : 0
        }
        cell.view.setAccessibilityHelp(count == 0 ? "ドラッグできません" : "ドラッグで\(scope.title(count: count))")
    }

    private let shelf: Shelf
    private let reader: InboundReader
    private let transfers: ResultTransfers
    private let suppliedClipboard: (any ShelfClipboard)?
    private var clipboard: any ShelfClipboard { suppliedClipboard ?? NSPasteboard.general }
    private let log = Logger(subsystem: "dev.keimvm.Shelf", category: "shelf")
    private let handle = ShelfHandleView()
    private var foreground: [NSView] = []
    private lazy var strip = CardStrip(cardSize: shelfLayout.cardSize.size)
    private var cardHints: [ShelfItem.ID: String] = [:]
    private var collectionView: NSCollectionView { strip.cards }
    var shelfLayout = ShelfLayout() {
        didSet {
            guard shelfLayout != oldValue, isViewLoaded else { return }
            let orderOrigin = orderList?.documentVisibleRect.origin
            let previewOrigin = previewScroll?.documentVisibleRect.origin
            strip.resize(to: shelfLayout) {
                updateToolbar()
                updatePager()
                renderTools()
                onSizeChange?()
                view.layoutSubtreeIfNeeded()
            }
            if let orderOrigin { orderList?.documentView?.scroll(orderOrigin) }
            if let previewOrigin { previewScroll?.documentView?.scroll(previewOrigin) }
        }
    }
    // Four small cards can leave less room for tools than three large ones.
    private var wideTools: Bool { shelfLayout.size.width >= ShelfController.size.width }
    private var compactTools: Bool { shelfLayout.size.width < 520 }
    private var toolWidth: CGFloat { shelfLayout.size.width - (wideTools ? 340 : 36) }
    private var narrow: Bool { toolWidth < 280 }
    private lazy var pagerHeight = strip.pager.heightAnchor.constraint(equalToConstant: 0)
    private var statusOverflow: CGFloat = 0
    var panelSize: CGSize {
        var size = shelfLayout.size
        size.height += toolsHeight + pagerHeight.constant + statusOverflow
        return size
    }
    private let dropView = ShelfDropView()
    private let emptyState = NSStackView()
    private let promiseStatus = NSTextField(labelWithString: "")
    private lazy var collapsedStatus = promiseStatus.heightAnchor.constraint(equalToConstant: 0)
    private let pasteStatus = NSTextField(labelWithString: "")
    private lazy var collapsedPasteStatus = pasteStatus.heightAnchor.constraint(equalToConstant: 0)
    private lazy var pasteButton = ShelfButton("ペースト", symbol: "list.clipboard", radius: 16,
                                               target: self, action: #selector(pasteItem(_:)))
    private let dragAllGrip = settingsIcon("circle.grid.3x3.fill", color: .labelColor, size: 11)
    private let dragAll = ShelfDragOriginView()
    private let dragAllCount = NSTextField(labelWithString: "")
    private let dragAllClick = settingsLabel("", size: 10, color: .secondaryLabelColor)
    private let tools = NSStackView()
    private weak var orderList: SelectionList?
    private weak var previewScroll: NSScrollView?
    private weak var fileResult: ShelfDragOriginView?
    var toolsHeight: CGFloat { tools.fittingSize.height }
    /// The drag in progress, kept alive until it ends.
    private var dragSource: ShelfDragSource?

    init(
        shelf: Shelf, reader: InboundReader, transfers: ResultTransfers = ResultTransfers(),
        clipboard: (any ShelfClipboard)? = nil
    ) {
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
        background.layer?.cornerRadius = 30
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 30
            background.embed(glass)
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            background.embed(material)
        }

        dropView.onDrop = { [weak self, reader, shelf, log] pasteboard in
            reader.read(pasteboard) { [weak self] items in
                log.info("Received \(items.count) item(s): \(items.map(\.kindDescription).joined(separator: ","), privacy: .public)")
                let result = shelf.append(items)
                self?.confirm(result)
            }
        }

        collectionView.dataSource = self
        strip.onScroll = { [weak self] in self?.updateHover() }
        let pager = strip.pager

        tools.orientation = .vertical
        tools.alignment = .centerX
        tools.spacing = 12
        tools.setHuggingPriority(.required, for: .vertical)

        // Hiding keeps the items, so the button does not look like closing for good.
        let hideButton = FirstMouseButton(
            image: NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "隠す")!,
            target: self,
            action: #selector(hide(_:))
        )
        hideButton.isBordered = false
        hideButton.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        hideButton.contentTintColor = .labelColor
        hideButton.toolTip = "隠す（項目は残ります）"

        pasteButton.toolTip = "テキストか Web リンクを1件追加"

        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 6
        let tray = settingsIcon("tray.and.arrow.down", color: .controlAccentColor, size: 34)
        tray.unregisterDraggedTypes()
        emptyState.addArrangedSubview(tray)
        let hint = settingsLabel("ここにドロップ", size: 15, weight: .semibold)
        hint.alignment = .center
        emptyState.addArrangedSubview(hint)
        emptyState.addArrangedSubview(settingsLabel("ファイル、テキスト、Web リンク", size: 12, color: .secondaryLabelColor))

        promiseStatus.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        promiseStatus.textColor = .secondaryLabelColor
        promiseStatus.alignment = .center
        promiseStatus.setAccessibilityElement(true)
        promiseStatus.setAccessibilityLabel("ファイルの受信状況")

        pasteStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        pasteStatus.alignment = .center
        pasteStatus.setAccessibilityElement(true)
        pasteStatus.setAccessibilityLabel("ペーストの結果")

        dragAllGrip.unregisterDraggedTypes()
        dragAll.drawsPlate = true
        dragAllCount.setAccessibilityElement(false)
        dragAllClick.setAccessibilityElement(false)
        dragAll.setAccessibilityElement(true)
        dragAll.setAccessibilityRole(.button)
        dragAll.onDragOut = { [weak self] event in
            guard let self else { return }
            beginDragOut(shelf.items.map(\.id), scope: .all, event: event)
        }
        let title = NSStackView.row([dragAllCount, dragAllGrip], spacing: 3)
        dragAll.embed(NSStackView.column([title, dragAllClick], spacing: 0, alignment: .centerX), horizontal: 6, vertical: 5)

        foreground = [dropView, handle, hideButton, pasteButton, dragAll]
        for subview in foreground {
            subview.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(subview)
        }
        for subview in [promiseStatus, pasteStatus, strip, emptyState, pager, tools] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            dropView.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            dropView.topAnchor.constraint(equalTo: background.topAnchor),
            dropView.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            dropView.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            dropView.trailingAnchor.constraint(equalTo: background.trailingAnchor),

            handle.topAnchor.constraint(equalTo: background.topAnchor),
            handle.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            handle.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            handle.heightAnchor.constraint(equalToConstant: Self.handleHeight),
            handle.message.leadingAnchor.constraint(greaterThanOrEqualTo: pasteButton.trailingAnchor, constant: 6),
            handle.message.trailingAnchor.constraint(lessThanOrEqualTo: dragAll.leadingAnchor, constant: -6),

            hideButton.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: Self.toolbarInset),
            hideButton.widthAnchor.constraint(equalToConstant: 30),
            hideButton.heightAnchor.constraint(equalToConstant: 30),
            hideButton.centerYAnchor.constraint(equalTo: handle.centerYAnchor),

            pasteButton.leadingAnchor.constraint(equalTo: hideButton.trailingAnchor, constant: 6),
            pasteButton.centerYAnchor.constraint(equalTo: handle.centerYAnchor),

            dragAll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -Self.toolbarInset),
            dragAll.centerYAnchor.constraint(equalTo: handle.centerYAnchor),
            dragAll.heightAnchor.constraint(equalToConstant: 40),

            promiseStatus.topAnchor.constraint(equalTo: handle.bottomAnchor),
            promiseStatus.leadingAnchor.constraint(equalTo: dropView.leadingAnchor, constant: ShelfLayout.inset + 8),
            promiseStatus.trailingAnchor.constraint(equalTo: dropView.trailingAnchor, constant: -ShelfLayout.inset - 8),

            pasteStatus.topAnchor.constraint(equalTo: promiseStatus.bottomAnchor),
            pasteStatus.leadingAnchor.constraint(equalTo: dropView.leadingAnchor, constant: 8),
            pasteStatus.trailingAnchor.constraint(equalTo: dropView.trailingAnchor, constant: -8),

            strip.topAnchor.constraint(equalTo: pasteStatus.bottomAnchor),
            strip.bottomAnchor.constraint(equalTo: pager.topAnchor),
            pager.centerXAnchor.constraint(equalTo: dropView.centerXAnchor),
            pager.bottomAnchor.constraint(equalTo: tools.topAnchor),
            pagerHeight,
            strip.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),

            tools.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            tools.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            tools.bottomAnchor.constraint(equalTo: dropView.bottomAnchor),

            emptyState.centerXAnchor.constraint(equalTo: strip.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
        ])
        // Secondary clicks outside the items come up to here.
        background.menu = makeShelfMenu()
        view = background
        // Originals may have moved since the last look; check when the pointer comes over the shelf (F10).
        // Moves show the × of the item under the pointer.
        background.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))

        updatePromiseStatus()
        reload()
    }

    func applyCatPunch(_ pose: CatPunch.Frame) {
        // AppKit still accepts drops across the full view during a layer transform (verification.md §30).
        view.layer?.setAffineTransform(pose.transform(aboutTopCenterOf: view.bounds.size))
        view.layer?.opacity = Float(pose.opacity)
        for subview in foreground {
            subview.layer?.opacity = Float(pose.content * (subview === handle ? pose.grip : 1))
        }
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

    override func viewWillDisappear() {
        super.viewWillDisappear()
        quickLookPanel?.close()
        showPasteError(nil)
    }

    @objc private func pasteItem(_ sender: NSButton) {
        switch reader.readPaste(clipboard) {
        case .success(let item): confirm(shelf.append([item]))
        case .failure(let error): showPasteError(error)
        }
    }

    private func showPasteError(_ error: InboundReader.PasteError?) {
        pasteStatus.stringValue = switch error {
        case .empty: "ペーストする内容がありません"
        case .unsupported: "テキストか Web リンクを1件コピーしてください"
        case .unavailable: "クリップボードを読み取れませんでした"
        case .saveFailed: "ペーストした内容を保存できませんでした"
        case nil: ""
        }
        pasteStatus.isHidden = error == nil
        collapsedPasteStatus.isActive = pasteStatus.isHidden
        updateHint()
    }

    func updatePromiseStatus() {
        let status = reader.promiseStatus
        promiseStatus.stringValue = switch (status.pending, status.failed) {
        case (0, 0): ""
        case (0, let failed): "受信完了・失敗 \(failed)件"
        case (let pending, 0): "受信待ち \(pending)件"
        case (let pending, let failed): "受信待ち \(pending)件・失敗 \(failed)件"
        }
        promiseStatus.isHidden = promiseStatus.stringValue.isEmpty
        collapsedStatus.isActive = promiseStatus.isHidden
        updateHint()
    }

    private func updateHint() {
        dropView.showsHint = shelf.items.isEmpty && promiseStatus.isHidden && pasteStatus.isHidden
        emptyState.isHidden = !dropView.showsHint
        let overflow = promiseStatus.isHidden || pasteStatus.isHidden ? 0 : pasteStatus.intrinsicContentSize.height
        if statusOverflow != overflow {
            statusOverflow = overflow
            onSizeChange?()
        }
    }

    private func updatePager() {
        strip.pager.isHidden = shelf.items.count <= shelfLayout.columns
        pagerHeight.constant = strip.pager.isHidden ? 0 : 34
    }

    private func updateToolbar() {
        pasteButton.imagePosition = narrow ? .imageOnly : .imageLeading
        dragAllGrip.isHidden = compactTools
        let ids = shelf.items.compactMap { $0.isAvailable ? $0.id : nil }
        dragAll.isHidden = ids.isEmpty
        let clear = Set(selectedIDs).isSuperset(of: ids)
        let total = "全\(ids.count)件"
        let count = ids.count == shelf.items.count ? total : "渡せる" + total
        dragAllCount.font = .monospacedDigitSystemFont(ofSize: narrow ? 10 : 12, weight: .semibold)
        dragAllCount.stringValue = count + "をドラッグ"
        dragAllClick.stringValue = clear ? "クリックで全解除" : "クリックで全選択"
        let room = (shelfLayout.size.width - ShelfHandleView.gripWidth) / 2 - Self.toolbarInset
        if compactTools && dragAll.fittingSize.width >= room {
            dragAllGrip.isHidden = false
            dragAllCount.stringValue = count
            if dragAll.fittingSize.width >= room { dragAllCount.stringValue = total }
        }
        dragAll.toolTip = "\(dragAllClick.stringValue)。ドラッグで選択に関係なく渡せる\(total)を一覧順にコピー"
        dragAll.setAccessibilityLabel("\(dragAllClick.stringValue)。ドラッグで渡せる\(total)をコピー")
        dragAll.setAccessibilityHelp("ドラッグでは選択に関係なく一覧順にコピーします")
        dragAll.onClick = { [weak self] _ in
            guard let self else { return }
            selection = clear ? nil : Selection(ids, in: shelf.items, showsOrder: selection?.showsOrder == true)
        }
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
            var current = Selection(selection.ids, in: shelf.items, showsOrder: selection.showsOrder)
            if current?.items != selection.items {
                if current?.ids == selection.ids, case .markdown = selection.body {
                    current?.body = .failed("項目が変わりました。再度確認してください")
                }
                self.selection = current
            }
        }
        showPasteError(nil)
        updateToolbar()
        if oldPagerHeight != pagerHeight.constant { onSizeChange?() }
        view.layoutSubtreeIfNeeded()
        if !shrinking { strip.reload(count: shelf.items.count) }
    }

    private func confirm(_ result: Shelf.AppendResult) {
        let added = result.addedCount
        if added > 0 {
            handle.confirm(narrow ? "\(added)件追加" : "\(added)件追加しました")
        } else if let id = result.firstDuplicateID, let index = shelf.items.firstIndex(where: { $0.id == id }) {
            showPasteError(nil)
            handle.dismiss()
            strip.revealDuplicate(at: index)
        }
    }

    private func select(_ id: ShelfItem.ID, command: Bool) {
        guard shelf.items.contains(where: { $0.id == id }) else { return }
        var ids = command ? selectedIDs : []
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
        } else {
            ids.append(id)
        }
        if ids != selectedIDs {
            selection = Selection(ids, in: shelf.items, showsOrder: selection?.showsOrder == true)
        }
        if !command, selection?.items.first?.canQuickLook == true {
            focusForQuickLook()
        }
    }

    override var acceptsFirstResponder: Bool { true }

    private func focusForQuickLook() {
        guard let window = view.window, window.canBecomeKey, window.isVisible, !window.ignoresMouseEvents,
              window.makeFirstResponder(self) else { return }
        // makeKey() alone can leave keyboard input in the other app even when isKeyWindow is true.
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
    }

    override func keyDown(with event: NSEvent) {
        guard let window = view.window, window.isKeyWindow, !window.ignoresMouseEvents,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift, .function]),
              event.keyCode == kVK_Space || event.keyCode == kVK_Escape else {
            return super.keyDown(with: event)
        }
        guard !event.isARepeat else { return }
        if let quickLookPanel {
            quickLookPanel.close()
        } else if event.keyCode == kVK_Space, selectedIDs.count == 1,
                  let item = selection?.items.first, item.canQuickLook {
            toggleQuickLook(item.id)
        }
    }

    private func openOriginal(_ id: ShelfItem.ID) {
        guard selectedIDs == [id], case .file = selection?.items.first,
              case .file(let reference) = shelf.refreshedItem(id: id), !reference.isMissing,
              let identity = reference.identity, FileIdentity(reference.url) == identity,
              selectedIDs == [id] else { return }
        guard openFile(reference.url) else {
            handle.confirm("開けませんでした")
            return
        }
        shelf.observeSaves(of: reference)
    }

    private func toggleQuickLook(_ id: ShelfItem.ID) {
        guard let window = view.window, window.isVisible, !window.ignoresMouseEvents else { return }
        if let quickLookPanel, quickLookPanel.item.id == id {
            quickLookPanel.close()
            return
        }
        guard let item = shelf.refreshedItem(id: id), item.canQuickLook,
              FileIdentity(item.url) == item.identity else { return }
        if let quickLookPanel {
            quickLookPanel.show(item)
        } else {
            guard let panel = ShelfQuickLookPanel(item: item, near: window) else {
                handle.confirm("プレビューを表示できませんでした")
                return
            }
            panel.delegate = self
            quickLookPanel = panel
        }
        focusForQuickLook()
    }

    @objc private func toggleOrder(_ sender: NSButton) {
        guard sender.isDescendant(of: tools) else { return }
        selection?.showsOrder.toggle()
    }

    @objc private func moveSelectionUp(_ sender: NSButton) {
        guard sender.tag > 0, sender.isDescendant(of: tools) else { return }
        var ids = selectedIDs
        ids.swapAt(sender.tag, sender.tag - 1)
        selection = Selection(ids, in: shelf.items, showsOrder: true)
        view.layoutSubtreeIfNeeded()
        orderList?.revealMoveUp(to: sender.tag - 1)
        handle.confirm(narrow ? "\(sender.tag)番に移動" : "\(sender.tag)番目に移動しました")
    }

    @objc private func clearSelection(_ sender: NSButton) {
        guard sender.isDescendant(of: tools) else { return }
        selection = nil
    }

    @objc private func cancelPreview(_ sender: NSButton) {
        guard sender.isDescendant(of: tools) else { return }
        selection?.body = .idle
    }

    private func readSelectedText(_ sender: NSButton) -> String? {
        guard selection?.input == .text, let id = selectedIDs.first,
              case .generated(let file, .text) = shelf.refreshedItem(id: id),
              sender.isDescendant(of: tools), file.isAvailable else { return nil }
        guard let text = try? file.readText() else {
            selection?.body = .failed("本文を読み込めません")
            return nil
        }
        return text
    }

    @objc private func previewText(_ sender: NSButton) {
        guard sender.isDescendant(of: tools), let text = readSelectedText(sender) else { return }
        selection?.body = .text(text)
    }

    @objc private func makeHTML(_ sender: NSButton) {
        guard sender.isDescendant(of: tools), let text = readSelectedText(sender) else { return }
        selection?.body = .html(.html(text, filename: toolSettings.htmlFilename))
    }

    @objc private func makeZIP(_ sender: NSButton) {
        guard sender.isDescendant(of: tools) else { return }
        let ids = selectedIDs
        guard var current = Selection(ids, in: shelf.refreshedItems(), showsOrder: selection?.showsOrder == true),
              current.ids == ids, selectedIDs == ids else { return }
        let items = current.items
        let task = Task.detached(priority: .userInitiated) { [weak self, makeArchive] in
            let body: Selection.Body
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

    @objc private func toggleContents(_ sender: NSButton) {
        guard sender.isDescendant(of: tools), case .zip(let archive, let expanded) = selection?.body else { return }
        selection?.body = .zip(archive, showsContents: !expanded)
    }

    @objc private func previewMarkdown(_ sender: NSButton) {
        guard sender.isDescendant(of: tools) else { return }
        let preview = shelf.markdown(for: selectedIDs)
        guard preview.matchesSelection(selectedIDs, in: shelf) else { return }
        selection?.body = .markdown(preview)
    }

    @objc private func copySelection(_ sender: NSButton) {
        guard sender.isDescendant(of: tools), let id = selectedIDs.first,
              let item = shelf.refreshedItem(id: id), selectedIDs == [id] else { return }
        switch item {
        case .file(let reference):
            guard let input = item.toolInput, toolSettings.visible(for: input).contains(.copyName),
                  FileIdentity(item.url) == reference.identity else {
                selection?.body = .failed("ファイルを確認できません")
                return
            }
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

    @objc private func copyPreview(_ sender: NSButton) {
        guard sender.isDescendant(of: tools), let body = selection?.body else { return }
        let text: String
        switch body {
        case .text(let preview):
            guard let current = readSelectedText(sender) else { return }
            guard current.utf8.elementsEqual(preview.utf8) else {
                selection?.body = .failed("本文が変わりました。再度確認してください")
                return
            }
            text = preview
        case .markdown(let preview):
            let refreshed = shelf.markdown(for: selectedIDs)
            guard sender.isDescendant(of: tools) else { return }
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
        handle.confirm(narrow ? "コピー完了" : "コピーしました")
    }

    private func updateTools() {
        let oldHeight = toolsHeight
        renderTools()
        if toolsHeight != oldHeight { onSizeChange?() }
    }

    private func renderTools() {
        tools.arrangedSubviews.forEach { $0.removeFromSuperview() }
        orderList = nil
        previewScroll = nil
        tools.edgeInsets.bottom = selection == nil ? 0 : 16
        guard let selection else { return }

        func link(_ title: String, _ action: Selector) -> NSButton {
            let button = FirstMouseButton(title: title, target: self, action: action)
            button.isBordered = false
            button.font = .systemFont(ofSize: 12, weight: .semibold)
            button.contentTintColor = .linkColor
            button.heightAnchor.constraint(equalToConstant: 30).isActive = true
            return button
        }

        let count = selection.ids.count
        let summary = settingsLabel("\(count)件選択中", size: 14, weight: .semibold)
        let header = NSStackView.row([summary], spacing: 8)
        let left = NSStackView.column([header], spacing: 6)
        let right = NSStackView.column([], spacing: 8, alignment: .trailing)
        header.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        let spacer = NSView()
        let actions = NSStackView.row([spacer], spacing: 8)
        func addResult(_ result: FileResult, count: Int = 1) {
            let origin = fileDragOrigin(for: result, count: count)
            // With two small cards the result and the return buttons need separate rows.
            if shelfLayout.size.width < 412 {
                right.addArrangedSubview(origin)
            } else {
                actions.addArrangedSubview(origin)
            }
        }
        var showOrder = selection.showsOrder
        var markdown: MarkdownPreview?

        switch selection.body {
        case .text(let text):
            right.addRow(preview(of: text))
            actions.addArrangedSubview(ShelfButton("キャンセル", target: self, action: #selector(cancelPreview(_:))))
            actions.addArrangedSubview(copyButton("コピー"))
        case .creatingZIP:
            summary.stringValue = "\(count)件を ZIP にまとめています…"
            actions.addArrangedSubview(ShelfButton("キャンセル", target: self, action: #selector(cancelPreview(_:))))
        case .zip(let archive, let expanded):
            showOrder = false
            if expanded {
                let entries = archive.names.enumerated().map { index, name in
                    "\(index + 1). \(name.singleLineFilename)"
                }
                left.addRow(preview(of: entries.joined(separator: "\n")))
            }
            let contents = ShelfButton("中身", target: self, action: #selector(toggleContents(_:)))
            contents.state = expanded ? .on : .off
            contents.setAccessibilityExpanded(expanded)
            addResult(.zip(archive.data), count: archive.names.count)
            actions.addArrangedSubview(contents)
            actions.addArrangedSubview(link("戻る", #selector(cancelPreview(_:))))
        case .html(let html):
            addResult(html)
            actions.addArrangedSubview(link("戻る", #selector(cancelPreview(_:))))
        case .markdown(let preview):
            markdown = preview
            showOrder = true
            let omitted = preview.omissions.count
            let included = count - omitted
            summary.font = .systemFont(ofSize: 12, weight: .semibold)
            summary.stringValue = "\(count)件選択・\(included)件コピー可"
            if omitted > 0 { summary.stringValue += "・\(omitted)件除外" }
            actions.addArrangedSubview(ShelfButton("キャンセル", target: self, action: #selector(cancelPreview(_:))))
            if included > 0 {
                right.addRow(self.preview(of: preview.body))
                actions.addArrangedSubview(copyButton(included == count ? "コピー" : "\(included)件のみコピー"))
            }
        case .idle, .failed:
            if count > 1 {
                let toggle = ShelfButton("選択順", symbol: "list.number",
                                         target: self, action: #selector(toggleOrder(_:)))
                toggle.state = showOrder ? .on : .off
                toggle.setAccessibilityExpanded(showOrder)
                header.addArrangedSubview(toggle)
            }
            if case .failed(let message, let item) = selection.body {
                if let item {
                    let name = settingsLabel(item.singleLineFilename, size: 12, color: .systemRed)
                    name.lineBreakMode = .byTruncatingMiddle
                    name.toolTip = item
                    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    right.addRow(name)
                }
                let reason = NSTextField(wrappingLabelWithString: message)
                reason.font = .systemFont(ofSize: 12, weight: .medium)
                reason.textColor = .systemRed
                reason.preferredMaxLayoutWidth = toolWidth
                right.addRow(reason)
            }
            let visible = selection.input.map { toolSettings.visible(for: $0) } ?? []
            let candidates = visible.filter { $0 != .markdown || selection.items.contains(where: \.supportsMarkdown) }
            if candidates.isEmpty {
                let message: String
                if count == 1 {
                    message = selection.items[0].isAvailable
                        ? "カードをドラッグして渡せます" : "原本を確認してください"
                } else if visible.contains(.markdown) {
                    message = "Markdown の対象はテキスト、Web リンク、HTML ファイルです"
                } else {
                    message = "利用できるツールがありません"
                }
                let hint = NSTextField(wrappingLabelWithString: message)
                hint.font = .systemFont(ofSize: 12, weight: .medium)
                hint.textColor = .secondaryLabelColor
                hint.alignment = .right
                hint.preferredMaxLayoutWidth = toolWidth
                right.addRow(hint)
            } else {
                let buttons = candidates.map { toolButton($0, for: selection) }
                if buttons.count == 1 {
                    buttons[0].widthAnchor.constraint(equalToConstant: min(280, toolWidth)).isActive = true
                    right.addArrangedSubview(buttons[0])
                } else {
                    let group = NSStackView.row(buttons)
                    group.distribution = .fillEqually
                    if compactTools { group.orientation = .vertical; group.alignment = .trailing }
                    right.addRow(group)
                    if compactTools {
                        for button in buttons { button.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true }
                    }
                }
            }
        }
        if actions.arrangedSubviews.count > 1 {
            if narrow && actions.fittingSize.width > toolWidth {
                spacer.removeFromSuperview()
                actions.orientation = .vertical
                actions.alignment = .trailing
            }
            right.addRow(actions)
        }
        header.addArrangedSubview(NSView())
        header.addArrangedSubview(link("選択解除", #selector(clearSelection(_:))))
        if narrow && header.fittingSize.width > toolWidth {
            summary.removeFromSuperview()
            left.insertArrangedSubview(summary, at: 0)
        }
        if showOrder {
            let list = SelectionList(names: selection.items.map(\.name), preview: markdown, target: self, action: #selector(moveSelectionUp(_:)))
            left.addRow(list)
            orderList = list
        }

        let separator = NSBox()
        separator.boxType = .separator
        tools.addRow(separator)
        let content = NSStackView.row([], spacing: wideTools ? 16 : 8)
        content.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 18)
        tools.addRow(content)
        if wideTools {
            content.addArrangedSubview(left)
            content.addArrangedSubview(right)
            left.widthAnchor.constraint(equalToConstant: 288).isActive = true
            right.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -340).isActive = true
        } else {
            content.orientation = .vertical
            content.addRow(left)
            content.addRow(right)
        }
    }

    private func copyButton(_ title: String) -> NSButton {
        let button = ShelfButton(title, target: self, action: #selector(copyPreview(_:)))
        button.isPrimary = true
        return button
    }

    private func toolButton(_ tool: ShelfTool, for selection: Selection) -> NSButton {
        let action: Selector
        let detail: String
        switch tool {
        case .text:
            action = #selector(previewText(_:))
            detail = "確認してコピー"
        case .html:
            action = #selector(makeHTML(_:))
            detail = toolSettings.htmlFilename.rawValue
        case .markdown:
            action = #selector(previewMarkdown(_:))
            let used = selection.items.count { $0.isAvailable && $0.supportsMarkdown }
            let omitted = selection.ids.count - used
            detail = omitted == 0 ? "\(used)件を選択順で確認" : "\(used)件が対象・\(omitted)件を除外"
        case .zip:
            action = #selector(makeZIP(_:))
            let unavailable = selection.items.count { !$0.isAvailable || $0.url.hasDirectoryPath }
            detail = unavailable == 0 ? "\(selection.ids.count)件を1ファイルに" : "\(unavailable)件の問題を確認"
        case .copyLink:
            action = #selector(copySelection(_:))
            detail = "URL のみ"
        case .copyName:
            action = #selector(copySelection(_:))
            detail = toolSettings.includesExtension ? "拡張子を含む" : "拡張子を除く"
        }
        return ShelfButton(tool: tool, detail: detail, target: self, action: action)
    }

    private func fileDragOrigin(for result: FileResult, count: Int) -> ShelfDragOriginView {
        let origin = ShelfDragOriginView()
        fileResult = origin
        let image = NSWorkspace.shared.icon(for: result.type)
        let icon = NSImageView(image: image)
        icon.unregisterDraggedTypes()
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = settingsLabel(result.name, size: 15, weight: .semibold)
        let action = compactTools ? "ドラッグしてコピー" : "何度でもドラッグしてコピー"
        let detail = switch count {
        case 1: action
        case _ where narrow: "\(count)件収録・ドラッグ"
        default: "\(count)件収録・\(action)"
        }
        let hint = settingsLabel(detail, size: 11, color: .secondaryLabelColor)
        let labels = NSStackView.column([name, hint], spacing: 3)
        let grip = settingsIcon("circle.grid.3x3.fill", size: 12)
        grip.unregisterDraggedTypes()
        let content = NSStackView.row([icon, labels, NSView(), grip])
        origin.drawsPlate = true
        origin.embed(content, horizontal: 12, vertical: 9)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
            origin.widthAnchor.constraint(equalToConstant: min(toolWidth, compactTools ? 262 : 350)),
        ])
        origin.setAccessibilityElement(true)
        origin.setAccessibilityRole(.group)
        origin.setAccessibilityLabel("\(result.name) をドラッグしてコピー")
        let (format, entries) = result.type == .zip ? ("ZIP", "（\(count)件収録）") : ("HTML", "")
        origin.setAccessibilityValue("\(format) 1件\(entries)")
        origin.onDragOut = { [weak self, weak origin] event in
            guard let self, let origin, origin.isDescendant(of: tools) else { return }
            let offer = transfers.offer(result)
            let item = NSDraggingItem(pasteboardWriter: offer.provider)
            let preview = ShelfDragPreview(title: "\(format) 1件をコピー", detail: result.name + entries, icon: image)
            beginDrag([item], preview: preview, event: event, onEnd: offer.end)
        }
        return origin
    }

    private func animateArchive() {
        guard let result = fileResult, view.window?.isVisible == true, let layer = view.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        view.layoutSubtreeIfNeeded()
        let destination = result.convert(NSPoint(x: 32, y: result.bounds.midY), to: view)
        for case let card as ShelfItemView in collectionView.visibleItems() where card.showsSelection {
            guard let image = card.imageView?.image else { continue }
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

    private func preview(of text: String) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        previewScroll = scroll
        let body = scroll.documentView as! NSTextView
        body.isEditable = false
        body.isSelectable = false
        body.isRichText = false
        body.font = .systemFont(ofSize: NSFont.systemFontSize)
        body.textContainerInset = NSSize(width: 8, height: 10)
        body.string = text
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 12
        scroll.layer?.masksToBounds = true
        scroll.heightAnchor.constraint(equalToConstant: wideTools ? 122 : 90).isActive = true
        return scroll
    }

    /// Marks the item under the pointer as hovered and the others not.
    private func updateHover() {
        guard let window = view.window else { return }
        let point = collectionView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let hovered = strip.interactiveCardArea.contains(point) ? collectionView.indexPathForItem(at: point) : nil
        for indexPath in collectionView.indexPathsForVisibleItems() {
            (collectionView.item(at: indexPath) as? ShelfItemView)?.isHovered = indexPath == hovered
        }
    }

    private func dragOut(_ id: ShelfItem.ID, event: NSEvent) {
        let ids = selectedIDs.contains(id) ? selectedIDs : [id]
        beginDragOut(ids, scope: ids.count > 1 ? .selection : .single, event: event)
    }

    private func beginDragOut(_ idsAtDragStart: [ShelfItem.ID], scope: ShelfDragPreview.Scope, event: NSEvent) {
        let byID = shelf.refreshedItems().byID
        let available = idsAtDragStart.compactMap { id -> ShelfItem? in
            guard let item = byID[id], item.isAvailable else { return nil }
            return item
        }
        guard let first = available.first else { return }
        let card = collectionView.visibleItems().compactMap { $0 as? ShelfItemView }.first { $0.item == first }
        let icon = card?.dragThumbnail ?? NSWorkspace.shared.icon(forFile: first.url.path)
        let preview = ShelfDragPreview(title: scope.title(count: available.count), detail: first.name.singleLineFilename, icon: icon)
        let draggingItems = available.map { NSDraggingItem(pasteboardWriter: $0.url as NSURL) }
        let ids = available.map(\.id)
        beginDrag(draggingItems, preview: preview, event: event) { [weak self] operation in
            if !operation.isEmpty { self?.onTakeOut?(ids) }
        }
        log.info("Drag out began with \(available.count) item(s): \(available.map(\.kindDescription).joined(separator: ","), privacy: .public)")
    }

    private func beginDrag(_ items: [NSDraggingItem], preview: ShelfDragPreview, event: NSEvent,
                           onEnd: @escaping (NSDragOperation) -> Void) {
        let image = preview.image()
        let point = view.convert(event.locationInWindow, from: nil)
        let offset = image.size.height / 2
        let frame = NSRect(origin: NSPoint(x: point.x - offset, y: point.y - offset), size: image.size)
        for (index, item) in items.enumerated() {
            item.setDraggingFrame(frame, contents: index == 0 ? image : nil)
        }
        let source = ShelfDragSource(announcement: preview.announcement) { [weak self] source, operation in
            if self?.dragSource === source { self?.dragSource = nil }
            self?.log.info("Drag out ended with operation \(operation.rawValue)")
            onEnd(operation)
        }
        dragSource = source
        startDragging(view, items, event, source)
    }

    /// The menu of one item (F14). A missing original cannot be shown in Finder.
    private func menu(for id: ShelfItem.ID) -> NSMenu? {
        guard let item = shelf.refreshedItem(id: id) else { return nil }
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
        menu.addItem(ActionMenuItem(title: "シェルフから外す") { [weak self] in self?.onRemove?([id]) })
        menu.addItem(.separator())
        menu.addItem(makeClearItem())
        return menu
    }

    /// The menu of the shelf outside its items (F14).
    private func makeShelfMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        menu.addItem(makeClearItem())
        return menu
    }

    private func makeClearItem() -> NSMenuItem {
        let item = ActionMenuItem(title: "シェルフを空にする") { [weak self] in self?.onClear?() }
        item.isEnabled = !shelf.items.isEmpty
        return item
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
            itemView.onSelect = { [weak self] id, command in self?.select(id, command: command) }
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
        menu.items.forEach { $0.isEnabled = !shelf.items.isEmpty }
    }
}

/// Top strip that moves the panel. A grip is drawn in the middle.
private final class ShelfHandleView: NSView {
    static let gripWidth: CGFloat = 36
    let message = settingsLabel("", size: 11, weight: .semibold)
    private var dismissal: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        message.isHidden = true
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.translatesAutoresizingMaskIntoConstraints = false
        addSubview(message)
        let center = message.centerXAnchor.constraint(equalTo: centerXAnchor)
        center.priority = .defaultLow
        NSLayoutConstraint.activate([center, message.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func confirm(_ text: String) {
        dismissal?.cancel()
        message.stringValue = text
        message.isHidden = false
        needsDisplay = true
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissal?.cancel()
        message.isHidden = true
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard message.isHidden else { return }
        let grip = NSRect(x: bounds.midX - Self.gripWidth / 2, y: bounds.midY - 2, width: Self.gripWidth, height: 4)
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: grip, xRadius: 2, yRadius: 2).fill()
    }
}

/// The panel is usually not key while another app is active; take the first click anyway (verification.md K2).
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A menu item that runs a closure.
private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run(_:)), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run(_ sender: NSMenuItem) {
        handler()
    }
}
