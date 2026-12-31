import AppKit
import UniformTypeIdentifiers

final class ShelfItemView: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ShelfItemView")

    private static let controlSize: CGFloat = 26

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
    private lazy var removeButton = ShelfButton("", symbol: "xmark", radius: 11.5, style: .card, target: self, action: #selector(remove))
    /// The place of the card in the selection. It is only there on a selected one.
    private lazy var number = ShelfButton("", radius: Self.controlSize / 2, style: .chosen, target: self, action: #selector(toggle))
    private var quickLookButton: ShelfButton?

    var isHovered = false {
        didSet {
            removeButton.isHidden = !isHovered
            quickLookButton?.isHidden = !isHovered
        }
    }

    var showsSelection: Bool { selectionNumber != nil }
    /// The keys act on the card (F30).
    var isMarked: Bool {
        get { preview.isMarked }
        set { preview.isMarked = newValue }
    }
    var paper: CardPaper { preview.paper }

    var selectionNumber: Int? {
        didSet {
            // The first click of a double click can leave the card out.
            if oldValue != nil, !showsSelection { container.dropPress() }
            container.setAccessibilitySelected(showsSelection)
            container.setAccessibilityValue(selectionNumber.map { "選択順 \($0)" })
            number.toolTip = "選択から外す"
            number.setAccessibilityLabel("\(label) を選択から外す")
            number.setAccessibilityValue(selectionNumber.map { "選択順 \($0)" })
            number.attributedTitle = NSAttributedString(string: selectionNumber.map(String.init) ?? "", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            number.isHidden = !showsSelection
            preview.isSelected = showsSelection
            placeControls()
            guard selectionNumber != oldValue, showsSelection, container.window?.isVisible == true,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = [0.8, 1.12, 1]
            pop.duration = 0.2
            number.layer?.add(pop, forKey: "order")
        }
    }

    private(set) var item: ShelfItem?
    var awaitsOpen: Bool {
        guard case .file = item else { return false }
        return container.awaitsSecondClick
    }

    static func duplicateHints(for items: [ShelfItem]) -> [ShelfItem.ID: String] {
        var originals: [String: [ShelfItem]] = [:]
        var received: [String: [ShelfItem.ID]] = [:]
        for item in items {
            switch item {
            case .file: originals[item.name.singleLineFilename, default: []].append(item)
            case .generated(_, .promise): received[item.name.singleLineFilename, default: []].append(item.id)
            case .generated(_, .text), .generated(_, .webURL), .generated(_, .image), .generated(_, .pdf): break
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

    private weak var scanLine: CALayer?

    func stopScan() { scanLine?.removeFromSuperlayer() }

    func scan() {
        guard case .image = item?.material, view.window?.isVisible == true, let layer = preview.layer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        stopScan()
        let line = CALayer()
        let rect = paper.place(in: preview.bounds)
        line.frame = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 2)
        line.backgroundColor = NSColor.systemCyan.cgColor
        line.shadowOpacity = 0.8
        line.shadowColor = NSColor.systemBlue.cgColor
        line.shadowRadius = 5
        layer.addSublayer(line)
        scanLine = line
        let sweep = CABasicAnimation(keyPath: "position.y")
        sweep.fromValue = preview.isFlipped ? rect.minY : rect.maxY
        sweep.toValue = preview.isFlipped ? rect.maxY : rect.minY
        sweep.duration = 1.2
        sweep.repeatCount = .infinity
        line.add(sweep, forKey: "scan")
    }

    func show(_ item: ShelfItem, hint: String? = nil) {
        if self.item?.id != item.id { stopScan() }
        if self.item?.id != item.id { container.cancelPress() }
        self.item = item
        source.stringValue = switch item {
        case .file: hint.map { "原本 · \($0)" } ?? "原本"
        case .generated(_, .promise): hint.map { "受信 \($0)・一時" } ?? "受信・一時"
        case .generated(_, .text): "一時テキスト"
        case .generated(_, .webURL): "一時リンク"
        case .generated(_, .image): "一時画像"
        case .generated(_, .pdf): "一時PDF"
        }
        source.lineBreakMode = hint?.contains("/") == true ? .byTruncatingTail : .byTruncatingMiddle
        // An original has nothing to add, unless its name is there twice.
        source.isHidden = if case .file = item { hint == nil } else { false }
        textField?.stringValue = caption(item.name)
        textField?.setAccessibilityValue(item.name)
        textField?.textColor = item.isAvailable ? .labelColor : .shelfSecondary
        status.stringValue = item.problem?.title ?? ""
        status.isHidden = item.isAvailable
        label = "\(item.name)\n\(source.stringValue)" + (item.problem.map { "（\($0.title)）" } ?? "")
        view.toolTip = [label, item.problem?.advice].compactMap(\.self).joined(separator: "\n")
        container.setAccessibilityLabel(label)
        updateQuickLook()
        preview.show(item, icon: item.icon)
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
            let button = ShelfButton("", symbol: "eye", radius: Self.controlSize / 2, style: .card,
                                     target: self, action: #selector(previewFile(_:)))
            button.toolTip = "クイックルック"
            button.isHidden = !isHovered
            container.addSubview(button)
            quickLookButton = button
            placeControls()
        }
        quickLookButton?.setAccessibilityLabel("\(label) をクイックルック")
    }

    /// Puts the controls on the corners of the paper. Around a small one they keep apart.
    private func placeControls() {
        let paper = container.convert(preview.paperFrame, from: preview)
        let space = paper.insetBy(dx: min(0, (paper.width - 60) / 2), dy: min(0, (paper.height - 60) / 2))
        func place(_ button: NSButton, width: CGFloat, height: CGFloat, center: NSPoint) {
            let bounds = container.bounds
            button.frame = NSRect(x: min(max(center.x - width / 2, 0), bounds.maxX - width),
                                  y: min(max(center.y - height / 2, 0), bounds.maxY - height), width: width, height: height)
        }
        place(removeButton, width: 23, height: 23, center: NSPoint(x: space.minX + 3, y: space.maxY - 3))
        let width = max(Self.controlSize, ceil(number.attributedTitle.size().width) + 10)
        place(number, width: width, height: Self.controlSize, center: NSPoint(x: space.maxX - 3, y: space.maxY - 3))
        if let quickLookButton {
            place(quickLookButton, width: Self.controlSize, height: Self.controlSize,
                  center: NSPoint(x: space.maxX - Self.controlSize / 2 - 5, y: space.minY + Self.controlSize / 2 + 5))
        }
        status.frame = NSRect(x: 2, y: paper.minY + paper.height * 0.27 - 8, width: container.bounds.width - 4, height: 16)
    }

    private var captionWidth: CGFloat = 0

    override func viewDidLayout() {
        super.viewDidLayout()
        placeControls()
        if captionWidth != container.bounds.width, let item {
            textField?.stringValue = caption(item.name)
        }
    }

    private func caption(_ name: String) -> String {
        captionWidth = container.bounds.width
        let name = name.singleLineFilename
        let string = NSAttributedString(string: name, attributes: [.font: Self.captionFont])
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let count = CTTypesetterSuggestLineBreak(typesetter, 0, max(1, captionWidth - 20))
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
        preview.onPaperChange = { [weak self] in self?.placeControls() }

        let label = NSTextField(wrappingLabelWithString: "")
        label.font = Self.captionFont
        label.maximumNumberOfLines = 2
        label.alignment = .center
        label.lineBreakMode = .byTruncatingHead
        label.translatesAutoresizingMaskIntoConstraints = false
        source.font = .systemFont(ofSize: 10, weight: .medium)
        source.textColor = .shelfSecondary
        source.alignment = .center
        source.translatesAutoresizingMaskIntoConstraints = false

        status.font = .systemFont(ofSize: 11, weight: .medium)
        status.textColor = .shelfAlert
        status.alignment = .center

        removeButton.toolTip = "シェルフから外す"
        removeButton.setAccessibilityLabel("シェルフから外す")
        removeButton.isHidden = true
        number.isHidden = true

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
        for subview in [preview, label, source, status, removeButton, number] {
            container.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: container.bottomAnchor, constant: 6 - ShelfCardPreview.captionHeight),
            source.topAnchor.constraint(equalTo: label.bottomAnchor),
            source.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            source.trailingAnchor.constraint(equalTo: label.trailingAnchor),
        ])
        view = container
        textField = label
    }

    func cancelPress() {
        container.cancelPress()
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
        isMarked = false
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
