import AppKit

/// The selection order is independent of the grid's shelf order.
final class SelectionList: NSScrollView {
    private final class Rows: NSStackView {
        override var isFlipped: Bool { true }
    }

    private let rows = Rows()

    init(names: [String], preview: MarkdownPreview?, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        rows.orientation = .vertical
        rows.spacing = 2
        rows.translatesAutoresizingMaskIntoConstraints = false
        documentView = rows
        for (index, name) in names.enumerated() {
            let line = name.components(separatedBy: .newlines).joined(separator: " ")
            let label = NSTextField(labelWithString: "\(index + 1). \(line)")
            label.lineBreakMode = .byTruncatingMiddle
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.toolTip = name
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let up = FirstMouseButton(title: "↑", target: target, action: action)
            up.controlSize = .small
            up.setContentHuggingPriority(.required, for: .horizontal)
            up.tag = index
            up.isEnabled = index > 0
            up.toolTip = "ひとつ上に移動"
            up.setAccessibilityLabel("\(name) をひとつ上に移動")
            let row = NSStackView(views: [label])
            if case .failure(let reason) = preview?.entries[index].result {
                let omission = NSTextField(labelWithString: "除外・\(reason.message)")
                omission.font = label.font
                omission.textColor = .systemRed
                row.addArrangedSubview(omission)
            }
            row.addArrangedSubview(up)
            row.distribution = .fill
            row.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 4)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: contentView.topAnchor),
            rows.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            rows.widthAnchor.constraint(equalTo: contentView.widthAnchor),
            heightAnchor.constraint(equalToConstant: min(rows.fittingSize.height, 100)),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func reveal(_ index: Int) {
        rows.scrollToVisible(rows.arrangedSubviews[index].frame)
    }
}

private extension MarkdownPreview.Reason {
    var message: String {
        switch self {
        case .removed: "棚から削除済み"
        case .missing: "見つかりません"
        case .unsupported: "対象外の種類"
        case .tooLarge: "サイズ上限超過"
        case .invalidText: "不正なテキスト"
        case .invalidLink: "不正なURL"
        case .unreadable: "読み取り失敗"
        }
    }
}
