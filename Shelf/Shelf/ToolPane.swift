import AppKit
import UniformTypeIdentifiers

/// The tools for the selection, below the cards. It shows what it is given and reports what was pressed.
final class ToolPane: NSStackView {
    enum Action {
        case tool(ShelfTool), copyPreview, cancel, toggleContents
        case toggleOrder, moveUp(Int), clearSelection
    }

    var onAction: ((Action) -> Void)?
    var onDragResult: ((FileResult, ShelfDragPreview, NSEvent) -> Void)?
    /// Goes up each time the buttons are replaced. An action that refreshes the files can check it
    /// afterwards to see whether what was pressed is still shown.
    private(set) var generation = 0
    private(set) weak var resultOrigin: ShelfDragOriginView?
    private weak var orderList: SelectionList?
    private weak var previewScroll: NSScrollView?
    /// Only the buttons now shown. A press can end after its button was replaced.
    private var buttonActions: [NSButton: Action] = [:]
    private var settings = ToolSettings()
    private var shelfLayout = ShelfLayout()

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .centerX
        spacing = 12
        setHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Keeps the lists scrolled where they were while `change` shows the same selection again.
    func keepingScroll(_ change: () -> Void) {
        let order = orderList?.documentVisibleRect.origin
        let preview = previewScroll?.documentVisibleRect.origin
        change()
        if let order { orderList?.documentView?.scroll(order) }
        if let preview { previewScroll?.documentView?.scroll(preview) }
    }

    func revealMoveUp(to index: Int) {
        orderList?.revealMoveUp(to: index)
    }

    @objc private func press(_ sender: NSButton) {
        if let action = buttonActions[sender] { onAction?(action) }
    }

    @objc private func moveItemUp(_ sender: NSButton) {
        if sender.isDescendant(of: self) { onAction?(.moveUp(sender.tag)) }
    }

    private func bind<Button: NSButton>(_ button: Button, to action: Action) -> Button {
        buttonActions[button] = action
        return button
    }

    private func button(_ title: String, symbol: String? = nil, _ action: Action) -> ShelfButton {
        bind(ShelfButton(title, symbol: symbol, target: self, action: #selector(press(_:))), to: action)
    }

    func show(_ selection: ShelfSelection?, settings: ToolSettings, layout: ShelfLayout) {
        generation += 1
        self.settings = settings
        shelfLayout = layout
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttonActions = [:]
        orderList = nil
        previewScroll = nil
        edgeInsets.bottom = selection == nil ? 0 : 16
        guard let selection else { return }

        func link(_ title: String, _ action: Action) -> NSButton {
            let button = bind(FirstMouseButton(title: title, target: self, action: #selector(press(_:))), to: action)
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
            actions.addArrangedSubview(button("キャンセル", .cancel))
            actions.addArrangedSubview(copyButton("コピー"))
        case .creatingZIP:
            summary.stringValue = "\(count)件を ZIP にまとめています…"
            actions.addArrangedSubview(button("キャンセル", .cancel))
        case .zip(let archive, let expanded):
            showOrder = false
            if expanded {
                let entries = archive.names.enumerated().map { index, name in
                    "\(index + 1). \(name.singleLineFilename)"
                }
                left.addRow(preview(of: entries.joined(separator: "\n")))
            }
            let contents = button("中身", .toggleContents)
            contents.state = expanded ? .on : .off
            contents.setAccessibilityExpanded(expanded)
            addResult(.zip(archive.data), count: archive.names.count)
            actions.addArrangedSubview(contents)
            actions.addArrangedSubview(link("戻る", .cancel))
        case .html(let html):
            addResult(html)
            actions.addArrangedSubview(link("戻る", .cancel))
        case .markdown(let preview):
            markdown = preview
            showOrder = true
            let omitted = preview.omissions.count
            let included = count - omitted
            summary.font = .systemFont(ofSize: 12, weight: .semibold)
            summary.stringValue = "\(count)件選択・\(included)件コピー可"
            if omitted > 0 { summary.stringValue += "・\(omitted)件除外" }
            actions.addArrangedSubview(button("キャンセル", .cancel))
            if included > 0 {
                right.addRow(self.preview(of: preview.body))
                actions.addArrangedSubview(copyButton(included == count ? "コピー" : "\(included)件のみコピー"))
            }
        case .idle, .failed:
            if count > 1 {
                let toggle = button("選択順", symbol: "list.number", .toggleOrder)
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
                reason.preferredMaxLayoutWidth = shelfLayout.toolWidth
                right.addRow(reason)
            }
            let visible = selection.input.map { settings.visible(for: $0) } ?? []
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
                hint.preferredMaxLayoutWidth = shelfLayout.toolWidth
                right.addRow(hint)
            } else {
                let buttons = candidates.map { toolButton($0, for: selection) }
                if buttons.count == 1 {
                    buttons[0].widthAnchor.constraint(equalToConstant: min(280, shelfLayout.toolWidth)).isActive = true
                    right.addArrangedSubview(buttons[0])
                } else {
                    let group = NSStackView.row(buttons)
                    group.distribution = .fillEqually
                    if shelfLayout.compactTools { group.orientation = .vertical; group.alignment = .trailing }
                    right.addRow(group)
                    if shelfLayout.compactTools {
                        for button in buttons { button.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true }
                    }
                }
            }
        }
        if actions.arrangedSubviews.count > 1 {
            if shelfLayout.narrowTools && actions.fittingSize.width > shelfLayout.toolWidth {
                spacer.removeFromSuperview()
                actions.orientation = .vertical
                actions.alignment = .trailing
            }
            right.addRow(actions)
        }
        header.addArrangedSubview(NSView())
        header.addArrangedSubview(link("選択解除", .clearSelection))
        if shelfLayout.narrowTools && header.fittingSize.width > shelfLayout.toolWidth {
            summary.removeFromSuperview()
            left.insertArrangedSubview(summary, at: 0)
        }
        if showOrder {
            let list = SelectionList(names: selection.items.map(\.name), preview: markdown, target: self, action: #selector(moveItemUp(_:)))
            left.addRow(list)
            orderList = list
        }

        let separator = NSBox()
        separator.boxType = .separator
        addRow(separator)
        let content = NSStackView.row([], spacing: shelfLayout.wideTools ? 16 : 8)
        content.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 18)
        addRow(content)
        if shelfLayout.wideTools {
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
        let copy = button(title, .copyPreview)
        copy.isPrimary = true
        return copy
    }

    private func toolButton(_ tool: ShelfTool, for selection: ShelfSelection) -> NSButton {
        let detail: String
        switch tool {
        case .text:
            detail = "確認してコピー"
        case .html:
            detail = settings.htmlFilename.rawValue
        case .markdown:
            let used = selection.items.count { $0.isAvailable && $0.supportsMarkdown }
            let omitted = selection.ids.count - used
            detail = omitted == 0 ? "\(used)件を選択順で確認" : "\(used)件が対象・\(omitted)件を除外"
        case .zip:
            let unavailable = selection.items.count { !$0.isAvailable || $0.url.hasDirectoryPath }
            detail = unavailable == 0 ? "\(selection.ids.count)件を1ファイルに" : "\(unavailable)件の問題を確認"
        case .copyLink:
            detail = "URL のみ"
        case .copyName:
            detail = settings.includesExtension ? "拡張子を含む" : "拡張子を除く"
        }
        return bind(ShelfButton(tool: tool, detail: detail, target: self, action: #selector(press(_:))), to: .tool(tool))
    }

    private func fileDragOrigin(for result: FileResult, count: Int) -> ShelfDragOriginView {
        let origin = ShelfDragOriginView()
        resultOrigin = origin
        let image = NSWorkspace.shared.icon(for: result.type)
        let icon = NSImageView(image: image)
        icon.unregisterDraggedTypes()
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = settingsLabel(result.name, size: 15, weight: .semibold)
        let action = shelfLayout.compactTools ? "ドラッグしてコピー" : "何度でもドラッグしてコピー"
        let detail = switch count {
        case 1: action
        case _ where shelfLayout.narrowTools: "\(count)件収録・ドラッグ"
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
            origin.widthAnchor.constraint(equalToConstant: min(shelfLayout.toolWidth, shelfLayout.compactTools ? 262 : 350)),
        ])
        origin.setAccessibilityElement(true)
        origin.setAccessibilityRole(.group)
        origin.setAccessibilityLabel("\(result.name) をドラッグしてコピー")
        let (format, entries) = result.type == .zip ? ("ZIP", "（\(count)件収録）") : ("HTML", "")
        origin.setAccessibilityValue("\(format) 1件\(entries)")
        origin.onDragOut = { [weak self, weak origin] event in
            guard let self, let origin, origin.isDescendant(of: self) else { return }
            onDragResult?(result, ShelfDragPreview(title: "\(format) 1件をコピー", detail: result.name + entries, icon: image), event)
        }
        return origin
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
        scroll.heightAnchor.constraint(equalToConstant: shelfLayout.wideTools ? 122 : 90).isActive = true
        return scroll
    }
}
