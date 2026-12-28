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

    convenience init(tool: ShelfForm, detail: String, target: AnyObject, action: Selector) {
        self.init(tool.title, radius: 17, target: target, action: action)
        drawsContent = true
        let name = settingsLabel(tool.title, weight: .semibold)
        let hint = settingsLabel(detail, size: 11, color: .shelfSecondary)
        hint.toolTip = detail
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityHelp(detail)
        let badge = tool.badge()
        badge.contentView?.unregisterDraggedTypes()
        embed(NSStackView.row([badge, NSStackView.column([name, hint], spacing: 2), NSView()], spacing: 8), horizontal: 12)
        heightAnchor.constraint(equalToConstant: 57).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The face fills the frame, so the frame is what has to line up.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override var intrinsicContentSize: NSSize {
        if drawsContent { return NSSize(width: NSView.noIntrinsicMetric, height: 57) }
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
