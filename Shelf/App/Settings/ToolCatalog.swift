import AppKit

extension ToolInput {
    var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        case .text: "文章"
        case .web: "Web リンク"
        case .txt: "TXT"
        case .html: "HTML"
        case .other: "その他"
        case .multiple: "複数選択"
        }
    }
}

extension ShelfTool {
    var info: (symbol: String, color: NSColor, summary: String, explanation: String) {
        switch self {
        case .text:
            ("text.alignleft", .systemTeal, "文章を確認してコピーします。",
             "ペーストした文章やドラッグした選択範囲を、改行を保ってコピーできます。Finder から置いた TXT ファイルは対象外です。")
        case .html:
            ("chevron.left.forwardslash.chevron.right", .systemOrange, "文章を HTML として取り出せます。",
             "選んだ文章をそのまま HTML ファイルにします。タグは追加しません。同じ結果を繰り返しドラッグできます。")
        case .markdown:
            ("arrow.down.doc", .systemIndigo, "引用や出典を選択順にまとめます。",
             "2件以上選ぶと、文章を引用、Web リンクを出典、HTML ファイルをコードとしてまとめます。コピーの前に除外した項目を確認できます。")
        case .zip:
            ("doc.zipper", .systemPurple, "選んだ項目を1つの ZIP にします。",
             "2件以上、合計64 MiB までのファイルを選択順にまとめます。同名のファイルには連番を付けます。フォルダやシンボリックリンクが含まれると作成できません。")
        case .copyLink:
            ("link", .systemBlue, "リンク先の URL をコピーします。",
             "Web リンクの URL だけをコピーします。リンク先のページは開きません。文字列として届いた URL は文章として扱います。")
        case .copyName:
            ("doc.on.doc", .systemGray, "ファイルの名前だけをコピーします。",
             "Finder などから置いたファイルの名前をコピーします。フォルダの場所は含めません。ファイルの中身は読みません。")
        }
    }

    func setting(in settings: ToolSettings) -> String? {
        switch self {
        case .html: settings.htmlFilename.rawValue
        case .copyName: settings.includesExtension ? "拡張子あり" : "拡張子なし"
        default: nil
        }
    }

    @MainActor
    func badge(size: CGFloat = 34) -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.fillColor = info.color
        box.cornerRadius = size * 0.27
        box.contentViewMargins = .zero
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: size * 0.49, weight: .medium)
        icon.contentTintColor = .white
        box.contentView = icon
        box.widthAnchor.constraint(equalToConstant: size).isActive = true
        box.heightAnchor.constraint(equalToConstant: size).isActive = true
        return box
    }
}

extension SettingsWindow: NSSearchFieldDelegate {
    var tools: ToolSettings {
        get { shelf.toolSettings }
        set {
            preferences.toolSettings = newValue
            shelf.toolSettings = newValue
            render()
        }
    }

    func openDetails(_ tool: ShelfTool) {
        detail = tool
        render()
    }

    func showCatalog() {
        heading(page.title, control: search)
        let filter = NSSegmentedControl(labels: ["すべて", "設定あり"], trackingMode: .selectOne,
                                        target: self, action: #selector(filterChanged))
        filter.selectedSegment = onlyConfigurable ? 1 : 0
        filter.setAccessibilityLabel("表示するツール")
        content.addArrangedSubview(filter)
        content.addRow(catalog)
        updateCatalog()
    }

    @objc private func filterChanged(_ sender: NSSegmentedControl) {
        onlyConfigurable = sender.selectedSegment == 1
        updateCatalog()
    }

    func controlTextDidChange(_ notification: Notification) {
        updateCatalog()
    }

    private func updateCatalog() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = ShelfTool.allCases.filter { tool in
            if onlyConfigurable && tool.setting(in: tools) == nil { return false }
            if query.isEmpty { return true }
            let inputs = ToolInput.allCases.filter { $0.tools.contains(tool) }
            let pages = Page.allCases.filter { $0.inputs.contains(where: inputs.contains) }
            let extensions = inputs.flatMap(\.fileExtensions).map { "." + $0 }
            let keywords = [tool.title, tool.info.summary] + inputs.map(\.title) + pages.map(\.title) + extensions
            return keywords.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        catalog.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if results.isEmpty {
            catalog.addArrangedSubview(settingsLabel("該当するツールはありません。", color: .secondaryLabelColor))
            let clear = NSButton(title: "絞り込みを解除", target: self, action: #selector(clearFilter))
            catalog.addArrangedSubview(clear)
        }
        for index in stride(from: 0, to: results.count, by: 2) {
            let row = NSStackView.row(results.dropFirst(index).prefix(2).map(toolCard))
            row.distribution = .fillEqually
            catalog.addRow(row)
        }
    }

    @objc private func clearFilter() {
        search.stringValue = ""
        onlyConfigurable = false
        render()
    }

    private func toolCard(_ tool: ShelfTool) -> NSView {
        let title = NSStackView.row([
            tool.badge(), settingsLabel(tool.title, weight: .semibold), NSView(), settingsIcon("chevron.right", size: 11),
        ], spacing: 7)
        let stack = NSStackView.column([], spacing: 8)
        stack.addRow(title)
        stack.addArrangedSubview(settingsLabel(tool.info.summary, size: 12, weight: .regular, color: .secondaryLabelColor))
        if let value = tool.setting(in: tools) {
            stack.addArrangedSubview(NSStackView.row([
                settingsIcon("slider.horizontal.3", color: .systemBlue, size: 11),
                settingsLabel(value, size: 12, color: .systemBlue),
            ], spacing: 5))
        }
        stack.addArrangedSubview(NSView())
        let button = SettingsButton(tool.title, content: stack, fill: .settingsCard, radius: 16, padding: 14) {
            [unowned self] in openDetails(tool)
        }
        button.heightAnchor.constraint(equalToConstant: 114).isActive = true
        button.setAccessibilityHelp(tool.info.summary)
        return button
    }

    func showDetails(_ tool: ShelfTool) {
        heading(tool.title, back: true)
        let explanation = NSTextField(wrappingLabelWithString: tool.info.explanation)
        explanation.font = .systemFont(ofSize: 13)
        explanation.preferredMaxLayoutWidth = 445
        let info = NSStackView.row([tool.badge(size: 54), explanation], spacing: 16)
        content.addRow(info)
        let (source, output) = example(for: tool)
        let example = NSStackView.row([
            NSView(), settingsLabel(source, weight: .semibold), settingsIcon("arrow.right"),
            settingsLabel(output, weight: .semibold), NSView(),
        ], spacing: 24)
        example.arrangedSubviews[0].widthAnchor.constraint(equalTo: example.arrangedSubviews[4].widthAnchor).isActive = true
        example.heightAnchor.constraint(equalToConstant: 76).isActive = true
        content.addRow(SettingsCard(example, tint: tool.info.color.withAlphaComponent(0.12)))
        if let setting = tool.setting(in: tools) {
            section("共通設定", trailing: resetButton(enabled: setting != tool.setting(in: ToolSettings())))
            if tool == .html {
                let file = NSPopUpButton()
                file.addItems(withTitles: HTMLFilename.allCases.map(\.rawValue))
                file.selectItem(withTitle: setting)
                file.target = self
                file.action = #selector(filenameChanged)
                group([option("ファイル名", icon: "doc", control: file)])
                note("次に HTML ファイルを作るときから使います。")
            } else {
                let control = toggle("拡張子を含める", isOn: tools.includesExtension, action: #selector(extensionChanged))
                group([option("拡張子を含める", icon: "textformat", control: control)])
                note("このツールを使うすべての形式に反映されます。")
            }
        } else {
            note("このツールには個別の設定はありません。")
        }
        section("対応する種類")
        let links = NSStackView.row([], spacing: 7)
        for input in ToolInput.allCases where input.tools.contains(tool) {
            let visible = tools.visible(for: input).contains(tool)
            let button = SettingsButton(input.title, content: NSStackView.row([
                settingsLabel(input.title, size: 12, color: visible ? .systemBlue : .labelColor),
                settingsIcon(visible ? "checkmark" : "chevron.right", color: visible ? .systemBlue : .secondaryLabelColor, size: 10),
            ], spacing: 4), fill: visible ? NSColor.systemBlue.withAlphaComponent(0.12) : .settingsCard,
                radius: 15, padding: 8) { [unowned self] in
                    if let destination = Page.allCases.first(where: { $0.inputs.contains(input) }) {
                        navigate(to: destination, input: input)
                    }
                }
            button.setAccessibilityValue(visible ? "表示中" : "非表示")
            links.addArrangedSubview(button)
        }
        content.addArrangedSubview(links)
        note("表示中の種類にはチェックが付きます。種類を選ぶと割り当てを変更できます。")
        if page != .catalog {
            let catalogButton = SettingsButton("ツール管理を開く", content: settingsLabel("ツール管理を開く", color: .linkColor)) {
                [unowned self] in navigate(to: .catalog)
            }
            content.addArrangedSubview(catalogButton)
        }
    }

    private func example(for tool: ShelfTool) -> (String, String) {
        switch tool {
        case .text: ("選択した文章", "確認してコピー")
        case .html: ("選択した文章", tools.htmlFilename.rawValue)
        case .markdown: ("引用 ＋ 出典", "Markdown")
        case .zip: ("画像 ＋ PDF", FileResult.zipName)
        case .copyName: ("資料.txt", tools.includesExtension ? "資料.txt" : "資料")
        case .copyLink: ("Web リンク", "https://example.com")
        }
    }

    func resetButton(enabled: Bool) -> NSButton {
        let button = NSButton(title: "標準に戻す", target: self, action: #selector(reset))
        button.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.isEnabled = enabled
        return button
    }

    @objc private func reset() {
        let defaults = ToolSettings()
        switch detail {
        case .html: tools.htmlFilename = defaults.htmlFilename
        case .copyName: tools.includesExtension = defaults.includesExtension
        default:
            if let input = currentInput { tools.reset(input) }
        }
    }

    @objc private func filenameChanged(_ sender: NSPopUpButton) {
        tools.htmlFilename = HTMLFilename.allCases[sender.indexOfSelectedItem]
    }

    @objc private func extensionChanged(_ sender: NSSwitch) {
        tools.includesExtension = sender.state == .on
    }
}
