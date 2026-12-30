import AppKit

/// The lower edge of the open shelf: buttons at both sides, and a success or the undo button in what they leave.
final class ShelfFooter: NSView {
    static let height: CGFloat = 46
    static let keepTitle = "渡しても残す"
    /// From the lower edge to the middle of the buttons.
    private static let center: CGFloat = 28
    private static let inset: CGFloat = 17
    private static let gap: CGFloat = 6

    var onHide: (() -> Void)?
    var onPaste: (() -> Void)?
    var onKeep: (() -> Void)?
    var onUndo: (() -> Void)?
    var onSelectAll: (() -> Void)?

    // Hiding keeps the items, so the button does not look like closing for good.
    private(set) lazy var hideButton = ShelfButton("", symbol: "minus", radius: 15, target: self, action: #selector(hide(_:)))
    private(set) lazy var pasteButton = ShelfButton("ペースト", symbol: "list.clipboard", radius: 16,
                                                    target: self, action: #selector(paste(_:)))
    private(set) lazy var keepButton = ShelfButton("", symbol: "pin", radius: 16, target: self, action: #selector(keep(_:)))
    private(set) lazy var undoButton = ShelfButton("", symbol: "arrow.uturn.backward", radius: 16,
                                                   target: self, action: #selector(undo(_:)))
    private(set) lazy var selectAllButton = ShelfButton("全選択", radius: 16, target: self, action: #selector(toggleAll(_:)))
    /// In the order in which the keys go through them (F30).
    var buttons: [ShelfButton] { [hideButton, pasteButton, keepButton, undoButton, selectAllButton] }

    private lazy var leading = NSStackView.row([hideButton, pasteButton, keepButton], spacing: Self.gap)
    private lazy var trailing = NSStackView.row([selectAllButton], spacing: Self.gap)
    private lazy var middle = NSStackView.row([message, undoButton])
    private lazy var middleStart = middle.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor)
    private lazy var middleEnd = trailingAnchor.constraint(greaterThanOrEqualTo: middle.trailingAnchor)
    private let message = BackedStack()
    private let label = settingsLabel("", size: 11, weight: .semibold)
    private let symbol = settingsIcon("checkmark.circle.fill", color: .shelfSuccess, size: 11)

    private struct Buttons: Equatable {
        let isWorkspace, keepsItems, allSelected: Bool
        let availableCount: Int
        let layout: ShelfLayout
    }
    private struct Middle: Equatable {
        let success: CatResult?
        let undoCount: Int
    }
    private var buttonsShown: Buttons?
    private var middleShown: Middle?

    init() {
        super.init(frame: .zero)
        hideButton.setAccessibilityLabel("隠す")
        hideButton.toolTip = "隠す（項目は残ります）"
        pasteButton.toolTip = "テキスト、画像、Web リンクを1件追加（⌘V）"
        keepButton.isSwitch = true
        keepButton.setAccessibilityLabel(Self.keepTitle)

        symbol.unregisterDraggedTypes()
        label.alignment = .center
        message.radius = 10
        message.spacing = 3
        message.addArrangedSubview(symbol)
        message.addArrangedSubview(label)

        for part in [leading, middle, trailing] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
            part.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -Self.center).isActive = true
        }
        let centered = middle.centerXAnchor.constraint(equalTo: centerXAnchor)
        centered.priority = .defaultLow
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            middleStart, middleEnd, centered,
            hideButton.widthAnchor.constraint(equalToConstant: 30),
            hideButton.heightAnchor.constraint(equalToConstant: 30),
            keepButton.widthAnchor.constraint(equalToConstant: 32),
            keepButton.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Says what the buttons do now, and shows those that fit in this layout. A result comes and goes with every
    /// operation, so only what is different is laid out and drawn again.
    func show(_ status: CatStatus, allSelected: Bool, layout: ShelfLayout) {
        let buttons = Buttons(isWorkspace: status.isWorkspace, keepsItems: status.keepsItems, allSelected: allSelected,
                              availableCount: status.availableCount, layout: layout)
        // The card itself tells that it was there already.
        let middle = Middle(success: status.result.flatMap { $0.isDuplicate ? nil : $0 }, undoCount: status.undoCount)
        let sidesChanged = buttons != buttonsShown
        if sidesChanged {
            buttonsShown = buttons
            show(buttons)
        }
        if sidesChanged || middle != middleShown {
            middleShown = middle
            show(middle, in: layout.size.width - middleStart.constant - middleEnd.constant)
        }
    }

    private func show(_ buttons: Buttons) {
        let layout = buttons.layout
        pasteButton.imagePosition = layout.narrowTools ? .imageOnly : .imageLeading
        // The menu and the pin on the bell work even where the button will not fit.
        keepButton.isHidden = layout.compactTools || buttons.isWorkspace
        keepButton.isOn = buttons.keepsItems
        keepButton.image = NSImage(systemSymbolName: buttons.keepsItems ? "pin.fill" : "pin", accessibilityDescription: nil)
        keepButton.toolTip = buttons.keepsItems ? "渡しても残す：オン（渡した項目はシェルフに残ります）" : "渡しても残す：オフ（渡した項目は外れます）"
        selectAllButton.isHidden = buttons.availableCount == 0
        selectAllButton.title = buttons.allSelected ? "全解除" : "全選択"
        selectAllButton.toolTip = buttons.allSelected ? "選択をすべて解除（⌘A）" : "渡せる全\(buttons.availableCount)件を一覧順に選択（⌘A）"
        selectAllButton.setAccessibilityLabel(selectAllButton.title)
        middleStart.constant = extent(of: leading)
        middleEnd.constant = extent(of: trailing)
    }

    private func show(_ middle: Middle, in room: CGFloat) {
        message.isHidden = middle.success == nil
        if let success = middle.success { show(success, in: room) }
        undoButton.isHidden = middle.undoCount == 0 || middle.success != nil
        if middle.undoCount > 0 { offerUndo(of: middle.undoCount, in: room) }
    }

    /// How far the buttons of one side reach from the edge, with the gap before what comes next. It places the middle and
    /// decides what fits there.
    private func extent(of side: NSStackView) -> CGFloat {
        side.arrangedSubviews.allSatisfy(\.isHidden) ? Self.inset : Self.inset + side.fittingSize.width + Self.gap
    }

    private func show(_ success: CatResult, in room: CGFloat) {
        func show(_ text: String, symbol showsSymbol: Bool, padding: CGFloat) {
            label.stringValue = text
            symbol.isHidden = !showsSymbol
            message.edgeInsets = NSEdgeInsets(top: 4, left: padding, bottom: 4, right: padding)
        }
        show(success.text, symbol: true, padding: 9)
        if message.fittingSize.width > room { show(success.short, symbol: false, padding: 4) }
        label.toolTip = success.text
        label.setAccessibilityLabel(success.text)
    }

    private func offerUndo(of count: Int, in room: CGFloat) {
        undoButton.title = "\(count)件を元に戻す"
        undoButton.toolTip = "外した\(count)件を元に戻す"
        undoButton.setAccessibilityLabel(undoButton.toolTip)
        undoButton.imagePosition = .imageLeading
        if undoButton.intrinsicContentSize.width > room { undoButton.imagePosition = .imageOnly }
    }

    @objc private func hide(_ sender: NSButton) { onHide?() }
    @objc private func paste(_ sender: NSButton) { onPaste?() }
    @objc private func keep(_ sender: NSButton) { onKeep?() }
    @objc private func undo(_ sender: NSButton) { onUndo?() }
    @objc private func toggleAll(_ sender: NSButton) { onSelectAll?() }

    /// Clicks beside the buttons go through to the background.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) as? NSButton }
}
