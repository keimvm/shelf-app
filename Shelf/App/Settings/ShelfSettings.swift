import AppKit

extension SettingsWindow {
    func showShelf() {
        let layout = preferences.shelfLayout
        heading(page.title, control: resetButton(enabled: layout != ShelfLayout(), action: #selector(resetSize)))
        let sample = ShelfSizeSample(layout: layout)
        content.addRow(ShelfPreview(content: sample, size: sample.frame.size, radius: 11))

        let dimensions = "基本サイズ  \(Int(layout.size.width)) × \(Int(layout.size.height)) pt"
        section("サイズ", trailing: settingsLabel(dimensions, size: 12, color: .secondaryLabelColor))
        let columns = NSSegmentedControl(labels: ShelfLayout.columnRange.map { "\($0)枚" }, trackingMode: .selectOne,
                                         target: self, action: #selector(changeColumns))
        columns.selectedSegment = layout.columns - ShelfLayout.columnRange.lowerBound
        let sizes = NSSegmentedControl(labels: ShelfLayout.CardSize.allCases.map(\.label), trackingMode: .selectOne,
                                       target: self, action: #selector(changeCardSize))
        sizes.selectedSegment = ShelfLayout.CardSize.allCases.firstIndex(of: layout.cardSize)!
        for control in [columns, sizes] {
            control.segmentDistribution = .fillEqually
            control.widthAnchor.constraint(equalToConstant: 250).isActive = true
        }
        group([
            option("シェルフの幅", icon: "arrow.left.and.right", control: columns),
            option("カードのサイズ", icon: "rectangle.expand.vertical", control: sizes),
        ])
        note("開いたシェルフが画面に収まらないときは、表示枚数を減らします。2枚でも収まらない場合は、カードも一時的に小さくなります。")

        section("クイックルック")
        let folders = shelf.previewFolders.folders
        guard !folders.isEmpty else {
            note("HTML や SVG の表示用に許可したフォルダはありません。")
            return
        }
        let list = NSPopUpButton()
        list.setAccessibilityLabel("許可したフォルダ")
        list.autoenablesItems = false
        list.cell?.lineBreakMode = .byTruncatingMiddle
        list.widthAnchor.constraint(equalToConstant: 332).isActive = true
        for folder in folders {
            let item = NSMenuItem(title: folder.path.singleLineFilename, action: nil, keyEquivalent: "")
            item.representedObject = folder
            list.menu?.addItem(item)
        }
        list.selectItem(at: 0)
        let revoke = SettingsButton("許可を取り消す", content: settingsLabel("許可を取り消す", color: .linkColor),
                                    padding: 6) { [weak self] in
            guard let self, let selected = list.selectedItem?.representedObject as? PreviewFolder else { return }
            shelf.previewFolders.forget(selected)
            if let panel = shelf.viewController?.quickLookPanel, selected.contains(panel.item.url) {
                panel.reloadWebPreview()
            }
        }
        group([NSStackView.row([list, NSView(), revoke])])
        note("HTML や SVG の表示に、許可したフォルダ内の画像、スタイルシート、フォントを使います。JavaScript の実行を選んで PDF を作るときはスクリプトも読み取ります。")
    }

    private func applySize(_ layout: ShelfLayout) {
        updateShelf { $0.shelfLayout = layout }
        render()
    }

    @objc private func resetSize() {
        applySize(ShelfLayout())
    }

    @objc private func changeColumns(_ sender: NSSegmentedControl) {
        var layout = preferences.shelfLayout
        layout.columns = ShelfLayout.columnRange.lowerBound + sender.selectedSegment
        applySize(layout)
    }

    @objc private func changeCardSize(_ sender: NSSegmentedControl) {
        var layout = preferences.shelfLayout
        layout.cardSize = ShelfLayout.CardSize.allCases[sender.selectedSegment]
        applySize(layout)
    }
}

/// Use one scale for every combination so the change in shelf width is visible even when it is hidden.
private final class ShelfSizeSample: NSView {
    private let shelfLayout: ShelfLayout
    private let scale: CGFloat = 0.34

    init(layout: ShelfLayout) {
        shelfLayout = layout
        let size = layout.size
        super.init(frame: NSRect(x: 0, y: 0, width: round(size.width * scale), height: round(size.height * scale)))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let samples: [(String, NSColor)] = [
            ("photo.fill", .systemBlue), ("text.alignleft", .systemTeal), ("link", .systemIndigo),
            ("folder.fill", .systemOrange), ("doc.fill", .systemPink), ("photo.fill", .systemGreen),
        ]
        let size = shelfLayout.cardSize.size
        for (index, sample) in samples.prefix(shelfLayout.columns).enumerated() {
            let left = ShelfLayout.inset + CGFloat(index) * shelfLayout.step
            let paper = ShelfCardPreview.area(in: size).offsetBy(dx: left, dy: 0)
            // A place for the name below each paper, and for the buttons below them all.
            let cover = NSRect(x: paper.minX * scale, y: (ShelfFooter.height + ShelfCardPreview.captionHeight) * scale,
                               width: paper.width * scale, height: paper.height * scale)
            NSColor.settingsCard.setFill()
            let sheet = NSBezierPath(roundedRect: cover, xRadius: 4, yRadius: 4)
            sheet.fill()
            sample.1.withAlphaComponent(0.2).setFill()
            sheet.fill()
            let icon = NSImage(systemSymbolName: sample.0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size.width * 0.11, weight: .medium))?
                .withSymbolConfiguration(.init(paletteColors: [sample.1]))
            if let icon {
                icon.draw(at: NSPoint(x: cover.midX - icon.size.width / 2, y: cover.midY - icon.size.height / 2),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }
            NSColor.tertiaryLabelColor.setFill()
            let line = NSRect(x: cover.midX - cover.width * 0.3, y: cover.minY - 8, width: cover.width * 0.6, height: 3)
            NSBezierPath(roundedRect: line, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}
