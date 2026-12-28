import AppKit

extension SettingsWindow {
    func showCatalog() {
        heading(page.title)
        note("カードを選ぶと、それぞれのボタンに選んだ項目の渡し方が表示されます。")
        group(ShelfForm.allCases.map { form in
            NSStackView.row([form.badge(), NSStackView.column([settingsLabel(form.title, weight: .semibold),
                                         settingsLabel(form.info.summary, size: 12, color: .secondaryLabelColor)], spacing: 3),
                  NSView()])
        }, rowHeight: 64)
        let tools = shelf.toolSettings
        section("ファイル名", trailing: resetButton(enabled: tools != ToolSettings(), action: #selector(resetTools)))
        let names = NSPopUpButton()
        names.addItems(withTitles: HTMLFilename.allCases.map(\.rawValue))
        names.selectItem(withTitle: tools.htmlFilename.rawValue)
        names.target = self
        names.action = #selector(filenameChanged)
        let control = toggle(isOn: tools.includesExtension, action: #selector(extensionChanged))
        group([option("HTML のファイル名", icon: "doc", control: names),
               option("名前のコピーに拡張子を含める", icon: "textformat", control: control)])
        note("置いた文章は「テキストにする」から HTML にできます。元のファイルの名前はカードの右クリックでコピーできます。")
    }

    @objc private func filenameChanged(_ sender: NSPopUpButton) {
        guard let name = sender.titleOfSelectedItem, let filename = HTMLFilename(rawValue: name) else { return }
        updateShelf { $0.toolSettings.htmlFilename = filename }
        render()
    }

    @objc private func extensionChanged(_ sender: NSSwitch) {
        updateShelf { $0.toolSettings.includesExtension = sender.state == .on }
        render()
    }

    @objc private func resetTools() {
        updateShelf { $0.toolSettings = ToolSettings() }
        render()
    }
}
