import AppKit

private extension ToolInput {
    var sample: (name: String, description: String) {
        switch self {
        case .png: ("朝の稜線.png", "PNG 画像")
        case .jpeg: ("朝の稜線.jpg", "JPEG 画像")
        case .heic: ("朝の稜線.heic", "HEIC 画像")
        case .text: ("選択したテキスト", "湖畔に朝の光が差し込んだ。")
        case .web: ("Web リンク", "https://example.com/lake")
        case .txt: ("メモ.txt", "テキストファイル")
        case .html: ("ページ.html", "HTML ファイル")
        case .other: ("旅のしおり.pdf", "PDF ファイル")
        case .multiple: ("3件を選択", "テキスト・Web リンク・ページ.html")
        }
    }

    var hint: String {
        switch self {
        case .png, .jpeg, .heic: "Finder などから置いた画像が対象です。形式ごとに表示を変更できます。"
        case .text: "ペーストしたテキストや、ドラッグした選択範囲が対象です。左端をドラッグするか矢印で並べ替えます。"
        case .web: "Web リンクとして受け取った項目が対象です。URL に見える文字列は「テキスト」で設定できます。"
        case .txt, .html, .other: "Finder などから置いたファイルが対象です。ペーストした文字列は「テキスト」で設定できます。"
        case .multiple: "2件以上選ぶと、選択した項目に対応するツールだけが表示されます。"
        }
    }
}

extension SettingsWindow {
    func showAssignment(_ input: ToolInput) {
        let formats = page.inputs
        if formats.count > 1 {
            let control = NSSegmentedControl(labels: formats.map(\.title), trackingMode: .selectOne,
                                             target: self, action: #selector(formatChanged))
            control.setAccessibilityLabel("ファイル形式")
            control.selectedSegment = formats.firstIndex(of: input)!
            heading(page.title, control: control)
        } else {
            heading(page.title)
        }
        let order = tools.order(for: input)
        let visible = tools.visible(for: input)
        content.addRow(preview(input, visible: visible))
        let defaults = ToolSettings()
        let changed = order != defaults.order(for: input) || visible != defaults.visible(for: input)
        section("表示するツール", trailing: resetButton(enabled: changed, action: #selector(reset)))
        let rows = order.enumerated().map { index, tool in
            var views: [NSView] = []
            if order.count > 1 {
                views.append(ReorderHandle { [unowned self] offset in
                    let destination = index + offset
                    if order.indices.contains(destination) { tools.move(tool, to: destination, for: input) }
                })
            }
            let summary = tool.setting(in: tools) ?? tool.info.summary
            let link = NSStackView.row([
                tool.badge(), settingsLabel(tool.title, weight: .semibold), NSView(),
                settingsLabel(summary, size: 12, weight: .regular, color: .secondaryLabelColor),
                settingsIcon("chevron.right", size: 11),
            ], spacing: 8)
            let button = SettingsButton(tool.title + "の詳細", content: link) { [unowned self] in openDetails(tool) }
            views.append(button)
            if order.count > 1 {
                for offset in [-1, 1] {
                    let name = offset < 0 ? "上" : "下"
                    let arrow = settingsIcon(offset < 0 ? "chevron.up" : "chevron.down", size: 11)
                    let move = SettingsButton("「\(tool.title)」を\(name)へ移動", content: arrow, padding: 2) {
                        [unowned self] in tools.move(tool, to: index + offset, for: input)
                    }
                    move.isEnabled = order.indices.contains(index + offset)
                    move.alphaValue = move.isEnabled ? 1 : 0.3
                    move.toolTip = name + "へ移動"
                    views.append(move)
                }
            }
            let control = toggle("「\(tool.title)」を表示", isOn: visible.contains(tool), action: #selector(visibilityChanged))
            control.tag = index
            views.append(control)
            let row = NSStackView.row(views, spacing: 8)
            row.distribution = .fill
            row.setCustomSpacing(12, after: button)
            return row
        }
        group(rows)
        note(input.hint)
    }

    private func preview(_ input: ToolInput, visible: [ShelfTool]) -> NSView {
        let sample = input.sample
        let grip = NSBox()
        grip.boxType = .custom
        grip.borderWidth = 0
        grip.cornerRadius = 2
        grip.fillColor = NSColor.labelColor.withAlphaComponent(0.2)
        grip.widthAnchor.constraint(equalToConstant: 36).isActive = true
        grip.heightAnchor.constraint(equalToConstant: 4).isActive = true
        let info = NSStackView.column([
            settingsLabel(sample.name, weight: .semibold),
            settingsLabel(sample.description, size: 12, weight: .regular, color: .secondaryLabelColor),
        ], spacing: 4)
        let icon = settingsIcon(page.icon.0, color: page.icon.1, size: 28)
        let example = NSStackView.row([icon, info, NSView()], spacing: 12)
        let actions = NSStackView.row([], spacing: 8)
        for tool in visible {
            let label = NSStackView.row([
                settingsIcon(tool.info.symbol, color: tool.info.color, size: 12),
                settingsLabel(tool.title, size: 12, weight: .semibold),
            ], spacing: 5)
            let button = SettingsButton(tool.title + "の詳細", content: label,
                                        fill: .settingsCard,
                                        radius: 15, padding: 8) { [unowned self] in openDetails(tool) }
            actions.addArrangedSubview(button)
        }
        if visible.isEmpty {
            actions.addArrangedSubview(settingsLabel("表示するツールはありません", size: 12, color: .secondaryLabelColor))
        }
        let stack = NSStackView.column([grip, example, actions], spacing: 12, alignment: .centerX)
        stack.edgeInsets = NSEdgeInsets(top: 9, left: 20, bottom: 14, right: 20)
        example.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        actions.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let preview = ShelfPreview(content: stack)
        preview.setAccessibilityLabel("シェルフのプレビュー")
        return preview
    }

    @objc private func formatChanged(_ sender: NSSegmentedControl) {
        navigate(to: page, input: page.inputs[sender.selectedSegment])
    }

    @objc private func visibilityChanged(_ sender: NSSwitch) {
        guard let input = currentInput else { return }
        let tool = tools.order(for: input)[sender.tag]
        tools.setVisible(sender.state == .on, tool: tool, for: input)
    }
}

private final class ReorderHandle: NSImageView {
    private let move: (Int) -> Void
    private var start: CGFloat = 0

    init(move: @escaping (Int) -> Void) {
        self.move = move
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "ドラッグで並べ替え")
        contentTintColor = .secondaryLabelColor
        toolTip = "ドラッグで並べ替え"
        widthAnchor.constraint(equalToConstant: 20).isActive = true
        heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow.y
        superview?.wantsLayer = true
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let row = superview else { return }
        let distance = event.locationInWindow.y - start
        row.layer?.zPosition = 1
        row.layer?.setAffineTransform(.init(translationX: 0, y: row.isFlipped ? -distance : distance))
        row.alphaValue = 0.7
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.pop()
        guard let row = superview else { return }
        row.layer?.setAffineTransform(.identity)
        row.layer?.zPosition = 0
        row.alphaValue = 1
        let offset = Int(((start - event.locationInWindow.y) / row.bounds.height).rounded())
        if offset != 0 { move(offset) }
    }
}
