import AppKit

extension SettingsWindow {
    func showCats() {
        let standard = preferences.catDesign == .classic && preferences.menuBarCatDesign == .classic
        heading(page.title, control: resetButton(enabled: !standard, action: #selector(resetCats)))

        designs("シェルフの猫", selected: preferences.catDesign, preview: shelfCats) { [unowned self] design in
            updateShelf { $0.catDesign = design }
        }
        note("手元と作業場の猫の顔が変わります。毛並みはそのままです。")

        designs("メニューバーアイコン", selected: preferences.menuBarCatDesign, preview: menuBarCats) { [unowned self] design in
            preferences.menuBarCatDesign = design
            onMenuBarDesignChanged?()
        }
        note("手元が空のときは眠り、項目を置くと目を開けて件数を表示します。")
    }

    @objc private func resetCats() {
        updateShelf { $0.catDesign = .classic }
        preferences.menuBarCatDesign = .classic
        onMenuBarDesignChanged?()
        render()
    }

    private func designs(_ title: String, selected: CatDesign, preview: (CatDesign) -> NSView,
                         choose: @escaping (CatDesign) -> Void) {
        section(title)
        let buttons = CatDesign.allCases.map { design in
            let chosen = design == selected
            let label = settingsLabel(design.title, size: 14, weight: .semibold)
            let column = NSStackView.column([preview(design), label], spacing: 10, alignment: .centerX)
            let button = SettingsButton("\(title)、\(design.title)", content: column, fill: .settingsCard,
                                        radius: 16, padding: 16) { [unowned self] in
                guard !chosen else { return }
                choose(design)
                render()
            }
            button.setButtonType(.radio)
            button.state = chosen ? .on : .off
            let mark = settingsIcon(chosen ? "checkmark.circle.fill" : "circle",
                                    color: chosen ? .controlAccentColor : .tertiaryLabelColor, size: 17)
            mark.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(mark)
            mark.topAnchor.constraint(equalTo: button.topAnchor, constant: 12).isActive = true
            mark.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -12).isActive = true
            return button
        }
        let row = NSStackView.row(buttons, spacing: 12)
        row.distribution = .fillEqually
        content.addRow(row)
    }

    private func shelfCats(_ design: CatDesign) -> NSView {
        let image = NSImage(size: NSSize(width: 224, height: 122), flipped: false) { bounds in
            MainActor.assumeIsolated {
                for (coat, x) in [(Coat.chatora, 30.0), (.mike, 194.0)] {
                    CatHead(coat: coat, design: design).draw(at: NSPoint(x: x, y: 13), scale: 0.44)
                }
                CatHead(coat: .kuro, design: design).draw(at: NSPoint(x: bounds.midX, y: 8), scale: 0.92)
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
        divider.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let awake = NSStackView.row([icon(asleep: false), settingsLabel("3", size: 21)], spacing: 3)
        let row = NSStackView.row([icon(asleep: true), divider, awake], spacing: 20)
        row.heightAnchor.constraint(equalToConstant: 62).isActive = true
        return row
    }
}
