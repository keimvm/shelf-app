import AppKit
import UniformTypeIdentifiers

/// The tools for the selection, above the cards. It shows what it is given and reports what was pressed.
final class ToolPane: BackedStack {
    static let scriptedPDFTitle = "JavaScript を実行して PDF にする"

    override var isFlipped: Bool { true }

    enum Action: Equatable {
        case tool(ShelfForm), scriptedPDF, format(TextProduct.Format), html, copyPreview, cancel, toggleContents, clearSelection
    }

    var onAction: ((Action) -> Void)?
    var onDragResult: ((FileResult, ShelfDragPreview, NSEvent) -> Void)?
    private(set) weak var resultOrigin: ShelfDragOriginView?
    private(set) weak var pageStrip: PageStrip?
    private weak var selectionList: SelectionList?
    private weak var previewScroll: NSScrollView?
    /// Only the buttons now shown. A press can end after its button was replaced.
    private var buttonActions: [NSButton: Action] = [:]
    private var lastTool: Action?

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
        let list = selectionList?.documentVisibleRect.origin
        let preview = previewScroll?.documentVisibleRect.origin
        let page = pageStrip?.documentVisibleRect.origin
        change()
        if let page { pageStrip?.documentView?.scroll(page) }
        if let list { selectionList?.documentView?.scroll(list) }
        if let preview { previewScroll?.documentView?.scroll(preview) }
    }

    /// The buttons that can be pressed, in the order they are read.
    var buttons: [ShelfButton] {
        func buttons(in view: NSView) -> [ShelfButton] {
            if let button = view as? ShelfButton { return button.canBePressed ? [button] : [] }
            return ((view as? NSStackView)?.arrangedSubviews ?? view.subviews).flatMap(buttons)
        }
        // Keep the usual Tab stops first, even when the script action fits in the header.
        var result = buttons(in: self)
        if let index = result.firstIndex(where: { action(of: $0) == .scriptedPDF }) {
            let run = result.remove(at: index)
            result.append(run)
        }
        return result
    }

    func action(of button: ShelfButton) -> Action? { buttonActions[button] }

    func button(for action: Action) -> ShelfButton? {
        buttons.first { self.action(of: $0) == action }
    }

    /// Where the keys go on after the button for `action`, which may be gone: the tool that led to it, or the last button,
    /// which copies or leads back.
    func button(after action: Action) -> ShelfButton? {
        button(for: action) ?? lastTool.flatMap { button(for: $0) } ?? buttons.last
    }

    @objc private func press(_ sender: NSButton) {
        guard sender.isEnabled, let action = buttonActions[sender] else { return }
        if case .tool = action { lastTool = action }
        if action == .scriptedPDF { lastTool = .tool(.pdf) }
        onAction?(action)
    }

    private func bind<Button: NSButton>(_ button: Button, to action: Action) -> Button {
        buttonActions[button] = action
        return button
    }

    private func button(_ title: String, style: ShelfFace.Style = .plate, _ action: Action) -> ShelfButton {
        bind(ShelfButton(title, style: style, target: self, action: #selector(press(_:))), to: action)
    }

    func show(_ selection: ShelfSelection?, hasCards: Bool, layout: ShelfLayout, showsScriptedPDFButton: Bool = false) {
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttonActions = [:]
        pageStrip = nil
        selectionList = nil
        previewScroll = nil
        resultOrigin = nil
        guard hasCards else { return }

        let items = selection?.items ?? []
        let count = items.count
        let body = selection?.body ?? .idle
        let content = NSStackView.column([], spacing: 12)
        content.edgeInsets = NSEdgeInsets(top: 15, left: 18, bottom: 0, right: 18)
        addRow(content)
        let summary = settingsLabel(count == 0 ? "渡す形" : "\(count)件選択中",
                                    size: layout.narrowTools ? 12 : 14, weight: .semibold)
        let title = NSStackView.row([summary], spacing: 8)
        let header = NSStackView.row([title, NSView()], spacing: 4)
        if count == 0 {
            title.addArrangedSubview(settingsLabel("カードを選ぶと使えます", size: 12, color: .shelfSecondary))
        } else {
            header.addArrangedSubview(button("選択解除", style: .quiet, .clearSelection))
        }
        header.heightAnchor.constraint(equalToConstant: 28).isActive = true
        content.addRow(header)

        func addList(_ omitted: [OmittedItem], always: Bool = false) {
            guard always || !omitted.isEmpty else { return }
            let list = SelectionList(items: items, omitted: omitted)
            selectionList = list
            content.addRow(list)
        }

        func addFile(_ file: FileResult, count: Int, names: [String] = [], expanded: Bool = false) {
            let origin = fileDragOrigin(for: file, count: count, layout: layout)
            let row = NSStackView.row([], spacing: 8)
            if layout.toolWidth < 402 {
                content.addArrangedSubview(origin)
            } else {
                row.addArrangedSubview(origin)
            }
            if !names.isEmpty {
                let contents = button("中身", style: .quiet, .toggleContents)
                contents.isOn = expanded
                if layout.toolWidth >= 570 && !expanded {
                    let hint = settingsLabel(names.prefix(8).joined(separator: "、") + (names.count > 8 ? "…" : ""),
                                             size: 11, color: .shelfSecondary)
                    hint.maximumNumberOfLines = 2
                    hint.lineBreakMode = .byTruncatingTail
                    hint.toolTip = hint.stringValue
                    hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    let group = NSStackView.column([contents, hint], spacing: 0)
                    group.widthAnchor.constraint(equalToConstant: layout.toolWidth - 430).isActive = true
                    hint.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
                    row.addArrangedSubview(group)
                } else {
                    row.addArrangedSubview(contents)
                }
            }
            row.addArrangedSubview(NSView())
            row.addArrangedSubview(button("戻る", style: .quiet, .cancel))
            content.addRow(row)
        }

        switch body {
        case .idle, .failed:
            if case .failed(let message, let item, let omitted) = body {
                let notice = ShelfNotice(source: "渡す形", title: item, names: [item].compactMap { $0 }, message: message)
                content.addArrangedSubview(ShelfNoticeRow(notice, width: layout.toolWidth, size: 12))
                addList(omitted)
            }
            if case .idle = body, count == 1, let problem = items.first?.problem {
                let notice = ShelfNotice(source: "選択した項目", message: problem.advice)
                content.addArrangedSubview(ShelfNoticeRow(notice, width: layout.toolWidth, size: 12))
            }
            let tiles = ShelfForm.allCases.map { form in
                let offer = form.offer(for: items)
                let tile = ShelfButton(tool: form, detail: offer.detail, target: self, action: #selector(press(_:)))
                tile.isEnabled = offer.isUsable
                if count > 0 && !offer.isUsable { tile.alphaValue = 0.68 }
                return bind(tile, to: .tool(form))
            }
            if layout.toolWidth >= 556 {
                let row = NSStackView.row(tiles, spacing: 8)
                row.distribution = .fillEqually
                content.addRow(row)
            } else {
                let column = NSStackView.column([], spacing: 6)
                for tile in tiles { column.addRow(tile) }
                content.addRow(column)
            }
            let pages = showsScriptedPDFButton ? items.count { $0.isAvailable && $0.material == .html } : 0
            if pages > 0 {
                let run = button(Self.scriptedPDFTitle, .scriptedPDF)
                let notice = "信頼できる HTML だけに使ってください。"
                let hint = settingsLabel(notice, size: 11, color: .shelfSecondary)
                run.toolTip = "選択した HTML \(pages)件のスクリプトを実行します。ネット上の素材は読み込みません。"
                run.setAccessibilityHelp(notice + (run.toolTip ?? ""))
                let width = run.fittingSize.width + hint.fittingSize.width + 12
                if header.fittingSize.width + width + 24 <= layout.toolWidth {
                    let option = NSStackView.row([run, hint], spacing: 6)
                    run.heightAnchor.constraint(equalToConstant: 28).isActive = true
                    header.insertArrangedSubview(option, at: 2)
                    header.insertArrangedSubview(NSView(), at: 3)
                } else if width <= layout.toolWidth {
                    content.addRow(NSStackView.row([run, hint, NSView()], spacing: 6))
                } else {
                    content.addRow(NSStackView.column([run, hint], spacing: 4))
                }
            }
        case .making(let form):
            title.insertArrangedSubview(ProgressMark(), at: 0)
            summary.stringValue = switch form {
            case .pdf: "\(count)件を PDF にしています…"
            case .zip: "\(count)件を ZIP にまとめています…"
            case .text: "\(count)件の文字を読み取っています…"
            }
            if form == .text {
                content.addRow(preview(of: "", layout: layout))
            }
            let row = NSStackView.row([NSView(), button("キャンセル", .cancel)], spacing: 8)
            if form == .text {
                let copy = button("コピー", style: .primary, .copyPreview)
                copy.isEnabled = false
                row.addArrangedSubview(copy)
            }
            content.addRow(row)
        case .text(let product, let format):
            summary.stringValue = product.title
            addList(product.omitted, always: format == .markdown)
            content.addRow(preview(of: product.body(format), layout: layout))
            let actions = NSStackView.row([NSView(), button("キャンセル", .cancel)], spacing: 8)
            let copy = product.omitted.isEmpty ? "コピー" : "\(product.pieces.count)件のみコピー"
            actions.addArrangedSubview(button(copy, style: .primary, .copyPreview))
            let options = NSStackView.row([], spacing: 2)
            if count > 1 {
                for (name, choice) in [("本文のみ", TextProduct.Format.plain), ("Markdown", .markdown)] {
                    let option = button(name, style: choice == format ? .plate : .quiet, .format(choice))
                    option.isSwitch = true
                    option.isOn = choice == format
                    options.addArrangedSubview(option)
                }
            } else if product.note != nil {
                options.addArrangedSubview(button("HTML ファイルにする", .html))
            }
            if !options.arrangedSubviews.isEmpty {
                if options.fittingSize.width + actions.fittingSize.width + 12 > layout.toolWidth {
                    content.addArrangedSubview(options)
                } else {
                    actions.insertArrangedSubview(options, at: 0)
                }
            }
            content.addRow(actions)
        case .pdf(let product):
            let included = count - product.omitted.count
            summary.stringValue = (included == count ? "" : "\(count)件中") + "\(included)件を PDF にしました"
            addList(product.omitted)
            addFile(product.file, count: product.pageCount)
            let strip = PageStrip(product)
            pageStrip = strip
            content.addRow(strip)
            if product.scriptFailed || product.missingWebResources {
                let message = product.scriptFailed
                    ? "一部の JavaScript を実行できませんでした。スクリプトや必要な素材が手元にあるか確認してください。"
                    : "一部の素材を読み取れませんでした。クイックルックでフォルダの許可を確認してください。"
                let notice = ShelfNotice(source: "HTML", message: message)
                content.addArrangedSubview(ShelfNoticeRow(notice, width: layout.toolWidth, size: 12))
            }
        case .zip(let archive, let expanded):
            summary.stringValue = "\(count)件を ZIP にまとめました"
            addFile(.zip(archive), count: count, names: archive.names, expanded: expanded)
            if expanded {
                let names = archive.names.enumerated().map { "\($0.offset + 1). \($0.element.singleLineFilename)" }
                content.addRow(preview(of: names.joined(separator: "\n"), layout: layout))
            }
        case .html(let html):
            summary.stringValue = "HTML ファイルにしました"
            addFile(html, count: 1)
        }
        if header.fittingSize.width > layout.toolWidth {
            title.removeFromSuperview()
            summary.font = .systemFont(ofSize: 12, weight: .semibold)
            summary.toolTip = summary.stringValue
            summary.lineBreakMode = .byTruncatingTail
            summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            title.widthAnchor.constraint(lessThanOrEqualToConstant: layout.toolWidth).isActive = true
            content.insertArrangedSubview(title, at: 0)
            content.setCustomSpacing(0, after: title)
        }
        let separator = NSBox()
        separator.boxType = .custom
        separator.borderWidth = 0
        separator.fillColor = .shelfLine
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        addRow(separator)
    }

    private func fileDragOrigin(for result: FileResult, count: Int, layout: ShelfLayout) -> ShelfDragOriginView {
        let origin = ShelfDragOriginView()
        resultOrigin = origin
        let image = NSWorkspace.shared.icon(for: result.type)
        let icon = NSImageView(image: image)
        icon.unregisterDraggedTypes()
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = settingsLabel(result.name, size: 15, weight: .semibold)
        name.lineBreakMode = .byTruncatingMiddle
        name.toolTip = result.name
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let format = result.type == .zip ? "ZIP" : result.type == .pdf ? "PDF" : "HTML"
        let unit = result.type == .pdf ? "\(count)ページ" : "\(count)件収録"
        let entries = result.type == .html ? "" : "（\(unit)）"
        let action = layout.compactTools ? "ドラッグしてコピー" : "何度でもドラッグしてコピー"
        let detail = entries.isEmpty ? action : unit + "・" + (layout.narrowTools ? "ドラッグ" : action)
        let hint = settingsLabel(detail, size: 11, color: .shelfSecondary)
        hint.toolTip = detail
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NSStackView.column([name, hint], spacing: 3)
        let grip = settingsIcon("circle.grid.3x3.fill", size: 12)
        grip.unregisterDraggedTypes()
        let content = NSStackView.row([icon, labels, NSView(), grip])
        origin.drawsPlate = true
        origin.embed(content, horizontal: 12, vertical: 9)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
            origin.widthAnchor.constraint(equalToConstant: min(layout.toolWidth, layout.toolWidth < 490 ? 262 : 350)),
        ])
        origin.setAccessibilityElement(true)
        origin.setAccessibilityRole(.group)
        origin.setAccessibilityLabel("\(result.name) をドラッグしてコピー")
        origin.setAccessibilityValue("\(format) 1件\(entries)")
        origin.onDragOut = { [weak self, weak origin] event in
            guard let self, let origin, origin.isDescendant(of: self) else { return }
            onDragResult?(result, ShelfDragPreview(title: "\(format) 1件をコピー", detail: result.name + entries, papers: [CardPaper(icon: image)]), event)
        }
        return origin
    }

    private func preview(of text: String, layout: ShelfLayout) -> NSScrollView {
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
        scroll.heightAnchor.constraint(equalToConstant: layout.compactTools ? 90 : 122).isActive = true
        return scroll
    }
}
