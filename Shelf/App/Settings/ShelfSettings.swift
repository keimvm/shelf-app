import AppKit

extension SettingsWindow {
    func showShelf() {
        let layout = preferences.shelfLayout
        heading(page.title, control: resetButton(enabled: layout != ShelfLayout(), action: #selector(resetSize)))
        let sample = ShelfSizeSample(layout: layout)
        let preview = ShelfPreview(content: sample, size: sample.frame.size, radius: 11)
        preview.setAccessibilityLabel("シェルフのプレビュー")
        content.addRow(preview)

        let dimensions = "基本サイズ  \(Int(layout.size.width)) × \(Int(layout.size.height)) pt"
        section("サイズ", trailing: settingsLabel(dimensions, size: 12, color: .secondaryLabelColor))
        let columns = NSSegmentedControl(labels: ShelfLayout.columnRange.map { "\($0)枚" }, trackingMode: .selectOne,
                                         target: self, action: #selector(changeColumns))
        columns.selectedSegment = layout.columns - ShelfLayout.columnRange.lowerBound
        let sizes = NSSegmentedControl(labels: ["小", "標準", "大"], trackingMode: .selectOne,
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
        note("ポインタの横に収まらないときは、表示枚数を減らします。2枚でも収まらない場合は、カードも一時的に小さくなります。")
    }

    private func applySize(_ layout: ShelfLayout) {
        preferences.shelfLayout = layout
        shelf.layout = layout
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
        let grip = NSRect(x: bounds.midX - 9, y: bounds.maxY - 11, width: 18, height: 2)
        NSColor.secondaryLabelColor.setFill()
        NSBezierPath(roundedRect: grip, xRadius: 1, yRadius: 1).fill()
        let samples: [(String, NSColor)] = [
            ("photo.fill", .systemBlue), ("text.alignleft", .systemTeal), ("link", .systemIndigo),
            ("folder.fill", .systemOrange), ("doc.fill", .systemPink), ("photo.fill", .systemGreen),
        ]
        let size = shelfLayout.cardSize.size
        for (index, sample) in samples.prefix(shelfLayout.columns).enumerated() {
            let left = ShelfLayout.inset + CGFloat(index) * shelfLayout.step
            let card = NSRect(x: (left + 5) * scale, y: 8, width: (size.width - 10) * scale, height: (size.height - 10) * scale)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: card, xRadius: 6, yRadius: 6).addClip()
            NSColor.settingsCard.setFill()
            card.fill()
            let cover = NSRect(x: card.minX, y: card.minY + 13, width: card.width, height: card.height - 13)
            sample.1.withAlphaComponent(0.2).setFill()
            cover.fill()
            let icon = NSImage(systemSymbolName: sample.0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size.width * 0.11, weight: .medium))?
                .withSymbolConfiguration(.init(paletteColors: [sample.1]))
            if let icon {
                icon.draw(at: NSPoint(x: cover.midX - icon.size.width / 2, y: cover.midY - icon.size.height / 2),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }
            NSColor.tertiaryLabelColor.setFill()
            let line = NSRect(x: card.minX + 6, y: card.minY + 5, width: card.width * 0.62, height: 3)
            NSBezierPath(roundedRect: line, xRadius: 1.5, yRadius: 1.5).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
