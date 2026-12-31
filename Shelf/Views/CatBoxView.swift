import AppKit

/// The box in which the cats of finished work sleep. Two of them look over the edge (F36).
final class CatBoxView: NSView {
    private static let floor: CGFloat = 14
    /// In the same proportion to the cats as the outline of the newcomer.
    private static let scale = NewcomerView.scale / PocketView.smallScale
    var design = CatDesign.classic { didSet { if design != oldValue { needsDisplay = true } } }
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
    /// While a cat is on its way.
    var awaitsCat = false { didSet { if awaitsCat != oldValue { needsDisplay = true } } }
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
        guard !isHidden, let superview, picture.contains(convert(point, from: superview)) else { return nil }
        return self
    }

    /// Around the box and the cats in it, for clicks.
    private var picture: NSRect {
        NSRect(x: bounds.midX - 40 * Self.scale, y: Self.floor - 8 * Self.scale, width: 80 * Self.scale, height: 62 * Self.scale)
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
        if awaitsCat {
            // AppKit passes a drag through transparent pixels. Back the whole view, so that a cat can be dropped
            // beside the picture (verification.md §84).
            NSColor.gray.withAlphaComponent(0.02).setFill()
            bounds.fill()
        }
        let g = NSGraphicsContext.current!.cgContext
        g.translateBy(x: bounds.midX, y: Self.floor)
        g.scaleBy(x: Self.scale, y: Self.scale)
        g.translateBy(x: -bounds.midX, y: -Self.floor)
        g.setAlpha(isOpen || isTargeted || increasesContrast ? 1 : NewcomerView.quiet)
        g.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { g.endTransparencyLayer() }
        let lifted = isOpen || isTargeted || !sleepers.isEmpty
        var place = AffineTransform(translationByX: bounds.midX, byY: Self.floor)
        place.scale(x: 1, y: -1)
        func shape(_ path: String) -> NSBezierPath { .outline(path).placed(place) }
        func board(_ path: NSBezierPath) {
            path.shade([0xfbf0d9, 0xe9d3af, 0xd5b68f], angle: -65)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            for i in 1...21 {
                let y = path.bounds.minY + CGFloat(i) * 1.63
                let grain = NSBezierPath(points: [CGPoint(x: 0, y: y), CGPoint(x: 40, y: y + sin(CGFloat(i)) * 0.46), CGPoint(x: 88, y: y)])
                grain.stroke(i.isMultiple(of: 3) ? 0x8c6036 : 0xfff7e9, width: i.isMultiple(of: 2) ? 0.5 : 0.94, alpha: 0.32)
            }
            NSGraphicsContext.restoreGraphicsState()
            path.stroke(0x68441e, width: 0.8, alpha: increasesContrast ? 1 : 0.65)
        }
        func cord(_ path: String, width: CGFloat) {
            shape(path).stroke(0x2f2c60, width: width)
            shape(path).stroke(0xa8a1d6, width: width * 0.25)
        }
        let shadow = NSRect(x: 0, y: Self.floor - 9, width: 88, height: 18)
        NSGradient(starting: NSColor(rgb: 0x0c0e24, alpha: 0.42), ending: NSColor(rgb: 0x0c0e24, alpha: 0))?
            .draw(in: NSBezierPath(ovalIn: shadow), relativeCenterPosition: .zero)
        if lifted {
            shape("M-31 -41H31V-30H-31Z").shade([0xe3c59a, 0x84603a], angle: -90)
            shape("M-31 -37L-26 -41L-13 -36L-5 -39L14 -36L23 -42L31 -37V-28H-31Z").fill(0xe6e2ed)
            let shown = sleepers.suffix(2)
            // The cheeks of wool and paper are wider and the eyes sit lower, just above the rim.
            let isWide = design != .classic
            let separation: CGFloat = isWide ? 11 : 14
            let height: CGFloat = (isOpen ? 22 : 19.5) + (isWide ? 7 : 0)
            let scale: CGFloat = isWide ? 0.32 : 0.36
            func sleeper(_ index: Int) {
                let x = shown.count == 1 ? 0 : index == 0 ? -separation : separation
                CatHead(coat: shown[index], design: design, isAsleep: true)
                    .draw(at: place.transform(NSPoint(x: x, y: -height)), scale: scale)
            }
            if shown.count == 2, design == .wool {
                // Clay has edges and a drawing has an outline. Wool needs more shadow of the next cat, and only on the wool.
                g.beginTransparencyLayer(auxiliaryInfo: nil)
                sleeper(0)
                g.setBlendMode(.sourceAtop)
                g.setShadow(offset: .zero, blur: 6, color: NSColor(rgb: 0x2a1c14, alpha: 0.7).cgColor)
                // The cat sets a shadow of its own. Around the layer this one stays.
                g.beginTransparencyLayer(auxiliaryInfo: nil)
                sleeper(1)
                g.endTransparencyLayer()
                g.endTransparencyLayer()
                sleeper(1)
            } else {
                shown.indices.forEach(sleeper)
            }
            shape("M-31 -34L-22 -37L-13 -34L-2 -36L6 -34L18 -37L31 -34V-30H-31Z").fill(0xffffff)
        }
        board(shape("M-32 -33H32V-1Q32 0 31 0H-31Q-32 0 -32 -1Z"))
        for y in [28, 18, 8] {
            shape("M-32 -\(y)H-29V-\(y - 5)H-32Z M32 -\(y)H29V-\(y - 5)H32Z").fill(0x966638, alpha: 0.44)
        }
        shape("M-32 -32H32").stroke(0xfffbf0, width: 1)
        shape("M-25 -17H-17V-9H-25Z").fill(0xb8432f)
        design.head.placed(CatShape.transform(chin: NSPoint(x: 23, y: Self.floor + 11), scale: 0.042)).fill(0xfbeedd)
        if lifted {
            board(shape("M32 -33L37 -34L43 0L38 1Z"))
            cord("M19 -33Q19 -27 16 -20M21 -33Q22 -22 23 -13", width: 2.2)
        } else {
            board(shape("M-34 -39L-31 -42H31L34 -39V-32H-34Z"))
            shape("M-34 -39H34").stroke(0xfffbf0, width: 1.2)
            cord("M16 -41L17 -36V-1", width: 4)
            cord("M12 -26Q17 -42 22 -25", width: 2.4)
        }
        if isTargeted { shape("M-32 -41H32V0H-32Z").stroke(0x0a7aff, width: 3) }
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
    private let cats = NSStackView.row([], spacing: 4)

    func setDesign(_ design: CatDesign) {
        for case let cat as SleepingCatView in cats.arrangedSubviews { cat.face.design = design }
    }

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
        for sleeper in sleepers {
            cats.addArrangedSubview(SleepingCatView(sleeper) { [weak self] in self?.onWake?(sleeper.id) })
        }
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
    let face: CatFaceView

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
