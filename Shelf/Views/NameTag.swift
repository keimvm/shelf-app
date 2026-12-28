import AppKit

/// What a cat is for, under its chin (F33).
final class NameTag: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 19
    private static let editingWidth: CGFloat = 168
    private let field = NSTextField(string: "")

    var text: String {
        didSet {
            if !isEditing { field.stringValue = text }
            toolTip = [text, hint].filter { !$0.isEmpty }.joined(separator: "\n")
            place()
        }
    }
    var hint = "" { didSet { toolTip = [text, hint].filter { !$0.isEmpty }.joined(separator: "\n") } }
    /// The middle of the tag in its superview, and how wide it can be there.
    var spot: (center: NSPoint, width: CGFloat) = (.zero, 88) { didSet { place() } }
    /// What the tag belongs to is under the pointer, and a click does something with it.
    var isPointed = false { didSet { if isPointed != oldValue { recolor() } } }
    private(set) var isEditing = false
    var onPress: (() -> Void)?
    /// Called once with the new name, or with nil if it stays.
    private var onEnd: ((String?) -> Void)?

    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        wantsLayer = true
        field.stringValue = text
        field.font = .systemFont(ofSize: 11, weight: .semibold)
        field.alignment = .center
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.isEditable = false
        field.isSelectable = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = self
        // The cat above it says the name.
        field.setAccessibilityElement(false)
        addSubview(field)
        recolor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func recolor() {
        field.textColor = isPointed ? .white : .labelColor
        needsDisplay = true
    }

    private func place() {
        let wanted = isEditing ? Self.editingWidth : ceil(field.attributedStringValue.size().width) + 20
        let width = isEditing ? wanted : min(wanted, spot.width)
        frame = NSRect(x: (spot.center.x - width / 2).rounded(), y: (spot.center.y - Self.height / 2).rounded(), width: width, height: Self.height)
        field.frame = bounds.insetBy(dx: 5, dy: 2)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isEditing else {
            return Self.drawPlate(in: bounds, dark: effectiveAppearance.isDark, pointed: isPointed)
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6.5, yRadius: 6.5)
        NSColor.textBackgroundColor.setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    /// A little glazed plate for the name and for news from this cat.
    static func drawPlate(in bounds: NSRect, dark: Bool, pointed: Bool = false) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let plate = NSBezierPath(roundedRect: rect, xRadius: 6.5, yRadius: 6.5)
        let colors = pointed ? [0x1669dd, 0x0a56c4] : dark ? [0x2a2d52, 0x1b1d3a] : [0xfdfaf3, 0xefe7d8]
        plate.shade(colors, angle: -90)
        let lip = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 5.5, yRadius: 5.5)
        lip.stroke(0xffffff, width: 0.8, alpha: dark || pointed ? 0.20 : 0.72)
        plate.stroke(pointed ? 0x04286e : dark ? 0x969ed6 : 0x785c3e, width: 1, alpha: increasesContrast ? 1 : 0.54)
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isEditing { return super.hitTest(point) }
        return !isHidden && frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }

    // MARK: A new name

    /// Lets the user type a name. The window must be able to take the keyboard.
    func edit(onEnd: @escaping (String?) -> Void) {
        guard !isEditing, window != nil else { return onEnd(nil) }
        self.onEnd = onEnd
        isEditing = true
        isPointed = false
        field.isEditable = true
        field.isSelectable = true
        field.setAccessibilityElement(true)
        field.setAccessibilityLabel("作業場の名前")
        // Over the names beside it.
        layer?.zPosition = 1
        superview?.addSubview(self)
        place()
        // Making the field the first responder before would start and end the input once more.
        field.selectText(nil)
        recolor()
    }

    /// Ends the input as Return does.
    func finishEditing() { end(name: Workspace.cleaned(field.stringValue)) }

    /// An input method takes Return and Esc for itself while it converts.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(insertNewline(_:)): finishEditing()
        case #selector(cancelOperation(_:)): end(name: nil)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { finishEditing() }

    private func end(name: String?) {
        guard isEditing else { return }
        isEditing = false
        let onEnd = onEnd
        self.onEnd = nil
        field.abortEditing()
        window?.makeFirstResponder(nil)
        field.isEditable = false
        field.isSelectable = false
        field.setAccessibilityElement(false)
        layer?.zPosition = 0
        if let name { text = name } else { field.stringValue = text }
        place()
        recolor()
        onEnd?(name)
    }
}
