import AppKit
import os

/// Content of the shelf panel: a handle bar with a hide button and a drag-all control above the item
/// grid. The whole panel accepts drops (F5); items are dragged out one at a time or all at once (F6).
/// Each item has a × and a menu to take it off, and the menus can empty the shelf (F14).
final class ShelfViewController: NSViewController, NSCollectionViewDataSource {
    static let handleHeight: CGFloat = 28

    /// Called when the hide button is clicked.
    var onHide: (() -> Void)?
    var onTakeOut: (([ShelfItem.ID]) -> Void)?
    var onRemove: (([ShelfItem.ID]) -> Void)?
    /// Called when the user empties the shelf through a menu (F14).
    var onClear: (() -> Void)?
    var onToolsHeightChange: (() -> Void)?

    private struct Selection {
        enum Body {
            case idle, preview(String), failed(String)
        }

        let ids: [ShelfItem.ID]
        let names: [String]
        let canPreview: Bool
        var body: Body = .idle

        init?(_ ids: [ShelfItem.ID], in shelf: Shelf) {
            let byID = Dictionary(shelf.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let items = ids.compactMap { byID[$0] }
            guard let first = items.first else { return nil }
            self.ids = items.map(\.id)
            names = items.map(\.name)
            if items.count == 1, case .generated(_, .text) = first {
                canPreview = first.isAvailable
                if !canPreview { body = .failed("本文を読み込めません") }
            } else {
                canPreview = false
            }
        }
    }

    private var selection: Selection? {
        didSet {
            if oldValue?.ids != selection?.ids {
                for case let cell as ShelfItemView in collectionView.visibleItems() {
                    showSelection(in: cell)
                }
            }
            updateTools()
        }
    }
    var selectedIDs: [ShelfItem.ID] { selection?.ids ?? [] }

    private func showSelection(in cell: ShelfItemView) {
        let index = cell.item.flatMap { selectedIDs.firstIndex(of: $0.id) }
        cell.selectionNumber = index.map { $0 + 1 }
    }

    private let shelf: Shelf
    private let reader: InboundReader
    private let copyPasteboard: NSPasteboard?
    private let log = Logger(subsystem: "dev.keimvm.Shelf", category: "shelf")
    private let collectionView = NSCollectionView()
    private let hint = NSTextField(labelWithString: "ここにドロップ")
    private let promiseStatus = NSTextField(labelWithString: "")
    private lazy var collapsedStatus = promiseStatus.heightAnchor.constraint(equalToConstant: 0)
    private let dragAll = ShelfDragOriginView()
    private let dragAllCount = NSTextField(labelWithString: "")
    private let tools = NSStackView()
    private weak var orderList: SelectionList?
    var toolsHeight: CGFloat { tools.fittingSize.height }
    /// The drag in progress, kept alive until it ends.
    private var dragSource: ShelfDragSource?

    init(shelf: Shelf, reader: InboundReader, copyPasteboard: NSPasteboard? = nil) {
        self.shelf = shelf
        self.reader = reader
        self.copyPasteboard = copyPasteboard
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func loadView() {
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active

        let dropView = ShelfDropView()
        dropView.onDrop = { [reader, shelf, log] pasteboard in
            reader.read(pasteboard) { items in
                log.info("Received \(items.count) item(s): \(items.map(\.kindDescription).joined(separator: ","), privacy: .public)")
                shelf.append(items)
            }
        }

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = ShelfItemView.size
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        layout.sectionInset = NSEdgeInsets(top: 4, left: 8, bottom: 8, right: 8)
        collectionView.collectionViewLayout = layout
        collectionView.backgroundColors = [.clear]
        collectionView.register(ShelfItemView.self, forItemWithIdentifier: ShelfItemView.identifier)
        collectionView.dataSource = self

        let scrollView = NSScrollView()
        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        tools.orientation = .vertical
        tools.alignment = .centerX
        tools.setHuggingPriority(.required, for: .vertical)

        let handle = ShelfHandleView()
        // Hiding keeps the items, so the button does not look like closing for good.
        let hideButton = FirstMouseButton(
            image: NSImage(systemSymbolName: "minus.circle.fill", accessibilityDescription: "隠す")!,
            target: self,
            action: #selector(hide(_:))
        )
        hideButton.isBordered = false
        hideButton.contentTintColor = .secondaryLabelColor
        hideButton.toolTip = "隠す（項目は残ります）"

        hint.textColor = .secondaryLabelColor
        hint.alignment = .center

        promiseStatus.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        promiseStatus.textColor = .secondaryLabelColor
        promiseStatus.alignment = .center
        promiseStatus.setAccessibilityElement(true)
        promiseStatus.setAccessibilityLabel("ファイルの受信状況")

        let dragAllIcon = NSImageView(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)!)
        dragAllIcon.contentTintColor = .secondaryLabelColor
        dragAllIcon.setAccessibilityElement(false)
        dragAllCount.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        dragAllCount.textColor = .secondaryLabelColor
        dragAllCount.setAccessibilityElement(false)
        dragAll.toolTip = "すべての項目をドラッグ"
        dragAll.setAccessibilityElement(true)
        dragAll.setAccessibilityRole(.group)
        dragAll.onDragOut = { [weak self, dragAll] event in
            guard let self else { return }
            shelf.refreshFiles()
            let center = NSPoint(x: dragAll.bounds.midX, y: dragAll.bounds.midY)
            beginDragOut(shelf.items, from: dragAll.convert(Self.iconFrame(centeredAt: center), to: view), event: event)
        }
        for subview in [dragAllIcon, dragAllCount] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            dragAll.addSubview(subview)
        }

        for subview in [dropView, handle, hideButton, dragAll] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(subview)
        }
        for subview in [promiseStatus, scrollView, hint, tools] {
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

            hideButton.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 8),
            hideButton.centerYAnchor.constraint(equalTo: handle.centerYAnchor),

            dragAll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -6),
            dragAll.topAnchor.constraint(equalTo: handle.topAnchor, constant: 4),
            dragAll.bottomAnchor.constraint(equalTo: handle.bottomAnchor, constant: -4),
            dragAllIcon.leadingAnchor.constraint(equalTo: dragAll.leadingAnchor, constant: 4),
            dragAllIcon.centerYAnchor.constraint(equalTo: dragAll.centerYAnchor),
            dragAllCount.leadingAnchor.constraint(equalTo: dragAllIcon.trailingAnchor, constant: 2),
            dragAllCount.trailingAnchor.constraint(equalTo: dragAll.trailingAnchor, constant: -4),
            dragAllCount.centerYAnchor.constraint(equalTo: dragAll.centerYAnchor),

            promiseStatus.topAnchor.constraint(equalTo: handle.bottomAnchor),
            promiseStatus.leadingAnchor.constraint(equalTo: dropView.leadingAnchor, constant: 8),
            promiseStatus.trailingAnchor.constraint(equalTo: dropView.trailingAnchor, constant: -8),

            scrollView.topAnchor.constraint(equalTo: promiseStatus.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: tools.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),

            tools.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            tools.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            tools.bottomAnchor.constraint(equalTo: dropView.bottomAnchor),

            hint.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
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
        hint.isHidden = !shelf.items.isEmpty || !promiseStatus.isHidden
    }

    /// Shows the shelf's current items.
    func reload() {
        if let selection {
            let current = Selection(selection.ids, in: shelf)
            if current?.ids != selection.ids || current?.canPreview != selection.canPreview || current?.names != selection.names {
                self.selection = current
            }
        }
        updateHint()
        let available = shelf.items.filter(\.isAvailable).count
        dragAll.isHidden = available == 0
        dragAllCount.stringValue = "\(available)"
        dragAll.setAccessibilityLabel("すべての項目をドラッグ（\(available)件）")
        collectionView.reloadData()
        // The pointer may now be over another item, as after clicking a × (the next item takes its place).
        collectionView.layoutSubtreeIfNeeded()
        updateHover()
    }

    private func select(_ id: ShelfItem.ID, command: Bool) {
        guard shelf.items.contains(where: { $0.id == id }) else { return }
        var ids = command ? selectedIDs : []
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
        } else {
            ids.append(id)
        }
        if ids != selectedIDs { selection = Selection(ids, in: shelf) }
    }

    @objc private func moveSelectionUp(_ sender: NSButton) {
        guard sender.tag > 0, sender.isDescendant(of: tools) else { return }
        var ids = selectedIDs
        ids.swapAt(sender.tag, sender.tag - 1)
        selection = Selection(ids, in: shelf)
        view.layoutSubtreeIfNeeded()
        orderList?.reveal(sender.tag - 1)
    }

    @objc private func clearSelection(_ sender: NSButton) {
        guard sender.isDescendant(of: tools) else { return }
        selection = nil
    }

    @objc private func cancelPreview(_ sender: NSButton) {
        guard sender.isDescendant(of: tools) else { return }
        selection?.body = .idle
    }

    private func readSelectedText() -> String? {
        guard selection?.canPreview == true, let id = selectedIDs.first,
              case .generated(let file, .text) = shelf.refreshedItem(id: id),
              file.isAvailable else { return nil }
        guard let text = try? file.readText() else {
            selection?.body = .failed("本文を読み込めません")
            return nil
        }
        return text
    }

    @objc private func previewText(_ sender: NSButton) {
        guard sender.isDescendant(of: tools), let text = readSelectedText() else { return }
        selection?.body = .preview(text)
    }

    @objc private func copyText(_ sender: NSButton) {
        guard sender.isDescendant(of: tools), case .preview(let preview) = selection?.body,
              let current = readSelectedText() else { return }
        guard current.utf8.elementsEqual(preview.utf8) else {
            selection?.body = .failed("本文が変わりました。再度確認してください")
            return
        }
        let pasteboard = copyPasteboard ?? .general
        pasteboard.clearContents()
        guard pasteboard.setString(preview, forType: .string) else {
            selection?.body = .failed("コピーできませんでした")
            return
        }
        selection?.body = .idle
    }

    private func updateTools() {
        let oldHeight = toolsHeight
        defer {
            if toolsHeight != oldHeight { onToolsHeightChange?() }
        }
        tools.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let selection else {
            tools.edgeInsets = NSEdgeInsets()
            return
        }
        tools.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

        func button(_ title: String, _ action: Selector) -> NSButton {
            let button = FirstMouseButton(title: title, target: self, action: action)
            button.controlSize = .small
            return button
        }

        let row = NSStackView()
        if selection.ids.count > 1 {
            let list = SelectionList(names: selection.names, target: self, action: #selector(moveSelectionUp(_:)))
            tools.addArrangedSubview(list)
            list.widthAnchor.constraint(equalTo: tools.widthAnchor, constant: -16).isActive = true
            orderList = list
        } else {
            let hint = NSTextField(labelWithString: "⌘クリックで複数選択")
            hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            hint.textColor = .secondaryLabelColor
            tools.addArrangedSubview(hint)
        }
        switch selection.body {
        case .preview(let text):
            let scroll = NSTextView.scrollableTextView()
            let body = scroll.documentView as! NSTextView
            body.isEditable = false
            body.isSelectable = false
            body.isRichText = false
            body.font = .systemFont(ofSize: NSFont.systemFontSize)
            body.textContainerInset = NSSize(width: 2, height: 6)
            body.string = text
            tools.addArrangedSubview(scroll)
            scroll.widthAnchor.constraint(equalTo: tools.widthAnchor, constant: -16).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: 112).isActive = true
            row.addArrangedSubview(button("キャンセル", #selector(cancelPreview(_:))))
            row.addArrangedSubview(button("コピー", #selector(copyText(_:))))
        case .idle, .failed:
            if case .failed(let message) = selection.body {
                let error = NSTextField(labelWithString: message)
                error.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                error.alignment = .center
                error.textColor = .systemRed
                tools.addArrangedSubview(error)
            }
            let count = NSTextField(labelWithString: "\(selectedIDs.count)件選択")
            count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            row.addArrangedSubview(count)
            if selection.canPreview {
                row.addArrangedSubview(button("本文を確認", #selector(previewText(_:))))
            }
        }
        row.addArrangedSubview(button("選択解除", #selector(clearSelection(_:))))
        tools.addArrangedSubview(row)
    }

    /// Marks the item under the pointer as hovered and the others not.
    private func updateHover() {
        guard let window = view.window else { return }
        let point = collectionView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let hovered = collectionView.visibleRect.contains(point) ? collectionView.indexPathForItem(at: point) : nil
        for indexPath in collectionView.indexPathsForVisibleItems() {
            (collectionView.item(at: indexPath) as? ShelfItemView)?.isHovered = indexPath == hovered
        }
    }

    private func dragOut(from itemView: ShelfItemView, event: NSEvent) {
        guard let id = itemView.item?.id, let imageView = itemView.imageView else { return }
        let frame = imageView.convert(imageView.bounds, to: view)
        guard let item = shelf.refreshedItem(id: id) else { return }
        beginDragOut([item], from: frame, event: event)
    }

    /// Starts dragging the available `items` out, `.copy` only (F6). Missing originals stay (F10).
    /// `frame` is where the drag image starts, in the root view.
    private func beginDragOut(_ items: [ShelfItem], from frame: NSRect, event: NSEvent) {
        let available = items.filter(\.isAvailable)
        guard !available.isEmpty else { return }
        let draggingItems = available.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: item.url as NSURL)
            let offset = CGFloat(min(index, 4)) * 4
            draggingItem.setDraggingFrame(frame.offsetBy(dx: offset, dy: -offset), contents: NSWorkspace.shared.icon(forFile: item.url.path))
            return draggingItem
        }
        let source = ShelfDragSource(itemIDs: available.map(\.id)) { [weak self] source, operation in
            self?.dragOutEnded(source, operation: operation)
        }
        dragSource = source
        view.beginDraggingSession(with: draggingItems, event: event, source: source)
        log.info("Drag out began with \(available.count) item(s): \(available.map(\.kindDescription).joined(separator: ","), privacy: .public)")
    }

    /// Takes the dragged items off the shelf when the destination accepted them (F6, F7).
    private func dragOutEnded(_ source: ShelfDragSource, operation: NSDragOperation) {
        dragSource = nil
        log.info("Drag out ended with operation \(operation.rawValue)")
        guard !operation.isEmpty else { return }
        onTakeOut?(source.itemIDs)
    }

    /// Takes the item of `itemView` off (F14).
    private func remove(_ itemView: ShelfItemView) {
        guard let id = itemView.item?.id else { return }
        onRemove?([id])
    }

    /// The menu of one item (F14). A missing original cannot be shown in Finder.
    private func menu(for itemView: ShelfItemView) -> NSMenu? {
        guard let id = itemView.item?.id, let item = shelf.refreshedItem(id: id) else { return nil }
        let menu = NSMenu()
        let reveal = ActionMenuItem(title: "Finder に表示") { [shelf] in
            guard let current = shelf.refreshedItem(id: id), current.isAvailable else { return }
            NSWorkspace.shared.activateFileViewerSelecting([current.url])
        }
        reveal.isEnabled = item.isAvailable
        menu.autoenablesItems = false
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

    private static func iconFrame(centeredAt center: NSPoint) -> NSRect {
        NSRect(x: center.x - 24, y: center.y - 24, width: 48, height: 48)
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
            itemView.item = shelf.items[indexPath.item]
            showSelection(in: itemView)
            itemView.onSelect = { [weak self] id, command in self?.select(id, command: command) }
            itemView.onDragOut = { [weak self] itemView, event in self?.dragOut(from: itemView, event: event) }
            itemView.onMenu = { [weak self] itemView in self?.menu(for: itemView) }
            itemView.onRemove = { [weak self] itemView in self?.remove(itemView) }
        }
        return view
    }
}

extension ShelfViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items.forEach { $0.isEnabled = !shelf.items.isEmpty }
    }
}

/// Top strip that moves the panel. A grip is drawn in the middle.
private final class ShelfHandleView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let grip = NSRect(x: bounds.midX - 18, y: bounds.midY - 2, width: 36, height: 4)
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
