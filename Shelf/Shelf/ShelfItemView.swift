import AppKit

/// One shelf item in the collection view: icon and name (F11). Dragging it takes the item out (F6), the ×
/// shown while the pointer is over it takes it off, and a secondary click opens its menu (F14). An item
/// whose original is gone is dimmed and marked "見つかりません" (F10).
final class ShelfItemView: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ShelfItemView")
    static let size = NSSize(width: 76, height: 84)

    /// Called when a drag starts on this item.
    var onDragOut: ((ShelfItemView, NSEvent) -> Void)?
    var onSelect: ((ShelfItem.ID, _ command: Bool) -> Void)?
    /// Makes the menu for a secondary click on this item.
    var onMenu: ((ShelfItemView) -> NSMenu?)?
    /// Called when the × is clicked.
    var onRemove: ((ShelfItemView) -> Void)?

    /// Whether the pointer is over this item, which shows the ×.
    var isHovered = false {
        didSet { removeButton.isHidden = !isHovered }
    }

    var showsSelection: Bool { selectionNumber != nil }

    var selectionNumber: Int? {
        didSet {
            number.isHidden = !showsSelection
            number.stringValue = selectionNumber.map(String.init) ?? ""
            container.layer?.borderWidth = showsSelection ? 2 : 0
            container.setAccessibilitySelected(showsSelection)
        }
    }

    private let container = ShelfDragOriginView()
    private let number = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "見つかりません")
    private lazy var removeButton = FirstMouseButton(
        image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "シェルフから外す")!,
        target: self,
        action: #selector(remove(_:))
    )

    var item: ShelfItem? {
        didSet {
            if oldValue?.id != item?.id { container.cancelPress() }
            guard let item else { return }
            imageView?.image = NSWorkspace.shared.icon(forFile: item.url.path)
            imageView?.alphaValue = item.isAvailable ? 1 : 0.35
            textField?.stringValue = item.name
            textField?.textColor = item.isAvailable ? .labelColor : .secondaryLabelColor
            status.isHidden = item.isAvailable
            view.toolTip = item.isAvailable ? item.name : "\(item.name)（見つかりません）"
        }
    }

    override func loadView() {
        let icon = NSImageView()
        // NSImageView's default registration intercepts Finder drops meant for ShelfDropView.
        icon.unregisterDraggedTypes()
        icon.imageScaling = .scaleProportionallyUpOrDown

        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.alignment = .center
        // One line, keeping the extension visible.
        label.lineBreakMode = .byTruncatingMiddle

        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1)
        status.textColor = .systemRed
        status.alignment = .center
        status.isHidden = true

        number.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        number.alignment = .center
        number.textColor = .white
        number.wantsLayer = true
        number.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        number.layer?.cornerRadius = 7
        number.isHidden = true

        removeButton.isBordered = false
        removeButton.contentTintColor = .secondaryLabelColor
        removeButton.toolTip = "シェルフから外す"
        removeButton.isHidden = true

        container.wantsLayer = true
        container.layer?.cornerRadius = 8
        container.layer?.borderColor = NSColor.controlAccentColor.cgColor
        container.onClick = { [weak self] command in
            guard let self, let id = item?.id else { return }
            onSelect?(id, command)
        }
        container.onDragOut = { [weak self] event in
            guard let self else { return }
            onDragOut?(self, event)
        }
        container.onMenu = { [weak self] in
            guard let self else { return nil }
            return onMenu?(self)
        }
        container.passThroughView = removeButton
        for subview in [icon, label, status, removeButton, number] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            icon.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            icon.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 48),
            icon.heightAnchor.constraint(equalToConstant: 48),

            label.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 2),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),

            status.topAnchor.constraint(equalTo: label.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
            status.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),

            // On the icon's top-left corner.
            removeButton.centerXAnchor.constraint(equalTo: icon.leadingAnchor, constant: 6),
            removeButton.centerYAnchor.constraint(equalTo: icon.topAnchor, constant: 6),
            number.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            number.topAnchor.constraint(equalTo: icon.topAnchor),
            number.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
        ])

        view = container
        imageView = icon
        textField = label
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        container.cancelPress()
        selectionNumber = nil
        isHovered = false
    }

    @objc private func remove(_ sender: NSButton) {
        onRemove?(self)
    }
}

