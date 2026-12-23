import AppKit

/// The card to drag and the places to take it, for one trial at a time.
@MainActor
final class Stage: NSView, NSDraggingSource {
    private struct Target {
        var frame: NSRect
        var title: String
    }

    static let size = NSSize(width: 900, height: 420)
    /// No other app accepts this type, so a card dropped outside the window changes nothing.
    private static let cardType = NSPasteboard.PasteboardType("dev.keimvm.OkinekoShake.card")
    private static let folders = ["請求書", "議事録", "写真", "契約", "見積もり", "下書き", "印刷用", "共有", "資料", "名簿", "広告", "予備"]

    var onDragBegan: (() -> Void)?
    var onDragEnded: (() -> Void)?

    private var operation: Operation?
    private(set) var card = NSRect.zero
    private var targets: [Target] = []
    private var hovered: Int?
    private var isDragging = false
    private var pressed: NSPoint?

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        registerForDraggedTypes([Self.cardType])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Where a hand would take the card, in this view's coordinates.
    var destination: NSPoint? {
        targets.first.map { NSPoint(x: $0.frame.midX, y: $0.frame.midY) }
    }

    func show(_ operation: Operation) {
        self.operation = operation
        hovered = nil
        let size = Self.size
        func place(_ x: CGFloat, _ y: CGFloat) -> NSRect {
            NSRect(x: x - 60, y: y - 22, width: 120, height: 44)
        }
        func target(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ title: String) -> Target {
            Target(frame: NSRect(x: x - width / 2, y: y - height / 2, width: width, height: height), title: title)
        }
        switch operation {
        case .shake:
            card = place(size.width / 2, size.height / 2)
            targets = []
        case .far:
            card = place(90, 210)
            targets = [target(780, 210, 200, 150, "ここへ")]
        case .small:
            card = place(90, 330)
            targets = [target(690, 90, 44, 44, "")]
        case .reorder:
            card = row(5)
            targets = [Target(frame: NSRect(x: row(2).minX, y: row(2).maxY - 11, width: row(2).width, height: 28), title: "")]
        case .compare:
            card = place(size.width / 2, 60)
            targets = [target(280, 270, 260, 170, "第 1 案"), target(620, 270, 260, 170, "第 2 案")]
        case .search:
            card = place(90, 40)
            let places = Array(Self.folders.indices).shuffled()
            targets = Self.folders.enumerated().map { index, title in
                let place = places[index]
                return target(CGFloat(place % 4) * 200 + 150, 350 - CGFloat(place / 4) * 110, 170, 86, title)
            }
        case .edge:
            card = place(200, 210)
            targets = [target(560, 210, 200, 150, "戻ってここへ")]
        }
        needsDisplay = true
    }

    private func row(_ index: Int) -> NSRect {
        NSRect(x: Self.size.width / 2 - 200, y: Self.size.height - 60 - CGFloat(index) * 54, width: 400, height: 44)
    }

    // MARK: Dragging

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pressed = card.contains(point) ? point : nil
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let pressed, hypot(point.x - pressed.x, point.y - pressed.y) >= 3 else { return }
        self.pressed = nil
        let contents = NSPasteboardItem()
        contents.setString("", forType: Self.cardType)
        let item = NSDraggingItem(pasteboardWriter: contents)
        item.setDraggingFrame(card, contents: NSImage(size: card.size, flipped: false) { [title = cardTitle] frame in
            MainActor.assumeIsolated { Self.drawCard(title, in: frame) }
            return true
        })
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
        isDragging = true
        needsDisplay = true
        onDragBegan?()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        needsDisplay = true
        onDragEnded?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let point = convert(sender.draggingLocation, from: nil)
        hovered = targets.firstIndex { $0.frame.contains(point) }
        needsDisplay = true
        return hovered == nil ? [] : .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        hovered = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { hovered != nil }

    // MARK: Drawing

    private var cardTitle: String { operation == .reorder ? "企画書.txt（6 行目）" : "企画書.txt" }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        guard let operation else { return }
        if operation == .reorder {
            for index in 0..<7 where index != 5 {
                Self.box(row(index), fill: .windowBackgroundColor, stroke: .separatorColor)
                Self.write("\(index + 1) 行目", in: row(index), color: .secondaryLabelColor)
            }
        }
        for (index, target) in targets.enumerated() {
            let isHovered = hovered == index
            if operation == .reorder {
                let line = NSRect(x: target.frame.minX, y: target.frame.midY - 2, width: target.frame.width, height: 4)
                NSColor.controlAccentColor.withAlphaComponent(isHovered ? 1 : 0.5).setFill()
                line.fill()
                continue
            }
            Self.box(target.frame, fill: .controlAccentColor.withAlphaComponent(isHovered ? 0.35 : 0.1), stroke: .controlAccentColor)
            // The names appear with the drag, so that finding the folder is part of it.
            Self.write(operation == .search && !isDragging ? "？" : target.title, in: target.frame)
        }
        if isDragging { NSGraphicsContext.current?.cgContext.setAlpha(0.3) }
        Self.drawCard(cardTitle, in: card)
    }

    private static func drawCard(_ title: String, in frame: NSRect) {
        box(frame, fill: .systemOrange, stroke: .clear)
        write(title, in: frame, color: .black)
    }

    private static func box(_ frame: NSRect, fill: NSColor, stroke: NSColor) {
        let path = NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.stroke()
    }

    private static func write(_ text: String, in frame: NSRect, color: NSColor = .labelColor) {
        let text = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: color])
        let size = text.size()
        text.draw(at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
    }
}
