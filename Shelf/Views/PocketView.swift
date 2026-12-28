import AppKit

/// The cat that holds the items while the shelf is folded (F31).
///
/// The face moves the cat and opens the shelf. The papers above it are the items, and a drag from them takes all of them.
/// The cats beside the one in use are small (F33).
final class PocketView: DropTargetView {
    static let size = CGSize(width: 148, height: 172)
    /// Without the papers, which lie on the open shelf.
    static let openHeight: CGFloat = 134
    /// Where the lower edge of the open shelf is. The tips of the ears reach over it.
    static let shelfLine: CGFloat = 121
    static let smallSize = CGSize(width: 88, height: 100)
    static let smallScale: CGFloat = 0.58
    static let maximumMagnification: CGFloat = 1.4

    let isSmall: Bool
    private let scale: CGFloat
    /// The middle of the head.
    private let center: CGPoint
    /// In frame coordinates. The drop area can be narrower on one side of the face.
    private(set) var chinX: CGFloat
    /// Where the cat sits, from the lower edge of the view.
    var floor: CGFloat { center.y - CatFaceView.chin * scale }

    /// Called when the cat is clicked.
    var onPress: (() -> Void)?
    var onUndo: (() -> Void)?
    var onHide: (() -> Void)?

    let face: CatFaceView
    /// The papers. A drag from here takes everything that can be handed over (F6).
    let papers = ShelfDragOriginView()
    private var sheets: [ShelfCardPreview] = []
    private let message = BackedStack()
    private let label = settingsLabel("", size: 11, weight: .semibold)
    private let symbol = settingsIcon("checkmark.circle.fill", color: .shelfSuccess, size: 11)
    private let progress = ProgressMark()
    private(set) lazy var undoButton = ShelfButton("", symbol: "arrow.uturn.backward", radius: 14, target: self, action: #selector(undo(_:)))
    /// Puts the cats away. As the × of a card, it is only there while the pointer is.
    private(set) lazy var hideButton = ShelfButton("", symbol: "minus", radius: Self.hideButtonSize / 2, style: .card,
                                                   target: self, action: #selector(hide(_:)))
    private static let hideButtonSize: CGFloat = 23
    private var success = ""
    private var reception = ""
    private var undoCount = 0
    private var availableCount = 0

    /// What the cat is for, as VoiceOver and the tooltip tell it.
    var title = "シェルフ" { didSet { if title != oldValue { updateLabel() } } }
    /// What a drag of the face does.
    var dragHint = "ドラッグで動かす" { didSet { if dragHint != oldValue { updateLabel() } } }

    /// Items stay here when a drag delivers them. The pin on the bell tells so, with the shelf open or folded.
    private(set) var keepsItems = false

    /// Whether the shelf is open. The items are there then, along with what there is to tell.
    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            papers.cancelPress()
            updateParts()
            updateLabel()
        }
    }

    /// Whether the cat looks out from behind the one in use. Only its face shows then, and that there is something to read.
    var isBehind = false {
        didSet {
            guard isBehind != oldValue else { return }
            updateParts()
            updateLabel()
        }
    }

    /// The pointer is over the cat.
    var isHovered = false { didSet { if isHovered != oldValue { updateParts() } } }

    /// Other cats look out on the left, where the button would cover them.
    var hidesOnRight = false { didSet { if hidesOnRight != oldValue { placeHideButton() } } }

    init(coat: Coat = .kuro, isSmall: Bool = false) {
        self.isSmall = isSmall
        scale = isSmall ? Self.smallScale : 1
        let size = isSmall ? Self.smallSize : Self.size
        center = CGPoint(x: size.width / 2, y: isSmall ? 45.5 : 78)
        chinX = center.x
        face = CatFaceView(coat: coat, scale: scale, bellScale: isSmall ? 0.72 : 1)
        // Only the top needs extra room for enlarged papers. Below the chin are the name tags.
        let height = isSmall ? size.height * Self.maximumMagnification : size.height
        super.init(frame: NSRect(x: 0, y: 0, width: size.width, height: height))
        wantsLayer = true
        // The window gets lower when the shelf opens. The cat stays where it is.
        if !isSmall { autoresizingMask = [.width, .height] }
        let paperLine = center.y + 6 * scale
        papers.frame = NSRect(x: 0, y: paperLine, width: size.width, height: size.height - paperLine)
        papers.onClick = { [weak self] _ in self?.onPress?() }
        papers.setAccessibilityElement(true)
        papers.setAccessibilityRole(.button)
        addSubview(papers)
        face.frame = NSRect(x: 0, y: 0, width: size.width, height: isSmall ? size.height : Self.openHeight)
        face.center = center
        face.onPress = { [weak self] in self?.onPress?() }
        addSubview(face)

        symbol.unregisterDraggedTypes()
        message.radius = 11
        message.spacing = 3
        message.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        for part in [progress, symbol, label] { message.addArrangedSubview(part) }
        message.heightAnchor.constraint(equalToConstant: 22).isActive = true
        for part in [message, undoButton] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
            NSLayoutConstraint.activate([
                part.centerXAnchor.constraint(equalTo: leftAnchor, constant: center.x),
                part.centerYAnchor.constraint(equalTo: bottomAnchor, constant: isSmall ? -13 : -22),
                part.widthAnchor.constraint(lessThanOrEqualToConstant: size.width),
            ])
        }
        if !isSmall {
            hideButton.toolTip = "隠す（項目は残ります）"
            hideButton.setAccessibilityLabel("隠す")
            addSubview(hideButton)
            placeHideButton()
        }
        papers.onMenu = { [weak self] in self?.menu }
        updateParts()
        updateLabel()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Called when a drag that can be dropped here comes over the cat.
    var onTargeted: (() -> Void)?
    override var isTargeted: Bool {
        didSet {
            face.isTargeted = isTargeted
            if isTargeted, !oldValue { onTargeted?() }
        }
    }
    override var menu: NSMenu? { didSet { face.menu = menu } }

    // MARK: What it holds

    func show(_ status: CatStatus) {
        let items = status.items
        title = status.isWorkspace || isSmall ? status.title : "シェルフ"
        keepsItems = status.keepsItems
        face.isPinned = !isSmall && !status.isWorkspace && keepsItems
        if !isSmall, undoCount != status.undoCount { offerUndo(of: status.undoCount) }
        let grew = items.count > face.count
        availableCount = status.availableCount
        success = (isSmall ? status.result?.short.replacingOccurrences(of: "\n", with: "") : status.result?.text) ?? ""
        reception = status.pending == 0 ? "" : (isSmall ? "" : "受信待ち ") + "\(status.pending)件"
        face.count = items.count
        face.hasProblem = status.hasProblem
        let shown = Array(items.suffix(4))
        let places = Self.places[shown.count]
        while sheets.count > shown.count { sheets.removeLast().removeFromSuperview() }
        for (index, item) in shown.enumerated() {
            if index == sheets.count {
                let sheet = ShelfCardPreview(frame: NSRect(x: 0, y: 0, width: 100 * scale, height: 100 * scale))
                sheet.tuckedScale = scale
                sheets.append(sheet)
                papers.addSubview(sheet)
            }
            let sheet = sheets[index]
            let place = places[index]
            sheet.tilt = place.tilt
            sheet.setFrameOrigin(NSPoint(x: center.x + (place.x - 50) * scale,
                                         y: center.y + (place.y - 50) * scale - papers.frame.minY))
            if sheet.item?.looksLike(item) != true { sheet.show(item, icon: item.icon) }
        }
        updateParts()
        updateLabel()
        if grew { land() }
    }

    /// From the back to the front, for each number of papers.
    private static let places: [[(x: CGFloat, y: CGFloat, tilt: CGFloat)]] = [
        [],
        [(0, 47, -4)],
        [(-17, 47, -10), (16, 45, 9)],
        [(-21, 46, -11), (21, 43, 13), (-1, 39, -3)],
        [(13, 51, 8), (-21, 46, -11), (23, 40, 15), (-7, 38, -4)],
    ]

    func sheet(for id: ShelfItem.ID) -> ShelfCardPreview? { sheets.first { $0.item?.id == id } }

    // MARK: What it tells

    private func offerUndo(of count: Int) {
        undoCount = count
        undoButton.title = "\(count)件を戻す"
        undoButton.imagePosition = .imageLeading
        undoButton.toolTip = "外した\(count)件を元に戻す"
        undoButton.setAccessibilityLabel(undoButton.toolTip)
    }

    private func updateParts() {
        papers.isHidden = isOpen || sheets.isEmpty || isBehind
        // The open shelf tells both itself.
        let text = success.isEmpty ? reception : success
        message.isHidden = isOpen || text.isEmpty || isBehind
        label.stringValue = text
        symbol.isHidden = success.isEmpty
        progress.isHidden = !success.isEmpty
        undoButton.isHidden = isOpen || undoCount == 0 || !message.isHidden
        // The open shelf has a button of its own.
        if !isSmall { hideButton.isHidden = isOpen || !isHovered }
        face.showsBell = message.isHidden && undoButton.isHidden && (!isBehind || face.hasProblem)
    }

    /// Beside the jaw, above what is told in the place of the bell.
    private func placeHideButton() {
        let size = Self.hideButtonSize
        hideButton.frame = NSRect(x: center.x + (hidesOnRight ? 56 : -56) - size / 2, y: 45 - size / 2, width: size, height: size)
    }

    @objc private func undo(_ sender: NSButton) { onUndo?() }
    @objc private func hide(_ sender: NSButton) { onHide?() }

    private func updateLabel() {
        let count = face.count
        let action = isOpen ? "クリックでたたむ" : "クリックで開く"
        // There is no tag to tell the name of a cat that looks out from behind.
        face.toolTip = (isBehind ? [title, action] : [action, dragHint]).filter { !$0.isEmpty }.joined(separator: "。")
        face.setAccessibilityLabel("\(title)、\(count == 0 ? "空" : "\(count)件")")
        face.setAccessibilityHelp(action + (keepsItems ? "。渡した項目は残ります" : "") + (face.hasProblem ? "。確認が必要なことがあります" : ""))
        face.setAccessibilityExpanded(isOpen)
        let total = "渡せる全\(availableCount)件"
        papers.toolTip = availableCount == 0 ? "いま渡せる項目がありません"
            : "ドラッグで\(total)をコピー" + (keepsItems ? "。渡した項目は残ります" : "")
        papers.setAccessibilityLabel(availableCount == 0 ? "渡せる項目なし" : papers.toolTip)
    }

    // MARK: Mouse

    /// The visible parts of a small cat, including what overlaps the next drop area.
    func picture(at point: CGPoint) -> NSView? {
        guard face.frame.contains(point) else { return nil }
        if let hit = face.hitTest(point) { return hit }
        if !papers.isHidden, sheets.contains(where: { $0.containsPaper(at: $0.convert(point, from: self)) }) { return papers }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit.isDescendant(of: message) { return face }
        return hit === self ? nil : hit
    }

    func cancelPress() {
        papers.cancelPress()
        face.cancelPress()
    }

    /// Finds out whether the pointer, at `point` on the screen, is over the cat, and returns what is under it there.
    func updateHover(at point: CGPoint) -> NSView? {
        guard let window, window.isVisible, let superview else {
            isHovered = false
            return nil
        }
        let place = superview.convert(window.convertPoint(fromScreen: point), from: nil)
        // The whole view, as the way to the button can lead over a transparent part.
        isHovered = frame.contains(place)
        return hitTest(place)
    }

    // MARK: Motion

    private(set) var magnification: CGFloat = 1

    /// AppKit can pick the destination again after mouse-up. Keep its frame fixed for the whole layout.
    func place(at chin: CGPoint, space: (left: CGFloat, right: CGFloat)) {
        chinX = space.left
        frame = CGRect(x: chin.x - chinX, y: chin.y - floor, width: space.left + space.right, height: frame.height)
        setBoundsOrigin(CGPoint(x: center.x - chinX, y: 0))
    }

    /// Zoom around the chin without changing the drop rectangle.
    func magnify(by factor: CGFloat, animated: Bool) {
        guard factor != magnification else { return }
        let previous = magnification
        magnification = factor
        bounds = CGRect(x: center.x - chinX / factor, y: floor * (1 - 1 / factor),
                        width: frame.width / factor, height: frame.height / factor)
        face.needsDisplay = true
        if animated { glide(from: 0, size: previous / factor, around: CGPoint(x: chinX, y: floor)) }
    }

    func draw(openness: CGFloat) {
        let scale = 0.2 + 0.8 * openness
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.setAffineTransform(CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale, tx: center.x * (1 - scale), ty: center.y * (1 - scale)))
        layer?.opacity = Float(min(1, openness * 2.5))
        CATransaction.commit()
    }

    /// The cat gives a little under something that drops into it.
    private func land() {
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        func squash(_ amount: CGFloat) -> CATransform3D {
            let x = 1 + amount * 0.5, y = 1 - amount
            let base = floor
            return CATransform3D(m11: x, m12: 0, m13: 0, m14: 0, m21: 0, m22: y, m23: 0, m24: 0, m31: 0, m32: 0, m33: 1, m34: 0,
                                 m41: center.x * (1 - x), m42: base * (1 - y), m43: 0, m44: 1)
        }
        let squeeze = CAKeyframeAnimation(keyPath: "transform")
        squeeze.values = [0, 0.12, -0.04, 0].map { NSValue(caTransform3D: squash($0)) }
        squeeze.keyTimes = [0, 0.35, 0.7, 1]
        squeeze.duration = 0.36
        face.layer?.add(squeeze, forKey: "land")
    }
}

/// The head of the cat, with the same outline as the icon in the menu bar.
final class CatFaceView: NSView {
    /// From the middle of the head down to the chin.
    static let chin: CGFloat = 53.475

    private let coat: Coat
    private let scale: CGFloat
    private let bellScale: CGFloat
    /// Around the middle of the head, in the coordinates of this view.
    var center = CGPoint.zero
    var onPress: (() -> Void)?
    /// Called when a drag starts, in place of moving the window.
    var onDrag: ((NSEvent) -> Void)?
    var count = 0 { didSet { if count != oldValue { needsDisplay = true } } }
    /// There is something to read on the shelf.
    var hasProblem = false { didSet { if hasProblem != oldValue { needsDisplay = true } } }
    /// Items stay when they are handed over.
    var isPinned = false { didSet { if isPinned != oldValue { needsDisplay = true } } }
    var showsBell = true { didSet { if showsBell != oldValue { needsDisplay = true } } }
    /// A drag is over the cat.
    var isTargeted = false { didSet { if isTargeted != oldValue { needsDisplay = true } } }
    var isAsleep = false { didSet { if isAsleep != oldValue { needsDisplay = true } } }
    private var press: NSEvent?

    init(coat: Coat = .kuro, scale: CGFloat = 1, bellScale: CGFloat = 1) {
        self.coat = coat
        self.scale = scale
        self.bellScale = bellScale
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let point = convert(point, from: superview)
        let head = CatShape.head.placed(CatShape.transform(chin: chinPoint, scale: scale))
        return head.contains(point) || bellIsVisible && bell.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func cancelPress() { press = nil }

    override func mouseDown(with event: NSEvent) { press = event }

    override func mouseDragged(with event: NSEvent) {
        guard let press, hypot(event.locationInWindow.x - press.locationInWindow.x,
                               event.locationInWindow.y - press.locationInWindow.y) >= 3 else { return }
        cancelPress()
        if let onDrag { onDrag(event) } else { window?.performDrag(with: press) }
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        cancelPress()
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    // MARK: Drawing

    private var chinPoint: NSPoint { NSPoint(x: center.x, y: center.y - Self.chin * scale) }

    private var bellIsVisible: Bool { showsBell && (count > 0 || hasProblem) }

    private var bell: NSRect {
        let height = 28 * bellScale
        let width = max(height, ceil(bellText.size().width) + pinWidth + 14 * bellScale)
        return NSRect(x: center.x - width / 2, y: chinPoint.y + 1.475 * scale - height / 2, width: width, height: height)
    }

    /// The room for the pin before the count. What there is to read comes first.
    private var pinWidth: CGFloat { isPinned && !hasProblem ? 14 : 0 }

    private static let pin = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [NSColor(rgb: 0x3a2503)])))

    private var bellText: NSAttributedString {
        NSAttributedString(string: hasProblem ? "!" : "\(count)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 15 * bellScale, weight: .semibold),
            .foregroundColor: hasProblem ? NSColor.white : NSColor(rgb: 0x3a2503),
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        // Scale the gradient itself so it fades to transparent along both axes.
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSAffineTransform()
        shadow.translateX(by: chinPoint.x, yBy: chinPoint.y + 3 * scale)
        shadow.scaleX(by: 65 * scale, yBy: 16 * scale)
        shadow.concat()
        NSGradient(starting: NSColor(rgb: 0x081735, alpha: 0.3), ending: NSColor(rgb: 0x081735, alpha: 0))?
            .draw(fromCenter: .zero, radius: 0, toCenter: .zero, radius: 1, options: [])
        NSGraphicsContext.restoreGraphicsState()

        CatHead(coat: coat, isTargeted: isTargeted, isAsleep: isAsleep).draw(at: chinPoint, scale: scale)

        guard bellIsVisible else { return }
        let bell = bell
        let shape = NSBezierPath(roundedRect: bell.insetBy(dx: 0.5, dy: 0.5), xRadius: (bell.height - 1) / 2, yRadius: (bell.height - 1) / 2)
        let colors = hasProblem ? (0xd42a35, 0xb3121f) : (0xffe28a, 0xf7a823)
        NSGradient(starting: NSColor(rgb: colors.0), ending: NSColor(rgb: colors.1))?.draw(in: shape, angle: -90)
        NSColor.white.withAlphaComponent(0.55).setStroke()
        shape.stroke()
        let text = bellText
        let textSize = text.size()
        let start = bell.midX - (pinWidth + textSize.width) / 2
        if pinWidth > 0, let pin = Self.pin {
            pin.draw(in: NSRect(x: start, y: bell.midY - pin.size.height / 2, width: pin.size.width, height: pin.size.height))
        }
        text.draw(at: NSPoint(x: start + pinWidth, y: bell.midY - textSize.height / 2))
    }
}
