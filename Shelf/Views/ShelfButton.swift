import AppKit

final class ShelfButton: NSButton, PointedView {
    private let radius: CGFloat
    private var face = ShelfFace()
    var style: ShelfFace.Style {
        get { face.style }
        set {
            face.style = newValue
            contentTintColor = switch newValue {
            case .plate, .quiet: .labelColor
            case .primary, .chosen: .white
            case .card: ShelfCardPreview.ink
            }
            needsDisplay = true
        }
    }
    /// What the button opened is showing. `state` cannot tell, as every click flips it.
    var isOn: Bool {
        get { face.isOn }
        set {
            face.isOn = newValue
            if isSwitch { setAccessibilityValue(newValue ? 1 : 0) } else { setAccessibilityExpanded(newValue) }
            needsDisplay = true
        }
    }
    /// `isOn` is a choice that stays, instead of something that the button opened.
    var isSwitch = false {
        didSet {
            setAccessibilityRole(.checkBox)
            setAccessibilityValue(isOn ? 1 : 0)
        }
    }
    var isPointed: Bool {
        get { face.isPointed }
        set {
            let pointed = newValue && isEnabled
            if pointed != face.isPointed { face.isPointed = pointed; needsDisplay = true }
        }
    }
    /// The keys act on the button (F30).
    var isFocused: Bool {
        get { face.isFocused }
        set { if newValue != face.isFocused { face.isFocused = newValue; needsDisplay = true } }
    }
    var canBePressed: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    private var drawsContent = false

    init(_ title: String, symbol: String? = nil, radius: CGFloat = 10, style: ShelfFace.Style = .plate,
         target: AnyObject, action: Selector) {
        self.radius = radius
        super.init(frame: .zero)
        isBordered = false
        // The keys stay with `ShelfViewController`, whatever the keyboard navigation setting of the system is.
        refusesFirstResponder = true
        self.style = style
        self.title = title
        if !title.isEmpty { setAccessibilityLabel(title) }
        self.target = target
        self.action = action
        font = .systemFont(ofSize: 12, weight: .semibold)
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            imageHugsTitle = true
            symbolConfiguration = .init(pointSize: 13, weight: .medium)
        }
    }

    /// The tile of a form, `width` wide. What the form does with the selection is only in the help, not in the tile.
    convenience init(tool: ShelfForm, help: String, width: CGFloat, target: AnyObject, action: Selector) {
        self.init(tool.title, radius: 15, target: target, action: action)
        drawsContent = true
        toolTip = help
        setAccessibilityHelp(help)
        let badge = tool.badge(size: 28)
        badge.contentView?.unregisterDraggedTypes()
        let name = settingsLabel(tool.title, size: width < 100 ? 12 : 13, weight: .semibold)
        // Too narrow for the longest name beside the badge, or for the name in one line below it.
        let isUpright = width < 142
        let isNarrow = width < 90
        if isNarrow {
            name.alignment = .center
            name.maximumNumberOfLines = 2
            name.lineBreakMode = .byWordWrapping
            // Breaks between words. Every name takes two lines, which keeps the badges in line.
            name.lineBreakStrategy = .pushOut
            name.preferredMaxLayoutWidth = 60
        }
        let content = isUpright ? NSStackView.column([badge, name], spacing: 5, alignment: .centerX)
            : NSStackView.row([badge, name], spacing: 7)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: isNarrow ? 82 : isUpright ? 66 : 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The face fills the frame, so the frame is what has to line up.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override var intrinsicContentSize: NSSize {
        if drawsContent { return NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
        if title.isEmpty { return NSSize(width: 28, height: 26) }
        return NSSize(width: super.intrinsicContentSize.width + (style == .quiet ? 10 : 20), height: style == .quiet ? 28 : 32)
    }

    // The panel is usually not key while another app is active; take the first click anyway (verification.md K2).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func draw(_ dirtyRect: NSRect) {
        face.isEnabled = isEnabled || drawsContent
        face.isPressed = isHighlighted
        face.draw(in: bounds, radius: radius)
        if !drawsContent { super.draw(dirtyRect) }
    }
}
