import AppKit
import UniformTypeIdentifiers

/// The tools for the selection, above the cards. It shows what it is given and reports what was pressed.
final class ToolPane: BackedStack {
    override var isFlipped: Bool { true }

    enum Action: Equatable {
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
    private var lastTool: Action?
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

    /// The buttons that can be pressed, in the order they are read.
    var buttons: [ShelfButton] {
        func buttons(in view: NSView) -> [ShelfButton] {
            if let button = view as? ShelfButton { return button.canBePressed ? [button] : [] }
            return ((view as? NSStackView)?.arrangedSubviews ?? view.subviews).flatMap(buttons)
        }
        return buttons(in: self)
    }

    func action(of button: ShelfButton) -> Action? {
        guard button.isDescendant(of: self) else { return nil }
        return buttonActions[button] ?? .moveUp(button.tag)
    }

    func button(for action: Action) -> ShelfButton? {
        buttons.first { self.action(of: $0) == action }
    }

    /// Where the keys go on after the button for `action`, which may be gone: the tool that led to it, or the last button,
    /// which copies or leads back.
    func button(after action: Action) -> ShelfButton? {
        button(for: action) ?? lastTool.flatMap { button(for: $0) } ?? buttons.last
    }

    @objc private func press(_ sender: NSButton) {
        guard let action = buttonActions[sender] else { return }
        if case .tool = action { lastTool = action }
        onAction?(action)
    }

    @objc private func moveItemUp(_ sender: NSButton) {
        if sender.isDescendant(of: self) { onAction?(.moveUp(sender.tag)) }
    }

    private func bind<Button: NSButton>(_ button: Button, to action: Action) -> Button {
        buttonActions[button] = action
        return button
    }

    private func button(_ title: String, symbol: String? = nil, style: ShelfFace.Style = .plate, _ action: Action) -> ShelfButton {
        bind(ShelfButton(title, symbol: symbol, style: style, target: self, action: #selector(press(_:))), to: action)
    }

    func show(_ selection: ShelfSelection?, settings: ToolSettings, layout: ShelfLayout) {
        generation += 1
        self.settings = settings
        shelfLayout = layout
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttonActions = [:]
        orderList = nil
        previewScroll = nil
        edgeInsets.top = selection == nil ? 0 : 16
        guard let selection else { return }

        let count = selection.ids.count
        let summary = settingsLabel("\(count)件選択中", size: layout.narrowTools ? 13 : 14, weight: .semibold)
        let title = NSStackView.row([summary], spacing: 6)
        let header = NSStackView.row([title], spacing: 6)
        let left = NSStackView.column([header], spacing: 6)
        let right = NSStackView.column([], spacing: 8, alignment: .trailing)
        header.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        let spacer = NSView()
        let actions = NSStackView.row([spacer], spacing: 8)
        actions.setCustomSpacing(0, after: spacer)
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
            title.insertArrangedSubview(ProgressMark(), at: 0)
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
            contents.isOn = expanded
            addResult(.zip(archive), count: archive.names.count)
            actions.addArrangedSubview(contents)
            actions.addArrangedSubview(button("戻る", style: .quiet, .cancel))
        case .html(let html):
            addResult(html)
            actions.addArrangedSubview(button("戻る", style: .quiet, .cancel))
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
                toggle.isOn = showOrder
                header.addArrangedSubview(toggle)
            }
            if case .failed(let message, let item) = selection.body {
                let notice = ShelfNotice(source: "ツールの結果", title: item, names: [item].compactMap { $0 }, message: message)
                right.addRow(ShelfNoticeRow(notice, width: shelfLayout.toolWidth, size: 12))
            }
            let visible = selection.input.map { settings.visible(for: $0) } ?? []
            let candidates = visible.filter { $0 != .markdown || selection.items.contains(where: \.supportsMarkdown) }
            if candidates.isEmpty {
                let message: String
                if count == 1 {
                    message = selection.items[0].problem?.advice ?? "カードをドラッグして渡せます"
                } else if visible.contains(.markdown) {
                    message = "Markdown の対象はテキスト、Web リンク、HTML ファイルです"
                } else {
                    message = "利用できるツールがありません"
                }
                let hint = NSTextField(wrappingLabelWithString: message)
                hint.font = .systemFont(ofSize: 12, weight: .medium)
                hint.textColor = .shelfSecondary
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
        let gap = NSView()
        header.addArrangedSubview(gap)
        header.setCustomSpacing(0, after: gap)
        header.addArrangedSubview(button("選択解除", style: .quiet, .clearSelection))
        if shelfLayout.narrowTools && header.fittingSize.width > shelfLayout.toolWidth {
            title.removeFromSuperview()
            left.insertArrangedSubview(title, at: 0)
        }
        if showOrder {
            let list = SelectionList(names: selection.items.map(\.name), preview: markdown, target: self, action: #selector(moveItemUp(_:)))
            left.addRow(list)
            orderList = list
        }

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
        let separator = NSBox()
        separator.boxType = .custom
        separator.borderWidth = 0
        separator.fillColor = .shelfLine
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        addRow(separator)
    }

    private func copyButton(_ title: String) -> NSButton {
        let copy = button(title, .copyPreview)
        copy.style = .primary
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
        let hint = settingsLabel(detail, size: 11, color: .shelfSecondary)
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
            onDragResult?(result, ShelfDragPreview(title: "\(format) 1件をコピー", detail: result.name + entries, papers: [CardPaper(icon: image)]), event)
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
