import AppKit

private final class CatSeriesList: NSStackView {
    private var choices: [CatDesign: (button: NSButton, mark: NSImageView)] = [:]

    func addSeries(_ design: CatDesign, shelf: NSView, menuBar: NSView, choose: @escaping () -> Void) {
        let label = settingsLabel(design.title, size: 16, weight: .semibold)
        let mark = settingsIcon("circle", size: 17)
        let column = NSStackView.column([], spacing: 20)
        column.addRow(NSStackView.row([label, NSView(), mark]))
        column.addRow(menuBar)
        let button = SettingsButton(design.title, content: NSStackView.row([shelf, column], spacing: 24), fill: .settingsCard,
                                    radius: 16, padding: 14) { [weak self] in
            self?.select(design)
            choose()
        }
        button.setButtonType(.radio)
        choices[design] = (button, mark)
        addRow(button)
    }

    func select(_ design: CatDesign) {
        for (option, choice) in choices {
            let selected = option == design
            choice.button.state = selected ? .on : .off
            choice.mark.image = NSImage(systemSymbolName: selected ? "checkmark.circle.fill" : "circle",
                                        accessibilityDescription: nil)
            choice.mark.contentTintColor = selected ? .controlAccentColor : .tertiaryLabelColor
        }
    }
}

extension SettingsWindow {
    func showCats() {
        let selected = preferences.catDesign
        let reset = resetButton(enabled: selected != .classic, action: #selector(resetCats))
        heading(page.title, control: reset)
        note("シェルフの猫とメニューバーのアイコンが一緒に変わります。毛並みはそのままです。")

        let list = CatSeriesList()
        list.orientation = .vertical
        list.spacing = 10
        for design in CatDesign.allCases {
            list.addSeries(design, shelf: shelfCats(design), menuBar: menuBarCats(design)) { [unowned self] in
                updateShelf { $0.catDesign = design }
                reset.isEnabled = design != .classic
            }
        }
        list.select(selected)

        content.addRow(list)
        note("手元が空のとき、メニューバーの猫は眠っています。項目を置くと目を開けて件数を表示します。")
    }

    @objc private func resetCats() {
        updateShelf { $0.catDesign = .classic }
        render()
    }

    private func shelfCats(_ design: CatDesign) -> NSView {
        let image = NSImage(size: NSSize(width: 212, height: 98), flipped: false) { bounds in
            MainActor.assumeIsolated {
                // The cheeks of wool and paper are wider.
                CatHead(coat: .kuro, design: design).draw(at: NSPoint(x: bounds.midX, y: 6.5), scale: design == .classic ? 0.82 : 0.72)
                for (coat, x) in [(Coat.chatora, 29.0), (.mike, 183.0)] {
                    CatHead(coat: coat, design: design).draw(at: NSPoint(x: x, y: 8), scale: 0.39)
                }
            }
            return true
        }
        return NSImageView(image: image)
    }

    private func menuBarCats(_ design: CatDesign) -> NSView {
        func icon(asleep: Bool) -> NSImageView {
            let view = NSImageView(image: design.menuBarImage(asleep: asleep))
            view.imageScaling = .scaleProportionallyUpOrDown
            view.contentTintColor = .labelColor
            view.widthAnchor.constraint(equalToConstant: 34).isActive = true
            view.heightAnchor.constraint(equalToConstant: 34).isActive = true
            return view
        }
        let divider = NSBox()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let left = NSView(), right = NSView()
        let awake = icon(asleep: false)
        let row = NSStackView.row([left, icon(asleep: true), divider, awake,
                                   settingsLabel("3", size: 21), right], spacing: 20)
        row.distribution = .fill
        row.setCustomSpacing(3, after: awake)
        left.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        return row
    }
}
