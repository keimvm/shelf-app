import AppKit

private final class CatSeriesList: NSStackView {
    override var isFlipped: Bool { true }
    private var choices: [CatDesign: (button: NSButton, mark: NSImageView)] = [:]

    func addSeries(_ design: CatDesign, previews: NSView, choose: @escaping () -> Void) {
        let label = settingsLabel(design.title, size: 16, weight: .semibold)
        let mark = settingsIcon("circle", size: 17)
        let column = NSStackView.column([], spacing: 8)
        column.addRow(NSStackView.row([label, NSView(), mark]))
        column.addRow(previews)
        let button = SettingsButton(design.title, content: column, fill: .settingsCard,
                                    radius: 16, padding: 18) { [weak self] in
            self?.select(design)
            choose()
        }
        button.setButtonType(.radio)
        choices[design] = (button, mark)
        addRow(button)
    }

    func reveal(_ design: CatDesign) {
        if let button = choices[design]?.button { button.scrollToVisible(button.bounds) }
    }

    /// Keep the list under the pointer when the choice changes.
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
        list.spacing = 12
        for design in CatDesign.allCases {
            list.addSeries(design, previews: previews(for: design)) { [unowned self] in
                updateShelf { $0.catDesign = design }
                reset.isEnabled = design != .classic
            }
        }
        list.select(selected)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = list
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: min(list.fittingSize.height, 408)),
        ])
        content.addRow(scroll)
        note("手元が空のとき、メニューバーの猫は眠っています。項目を置くと目を開けて件数を表示します。")

        window?.contentView?.layoutSubtreeIfNeeded()
        list.reveal(selected)
    }

    @objc private func resetCats() {
        updateShelf { $0.catDesign = .classic }
        render()
    }

    private func previews(for design: CatDesign) -> NSView {
        let shelf = shelfCats(design)
        let menu = menuBarCats(design)
        let previews = NSStackView.row([shelf, divider(height: 88), menu])
        previews.distribution = .fill
        shelf.widthAnchor.constraint(equalTo: menu.widthAnchor).isActive = true
        return previews
    }

    private func divider(height: CGFloat) -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: height).isActive = true
        return line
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
        let left = NSView(), right = NSView()
        let awake = icon(asleep: false)
        let row = NSStackView.row([left, icon(asleep: true), divider(height: 24), awake,
                                   settingsLabel("3", size: 21), right], spacing: 20)
        row.distribution = .fill
        row.setCustomSpacing(3, after: awake)
        left.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        return row
    }
}
