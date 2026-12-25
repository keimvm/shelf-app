import AppKit

final class CardStrip: NSScrollView {
    private let flow = NSCollectionViewFlowLayout()
    private var step: CGFloat { flow.itemSize.width + flow.minimumLineSpacing }
    private var firstIndex: Int { max(0, Int((contentView.bounds.minX / step).rounded())) }

    let cards = NSCollectionView()
    var interactiveCardArea: NSRect { contentView.bounds.insetBy(dx: ShelfLayout.inset, dy: 0) }
    /// The cards that can be seen as a whole.
    var indexesInView: [Int] { (0..<count).filter(isInView) }

    func isInView(_ index: Int) -> Bool {
        guard index < count, let frame = cards.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return false }
        let area = interactiveCardArea.insetBy(dx: -1, dy: 0)
        return area.minX <= frame.minX && frame.maxX <= area.maxX
    }
    let pager = BackedStack()
    private let range = NSTextField(labelWithString: "")
    private lazy var previous = pageButton(-1, symbol: "chevron.left", label: "前のカード")
    private lazy var next = pageButton(1, symbol: "chevron.right", label: "次のカード")
    private(set) var count = 0
    private weak var duplicateBadge: DuplicateBadge?
    var onScroll: (() -> Void)?
    var onBackgroundPress: (() -> Void)?

    private let clock: MainClock

    init(cardSize: CGSize, clock: MainClock) {
        self.clock = clock
        super.init(frame: .zero)
        setAccessibilityLabel("カード一覧")
        flow.scrollDirection = .horizontal
        flow.itemSize = cardSize
        flow.sectionInset = NSEdgeInsets(top: 0, left: ShelfLayout.inset, bottom: 0, right: ShelfLayout.inset)
        flow.minimumInteritemSpacing = ShelfLayout.spacing
        flow.minimumLineSpacing = ShelfLayout.spacing
        cards.collectionViewLayout = flow
        cards.backgroundColors = [.clear]
        cards.register(ShelfItemView.self, forItemWithIdentifier: ShelfItemView.identifier)
        documentView = cards
        drawsBackground = false
        range.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        range.textColor = .shelfSecondary
        pager.alignment = .centerY
        pager.radius = 14
        pager.margin = 3
        pager.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
        for part in [previous, range, next] { pager.addArrangedSubview(part) }
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
        contentView.postsBoundsChangedNotifications = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Everything but the cards acts as the shelf's background.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard hit !== cards, hit !== contentView,
              interactiveCardArea.contains(contentView.convert(point, from: superview)) else { return self }
        return hit
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onBackgroundPress?()
    }

    private func pageButton(_ direction: Int, symbol: String, label: String) -> NSButton {
        let button = ShelfButton("", symbol: symbol, radius: 13, target: self, action: #selector(page))
        button.tag = direction
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    /// Keep the same first card, or stay at the end if the strip was scrolled all the way there.
    func resize(to layout: ShelfLayout, updatePanel: () -> Void) {
        dismissDuplicate()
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
        dismissDuplicate()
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

    @discardableResult
    func reveal(at index: Int) -> NSRect? {
        let path = IndexPath(item: index, section: 0)
        guard let frame = cards.layoutAttributesForItem(at: path)?.frame else { return nil }
        cards.scrollToVisible(frame.insetBy(dx: -ShelfLayout.inset, dy: 0))
        cards.layoutSubtreeIfNeeded()
        return frame
    }

    func revealDuplicate(at index: Int) {
        guard let frame = reveal(at: index) else { return }

        dismissDuplicate()
        let badge = DuplicateBadge(over: contentView.convert(frame, from: cards))
        contentView.addSubview(badge)
        duplicateBadge = badge
        clock.after(MainClock.confirmation) { [weak badge] in badge?.removeFromSuperview() }
    }

    func dismissDuplicate() {
        duplicateBadge?.removeFromSuperview()
    }

    @objc private func page(_ sender: NSButton) {
        move(to: firstIndex + sender.tag, alignRight: false)
    }

    private func move(to index: Int, alignRight: Bool) {
        guard count > 0 else { return }
        let path = IndexPath(item: min(max(0, index), count - 1), section: 0)
        guard let frame = cards.layoutAttributesForItem(at: path)?.frame else { return }
        let padded = frame.insetBy(dx: -ShelfLayout.inset, dy: 0)
        let x = alignRight ? padded.maxX - contentSize.width : padded.minX
        let end = flow.collectionViewContentSize.width - contentSize.width
        contentView.scroll(to: NSPoint(x: max(0, min(x, end)), y: 0))
        reflectScrolledClipView(contentView)
    }

    @objc private func scrolled() {
        onScroll?()
        guard count > 0, !pager.isHidden else { return }
        let first = min(count - 1, firstIndex)
        let last = min(count, first + Int((interactiveCardArea.width / step).rounded()))
        range.stringValue = "\(first + 1)〜\(last) / \(count)"
        previous.isEnabled = contentView.bounds.minX > 1
        next.isEnabled = contentView.bounds.maxX < cards.bounds.width - 1
    }
}

private final class DuplicateBadge: NSView {
    init(over card: NSRect) {
        let label = settingsLabel("追加済み", size: 11, weight: .semibold, color: .white)
        var frame = NSRect(origin: .zero, size: label.fittingSize).insetBy(dx: -6, dy: -4)
        // Between the controls on the corners of the paper: × at the top and the eye at the bottom.
        let paper = ShelfCardPreview.area(in: card.size).offsetBy(dx: card.minX, dy: card.minY)
        frame.origin = NSPoint(x: paper.midX - frame.width / 2, y: paper.midY - 8 - frame.height / 2)
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = ShelfCardPreview.blue.cgColor
        embed(label, horizontal: 6, vertical: 4)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
