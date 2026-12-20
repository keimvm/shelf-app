import AppKit

final class ShelfItemView: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ShelfItemView")

    var onDragOut: ((ShelfItem.ID, NSEvent) -> Void)?
    var onSelect: ((ShelfItem.ID, _ command: Bool) -> Void)?
    var onOpen: ((ShelfItem.ID) -> Void)?
    var onQuickLook: ((ShelfItem.ID) -> Void)?
    var onMenu: ((ShelfItem.ID) -> NSMenu?)?
    var onRemove: ((ShelfItem.ID) -> Void)?

    private let container = ShelfDragOriginView()
    private let preview = ShelfCardPreview()
    private let status = NSTextField(labelWithString: "見つかりません")
    private lazy var removeButton = FirstMouseButton(
        image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "シェルフから外す")!,
        target: self, action: #selector(remove)
    )
    private lazy var number = FirstMouseButton(title: "", target: self, action: #selector(toggle))
    private var quickLookButton: FirstMouseButton?

    var isHovered = false {
        didSet {
            removeButton.isHidden = !isHovered
            quickLookButton?.isHidden = !isHovered
        }
    }

    var showsSelection: Bool { selectionNumber != nil }

    var selectionNumber: Int? {
        didSet {
            if oldValue != nil, !showsSelection { container.cancelPress() }
            preview.isSelected = showsSelection
            container.setAccessibilitySelected(showsSelection)
            let action = showsSelection ? "選択から外す" : "選択に追加"
            number.toolTip = action
            number.setAccessibilityLabel("\(item?.name ?? "") を\(action)")
            number.setAccessibilityValue(selectionNumber.map { "選択順 \($0)" })
            number.layer?.backgroundColor = showsSelection ? ShelfCardPreview.blue.cgColor : NSColor.white.withAlphaComponent(0.9).cgColor
            number.layer?.borderWidth = showsSelection ? 1.5 : 0
            number.image = showsSelection ? nil : NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            number.attributedTitle = NSAttributedString(string: selectionNumber.map(String.init) ?? "", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            let width = max(26, ceil(number.attributedTitle.size().width) + 10)
            number.frame = NSRect(x: container.bounds.maxX - 15 - width, y: container.bounds.maxY - 41, width: width, height: 26)
            number.imagePosition = showsSelection ? .noImage : .imageOnly
            guard selectionNumber != oldValue, showsSelection, container.window?.isVisible == true,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [0.8, 1.12, 1]
            pop.duration = 0.2
            number.layer?.add(pop, forKey: "order")
        }
    }

    var item: ShelfItem? {
        didSet {
            if oldValue?.id != item?.id { container.cancelPress() }
            updateQuickLook()
            guard let item else { return }
            let icon = NSWorkspace.shared.icon(forFile: item.url.path)
            imageView?.image = icon
            imageView?.alphaValue = item.isAvailable ? 1 : 0.35
            textField?.stringValue = caption(item.name)
            textField?.setAccessibilityValue(item.name)
            textField?.textColor = item.isAvailable ? .labelColor : .secondaryLabelColor
            status.isHidden = item.isAvailable
            view.toolTip = item.isAvailable ? item.name : "\(item.name)（見つかりません）"
            preview.show(item, icon: icon)
        }
    }

    private func updateQuickLook() {
        guard let item, item.canQuickLook else {
            container.onQuickLook = nil
            quickLookButton?.removeFromSuperview()
            quickLookButton = nil
            return
        }
        container.onQuickLook = { [weak self, id = item.id] in self?.onQuickLook?(id) }
        if quickLookButton == nil {
            let button = FirstMouseButton(image: NSImage(systemSymbolName: "eye", accessibilityDescription: nil)!,
                                          target: self, action: #selector(previewFile(_:)))
            button.frame = NSRect(x: view.bounds.maxX - 41, y: 55, width: 26, height: 26)
            button.autoresizingMask = .minXMargin
            button.toolTip = "クイックルック"
            button.isHidden = !isHovered
            style(button)
            container.addSubview(button)
            quickLookButton = button
        }
        quickLookButton?.setAccessibilityLabel("\(item.name) をクイックルック")
    }

    private var captionWidth: CGFloat = 0

    override func viewDidLayout() {
        super.viewDidLayout()
        if captionWidth != container.bounds.width, let item {
            textField?.stringValue = caption(item.name)
        }
    }

    private func caption(_ name: String) -> String {
        captionWidth = container.bounds.width
        let name = name.singleLineFilename
        let string = NSAttributedString(string: name, attributes: [.font: Self.captionFont])
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var count = CTTypesetterSuggestClusterBreak(typesetter, 0, max(1, captionWidth - 62))
        guard count > 0, count < string.length else { return name }
        let text = name as NSString
        let dot = text.range(of: ".", options: .backwards).location
        if dot > 0, dot < count { count = dot }
        return text.substring(to: count) + "\n" + text.substring(from: count)
    }

    private static let captionFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    override func loadView() {
        container.frame.size = ShelfLayout.CardSize.standard.size
        preview.frame = container.bounds
        preview.autoresizingMask = [.width, .height]
        let icon = NSImageView(frame: NSRect(x: 16, y: 15, width: 22, height: 22))
        // NSImageView's default registration intercepts Finder drops meant for ShelfDropView.
        icon.unregisterDraggedTypes()
        icon.imageScaling = .scaleProportionallyUpOrDown

        let label = NSTextField(wrappingLabelWithString: "")
        label.font = Self.captionFont
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false

        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.textColor = .systemRed
        status.alignment = .center
        status.frame = NSRect(x: 5, y: container.bounds.midY - 22, width: container.bounds.width - 10, height: 18)
        status.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        status.isHidden = true

        removeButton.frame = NSRect(x: 0, y: container.bounds.maxY - 23, width: 23, height: 23)
        removeButton.autoresizingMask = .minYMargin
        removeButton.toolTip = "シェルフから外す"
        removeButton.isHidden = true
        number.frame.size = NSSize(width: 26, height: 26)
        number.autoresizingMask = [.minXMargin, .minYMargin]
        style(removeButton)
        style(number)

        container.onClick = { [weak self] action in
            guard let self, let id = item?.id else { return }
            switch action {
            case .select: onSelect?(id, false)
            case .toggle: onSelect?(id, true)
            case .open: onOpen?(id)
            }
        }
        container.onDragOut = { [weak self] event in
            guard let self, let id = item?.id else { return }
            onDragOut?(id, event)
        }
        container.onMenu = { [weak self] in
            guard let self, let id = item?.id else { return nil }
            return onMenu?(id)
        }
        for subview in [preview, icon, label, status, removeButton, number] {
            container.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
        ])
        view = container
        imageView = icon
        textField = label
    }

    private func style(_ button: NSButton) {
        button.isBordered = false
        button.contentTintColor = NSColor(srgbRed: 0.11, green: 0.18, blue: 0.28, alpha: 1)
        button.wantsLayer = true
        button.layer?.cornerRadius = button.frame.height / 2
        button.layer?.backgroundColor = NSColor.white.cgColor
        button.layer?.borderColor = NSColor.white.cgColor
        button.layer?.shadowOpacity = 0.18
        button.layer?.shadowRadius = 3
        button.layer?.shadowOffset = CGSize(width: 0, height: -1)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        container.cancelPress()
        item = nil
        preview.reset()
        number.layer?.removeAnimation(forKey: "order")
        selectionNumber = nil
        isHovered = false
    }

    @objc private func toggle() {
        container.cancelPress()
        container.onClick?(.toggle)
    }

    @objc private func remove() {
        container.cancelPress()
        if let id = item?.id { onRemove?(id) }
    }

    @objc private func previewFile(_ sender: NSButton) {
        guard sender === quickLookButton else { return }
        container.cancelPress()
        container.onQuickLook?()
    }
}
