import AppKit

final class CardStrip: NSScrollView {
    private let flow = NSCollectionViewFlowLayout()
    private var step: CGFloat { flow.itemSize.width + flow.minimumLineSpacing }
    private var firstIndex: Int { max(0, Int((contentView.bounds.minX / step).rounded())) }

    let cards = NSCollectionView()
    let pager = NSStackView()
    private let range = NSTextField(labelWithString: "")
    private lazy var previous = pageButton(-1, symbol: "chevron.left", label: "前のカード")
    private lazy var next = pageButton(1, symbol: "chevron.right", label: "次のカード")
    private(set) var count = 0
    var onScroll: (() -> Void)?

    init(cardSize: CGSize) {
        super.init(frame: .zero)
        flow.scrollDirection = .horizontal
        flow.itemSize = cardSize
        flow.minimumInteritemSpacing = ShelfLayout.spacing
        flow.minimumLineSpacing = ShelfLayout.spacing
        cards.collectionViewLayout = flow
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

    /// Keep the same first card, or stay at the end if the strip was scrolled all the way there.
    func resize(to layout: ShelfLayout, updatePanel: () -> Void) {
        let atEnd = contentView.bounds.minX > 0 && contentView.bounds.maxX >= cards.bounds.width - 1
        let first = firstIndex
        flow.itemSize = layout.cardSize.size
        updatePanel()
        cards.layoutSubtreeIfNeeded()
        move(to: atEnd ? count - 1 : first, alignRight: atEnd)
        cards.layoutSubtreeIfNeeded()
        scrolled()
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
        move(to: firstIndex + sender.tag, alignRight: false)
    }

    private func move(to index: Int, alignRight: Bool) {
        guard count > 0 else { return }
        let path = IndexPath(item: min(max(0, index), count - 1), section: 0)
        guard let frame = cards.layoutAttributesForItem(at: path)?.frame else { return }
        let x = alignRight ? frame.maxX - contentSize.width : frame.minX
        contentView.scroll(to: NSPoint(x: max(0, x), y: 0))
        reflectScrolledClipView(contentView)
    }

    @objc private func scrolled() {
        onScroll?()
        guard count > 0, !pager.isHidden else { return }
        let first = min(count - 1, firstIndex)
        let last = min(count, Int((contentView.bounds.maxX / step).rounded()))
        range.stringValue = "\(first + 1)〜\(last) / \(count)"
        previous.isEnabled = contentView.bounds.minX > 1
        next.isEnabled = contentView.bounds.maxX < cards.bounds.width - 1
    }
}
