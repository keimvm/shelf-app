import AppKit

/// The cats beside the one in use, the names under all of them, and the outline and the box at the end (F33).
final class CatRowView: NSView {
    /// How far the names reach below the window of the cat in use.
    static let below: CGFloat = 14
    static let height = below + PocketView.size.height
    /// Room at both ends, for cats that move and for names that are typed.
    static let margin: CGFloat = 48
    /// Where all of them sit.
    private static let floor = below + 78 - CatFaceView.chin
    private static let nameLine = floor - 25

    struct Resident {
        let id: UUID
        /// Nil for the one in use, which has a window of its own.
        var small: PocketView?
        var tag: NameTag?
    }

    let newcomer = NewcomerView()
    let box = CatBoxView()
    var design = CatDesign.classic {
        didSet {
            newcomer.design = design
            box.design = design
        }
    }
    private var residents: [Resident] = []
    /// From the left edge of this view to the middle of the cat in use.
    private var origin: CGFloat = 0
    private(set) var row = CatRow()
    private var dropScale: CGFloat? { didSet { if dropScale != oldValue { needsDisplay = true } } }
    var hasDropTarget: Bool { residents.contains { $0.small?.isTargeted == true } }
    var isMagnifying: Bool { dropScale != nil }
    /// Only a drawing hint. AppKit still decides where to deliver the drag.
    private weak var paperHint: PocketView? {
        didSet {
            guard oldValue !== paperHint else { return }
            if let oldValue { oldValue.face.isTargeted = oldValue.isTargeted }
            paperHint?.face.isTargeted = true
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(redraw), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The row has a window of its own, which the shelf does not redraw.
    @objc private func redraw() { redrawAll() }

    static func size(for row: CatRow) -> CGSize {
        CGSize(width: (row.right - row.left + margin * 2).rounded(.up), height: height)
    }

    /// Every picture that can come from another place, with the middle of the floor under it.
    func pictures(of member: CatRow.Member) -> [(view: NSView, anchor: NSPoint)] {
        let views: [NSView?] = switch member {
        case .cat(let id): residents.first { $0.id == id }.map { [$0.small, $0.tag] } ?? []
        case .newcomer: [newcomer, newcomer.label]
        case .box: [box, box.label]
        }
        return views.compactMap(\.self).filter { $0.superview === self }
            .map { ($0, NSPoint(x: ($0 as? PocketView)?.chinX ?? $0.frame.width / 2, y: Self.floor - $0.frame.minY)) }
    }

    /// Puts everything where `row` says. Whatever is not in it goes.
    func arrange(_ row: CatRow, _ residents: [Resident]) {
        paperHint = nil
        self.row = row
        self.residents = residents
        origin = (Self.margin - row.left).rounded()
        var shown: [NSView] = []
        for resident in residents {
            let place = row.places[.cat(resident.id)] ?? 0
            let x = origin + place
            if let small = resident.small {
                small.isBehind = row.isStacked
                small.place(at: NSPoint(x: x, y: Self.floor), space: row.dropSpace(at: place))
                shown.append(small)
            }
            if let tag = resident.tag {
                tag.spot = (NSPoint(x: x, y: Self.nameLine), (resident.small == nil ? CatRow.bigWidth : row.step) - 6)
                shown.append(tag)
            }
        }
        for (member, view, tag) in [(CatRow.Member.newcomer, newcomer as NSView, newcomer.label), (.box, box, box.label)] {
            guard let place = row.places[member] else { continue }
            view.setFrameOrigin(NSPoint(x: origin + place - view.frame.width / 2, y: Self.floor - NewcomerView.floor))
            tag.spot = (NSPoint(x: origin + place, y: Self.nameLine), CatRow.smallWidth - 4)
            shown += [view, tag]
        }
        for view in subviews where !shown.contains(view) {
            view.layer?.removeAllAnimations()
            view.removeFromSuperview()
        }
        for view in shown where view.superview !== self { addSubview(view) }
        // The nearest cat covers the next one in the stack. In a row that is too long, the last one is not covered.
        let cats = residents.compactMap(\.small)
        let order: [PocketView] = row.isStacked ? cats.reversed() : cats
        if subviews.compactMap({ $0 as? PocketView }) != order {
            for cat in order.reversed() { addSubview(cat, positioned: .below, relativeTo: nil) }
        }
    }

    /// Nil ends the drag over the row. An empty dictionary keeps the ordinary sizes over the cat in use.
    func magnify(_ emphasis: [UUID: CGFloat]?, beside pocket: PocketView, animated: Bool) {
        if emphasis == nil { paperHint = nil }
        guard emphasis != nil || dropScale != nil else { return }
        // The open shelf leaves less room for papers above the heads.
        let maximum: CGFloat = pocket.isOpen ? 1.18 : PocketView.maximumMagnification
        dropScale = emphasis == nil ? nil : maximum
        let weights = emphasis ?? [:]
        let share = min(1, weights.values.reduce(0, +))
        pocket.magnify(by: 1 - (1 - PocketView.smallScale) * share, animated: animated)
        // Where the cats have to overlap, keep the closest one in front.
        for resident in residents {
            guard let cat = resident.small else { continue }
            let weight = weights[resident.id, default: 0]
            if row.step < CatRow.smallWidth { cat.layer?.zPosition = weight }
            cat.magnify(by: 1 + (maximum - 1) * weight, animated: animated)
        }
    }

    /// A single movement can land on the enlarged part of a paper. Check both the registered
    /// destination and the window under the pointer, so a gap or the open shelf cannot light a cat.
    func paperTarget(at point: CGPoint) -> PocketView? {
        guard isMagnifying, !hasDropTarget, let window,
              let cat = dropTarget(at: point), cat.magnification > 1, view(at: point) === cat.papers,
              NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber else { return nil }
        return cat
    }

    func hintPaper(at point: CGPoint?) {
        paperHint = point.flatMap(paperTarget)
    }

    var hasPaperHint: Bool { paperHint != nil }

    /// At speed a drag can reach the forehead or a paper before the taller picture is on screen. AppKit passes
    /// it through transparent pixels. Back just the extra height during the drag, leaving the gaps clear.
    override func draw(_ dirtyRect: NSRect) {
        guard let dropScale else { return }
        NSColor.gray.withAlphaComponent(0.02).setFill()
        let head = (CatShape.chin.y - 24) * PocketView.smallScale
        for cat in residents.compactMap(\.small) {
            let top = cat.papers.isHidden ? head : cat.papers.frame.maxY - cat.floor
            let width = min(row.step - 8, cat.papers.isHidden ? 68 : 44)
            let area = CGRect(x: cat.frame.minX + cat.chinX - width / 2, y: Self.floor + head,
                              width: width, height: top * dropScale - head)
            NSBezierPath(roundedRect: area, xRadius: 10, yRadius: 10).fill()
        }
    }

    /// The cats come out from behind the one in use.
    func draw(openness: CGFloat) {
        let size = 0.3 + 0.7 * openness
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in subviews {
            let start = origin - view.frame.minX
            view.layer?.setAffineTransform(CGAffineTransform(a: size, b: 0, c: 0, d: size, tx: start * (1 - size),
                                                             ty: (Self.floor - view.frame.minY) * (1 - size)))
            view.layer?.opacity = Float(min(1, openness * (view is NameTag ? 1.5 : 2.5) - (view is NameTag ? 0.5 : 0)))
        }
        CATransaction.commit()
    }

    /// Clicks beside the cats go to what is behind.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // A cheek or a paper can cover the next cat's drop area. For clicks follow the drawing
        // order, leaving the tags, the box and the newcomer in front of the cats.
        if row.step < CatRow.smallWidth, !isMagnifying, !hasDropTarget, let superview,
           hit === self || hit is CatFaceView || hit is ShelfDragOriginView {
            for case let cat as PocketView in subviews.reversed() where !cat.isHidden {
                if let part = cat.picture(at: cat.convert(point, from: superview)) { return part }
            }
        }
        return hit === self ? nil : hit
    }

    /// AppKit uses the registered rectangles, even where the frontmost picture is another cat.
    func dropTarget(at point: CGPoint) -> PocketView? {
        guard let window else { return nil }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        return residents.lazy.compactMap(\.small).first { NSMouseInRect(local, $0.frame, isFlipped) }
    }

    func view(at point: CGPoint) -> NSView? {
        guard let window, let superview else { return nil }
        return hitTest(superview.convert(window.convertPoint(fromScreen: point), from: nil))
    }
}

extension NSView {
    /// Lets the picture of the view come from `dx` beside its place, `size` times as large around `anchor`.
    func glide(from dx: CGFloat, size: CGFloat = 1, around anchor: NSPoint = .zero) {
        guard dx != 0 || size != 1, window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(CGAffineTransform(
            a: size, b: 0, c: 0, d: size, tx: dx + anchor.x * (1 - size), ty: anchor.y * (1 - size))))
        move.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        move.duration = 0.125
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
        layer?.add(move, forKey: "glide")
    }
}

/// The place for a cat that is not there yet. A click makes a workspace (F33).
final class NewcomerView: NSView {
    fileprivate static let floor: CGFloat = 14
    /// Smaller than the cats beside it, which are what the row is about.
    static let scale: CGFloat = 0.46
    /// How strongly the outline and the box are drawn until they are pointed at or take a cat.
    static let quiet: CGFloat = 0.8
    var design = CatDesign.classic { didSet { if design != oldValue { needsDisplay = true } } }
    let label = NameTag("作業場にする")
    var onPress: (() -> Void)?
    /// What a click does, or why there is nothing to do.
    var title: String { get { label.text } set { label.text = newValue; setAccessibilityLabel(newValue) } }
    var isEnabled = true { didSet { if isEnabled != oldValue { update() } } }
    private var isPointed = false { didSet { if isPointed != oldValue { update() } } }

    init() {
        super.init(frame: NSRect(origin: .zero, size: PocketView.smallSize))
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label.text)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        label.onPress = { [weak self] in self?.press() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func update() {
        label.isPointed = isPointed && isEnabled
        alphaValue = isEnabled ? 1 : 0.5
        setAccessibilityEnabled(isEnabled)
        needsDisplay = true
    }

    private func press() { if isEnabled { onPress?() } }

    private var place: AffineTransform {
        CatShape.transform(chin: NSPoint(x: bounds.midX, y: Self.floor), scale: Self.scale)
    }

    private var outline: NSBezierPath { design.head.placed(place) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview, outline.contains(convert(point, from: superview)) else { return nil }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) { isPointed = outline.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { isPointed = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if outline.contains(convert(event.locationInWindow, from: nil)) { press() }
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return isEnabled
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark, pointed = isPointed && isEnabled
        let line = pointed ? (dark ? 0xa9d0ff : 0x0a5ed1) : (dark ? 0xfff6ea : 0x4d3a2f)
        let colors = pointed ? (dark ? [0x5b7196, 0x40516f] : [0xe3edfb, 0xc6daf5])
            : (dark ? [0x86776d, 0x685b52] : [0xf3eadf, 0xe9dbca])
        let outline = outline
        let g = NSGraphicsContext.current!.cgContext
        g.setAlpha(pointed || increasesContrast ? 1 : Self.quiet)
        g.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { g.endTransparencyLayer() }
        outline.shade(colors, angle: -65)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        if design == .classic {
            NSBezierPath.outline("M7 4L40 75L72 78L34 99L15 72Z M137 4L72 78V112L110 99L129 72Z")
                .placed(place).fill(0x402a1c, alpha: 0.09)
        }
        for i in 1...170 {
            let spot = NSRect(x: CGFloat(i * 53 % 139), y: CGFloat(i * i * 31 % 113), width: 1.5, height: 1.4)
            NSBezierPath(ovalIn: spot).placed(place).fill(i.isMultiple(of: 2) ? 0xffffff : 0x583824, alpha: 0.13)
        }
        NSGraphicsContext.restoreGraphicsState()
        outline.setLineDash([4.2, 3.2], count: 2, phase: 0)
        let plus = CatShape.plus.placed(place)
        for path in [outline, plus] {
            let weight: CGFloat = path === plus ? 2 : increasesContrast ? 2 : 1.2
            path.placed(AffineTransform(translationByX: 0.3, byY: -0.5))
                .stroke(dark ? 0x140c08 : 0xffffff, width: weight, alpha: 0.8)
            path.stroke(line, width: weight)
        }
    }
}
