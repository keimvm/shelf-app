import AppKit
import UniformTypeIdentifiers

final class ShelfItemView: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ShelfItemView")

    private static let controlInset: CGFloat = 15
    private static let controlSize: CGFloat = 26
    static let cornerControlExtent = controlInset + controlSize

    var onDragOut: ((ShelfItem.ID, NSEvent) -> Void)?
    var onSelect: ((ShelfItem.ID, _ command: Bool) -> Void)?
    var onOpen: ((ShelfItem.ID) -> Void)?
    var onQuickLook: ((ShelfItem.ID) -> Void)?
    var onMenu: ((ShelfItem.ID) -> NSMenu?)?
    var onRemove: ((ShelfItem.ID) -> Void)?

    private let container = ShelfDragOriginView()
    private let preview = ShelfCardPreview()
    private let source = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    /// Names the card for a screen reader. The tooltip adds what to do about a problem.
    private var label = ""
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
    var dragThumbnail: NSImage? { preview.dragThumbnail }

    var selectionNumber: Int? {
        didSet {
            if oldValue != nil, !showsSelection { container.cancelPress() }
            container.setAccessibilitySelected(showsSelection)
            let action = showsSelection ? "選択から外す" : "選択に追加"
            number.toolTip = action
            number.setAccessibilityLabel("\(label) を\(action)")
            number.setAccessibilityValue(selectionNumber.map { "選択順 \($0)" })
            number.layer?.backgroundColor = showsSelection ? ShelfCardPreview.blue.cgColor : NSColor.white.withAlphaComponent(0.9).cgColor
            number.layer?.borderWidth = showsSelection ? 1.5 : 0
            number.image = showsSelection ? nil : NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            number.attributedTitle = NSAttributedString(string: selectionNumber.map(String.init) ?? "", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            let width = max(Self.controlSize, ceil(number.attributedTitle.size().width) + 10)
            preview.selectionWidth = showsSelection ? width : nil
            number.frame = NSRect(x: container.bounds.maxX - Self.controlInset - width,
                                  y: container.bounds.maxY - Self.cornerControlExtent,
                                  width: width, height: Self.controlSize)
            number.imagePosition = showsSelection ? .noImage : .imageOnly
            guard selectionNumber != oldValue, showsSelection, container.window?.isVisible == true,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [0.8, 1.12, 1]
            pop.duration = 0.2
            number.layer?.add(pop, forKey: "order")
        }
    }

    private(set) var item: ShelfItem?

    static func duplicateHints(for items: [ShelfItem]) -> [ShelfItem.ID: String] {
        var originals: [String: [ShelfItem]] = [:]
        var received: [String: [ShelfItem.ID]] = [:]
        for item in items {
            switch item {
            case .file: originals[item.name.singleLineFilename, default: []].append(item)
            case .generated(_, .promise): received[item.name.singleLineFilename, default: []].append(item.id)
            case .generated(_, .text), .generated(_, .webURL): break
            }
        }
        var hints: [ShelfItem.ID: String] = [:]
        for ids in received.values where ids.count > 1 {
            for (index, id) in ids.enumerated() { hints[id] = String(index + 1) }
        }
        for group in originals.values where group.count > 1 {
            var pending = group
            var depth = 1
            while !pending.isEmpty {
                let paths = Dictionary(grouping: pending) { $0.url.pathComponents.dropLast().suffix(depth) }
                pending.removeAll()
                for (path, matches) in paths {
                    if matches.count == 1 {
                        hints[matches[0].id] = NSString.path(withComponents: Array(path)).singleLineFilename
                    } else if path.count == depth {
                        pending.append(contentsOf: matches)
                    }
                }
                depth += 1
            }
        }
        return hints
    }

    func show(_ item: ShelfItem, hint: String? = nil) {
        if self.item?.id != item.id { container.cancelPress() }
        self.item = item
        source.stringValue = switch item {
        case .file: hint.map { "原本 · \($0)" } ?? "原本"
        case .generated(_, .promise): hint.map { "受信 \($0)・一時" } ?? "受信・一時"
        case .generated(_, .text): "一時テキスト"
        case .generated(_, .webURL): "一時リンク"
        }
        source.lineBreakMode = hint?.contains("/") == true ? .byTruncatingTail : .byTruncatingMiddle
        let icon = item.icon
        imageView?.image = icon
        imageView?.alphaValue = item.isAvailable ? 1 : 0.35
        textField?.stringValue = caption(item.name)
        textField?.setAccessibilityValue(item.name)
        textField?.textColor = item.isAvailable ? .labelColor : .secondaryLabelColor
        status.stringValue = item.problem?.title ?? ""
        status.isHidden = item.isAvailable
        label = "\(item.name)\n\(source.stringValue)" + (item.problem.map { "（\($0.title)）" } ?? "")
        view.toolTip = [label, item.problem?.advice].compactMap(\.self).joined(separator: "\n")
        container.setAccessibilityLabel(label)
        updateQuickLook()
        preview.show(item, icon: icon)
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
            button.frame = NSRect(x: view.bounds.maxX - Self.cornerControlExtent, y: 64,
                                  width: Self.controlSize, height: Self.controlSize)
            button.autoresizingMask = .minXMargin
            button.toolTip = "クイックルック"
            button.isHidden = !isHovered
            style(button)
            container.addSubview(button)
            quickLookButton = button
        }
        quickLookButton?.setAccessibilityLabel("\(label) をクイックルック")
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
        let count = CTTypesetterSuggestLineBreak(typesetter, 0, max(1, captionWidth - 30))
        guard count > 0, count < string.length else { return name }
        let stem = name[..<(name.dropFirst().lastIndex(of: ".") ?? name.endIndex)]
        let digits = stem.reversed().prefix(while: \.isNumber).count
        let keep = digits == stem.count ? 1 : max(1, digits)
        let split = min(String.Index(utf16Offset: count, in: name), stem.dropLast(keep).endIndex)
        guard split > name.startIndex else { return name }
        return String(name[..<split]) + "\n" + name[split...]
    }

    private static let captionFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    override func loadView() {
        container.frame.size = ShelfLayout.CardSize.standard.size
        container.setAccessibilityElement(true)
        container.setAccessibilityRole(.group)
        preview.frame = container.bounds
        preview.autoresizingMask = [.width, .height]
        let icon = NSImageView(frame: NSRect(x: 12, y: 9, width: 16, height: 16))
        // NSImageView's default registration intercepts Finder drops meant for ShelfDropView.
        icon.unregisterDraggedTypes()
        icon.imageScaling = .scaleProportionallyUpOrDown

        let label = NSTextField(wrappingLabelWithString: "")
        label.font = Self.captionFont
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingHead
        label.translatesAutoresizingMaskIntoConstraints = false
        source.font = .systemFont(ofSize: 10, weight: .medium)
        source.textColor = .secondaryLabelColor
        source.translatesAutoresizingMaskIntoConstraints = false

        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.textColor = .systemRed
        status.alignment = .center
        status.frame = NSRect(x: 5, y: container.bounds.midY - 7, width: container.bounds.width - 10, height: 18)
        status.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        status.isHidden = true

        removeButton.frame = NSRect(x: 0, y: container.bounds.maxY - 23, width: 23, height: 23)
        removeButton.autoresizingMask = .minYMargin
        removeButton.toolTip = "シェルフから外す"
        removeButton.isHidden = true
        number.frame.size = NSSize(width: Self.controlSize, height: Self.controlSize)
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
        for subview in [preview, icon, label, source, status, removeButton, number] {
            container.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: container.bottomAnchor, constant: -41),
            source.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 1),
            source.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            source.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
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
        // The next item usually needs the button again, and AppKit keeps a little memory for each new one.
        container.onQuickLook = nil
        source.stringValue = ""
        label = ""
        view.toolTip = nil
        container.setAccessibilityLabel(nil)
        container.setAccessibilityHelp(nil)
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

extension ShelfItem {
    /// A server that stopped answering can hold up a look at the file itself, so only its name is used there.
    @MainActor var icon: NSImage {
        if case .file(let reference) = self, !reference.isAvailable || reference.isOnNetwork {
            let isDirectory = reference.identity?.isDirectory == true
            let named = UTType(filenameExtension: url.pathExtension, conformingTo: isDirectory ? .directory : .data)
            return NSWorkspace.shared.icon(for: named ?? (isDirectory ? .folder : .data))
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
