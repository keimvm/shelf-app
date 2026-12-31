import AppKit

private final class CatSeriesGrid: NSGridView {
    private var choices: [CatDesign: (button: NSButton, mark: NSImageView)] = [:]

    func addSeries(_ design: CatDesign, shelf: NSView, menuBar: NSView, choose: @escaping () -> Void) {
        let label = settingsLabel(design.title, size: 16, weight: .semibold)
        let mark = settingsIcon("circle", size: 17)
        let column = NSStackView.column([], spacing: 12, alignment: .centerX)
        column.addRow(NSStackView.row([label, NSView(), mark]))
        column.addArrangedSubview(shelf)
        column.addRow(menuBar)
        let button = SettingsButton(design.title, content: column, fill: .settingsCard, radius: 16, padding: 14) { [weak self] in
            self?.select(design)
            choose()
        }
        button.setButtonType(.radio)
        let index = choices.count
        cell(atColumnIndex: index % numberOfColumns, rowIndex: index / numberOfColumns).contentView = button
        if let other = choices.values.first {
            button.widthAnchor.constraint(equalTo: other.button.widthAnchor).isActive = true
        }
        choices[design] = (button, mark)
    }

    // Arrow keys select a neighboring preview without wrapping at the edge of the grid.
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let window, let button = window.firstResponder as? NSButton,
              let current = cell(for: button), let column = current.column, let row = current.row else {
            return super.keyDown(with: event)
        }
        var x = index(of: column), y = index(of: row)
        switch event.specialKey {
        case .leftArrow: x -= 1
        case .rightArrow: x += 1
        case .upArrow: y -= 1
        case .downArrow: y += 1
        default: return super.keyDown(with: event)
        }
        guard (0..<numberOfColumns).contains(x), (0..<numberOfRows).contains(y),
              let next = cell(atColumnIndex: x, rowIndex: y).contentView as? NSButton else { return }
        window.makeFirstResponder(next)
        next.performClick(nil)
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

        // Keep all four radio buttons in one group, with both menu bar states visible for every series.
        let grid = CatSeriesGrid(numberOfColumns: 2, rows: (CatDesign.allCases.count + 1) / 2)
        grid.columnSpacing = 12
        grid.rowSpacing = 12
        grid.xPlacement = .fill
        grid.yPlacement = .fill
        for design in CatDesign.allCases {
            grid.addSeries(design, shelf: shelfCats(design), menuBar: menuBarCats(design)) { [unowned self] in
                updateShelf { $0.catDesign = design }
                reset.isEnabled = design != .classic
            }
        }
        grid.select(selected)

        content.addRow(grid)
        note("手元が空のとき、メニューバーの猫は眠っています。項目を置くと目を開けて件数を表示します。")
        // The previews replace the previous page after the panel built its key view loop.
        window?.recalculateKeyViewLoop()
    }

    @objc private func resetCats() {
        updateShelf { $0.catDesign = .classic }
        render()
    }

    private func shelfCats(_ design: CatDesign) -> NSView {
        let image = NSImage(size: NSSize(width: 212, height: 98), flipped: false) { bounds in
            MainActor.assumeIsolated {
                // Allow room for the rounder cheeks beside the two small cats.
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
