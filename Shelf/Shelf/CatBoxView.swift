import AppKit

/// The box in which the cats of finished work sleep. Two of them look over the edge (F36).
final class CatBoxView: NSView {
    private static let floor: CGFloat = 14
    let label = NameTag("箱")
    var onPress: (() -> Void)?
    /// Puts a cat into the box that was dropped on it.
    var onCat: ((UUID) -> Void)?
    /// Whether a cat can go into the box now.
    var accepts: (UUID) -> Bool = { _ in false }
    var sleepers: [Coat] = [] {
        didSet {
            guard sleepers != oldValue else { return }
            label.text = sleepers.isEmpty ? "箱" : "箱 \(sleepers.count)"
            setAccessibilityLabel(sleepers.isEmpty ? "箱、空" : "箱、\(sleepers.count)匹")
            needsDisplay = true
        }
    }
    /// What is in the box is on the shelf.
    var isOpen = false {
        didSet {
            setAccessibilityExpanded(isOpen)
            if isOpen != oldValue { needsDisplay = true }
        }
    }
    private var isTargeted = false { didSet { if isTargeted != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: NSRect(origin: .zero, size: PocketView.smallSize))
        wantsLayer = true
        toolTip = "終わった作業場の猫をここへドラッグすると休む。クリックで中を見る"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("箱、空")
        registerForDraggedTypes([CatDragSource.type])
        label.onPress = { [weak self] in self?.onPress?() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview, NSRect(x: 4, y: 6, width: 80, height: 62).contains(convert(point, from: superview)) else { return nil }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if let superview, hitTest(superview.convert(event.locationInWindow, from: nil)) != nil { onPress?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    // MARK: Cats

    private func cat(in drag: NSDraggingInfo) -> UUID? {
        guard let id = (drag.draggingSource as? CatDragSource)?.id, accepts(id) else { return nil }
        return id
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isTargeted = cat(in: sender) != nil
        return isTargeted ? .move : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { isTargeted = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isTargeted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        guard let id = cat(in: sender) else { return false }
        // The drag still shows the cat that goes.
        DispatchQueue.main.async { [weak self] in self?.onCat?(id) }
        return true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        // The drawing has its origin in the middle of the floor and goes down.
        var place = AffineTransform(translationByX: bounds.midX, byY: Self.floor)
        place.scale(x: 1, y: -1)
        func shape(_ letters: String) -> NSBezierPath { .outline(letters).placed(place) }
        let floor = place.transform(NSPoint.zero)
        NSGradient(starting: NSColor(rgb: 0x0a1c3c, alpha: 0.34), ending: NSColor(rgb: 0x0a1c3c, alpha: 0))?
            .draw(in: NSBezierPath(ovalIn: NSRect(x: floor.x - 44, y: floor.y - 10, width: 88, height: 20)), relativeCenterPosition: .zero)
        NSColor(rgb: 0x8d5f33).setFill()
        shape("M-31 -40H31V-6H-31Z").fill()

        let shown = sleepers.suffix(2)
        for (index, coat) in shown.enumerated() {
            let x: CGFloat = shown.count == 1 ? 0 : index == 0 ? -14 : 14
            let chin = place.transform(NSPoint(x: x, y: isOpen ? -22 : -19))
            CatHead(coat: coat, isAsleep: true).draw(at: CatShape.placed(chin: chin, unit: CatShape.unit * 0.36), scale: 0.36)
        }

        let flap: (x: Int, y: Int) = isOpen || isTargeted ? (47, -17) : (43, -27)
        NSColor(rgb: 0xd3a068).setFill()
        shape("M-32 -33L-\(flap.x) \(flap.y)L-\(flap.x - 6) \(flap.y + 7)L-32 -25Z").fill()
        NSColor(rgb: 0xc08a50).setFill()
        shape("M32 -33L\(flap.x) \(flap.y)L\(flap.x - 6) \(flap.y + 7)L32 -25Z").fill()
        let front = shape("M-32 -33H32L30 -2Q30 0 28 0H-28Q-30 0 -30 -2Z")
        NSGradient(starting: NSColor(rgb: 0xe4b67c), ending: NSColor(rgb: 0xc98f52))?.draw(in: front, angle: -90)
        front.lineWidth = isTargeted ? 3 : increasesContrast ? 2 : 1
        (isTargeted ? NSColor.controlAccentColor : NSColor(rgb: 0x603a14, alpha: increasesContrast ? 1 : 0.5)).setStroke()
        front.stroke()
        NSColor(rgb: 0xf2dcb4, alpha: 0.85).setFill()
        shape("M-7 -33H7V-20L3.5 -22L0 -20L-3.5 -22L-7 -20Z").fill()
    }
}

/// Source of the drag that takes a cat to the box. No other app can do anything with it.
final class CatDragSource: NSObject, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("dev.keimvm.Shelf.cat")
    let id: UUID
    private let onEnd: () -> Void

    init(id: UUID, onEnd: @escaping () -> Void) {
        self.id = id
        self.onEnd = onEnd
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { onEnd() }
}

/// The sleeping cats, over the cards of the open shelf. A click wakes one of them (F36).
final class SleepingCatsView: DropTargetView {
    struct Sleeper {
        let id: UUID
        let name: String
        let coat: Coat
        let count: Int
        let since: Date
    }

    var onWake: ((UUID) -> Void)?
    private var onClose: () -> Void

    init(_ sleepers: [Sleeper], onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(frame: .zero)
        wantsLayer = true
        let title = settingsLabel(sleepers.isEmpty ? "箱は空です" : "休んでいる作業場", size: 13, weight: .semibold)
        let hint = settingsLabel(
            sleepers.isEmpty ? "仕事が終わったら、作業場の猫を箱へドラッグしてください。中身は覚えたまま休みます。" : "猫を押すと起きて、中身がシェルフに並びます。",
            size: 11, color: .shelfSecondary)
        hint.lineBreakMode = .byWordWrapping
        hint.maximumNumberOfLines = 2
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let close = ShelfButton("", symbol: "xmark", radius: 14, target: self, action: #selector(close(_:)))
        close.toolTip = "箱を閉じる"
        close.setAccessibilityLabel("箱を閉じる")
        let cats = NSStackView.row(sleepers.map { sleeper in
            SleepingCatView(sleeper) { [weak self] in self?.onWake?(sleeper.id) }
        }, spacing: 4)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = cats
        cats.translatesAutoresizingMaskIntoConstraints = false
        for view in [title, hint, close, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            hint.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            hint.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -8),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            close.widthAnchor.constraint(equalToConstant: 28),
            close.heightAnchor.constraint(equalToConstant: 28),
            scroll.topAnchor.constraint(greaterThanOrEqualTo: hint.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            scroll.heightAnchor.constraint(equalToConstant: SleepingCatView.size.height),
            cats.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            cats.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(colors: ShelfDropView.tint(for: effectiveAppearance).map { $0.withAlphaComponent(1) })?.draw(in: bounds, angle: 90)
    }

    // The cards under it are not to be clicked.
    override func mouseDown(with event: NSEvent) {}
    @objc private func close(_ sender: NSButton) { onClose() }

    /// "今日まで" for work that was finished today, and the day otherwise.
    static func until(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "今日まで" }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = "\(parts.month ?? 0)月\(parts.day ?? 0)日まで"
        return calendar.isDate(date, equalTo: now, toGranularity: .year) ? day : "\(parts.year ?? 0)年\(day)"
    }
}

private final class SleepingCatView: NSView {
    static let size = NSSize(width: 104, height: 126)
    private let onPress: () -> Void
    private let face: CatFaceView

    init(_ sleeper: SleepingCatsView.Sleeper, onPress: @escaping () -> Void) {
        self.onPress = onPress
        face = CatFaceView(coat: sleeper.coat, scale: PocketView.smallScale, bellScale: 0.72)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        face.isAsleep = true
        face.count = sleeper.count
        face.frame = NSRect(x: 0, y: 36, width: Self.size.width, height: 86)
        face.center = NSPoint(x: Self.size.width / 2, y: 45)
        face.setAccessibilityElement(false)
        let name = settingsLabel(sleeper.name, size: 12, weight: .semibold)
        let until = settingsLabel(SleepingCatsView.until(sleeper.since), size: 10, color: .shelfSecondary)
        for (label, y) in [(name, 18), (until, 3)] as [(NSTextField, CGFloat)] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: 2, y: y, width: Self.size.width - 4, height: 16)
            addSubview(label)
        }
        addSubview(face)
        toolTip = "\(sleeper.name)を起こす"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(sleeper.name)、\(sleeper.count)件、\(SleepingCatsView.until(sleeper.since))")
        setAccessibilityHelp("起こす")
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { face.isTargeted = true }
    override func mouseUp(with event: NSEvent) {
        face.isTargeted = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() }
    }

    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}
