import AppKit

/// One notice, with a symbol that tells it from a success without its color.
final class ShelfNoticeRow: NSStackView {
    init(_ notice: ShelfNotice, width: CGFloat, size: CGFloat = NSFont.smallSystemFontSize) {
        super.init(frame: .zero)
        let symbol = settingsIcon("exclamationmark.triangle.fill", color: .shelfAlert, size: size)
        symbol.unregisterDraggedTypes()
        symbol.heightAnchor.constraint(equalToConstant: ceil(size * 1.3)).isActive = true
        let text = NSStackView.column([], spacing: 1)
        if let title = notice.title {
            let label = settingsLabel(title.singleLineFilename, size: size, weight: .semibold, color: .shelfAlert)
            // The end of a single name tells it from its neighbors. In a list the first name should stay whole.
            label.lineBreakMode = notice.names.count == 1 ? .byTruncatingMiddle : .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let shown = notice.names.prefix(20)
            let rest = notice.names.count - shown.count
            label.toolTip = notice.names.isEmpty ? nil : (shown + (rest > 0 ? ["ほか \(rest)件"] : [])).joined(separator: "\n")
            label.setAccessibilityLabel(notice.source)
            text.addArrangedSubview(label)
        }
        let message = NSTextField(wrappingLabelWithString: notice.message)
        message.font = .systemFont(ofSize: size, weight: .medium)
        message.isSelectable = false
        message.preferredMaxLayoutWidth = width - symbol.fittingSize.width - 6
        // Next to a short title the text would be cut off.
        message.setContentCompressionResistancePriority(.required, for: .horizontal)
        message.setAccessibilityLabel(notice.source)
        text.addArrangedSubview(message)
        alignment = .top
        spacing = 6
        addArrangedSubview(symbol)
        addArrangedSubview(text)
        widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        for stack in [self, text] { stack.setHuggingPriority(.defaultHigh, for: .horizontal) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The reception status and the notices, between the handle and the cards.
final class ShelfNotices: NSStackView {
    private static let padding: CGFloat = 10
    private let backing = BackedStack()
    private let status = NSStackView.row([], spacing: 4)
    private let progress = ProgressMark()
    private let reception = NSTextField(labelWithString: "")
    private var notices: [ShelfNotice] = []
    private var textWidth: CGFloat = 0

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        setHuggingPriority(.required, for: .vertical)
        backing.radius = 10
        backing.orientation = .vertical
        backing.spacing = 6
        backing.setHuggingPriority(.required, for: .vertical)
        backing.setHuggingPriority(.defaultHigh, for: .horizontal)
        reception.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        reception.textColor = .shelfSecondary
        reception.setAccessibilityElement(true)
        reception.setAccessibilityLabel("ファイルの受信状況")
        status.addArrangedSubview(progress)
        status.addArrangedSubview(reception)
        status.isHidden = true
        backing.addArrangedSubview(status)
        addArrangedSubview(backing)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The height that the shelf has no room for.
    func overflow(besides strip: NSScrollView) -> CGFloat {
        guard !isHidden else { return 0 }
        // The status fits above the cards, unless a scroll bar that always shows takes its room.
        let room = strip.scrollerStyle == .legacy ? 0 : progress.fittingSize.height
        return max(0, fittingSize.height - room)
    }

    func show(reception text: String, isReceiving: Bool, notices: [ShelfNotice], width: CGFloat) {
        reception.stringValue = text
        progress.isHidden = !isReceiving
        status.isHidden = text.isEmpty
        isHidden = text.isEmpty && notices.isEmpty
        guard notices != self.notices || width != textWidth else { return }
        self.notices = notices
        textWidth = width
        backing.arrangedSubviews.filter { $0 !== status }.forEach { $0.removeFromSuperview() }
        backing.edgeInsets = NSEdgeInsets(top: notices.isEmpty ? 0 : 6, left: Self.padding, bottom: notices.isEmpty ? 0 : 6, right: Self.padding)
        // On a wide shelf a line this long would be hard to read.
        for notice in notices { backing.addArrangedSubview(ShelfNoticeRow(notice, width: min(width, 460) - Self.padding * 2)) }
    }
}
