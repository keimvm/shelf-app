import AppKit
import os
import UniformTypeIdentifiers

final class ShelfViewController: NSViewController, NSCollectionViewDataSource {
    static let handleHeight: CGFloat = 28

    /// Called when the hide button is clicked.
    var onHide: (() -> Void)?
    var onTakeOut: (([ShelfItem.ID]) -> Void)?
    var onRemove: (([ShelfItem.ID]) -> Void)?
    /// Called when the user empties the shelf through a menu (F14).
    var onClear: (() -> Void)?
    var onToolsHeightChange: (() -> Void)?
    var startDragging: (NSView, [NSDraggingItem], NSEvent, ShelfDragSource) -> Void = { view, items, event, source in
        view.beginDraggingSession(with: items, event: event, source: source)
    }
    var makeArchive: @Sendable ([ShelfItem]) throws -> Data = ZIPArchive.make

    private struct Selection {
        enum Body {
            case idle, text(String), markdown(MarkdownPreview)
            case creatingZIP(Task<Void, Never>), file(FileResult)
            case failed(String, item: String? = nil)
        }

        let ids: [ShelfItem.ID]
        let items: [ShelfItem]
        let input: ToolInput?
        var body: Body = .idle

        init?(_ ids: [ShelfItem.ID], in source: [ShelfItem]) {
            let byID = Dictionary(source.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            items = ids.compactMap { byID[$0] }
            guard let first = items.first else { return nil }
            self.ids = items.map(\.id)
            if items.count > 1 {
                input = .multiple
            } else {
                input = first.toolInput
                if case .generated(_, .text) = first, !first.isAvailable { body = .failed("本文を読み込めません") }
            }
        }
    }

    var toolSettings = ToolSettings() {
        didSet {
            guard let selection, let input = selection.input,
                  oldValue.visible(for: input) != toolSettings.visible(for: input) else { return }
            switch selection.body {
            case .idle, .failed: updateTools()
            case .text, .file, .creatingZIP, .markdown: break
            }
        }
    }

    private var selection: Selection? {
        willSet { zipTask?.cancel() }
        didSet {
            showPasteError(nil)
            if oldValue?.ids != selection?.ids {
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

    isolated deinit { zipTask?.cancel() }

    private func showSelection(in cell: ShelfItemView) {
        let index = cell.item.flatMap { selectedIDs.firstIndex(of: $0.id) }
        cell.selectionNumber = index.map { $0 + 1 }
    }

    private let shelf: Shelf
    private let reader: InboundReader
    private let transfers: ResultTransfers
    private let suppliedClipboard: (any ShelfClipboard)?
    private var clipboard: any ShelfClipboard { suppliedClipboard ?? NSPasteboard.general }
    private let log = Logger(subsystem: "dev.keimvm.Shelf", category: "shelf")
    private let collectionView = NSCollectionView()
    private let hint = NSTextField(labelWithString: "ここにドロップ")
    private let promiseStatus = NSTextField(labelWithString: "")
    private lazy var collapsedStatus = promiseStatus.heightAnchor.constraint(equalToConstant: 0)
    private let pasteStatus = NSTextField(labelWithString: "")
    private lazy var collapsedPasteStatus = pasteStatus.heightAnchor.constraint(equalToConstant: 0)
    private let dragAll = ShelfDragOriginView()
    private let dragAllCount = NSTextField(labelWithString: "")
    private let tools = NSStackView()
    private weak var orderList: SelectionList?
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

        let pasteButton = FirstMouseButton(title: "ペースト", target: self, action: #selector(pasteItem(_:)))
        pasteButton.controlSize = .small
        pasteButton.toolTip = "文章か Web リンクを1件追加"

        hint.textColor = .secondaryLabelColor
        hint.alignment = .center

        promiseStatus.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        promiseStatus.textColor = .secondaryLabelColor
        promiseStatus.alignment = .center
        promiseStatus.setAccessibilityElement(true)
        promiseStatus.setAccessibilityLabel("ファイルの受信状況")

        pasteStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        pasteStatus.alignment = .center
        pasteStatus.setAccessibilityElement(true)
        pasteStatus.setAccessibilityLabel("ペーストの結果")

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
            let center = NSPoint(x: dragAll.bounds.midX, y: dragAll.bounds.midY)
            beginDragOut(shelf.refreshFiles(), from: dragAll.convert(Self.iconFrame(centeredAt: center), to: view), event: event)
        }
        for subview in [dragAllIcon, dragAllCount] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            dragAll.addSubview(subview)
        }

        for subview in [dropView, handle, hideButton, pasteButton, dragAll] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(subview)
        }
        for subview in [promiseStatus, pasteStatus, scrollView, hint, tools] {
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

            pasteButton.leadingAnchor.constraint(equalTo: hideButton.trailingAnchor, constant: 6),
            pasteButton.centerYAnchor.constraint(equalTo: handle.centerYAnchor),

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

            pasteStatus.topAnchor.constraint(equalTo: promiseStatus.bottomAnchor),
            pasteStatus.leadingAnchor.constraint(equalTo: promiseStatus.leadingAnchor),
            pasteStatus.trailingAnchor.constraint(equalTo: promiseStatus.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: pasteStatus.bottomAnchor),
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

    override func viewWillDisappear() {
        super.viewWillDisappear()
        showPasteError(nil)
    }

    @objc private func pasteItem(_ sender: NSButton) {
        switch reader.readPaste(clipboard) {
        case .success(let item): shelf.append([item])
        case .failure(let error): showPasteError(error)
        }
    }

    private func showPasteError(_ error: InboundReader.PasteError?) {
        pasteStatus.stringValue = switch error {
        case .empty: "ペーストする内容がありません"
        case .unsupported: "文章か Web リンクを1件コピーしてください"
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
        hint.isHidden = !shelf.items.isEmpty || !promiseStatus.isHidden || !pasteStatus.isHidden
    }

    /// Shows the shelf's current items.
    func reload() {
        if let selection {
            var current = Selection(selection.ids, in: shelf.items)
            if current?.ids != selection.ids {
                self.selection = current
            } else if current?.items != selection.items {
                if case .markdown = selection.body {
                    current?.body = .failed("項目が変わりました。再度確認してください")
                }
                self.selection = current
            }
        }
        showPasteError(nil)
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
        if ids != selectedIDs { selection = Selection(ids, in: shelf.items) }
    }

    @objc private func moveSelectionUp(_ sender: NSButton) {
        guard sender.tag > 0, sender.isDescendant(of: tools) else { return }
        var ids = selectedIDs
        ids.swapAt(sender.tag, sender.tag - 1)
        selection = Selection(ids, in: shelf.items)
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
        selection?.body = .file(.html(text, filename: toolSettings.htmlFilename))
    }

    @objc private func makeZIP(_ sender: NSButton) {
        guard sender.isDescendant(of: tools) else { return }
        let ids = selectedIDs
        guard var current = Selection(ids, in: shelf.refreshFiles()),
              current.ids == ids, selectedIDs == ids else { return }
        let items = current.items
        let task = Task.detached(priority: .userInitiated) { [weak self, makeArchive] in
            let body: Selection.Body
            do {
                try Task.checkCancellation()
                body = .file(.zip(try makeArchive(items)))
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
            }
        }
        current.body = .creatingZIP(task)
        selection = current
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
        case .idle, .failed, .file, .creatingZIP:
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

        func toolButton(_ tool: ShelfTool) -> NSButton {
            let action = switch tool {
            case .text: #selector(previewText(_:))
            case .html: #selector(makeHTML(_:))
            case .markdown: #selector(previewMarkdown(_:))
            case .zip: #selector(makeZIP(_:))
            case .copyLink, .copyName: #selector(copySelection(_:))
            }
            return button(tool.title, action)
        }

        func label(_ text: String, color: NSColor = .labelColor) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = color
            return label
        }

        func addOrderList(_ summary: String, preview: MarkdownPreview? = nil) {
            tools.addArrangedSubview(label(summary))
            let list = SelectionList(names: selection.items.map(\.name), preview: preview, target: self, action: #selector(moveSelectionUp(_:)))
            tools.addArrangedSubview(list)
            list.widthAnchor.constraint(equalTo: tools.widthAnchor, constant: -16).isActive = true
            orderList = list
        }

        let row = NSStackView()
        let count = selection.ids.count
        switch selection.body {
        case .text(let text):
            addPreview(text)
            row.addArrangedSubview(button("キャンセル", #selector(cancelPreview(_:))))
            row.addArrangedSubview(button("コピー", #selector(copyPreview(_:))))
        case .creatingZIP:
            addOrderList("\(count)件を ZIP にまとめています…")
            row.addArrangedSubview(button("キャンセル", #selector(cancelPreview(_:))))
        case .file(let result):
            tools.addArrangedSubview(fileDragOrigin(for: result, count: count))
            row.addArrangedSubview(button("戻る", #selector(cancelPreview(_:))))
        case .markdown(let preview):
            let omitted = preview.omissions.count
            let included = count - omitted
            var summary = "\(count)件選択・\(included)件コピー可"
            if omitted > 0 { summary += "・\(omitted)件除外" }
            addOrderList(summary, preview: preview)
            row.addArrangedSubview(button("キャンセル", #selector(cancelPreview(_:))))
            if included > 0 {
                addPreview(preview.body)
                let title = included == count ? "コピー" : "\(included)件のみコピー"
                row.addArrangedSubview(button(title, #selector(copyPreview(_:))))
            }
        case .idle, .failed:
            if case .failed(let message, let item) = selection.body {
                if let item {
                    let name = label(item.components(separatedBy: .newlines).joined(separator: " "), color: .systemRed)
                    name.lineBreakMode = .byTruncatingMiddle
                    name.toolTip = item
                    name.alignment = .center
                    tools.addArrangedSubview(name)
                    name.widthAnchor.constraint(equalTo: tools.widthAnchor, constant: -16).isActive = true
                }
                let reason = label(message, color: .systemRed)
                reason.lineBreakMode = .byWordWrapping
                reason.maximumNumberOfLines = 0
                reason.preferredMaxLayoutWidth = ShelfController.size.width - 16
                reason.alignment = .center
                tools.addArrangedSubview(reason)
            }
            let visible = selection.input.map { toolSettings.visible(for: $0) } ?? []
            let candidates = visible.filter { $0 != .markdown || selection.items.contains(where: \.supportsMarkdown) }
            if count == 1 {
                row.addArrangedSubview(label("1件選択"))
                let hintRow = candidates.isEmpty ? tools : row
                hintRow.addArrangedSubview(label("⌘クリックで複数選択", color: .secondaryLabelColor))
            } else {
                addOrderList("\(count)件選択")
                if candidates.isEmpty, visible.contains(.markdown) {
                    tools.addArrangedSubview(label("Markdown の対象は文章・Web リンク・HTML", color: .secondaryLabelColor))
                }
            }
            if !candidates.isEmpty {
                if count > 1, candidates.count == 1 {
                    row.addArrangedSubview(toolButton(candidates[0]))
                } else {
                    tools.addArrangedSubview(NSStackView(views: candidates.map(toolButton)))
                }
            }
        }
        row.addArrangedSubview(button("選択解除", #selector(clearSelection(_:))))
        tools.addArrangedSubview(row)
    }

    private func fileDragOrigin(for result: FileResult, count: Int) -> ShelfDragOriginView {
        let origin = ShelfDragOriginView()
        let image = NSWorkspace.shared.icon(for: result.type)
        let icon = NSImageView(image: image)
        icon.unregisterDraggedTypes()
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(labelWithString: result.name)
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let hint = NSTextField(labelWithString: count > 1 ? "\(count)件収録・ドラッグしてコピー" : "ドラッグしてコピー")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [name, hint])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        let content = NSStackView(views: [icon, labels])
        content.translatesAutoresizingMaskIntoConstraints = false
        origin.addSubview(content)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
            content.leadingAnchor.constraint(equalTo: origin.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: origin.trailingAnchor),
            content.topAnchor.constraint(equalTo: origin.topAnchor),
            content.bottomAnchor.constraint(equalTo: origin.bottomAnchor),
        ])
        origin.setAccessibilityElement(true)
        origin.setAccessibilityRole(.group)
        origin.setAccessibilityLabel("\(result.name) をドラッグしてコピー")
        if count > 1 { origin.setAccessibilityValue("\(count)件収録") }
        origin.onDragOut = { [weak self, weak origin] event in
            guard let self, let origin, origin.isDescendant(of: tools) else { return }
            let offer = transfers.offer(result)
            let item = NSDraggingItem(pasteboardWriter: offer.provider)
            let point = view.convert(event.locationInWindow, from: nil)
            item.setDraggingFrame(Self.iconFrame(centeredAt: point), contents: image)
            beginDrag([item], event: event, onEnd: offer.end)
        }
        return origin
    }

    private func addPreview(_ text: String) {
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
        let ids = available.map(\.id)
        beginDrag(draggingItems, event: event) { [weak self] operation in
            if !operation.isEmpty { self?.onTakeOut?(ids) }
        }
        log.info("Drag out began with \(available.count) item(s): \(available.map(\.kindDescription).joined(separator: ","), privacy: .public)")
    }

    private func beginDrag(_ items: [NSDraggingItem], event: NSEvent, onEnd: @escaping (NSDragOperation) -> Void) {
        let source = ShelfDragSource { [weak self] source, operation in
            if self?.dragSource === source { self?.dragSource = nil }
            self?.log.info("Drag out ended with operation \(operation.rawValue)")
            onEnd(operation)
        }
        dragSource = source
        startDragging(view, items, event, source)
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
