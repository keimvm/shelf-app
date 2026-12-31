import AppKit
import UniformTypeIdentifiers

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

    var onPress: (() -> Void)?
    var onUndo: (() -> Void)?
    var onHide: (() -> Void)?

    let face: CatFaceView
    var design: CatDesign {
        get { face.design }
        set {
            guard newValue != design else { return }
            stopMotion()
            face.design = newValue
            if !isSmall { placeHideButton() }
        }
    }
    /// The papers. A drag from here takes everything that can be handed over (F6).
    let papers = ShelfDragOriginView()
    private var sheets: [ShelfCardPreview] = []
    private let message = CatMessage()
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
            stopMotion()
            if !isSmall { face.setFrameSize(isOpen ? CGSize(width: Self.size.width, height: Self.openHeight) : Self.size) }
            papers.cancelPress()
            updateParts()
            updateLabel()
        }
    }

    /// Whether the cat looks out from behind the one in use. Only its face shows then, and that there is something to read.
    var isBehind = false {
        didSet {
            guard isBehind != oldValue else { return }
            if isBehind { stopMotion() }
            updateParts()
            updateLabel()
        }
    }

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
        // The whole fan rocks with the head, independently of the fixed drop rectangle.
        papers.wantsLayer = true
        let paperLine = center.y + 6 * scale
        papers.frame = NSRect(x: 0, y: paperLine, width: size.width, height: size.height - paperLine)
        papers.onClick = { [weak self] _ in self?.onPress?() }
        papers.setAccessibilityElement(true)
        papers.setAccessibilityRole(.button)
        addSubview(papers)
        face.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        face.center = center
        face.onPress = { [weak self] in self?.onPress?() }
        addSubview(face)

        symbol.unregisterDraggedTypes()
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
    override var catDrop: CatDrop? {
        didSet { if oldValue != catDrop { updateParts() } }
    }
    /// The open shelf and the head share a label, but each accepts only its own drop.
    var shelfDrop: CatDrop? {
        didSet { if oldValue != shelfDrop { updateParts() } }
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
        if landing != nil, !grew, (items.count != face.count || items.last?.id != sheets.last?.item?.id) { stopMotion() }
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
            sheet.tilt = places[index].tilt
            if sheet.item?.looksLike(item) != true { sheet.show(item, icon: item.icon) }
        }
        placeSheets()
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
        [(-21, 46, -11), (23, 42, 14), (12, 51, 8), (-7, 38, -4)],
    ]

    /// Wool pushes the newest paper up a little until the paws have pulled it in.
    private func placeSheets() {
        let lift = face.act.landed.map(design.lift) ?? 0
        for (sheet, place) in zip(sheets, Self.places[sheets.count]) {
            let up = sheet === sheets.last ? lift : 0, angle = place.tilt * .pi / 180
            sheet.setFrameOrigin(NSPoint(x: center.x + (place.x + sin(angle) * up - 50) * scale,
                                         y: center.y + (place.y + cos(angle) * up - 50) * scale - papers.frame.minY))
        }
    }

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
        // The open shelf shows results and undo. The cat still tells what releasing the mouse will do.
        let drop = catDrop ?? (isOpen ? shelfDrop : nil)
        let text = drop?.rawValue ?? (success.isEmpty && undoCount == 0 ? reception : success)
        message.isHidden = (isOpen && drop == nil) || text.isEmpty || isBehind
        label.stringValue = text
        symbol.isHidden = drop != nil || success.isEmpty
        progress.isHidden = drop != nil || !success.isEmpty
        undoButton.isHidden = isOpen || undoCount == 0 || !message.isHidden
        // The open shelf has a button of its own.
        if !isSmall { hideButton.isHidden = isOpen || !isHovered }
        face.showsBell = message.isHidden && undoButton.isHidden && (!isBehind || face.hasProblem)
    }

    /// Keep clear of the message and undo button. The round ears of the matte cat reach further out at the sides.
    private func placeHideButton() {
        let size = Self.hideButtonSize
        let (side, height): (CGFloat, CGFloat) = switch design {
        case .classic: (61, 50)
        case .wool, .crayon: (61, center.y + 33)
        // The pointer at the button's center must stay inside the shorter panel during an open and fold.
        case .matte: (62, Self.openHeight - 1)
        }
        hideButton.frame = NSRect(x: center.x + (hidesOnRight ? side : -side) - size / 2,
                                  y: height - size / 2, width: size, height: size)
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

    /// The visible parts of the cat, including any paper that overlaps the next drop area.
    func picture(at point: CGPoint) -> NSView? {
        guard face.frame.contains(point) else { return nil }
        if let hit = face.hitTest(point) { return hit }
        if !papers.isHidden, sheets.contains(where: { $0.containsPaper(at: $0.convert(point, from: self)) }) { return papers }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit.isDescendant(of: message) { return face }
        // Clicks beside the ears can pass through. During a drag keep the whole magnified drop area.
        if hit === papers, magnification == 1, !isTargeted { return picture(at: convert(point, from: superview)) }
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

    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var dropPoint: CGPoint?
    private var link: CADisplayLink?
    var isMoving: Bool { link != nil }
    private var start: CFTimeInterval = 0
    private var initial = CatPose.still
    private var goal = CatPose.still
    private var landing: CatLanding?
    /// When the last paper reaches the pocket, on the same clock as `start`.
    private var impact: CFTimeInterval?
    private var attention: (start: CGFloat, goal: CGFloat) = (0, 0)
    private var gift = (kind: CatAct.Gift.page, isFromLeft: false)

    private func offset(at point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - center.x) / scale, y: (point.y - center.y) / scale)
    }

    /// Only the position is known before the drop. A delayed delivery has no longer got a drag image to follow.
    func watchDrag(at point: CGPoint?) {
        guard let window, window.isVisible, !reducesMotion() else { return stopMotion() }
        let next = point.map { CatPose.watching(offset(at: convert(window.convertPoint(fromScreen: $0), from: nil))) } ?? .still
        guard next != goal else { return }
        goal = next
        attention.goal = point == nil ? 0 : 1
        beginMotion()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropPoint = offset(at: convert(sender.draggingLocation, from: nil))
        defer { dropPoint = nil }
        return super.performDragOperation(sender)
    }

    private func land() {
        guard window?.isVisible == true, !isBehind, !reducesMotion(), !isTargeted,
              let place = Self.places[sheets.count].last else { return }
        goal = .still
        attention.goal = 0
        let from = isOpen ? nil : dropPoint
        beginMotion(CatLanding(initial: face.pose, from: from, to: CGPoint(x: place.x, y: place.y), tilt: place.tilt))
    }

    private func beginMotion(_ arrival: CatLanding? = nil) {
        initial = face.pose
        attention.start = face.act.attention
        start = CACurrentMediaTime()
        if let arrival, arrival.from != nil || face.act.landed == nil {
            impact = start + arrival.impact
            gift = (sheets.last?.item?.gift ?? .page, (arrival.from?.x ?? 0) < 0)
        } else if let last = impact {
            // Files of one drag can arrive one after the other. The cat goes on with the first and only rocks again.
            // When another drag comes, a paper that was still on its way is in its place at once.
            impact = min(last, start - (face.act.landed ?? 0))
        }
        landing = arrival
        if link == nil {
            link = displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        advanceMotion(by: 0)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard window?.isVisible == true, !reducesMotion() else { return stopMotion() }
        advanceMotion(by: max(0, link.targetTimestamp - start))
    }

    func advanceMotion(by elapsed: Double) {
        guard isMoving else { return }
        let pose: CatPose, isTurning: Bool
        if let landing {
            isTurning = elapsed < CatLanding.duration
            pose = landing.pose(at: elapsed)
        } else {
            let duration = initial == .still || goal == .still ? 0.15 : 0.085
            let t = min(1, elapsed / duration)
            isTurning = t < 1
            pose = initial.toward(goal, by: 1 - pow(1 - t, 3))
        }
        let flight = landing?.paper(at: elapsed, pose: pose)
        let act = act(after: elapsed, isReceiving: flight != nil)
        draw(pose, act, flight: flight)
        guard !isTurning, act.landed == nil, act.attention == (design.settling > 0 ? attention.goal : 0),
              !design.isRedrawn || act == .rest else { return }
        if goal == .still { stopMotion() } else { endMotion() }
    }

    private func act(after elapsed: Double, isReceiving: Bool) -> CatAct {
        guard design.settling > 0 else { return .rest }
        var act = CatAct.rest
        // The cat goes on waiting until the paper is there.
        act.attention = CatAct.attention(from: attention.start, to: attention.goal, after: elapsed - max(0, (impact ?? start) - start))
        act.isReceiving = isReceiving
        if let landed = impact.map({ start + elapsed - $0 }), landed >= 0, landed < design.settling {
            act.landed = landed
            (act.gift, act.isFromLeft) = gift
        }
        if design.isRedrawn, act != .rest { act.version = CatAct.version(at: start + elapsed) }
        return act
    }

    private func draw(_ pose: CatPose, _ act: CatAct, flight: CatLanding.Paper? = nil) {
        face.pose = pose
        let wasLanded = face.act.landed != nil
        face.act = act
        if wasLanded || act.landed != nil { placeSheets() }
        if let flight, let sheet = sheets.last {
            face.flight = (sheet, flight)
        } else {
            face.flight = nil
        }
        let pivot = CGPoint(x: center.x, y: floor + CatPose.pivotHeight * scale - papers.frame.minY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        papers.layer?.setAffineTransform(pose.transform(around: pivot, scale: scale))
        CATransaction.commit()
    }

    private func endMotion() {
        link?.invalidate()
        link = nil
        landing = nil
    }

    func stopMotion() {
        endMotion()
        initial = .still
        goal = .still
        impact = nil
        attention = (0, 0)
        draw(.still, .rest)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopMotion() }
    }
}

private extension ShelfItem {
    /// What the crayon cat draws when this lands. The name and the kind of entry are enough to tell.
    var gift: CatAct.Gift {
        if identity?.isDirectory == true { return .folder }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true ? .photo : .page
    }
}

/// The face and bell of a cat on the shelf or in the box.
final class CatFaceView: NSView {
    /// From the middle of the head down to the chin.
    static let chin = CatPose.chin

    private let coat: Coat
    var design = CatDesign.classic { didSet { if design != oldValue { needsDisplay = true } } }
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
    var isTargeted = false { didSet { if isTargeted != oldValue { needsDisplay = true } } }
    var isAsleep = false { didSet { if isAsleep != oldValue { needsDisplay = true } } }
    var pose = CatPose.still { didSet { if pose != oldValue { needsDisplay = true } } }
    var act = CatAct.rest { didSet { if act != oldValue { needsDisplay = true } } }
    var flight: (sheet: ShelfCardPreview, paper: CatLanding.Paper)? {
        didSet {
            if oldValue?.sheet !== flight?.sheet {
                oldValue?.sheet.alphaValue = 1
                flight?.sheet.alphaValue = 0
            }
            if oldValue != nil || flight != nil { needsDisplay = true }
        }
    }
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
        let head = design.head.placed(CatShape.transform(chin: chinPoint, scale: scale))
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

        let g = NSGraphicsContext.current!.cgContext
        g.saveGState()
        defer { g.restoreGState() }
        let pivot = CGPoint(x: center.x, y: chinPoint.y + CatPose.pivotHeight * scale)
        // When the shelf is open the window ends just above the ear tips.
        let isUnderShelf = bounds.height == PocketView.openHeight
        if isUnderShelf {
            g.translateBy(x: 0, y: -abs(pose.tilt) - 3 * pose.alert)
        }
        g.concatenate(pose.transform(around: pivot, scale: scale))
        if let flight, !flight.paper.inFront { drawFlight(flight.sheet, at: flight.paper, in: g) }
        CatHead(coat: coat, design: design, isTargeted: isTargeted, isAsleep: isAsleep, pose: pose, act: act,
                isUnderShelf: isUnderShelf)
            .draw(at: chinPoint, scale: scale, contrast: increasesContrast)
        if let flight, flight.paper.inFront { drawFlight(flight.sheet, at: flight.paper, in: g) }

        guard bellIsVisible else { return }
        let bell = bell
        g.translateBy(x: bell.midX, y: bell.midY)
        g.rotate(by: -pose.bell * .pi / 180)
        g.translateBy(x: -bell.midX, y: -bell.midY)
        drawBell(in: bell)
    }

    private func drawFlight(_ sheet: ShelfCardPreview, at paper: CatLanding.Paper, in g: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: true)
        g.translateBy(x: center.x + paper.center.x * scale, y: center.y + paper.center.y * scale)
        g.rotate(by: -paper.angle * .pi / 180)
        g.scaleBy(x: paper.width * scale, y: -paper.height * scale)
        let size = sheet.paperFrame.size
        sheet.paper.draw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
    }

    private func drawBell(in bell: NSRect) {
        let radius = bell.height / 2 - 0.8
        let shape = NSBezierPath(roundedRect: bell.insetBy(dx: 0.8, dy: 0.8), xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let bellShadow = NSShadow()
        bellShadow.shadowColor = NSColor(rgb: 0x0a0818, alpha: 0.45)
        bellShadow.shadowBlurRadius = 3.5 * bellScale
        bellShadow.shadowOffset = CGSize(width: 0, height: -bellScale)
        bellShadow.set()
        shape.fill(hasProblem ? 0xa5121e : 0xc98d24)
        NSGraphicsContext.restoreGraphicsState()
        let colors = hasProblem ? [0xd3303a, 0xb81a27, 0x7d0a16] : [0xffe9a4, 0xefc354, 0xdda036, 0xc68a2c, 0xe6b358]
        shape.shade(colors, angle: -68)
        shape.stroke(0xfff0c2, width: 0.9, alpha: 0.65)
        let left = AffineTransform(m11: bellScale, m12: 0, m21: 0, m22: bellScale, tX: bell.minX, tY: bell.midY)
        NSBezierPath.outline("M3 4Q5 10 10 11.6L13 9.6Q8 7.6 6.6 2.6Z").placed(left).fill(0xffffff, alpha: 0.50)
        let slot = NSBezierPath.outline("M-7.4 -8Q0 -11.8 7.4 -8")
        let cut = hasProblem ? 0x4a040b : 0x4a2a05
        var place = left
        place.tX = bell.midX
        slot.placed(place).stroke(cut, width: bellScale)
        NSBezierPath(ovalIn: CGRect(x: -1.35, y: -11.95, width: 2.7, height: 2.7)).placed(place).fill(cut)
        let text = bellText
        let textSize = text.size()
        let start = bell.midX - (pinWidth + textSize.width) / 2
        if pinWidth > 0, let pin = Self.pin {
            pin.draw(in: NSRect(x: start, y: bell.midY - pin.size.height / 2, width: pin.size.width, height: pin.size.height))
        }
        text.draw(at: NSPoint(x: start + pinWidth, y: bell.midY - textSize.height / 2 + bellScale))
    }
}

private final class CatMessage: BackedStack {
    override func draw(_ dirtyRect: NSRect) {
        NameTag.drawPlate(in: bounds, dark: effectiveAppearance.isDark)
    }
}
