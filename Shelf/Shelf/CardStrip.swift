import AppKit

final class CardStrip: NSScrollView {
    static let step = ShelfItemView.size.width + 4
    static let inset: CGFloat = 16

    let cards = NSCollectionView()
    let pager = NSStackView()
    private let range = NSTextField(labelWithString: "")
    private lazy var previous = pageButton(-1, symbol: "chevron.left", label: "前のカード")
    private lazy var next = pageButton(1, symbol: "chevron.right", label: "次のカード")
    private(set) var count = 0
    var onScroll: (() -> Void)?

    init() {
        super.init(frame: .zero)
        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = ShelfItemView.size
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        layout.sectionInset = NSEdgeInsets(top: 0, left: Self.inset, bottom: 0, right: Self.inset)
        cards.collectionViewLayout = layout
        cards.backgroundColors = [.clear]
        cards.register(ShelfItemView.self, forItemWithIdentifier: ShelfItemView.identifier)
        documentView = cards
        drawsBackground = false
        range.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        range.textColor = .secondaryLabelColor
        pager.alignment = .centerY
        for part in [previous, range, next] { pager.addArrangedSubview(part) }
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
        contentView.postsBoundsChangedNotifications = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func pageButton(_ direction: Int, symbol: String, label: String) -> NSButton {
        let button = ShelfButton("", symbol: symbol, radius: 13, target: self, action: #selector(page))
        button.tag = direction
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    func reload(count: Int) {
        let added = count > self.count
        self.count = count
        cards.reloadData()
        cards.layoutSubtreeIfNeeded()
        if added {
            move(to: count - 1, alignRight: true)
            cards.layoutSubtreeIfNeeded()
            if window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               let last = cards.item(at: IndexPath(item: count - 1, section: 0)) {
                let land = CABasicAnimation(keyPath: "transform.scale")
                land.fromValue = 0.92
                land.toValue = 1
                land.duration = 0.2
                land.timingFunction = CAMediaTimingFunction(name: .easeOut)
                last.view.layer?.add(land, forKey: "land")
            }
        }
        scrolled()
    }

    @objc private func page(_ sender: NSButton) {
        let first = Int((contentView.bounds.minX / Self.step).rounded())
        move(to: first + sender.tag, alignRight: false)
    }

    private func move(to index: Int, alignRight: Bool) {
        guard count > 0 else { return }
        let path = IndexPath(item: min(max(0, index), count - 1), section: 0)
        guard let frame = cards.layoutAttributesForItem(at: path)?.frame else { return }
        let x = alignRight ? frame.maxX + Self.inset - contentSize.width : frame.minX - Self.inset
        contentView.scroll(to: NSPoint(x: max(0, x), y: 0))
        reflectScrolledClipView(contentView)
    }

    @objc private func scrolled() {
        onScroll?()
        guard count > 0, !pager.isHidden else { return }
        let first = min(count - 1, max(0, Int((contentView.bounds.minX / Self.step).rounded())))
        let last = min(count, Int((contentView.bounds.maxX / Self.step).rounded()))
        range.stringValue = "\(first + 1)〜\(last) / \(count)"
        previous.isEnabled = contentView.bounds.minX > 1
        next.isEnabled = contentView.bounds.maxX < cards.bounds.width - 1
    }
}
