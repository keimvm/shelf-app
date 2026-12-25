import AppKit

/// The setting itself, as the name of an appearance need not tell (verification.md §48).
var increasesContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

extension MainClock {
    /// How long a success stays in view.
    static let confirmation: TimeInterval = 1.6
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

/// The shelf is almost opaque, but bright or dark things behind it still tint it (verification.md §48).
/// Text is only put on that background, on `shelfPlate` or on `shelfBacking`.
extension NSColor {
    private static func shelf(light: NSColor, dark: NSColor, highContrastLight: NSColor? = nil,
                              highContrastDark: NSColor? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let normal = appearance.isDark ? dark : light
            guard increasesContrast else { return normal }
            return (appearance.isDark ? highContrastDark : highContrastLight) ?? normal
        }
    }

    private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// Under a control.
    static let shelfPlate = shelf(light: rgb(1, 1, 1, 0.68), dark: rgb(0.2, 0.24, 0.34, 0.88),
                                  highContrastLight: .white, highContrastDark: rgb(0.13, 0.16, 0.24))
    /// Under text that is not on a control.
    static let shelfBacking = shelf(light: rgb(0.92, 0.945, 1, 0.82), dark: rgb(0.07, 0.11, 0.2, 0.82),
                                    highContrastLight: rgb(0.95, 0.965, 1), highContrastDark: rgb(0.03, 0.05, 0.1))
    static let shelfSecondary = shelf(light: rgb(0, 0, 0, 0.68), dark: rgb(1, 1, 1, 0.8),
                                      highContrastLight: .black, highContrastDark: .white)
    static let shelfLine = shelf(light: rgb(0, 0, 0, 0.14), dark: rgb(1, 1, 1, 0.18),
                                 highContrastLight: rgb(0, 0, 0, 0.75), highContrastDark: rgb(1, 1, 1, 0.8))
    /// Goes with a symbol or words that say the same.
    static let shelfAlert = shelf(light: rgb(0.62, 0, 0.05), dark: rgb(1, 0.62, 0.58))
    static let shelfSuccess = shelf(light: rgb(0, 0.33, 0.13), dark: rgb(0.5, 0.92, 0.62))
    static let shelfAccent = shelf(light: ShelfCardPreview.blue, dark: .systemCyan)
}

/// How everything that can be pressed is drawn. The outline as well as the color tells the states apart.
@MainActor
struct ShelfFace {
    enum Style {
        case plate, primary
        /// Only an outline, for the way back out of something.
        case quiet
        /// On a card, whose picture can have any color.
        case card
        /// The number of a selected card.
        case chosen
    }

    var style = Style.plate
    var isEnabled = true
    var isPointed = false
    var isPressed = false
    var isOn = false
    /// The keys act on it (F30).
    var isFocused = false

    /// The colors under the title, from the bottom.
    var fills: [NSColor] {
        let isBlue = style == .primary || style == .chosen
        let plate: NSColor? = switch style {
        case .plate: .shelfPlate
        case .primary, .chosen: ShelfCardPreview.blue
        case .quiet: nil
        case .card: .white
        }
        let strength = isPressed ? 0.2 : 0.1
        let mark = (isBlue ? NSColor.black : .controlAccentColor).withAlphaComponent(strength)
        return [plate, isPressed || isPointed || isOn ? mark : nil].compactMap { $0 }
    }

    func draw(in bounds: NSRect, radius: CGFloat) {
        // A disabled control has no plate, only its dimmed symbol.
        guard isEnabled else { return }
        let lineWidth: CGFloat = isOn || (isPointed && increasesContrast) || style == .chosen ? 2 : 1
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), radius: radius)
        path.lineWidth = lineWidth
        for fill in fills {
            fill.setFill()
            path.fill()
        }
        let line: NSColor = switch style {
        case .chosen: .white
        case .card: ShelfCardPreview.ink.withAlphaComponent(isPointed || isPressed || increasesContrast ? 0.75 : 0.25)
        case .plate, .primary, .quiet:
            isOn ? .shelfAccent : isPointed || isPressed ? .shelfAccent.withAlphaComponent(0.6) : .shelfLine
        }
        line.setStroke()
        path.stroke()
        if isFocused { Self.drawFocus(in: bounds, radius: radius) }
    }

    /// A line between two thin ones of the opposite brightness, as one of them shows on any picture or color. That also
    /// tells it from the outlines of the other states.
    static func drawFocus(in bounds: NSRect, radius: CGFloat) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2.5, dy: 2.5), radius: radius - 2.5)
        let colors = NSAppearance.currentDrawing().isDark ? [ShelfCardPreview.ink, .white] : [.white, ShelfCardPreview.ink]
        for (color, width) in zip(colors, [5, 3]) {
            path.lineWidth = CGFloat(width)
            color.setStroke()
            path.stroke()
        }
    }
}

private extension NSBezierPath {
    /// A radius of more than half the height would bend the sides.
    convenience init(roundedRect rect: NSRect, radius: CGFloat) {
        let radius = min(radius, rect.width / 2, rect.height / 2)
        self.init(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
}

/// A view that shows when the pointer is over it. `ShelfViewController` finds out which one that is.
protocol PointedView: NSView {
    var isPointed: Bool { get set }
}

/// Rows of text on their own backing.
class BackedStack: NSStackView {
    var radius: CGFloat = 0
    /// Height left free above and below.
    var margin: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        NSColor.shelfBacking.setFill()
        guard radius > 0 else { return bounds.fill() }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: margin + 0.5), radius: radius)
        path.fill()
        NSColor.shelfLine.setStroke()
        path.stroke()
    }
}

/// Turns while work goes on. With reduced motion it is an hourglass that stands still.
final class ProgressMark: NSView {
    private let spinner = NSProgressIndicator()
    private let still = settingsIcon("hourglass", color: .shelfSecondary, size: 12)

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        still.unregisterDraggedTypes()
        for view in [spinner, still] { embed(view) }
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 16), heightAnchor.constraint(equalToConstant: 16)])
        setAccessibilityElement(false)
        update()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(update), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func update() {
        still.isHidden = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if still.isHidden { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }
}
