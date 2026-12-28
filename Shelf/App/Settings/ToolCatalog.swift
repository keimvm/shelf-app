import AppKit

extension SettingsWindow {
    func showCatalog() {
        let tools = shelf.toolSettings
        heading(page.title, control: resetButton(enabled: tools != ToolSettings(), action: #selector(resetTools)))
        group(ShelfForm.allCases.map { form in
            NSStackView.row([form.badge(), NSStackView.column([settingsLabel(form.title, weight: .semibold),
                                         settingsLabel(form.info.summary, size: 12, color: .secondaryLabelColor)], spacing: 3),
                  NSView()])
        }, rowHeight: 56)

        section("HTML の PDF 作成")
        let scripts = toggle(isOn: tools.showsScriptedPDFButton, action: #selector(scriptButtonChanged))
        group([option("「\(ToolPane.scriptedPDFTitle)」ボタンを表示", icon: "chevron.left.forwardslash.chevron.right",
                      control: scripts)], rowHeight: 48)
        note("HTML を選ぶと表示されます。JavaScript はこのボタンを押したときだけ実行します。")

        section("ファイル名")
        let names = NSPopUpButton()
        names.addItems(withTitles: HTMLFilename.allCases.map(\.rawValue))
        names.selectItem(withTitle: tools.htmlFilename.rawValue)
        names.target = self
        names.action = #selector(filenameChanged)
        let control = toggle(isOn: tools.includesExtension, action: #selector(extensionChanged))
        group([option("HTML のファイル名", icon: "doc", control: names),
               option("名前のコピーに拡張子を含める", icon: "textformat", control: control)], rowHeight: 48)
        note("置いた文章は「テキストにする」から HTML にできます。元のファイルの名前はカードの右クリックでコピーできます。")
    }

    @objc private func scriptButtonChanged(_ sender: NSSwitch) {
        updateShelf { $0.toolSettings.showsScriptedPDFButton = sender.state == .on }
        render()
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
