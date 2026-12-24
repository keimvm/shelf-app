import AppKit

/// The cat that holds the items while the shelf is folded (F31).
///
/// The face moves the cat and opens the shelf. The papers above it are the items, and a drag from them takes all of them.
final class PocketView: DropTargetView {
    static let size = CGSize(width: 148, height: 172)
    /// Without the papers, which lie on the open shelf.
    static let openHeight: CGFloat = 134
    /// Where the lower edge of the open shelf is. The tips of the ears reach 12 pt over it.
    static let shelfLine: CGFloat = 121
    private static let center = CGPoint(x: 74, y: 78)

    /// Called when the cat is clicked.
    var onPress: (() -> Void)?

    let face = CatFaceView()
    /// The papers. A drag from here takes everything that can be handed over (F6).
    let papers = ShelfDragOriginView()
    private var sheets: [ShelfCardPreview] = []
    private let message = BackedStack()
    private let label = settingsLabel("", size: 11, weight: .semibold)
    private let symbol = settingsIcon("checkmark.circle.fill", color: .shelfSuccess, size: 11)
    private let progress = ProgressMark()
    let undoButton: ShelfButton
    private var dismissal: Task<Void, Never>?
    private var confirmation = ""
    private var reception = ""
    private var undoCount = 0
    private var availableCount = 0

    /// Items stay here when a drag delivers them. The pin on the bell tells so, with the shelf open or folded.
    var keepsItems = false {
        didSet {
            guard keepsItems != oldValue else { return }
            face.isPinned = keepsItems
            updateLabel()
        }
    }

    /// Whether the shelf is open. The items are there then, along with what there is to tell.
    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            papers.cancelPress()
            updateParts()
            updateLabel()
        }
    }

    init(target: AnyObject, undo: Selector) {
        undoButton = ShelfButton("", symbol: "arrow.uturn.backward", radius: 14, target: target, action: undo)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        // The window gets lower when the shelf opens. The cat stays where it is.
        autoresizingMask = [.width, .height]
        papers.frame = NSRect(x: 0, y: Self.center.y + 6, width: Self.size.width, height: Self.size.height - Self.center.y - 6)
        papers.onClick = { [weak self] _ in self?.onPress?() }
        papers.setAccessibilityElement(true)
        papers.setAccessibilityRole(.button)
        addSubview(papers)
        face.frame = NSRect(x: 0, y: 0, width: Self.size.width, height: Self.openHeight)
        face.center = Self.center
        face.onPress = { [weak self] in self?.onPress?() }
        addSubview(face)

        symbol.unregisterDraggedTypes()
        message.radius = 11
        message.spacing = 3
        message.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        for part in [progress, symbol, label] { message.addArrangedSubview(part) }
        for part in [message, undoButton] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
            NSLayoutConstraint.activate([
                part.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Self.center.x),
                part.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -22),
                part.widthAnchor.constraint(lessThanOrEqualToConstant: Self.size.width),
            ])
        }
        papers.onMenu = { [weak self] in self?.menu }
        updateParts()
        updateLabel()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isTargeted: Bool { didSet { face.isTargeted = isTargeted } }
    override var menu: NSMenu? { didSet { face.menu = menu } }

    // MARK: What it holds

    func show(_ items: [ShelfItem], available: Int, reception: String, hasProblem: Bool) {
        let grew = items.count > face.count
        availableCount = available
        self.reception = reception
        face.count = items.count
        face.hasProblem = hasProblem
        let shown = Array(items.suffix(4))
        let places = Self.places[shown.count]
        while sheets.count > shown.count { sheets.removeLast().removeFromSuperview() }
        for (index, item) in shown.enumerated() {
            if index == sheets.count {
                let sheet = ShelfCardPreview(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
                sheets.append(sheet)
                papers.addSubview(sheet)
            }
            let sheet = sheets[index]
            let place = places[index]
            sheet.tilt = place.tilt
            sheet.setFrameOrigin(NSPoint(x: Self.center.x + place.x - 50, y: Self.center.y + place.y - 50 - papers.frame.minY))
            if sheet.item != item { sheet.show(item, icon: item.icon) }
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

    /// Shows a success for a moment. The open shelf does so itself.
    func confirm(_ text: String) {
        dismissal?.cancel()
        confirmation = text
        updateParts()
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissal?.cancel()
        confirmation = ""
        updateParts()
    }

    func offerUndo(of count: Int) {
        undoCount = count
        undoButton.title = "\(count)件を戻す"
        undoButton.imagePosition = .imageLeading
        undoButton.toolTip = "外した\(count)件を元に戻す"
        undoButton.setAccessibilityLabel(undoButton.toolTip)
        updateParts()
    }

    private func updateParts() {
        papers.isHidden = isOpen || sheets.isEmpty
        let text = confirmation.isEmpty ? reception : confirmation
        message.isHidden = isOpen || text.isEmpty
        label.stringValue = text
        symbol.isHidden = confirmation.isEmpty
        progress.isHidden = !confirmation.isEmpty
        undoButton.isHidden = isOpen || undoCount == 0 || !message.isHidden
        face.showsBell = message.isHidden && undoButton.isHidden
    }

    private func updateLabel() {
        let count = face.count
        let action = isOpen ? "クリックでたたむ" : "クリックで開く"
        face.toolTip = action + "。ドラッグで動かす"
        face.setAccessibilityLabel("シェルフ、\(count == 0 ? "空" : "\(count)件")")
        face.setAccessibilityHelp(action + (keepsItems ? "。渡した項目は残ります" : "") + (face.hasProblem ? "。確認が必要なことがあります" : ""))
        face.setAccessibilityExpanded(isOpen)
        let total = "渡せる全\(availableCount)件"
        papers.toolTip = availableCount == 0 ? "いま渡せる項目がありません"
            : "ドラッグで\(total)をコピー" + (keepsItems ? "。渡した項目は残ります" : "")
        papers.setAccessibilityLabel(availableCount == 0 ? "渡せる項目なし" : "ドラッグで\(total)をコピー")
    }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit.isDescendant(of: message) { return face }
        return hit === self ? nil : hit
    }

    func cancelPress() {
        papers.cancelPress()
        face.cancelPress()
    }

    // MARK: Motion

    func draw(openness: CGFloat) {
        let scale = 0.2 + 0.8 * openness
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.setAffineTransform(CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale, tx: Self.center.x * (1 - scale), ty: Self.center.y * (1 - scale)))
        layer?.opacity = Float(min(1, openness * 2.5))
        CATransaction.commit()
    }

    /// The cat gives a little under something that drops into it.
    private func land() {
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        func squash(_ amount: CGFloat) -> CATransform3D {
            let x = 1 + amount * 0.5, y = 1 - amount
            let base = Self.center.y - 54
            return CATransform3D(m11: x, m12: 0, m13: 0, m14: 0, m21: 0, m22: y, m23: 0, m24: 0, m31: 0, m32: 0, m33: 1, m34: 0,
                                 m41: Self.center.x * (1 - x), m42: base * (1 - y), m43: 0, m44: 1)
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
    private static let scale: CGFloat = 7.33
    /// Around the middle of the head, in the coordinates of this view.
    var center = CGPoint.zero
    var onPress: (() -> Void)?
    var count = 0 { didSet { if count != oldValue { needsDisplay = true } } }
    /// There is something to read on the shelf.
    var hasProblem = false { didSet { if hasProblem != oldValue { needsDisplay = true } } }
    /// Items stay when they are handed over.
    var isPinned = false { didSet { if isPinned != oldValue { needsDisplay = true } } }
    var showsBell = true { didSet { if showsBell != oldValue { needsDisplay = true } } }
    /// A drag is over the cat.
    var isTargeted = false { didSet { if isTargeted != oldValue { needsDisplay = true } } }
    private var press: NSEvent?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let point = convert(point, from: superview)
        return head.contains(point) || bellIsVisible && bell.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func cancelPress() { press = nil }

    override func mouseDown(with event: NSEvent) { press = event }

    override func mouseDragged(with event: NSEvent) {
        guard let press, hypot(event.locationInWindow.x - press.locationInWindow.x,
                               event.locationInWindow.y - press.locationInWindow.y) >= 3 else { return }
        cancelPress()
        window?.performDrag(with: press)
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

    /// From the coordinates of the icon, 20 × 20 with the origin at the top.
    private func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        NSPoint(x: center.x + (x - 10) * Self.scale, y: center.y + 74.8 - y * Self.scale)
    }

    private func curve(_ path: NSBezierPath, _ control: (CGFloat, CGFloat), _ end: (CGFloat, CGFloat)) {
        path.curve(to: point(end.0, end.1), controlPoint: point(control.0, control.1))
    }

    private var head: NSBezierPath {
        let path = NSBezierPath()
        path.move(to: point(1, 3.5))
        curve(path, (0.95, 2.5), (2.1, 3))
        path.line(to: point(6.1, 5.6))
        curve(path, (10, 5.2), (13.9, 5.6))
        path.line(to: point(17.9, 3))
        curve(path, (19.05, 2.5), (19, 3.5))
        path.line(to: point(18.45, 10.3))
        curve(path, (17.9, 17.5), (10, 17.5))
        curve(path, (2.1, 17.5), (1.55, 10.3))
        path.close()
        return path
    }

    private var bellIsVisible: Bool { showsBell && (count > 0 || hasProblem) }

    private var bell: NSRect {
        let width = max(28, ceil(bellText.size().width) + pinWidth + 14)
        return NSRect(x: center.x - width / 2, y: center.y - 66, width: width, height: 28)
    }

    /// The room for the pin before the count. What there is to read comes first.
    private var pinWidth: CGFloat { isPinned && !hasProblem ? 14 : 0 }

    private static let pin = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [color(0x3a2503)])))

    private var bellText: NSAttributedString {
        NSAttributedString(string: hasProblem ? "!" : "\(count)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: hasProblem ? NSColor.white : Self.color(0x3a2503),
        ])
    }

    private static func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }

    override func draw(_ dirtyRect: NSRect) {
        let floor = point(10, 17.4)
        let shadow = NSRect(x: floor.x - 70, y: floor.y - 18, width: 140, height: 36)
        NSGradient(starting: Self.color(0x0a1c3c, 0.42), ending: Self.color(0x0a1c3c, 0))?
            .draw(in: NSBezierPath(ovalIn: shadow), relativeCenterPosition: .zero)

        let head = head
        NSGradient(starting: Self.color(0x343d5e), ending: Self.color(0x0a0c1c))?.draw(in: head, angle: -70)
        // The dark head needs an edge on a dark background.
        (isTargeted ? NSColor.controlAccentColor : Self.color(0x7d8fc4, increasesContrast ? 1 : 0.6)).setStroke()
        head.lineWidth = isTargeted ? 3 : increasesContrast ? 2 : 1
        head.lineJoinStyle = .round
        head.stroke()

        let size = NSSize(width: 7.2, height: isTargeted ? 14 : 11.9)
        for x in [7.05, 12.95] {
            let eye = point(x, 10.4)
            NSGradient(starting: Self.color(0xfff0b0), ending: Self.color(0xffb01f))?.draw(in: NSBezierPath(ovalIn: NSRect(
                x: eye.x - size.width, y: eye.y - size.height, width: size.width * 2, height: size.height * 2)), angle: -90)
        }
        let mouth = NSBezierPath()
        mouth.move(to: point(8.9, 12.75))
        curve(mouth, (9.45, 13.6), (10, 12.85))
        curve(mouth, (10.55, 13.6), (11.1, 12.75))
        mouth.lineWidth = 2.6
        mouth.lineCapStyle = .round
        mouth.lineJoinStyle = .round
        Self.color(0xc9d3f3).setStroke()
        mouth.stroke()

        guard bellIsVisible else { return }
        let bell = bell
        let shape = NSBezierPath(roundedRect: bell.insetBy(dx: 0.5, dy: 0.5), xRadius: 13.5, yRadius: 13.5)
        let colors = hasProblem ? (Self.color(0xd42a35), Self.color(0xb3121f)) : (Self.color(0xffe28a), Self.color(0xf7a823))
        NSGradient(starting: colors.0, ending: colors.1)?.draw(in: shape, angle: -90)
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
