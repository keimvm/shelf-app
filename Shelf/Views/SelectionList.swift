import AppKit

/// What goes into the Markdown, in its order, and why the rest is left out (F17).
final class SelectionList: NSScrollView {
    private final class Rows: NSStackView {
        override var isFlipped: Bool { true }
    }

    init(names: [String], preview: MarkdownPreview) {
        super.init(frame: .zero)
        let rows = Rows()
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        rows.orientation = .vertical
        rows.spacing = 6
        rows.translatesAutoresizingMaskIntoConstraints = false
        documentView = rows
        for (index, name) in names.enumerated() {
            let label = NSTextField(labelWithString: "\(index + 1). \(name.singleLineFilename)")
            label.lineBreakMode = .byTruncatingMiddle
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.toolTip = name
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView.column([label], spacing: 0)
            if case .failure(let reason) = preview.entries[index].result {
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

private extension MarkdownPreview.Reason {
    var message: String {
        switch self {
        case .removed: "シェルフから外れました"
        case .unsupported: "対象外の種類"
        case .tooLarge: "サイズ上限超過"
        case .invalidText: "不正なテキスト"
        case .invalidLink: "不正なURL"
        case .problem(let problem): problem.title
        }
    }
}
