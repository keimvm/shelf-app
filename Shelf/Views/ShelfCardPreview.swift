import AppKit

/// Shows an item as its paper: on a card, or tucked behind the head of the cat.
final class ShelfCardPreview: NSView {
    nonisolated static let blue = NSColor(srgbRed: 0.04, green: 0.37, blue: 0.82, alpha: 1)
    static let ink = NSColor(srgbRed: 0.1, green: 0.18, blue: 0.29, alpha: 1)
    /// Room for the caption of a card, below the paper.
    static let captionHeight: CGFloat = 50
    private static let topInset: CGFloat = 14
    private static let sideInset: CGFloat = 12

    private var task: Task<Void, Never>?
    private(set) var item: ShelfItem?
    private(set) var paper = CardPaper() {
        didSet {
            needsDisplay = true
            onPaperChange?()
        }
    }
    /// Called when the paper gets another shape, as what is on it is read later than the rest.
    var onPaperChange: (() -> Void)?
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }
    var isMarked = false { didSet { if isMarked != oldValue { needsDisplay = true } } }
    /// The angle in degrees behind the cat, clockwise. The paper is in the middle there and has no caption.
    var tilt: CGFloat? { didSet { if tilt != oldValue { needsDisplay = true } } }
    /// The size of the cat, which the paper behind it follows.
    var tuckedScale: CGFloat = 1

    override var isFlipped: Bool { true }

    isolated deinit { task?.cancel() }

    static func area(in size: NSSize) -> NSRect {
        NSRect(x: sideInset, y: topInset, width: size.width - sideInset * 2, height: size.height - topInset - captionHeight)
    }

    /// Where the paper is, in the coordinates of this view.
    var paperFrame: NSRect {
        guard tilt != nil else { return paper.place(in: Self.area(in: bounds.size)) }
        let place = paper.place(in: NSRect(x: 0, y: 0, width: 76, height: 76))
        return NSRect(x: bounds.midX - place.width / 2, y: bounds.midY - place.height / 2, width: place.width, height: place.height)
    }

    func show(_ item: ShelfItem, icon: NSImage) {
        reset()
        self.item = item
        guard item.isAvailable else {
            paper = CardPaper(cover: .missing, icon: icon)
            return
        }
        switch item {
        case .generated(let file, .text):
            let text = file.cardPreview ?? item.url.deletingPathExtension().lastPathComponent
            let preview = Self.textPreview(text)
            paper = CardPaper(cover: .text(title: preview.title, body: preview.body), icon: icon)
            setAccessibilityLabel(preview.title)
        case .generated(let file, .webURL):
            paper = CardPaper(cover: .web(file.cardPreview ?? item.url.deletingPathExtension().lastPathComponent), icon: icon)
        case .file, .generated(_, .promise), .generated(_, .image), .generated(_, .pdf):
            let covers = CardCover.Store.shared
            if let cover = covers.cover(of: item) {
                paper = CardPaper(cover: cover, icon: icon)
                return
            }
            paper = CardPaper(icon: icon)
            task = Task { [weak self] in
                let cover = await covers.read(item.url, item.identity)
                guard !Task.isCancelled else { return }
                covers.keep(cover, of: item)
                self?.paper.cover = cover
            }
        }
    }

    private static func textPreview(_ text: String) -> (title: String, body: String) {
        if text.first == "<" {
            let tags = [/<title(?:\s[^>]*)?>(.*?)<\/title\s*>/, /<h1(?:\s[^>]*)?>(.*?)<\/h1\s*>/]
            let headings = tags.compactMap { tag in
                text.firstMatch(of: tag.ignoresCase().dotMatchesNewlines())?.1
                    .replacing(/<[^>]*>/, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }.filter { !$0.isEmpty }
            if let title = headings.first { return (title, headings.dropFirst().first ?? "") }
        }
        let lines = text.split(maxSplits: 1, whereSeparator: \.isNewline)
        if lines.count == 2 { return (String(lines[0]), String(lines[1])) }
        return (String(text.prefix(8)), String(text.dropFirst(8)))
    }

    func reset() {
        task?.cancel()
        task = nil
        item = nil
        setAccessibilityLabel(nil)
        paper = CardPaper()
    }

    private var paperTransform: NSAffineTransform? {
        guard let tilt else { return nil }
        let turn = NSAffineTransform()
        turn.translateX(by: bounds.midX, yBy: bounds.midY)
        turn.rotate(byDegrees: tilt)
        turn.scale(by: tuckedScale)
        turn.translateX(by: -bounds.midX, yBy: -bounds.midY)
        return turn
    }

    /// A paper that sticks out over another cat can take a click or start a drag.
    func containsPaper(at point: CGPoint) -> Bool {
        let turn = paperTransform
        turn?.invert()
        let local = turn?.transform(point) ?? point
        let rect = paperFrame
        guard paper.isSheet else { return rect.contains(local) }
        return NSBezierPath(roundedRect: rect, xRadius: CardPaper.radius, yRadius: CardPaper.radius).contains(local)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = paperFrame
        paperTransform?.concat()
        paper.draw(in: rect)
        if isSelected {
            let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -4, dy: -4), xRadius: 10, yRadius: 10)
            ring.lineWidth = 3
            NSColor.shelfAccent.setStroke()
            ring.stroke()
        }
        // Inside the ring of a selected card, so that both can be seen at once.
        if isMarked { ShelfFace.drawFocus(in: rect, radius: CardPaper.radius) }
    }
}
