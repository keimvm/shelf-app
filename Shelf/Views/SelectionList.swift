import AppKit

/// What goes into the result, in its order, and why the rest is left out (F17).
final class SelectionList: NSScrollView {
    private final class Rows: NSStackView {
        override var isFlipped: Bool { true }
    }

    init(items: [ShelfItem], omitted: [OmittedItem]) {
        super.init(frame: .zero)
        let rows = Rows()
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        rows.orientation = .vertical
        rows.spacing = 6
        rows.translatesAutoresizingMaskIntoConstraints = false
        documentView = rows
        let reasons = Dictionary(uniqueKeysWithValues: omitted.map { ($0.id, $0.reason) })
        for (index, item) in items.enumerated() {
            let name = item.name
            let label = NSTextField(labelWithString: "\(index + 1). \(name.singleLineFilename)")
            label.lineBreakMode = .byTruncatingMiddle
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.toolTip = name
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView.column([label], spacing: 0)
            if let reason = reasons[item.id] {
                let omission = NSTextField(labelWithString: "除外・\(reason.message)")
                omission.font = .systemFont(ofSize: 11, weight: .medium)
                omission.textColor = .shelfAlert
                row.addArrangedSubview(omission)
            }
            row.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 4)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: contentView.topAnchor),
            rows.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            rows.widthAnchor.constraint(equalTo: contentView.widthAnchor),
            heightAnchor.constraint(equalToConstant: min(rows.fittingSize.height, 126)),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }
}
