import AppKit

extension NSColor {
    static let settingsCard = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.18, green: 0.19, blue: 0.23, alpha: 1)
            : .white
    }
}

@MainActor
func settingsLabel(_ title: String, size: CGFloat = 13, weight: NSFont.Weight = .medium,
                   color: NSColor = .labelColor) -> NSTextField {
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    return label
}

@MainActor
func settingsIcon(_ symbol: String, color: NSColor = .secondaryLabelColor, size: CGFloat = 16) -> NSImageView {
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    icon.symbolConfiguration = .init(pointSize: size, weight: .medium)
    icon.contentTintColor = color
    icon.widthAnchor.constraint(equalToConstant: size + 4).isActive = true
    icon.setAccessibilityElement(false)
    return icon
}

extension NSStackView {
    static func row(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    static func column(_ views: [NSView], spacing: CGFloat = 10,
                       alignment: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = alignment
        stack.spacing = spacing
        return stack
    }

    func addRow(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor, constant: -edgeInsets.left - edgeInsets.right).isActive = true
    }
}

extension NSView {
    func embed(_ child: NSView, horizontal: CGFloat = 0, vertical: CGFloat = 0) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: topAnchor, constant: vertical),
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontal),
            child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontal),
            child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical),
        ])
    }
}

final class SettingsButton: NSButton {
    private let perform: () -> Void
    private let fill: NSColor?
    private let radius: CGFloat

    init(_ label: String, content: NSView, fill: NSColor? = nil, radius: CGFloat = 10,
         padding: CGFloat = 0, action: @escaping () -> Void) {
        self.perform = action
        self.fill = fill
        self.radius = radius
        super.init(frame: .zero)
        title = ""
        isBordered = false
        target = self
        self.action = #selector(pressed)
        setAccessibilityLabel(label)
        embed(content, horizontal: padding, vertical: padding)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func pressed() { perform() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if let fill {
            fill.setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.08).setStroke()
            path.stroke()
        }
        if isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            path.fill()
        }
    }
}

final class SettingsCard: NSView {
    let tint: NSColor

    init(_ content: NSView, tint: NSColor = .settingsCard, padding: CGFloat = 16) {
        self.tint = tint
        super.init(frame: .zero)
        embed(content, horizontal: padding)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16)
        tint.setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.09).setStroke()
        shape.stroke()
    }
}

final class SettingsSidebar: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let colors: [NSColor] = dark
            ? [.init(srgbRed: 0.06, green: 0.17, blue: 0.33, alpha: 0.92),
               .init(srgbRed: 0.18, green: 0.13, blue: 0.26, alpha: 0.85),
               .init(srgbRed: 0.06, green: 0.09, blue: 0.18, alpha: 0.9)]
            : [.init(srgbRed: 0.73, green: 0.86, blue: 1, alpha: 0.88),
               .init(srgbRed: 1, green: 0.94, blue: 0.96, alpha: 0.82),
               .init(srgbRed: 0.89, green: 0.97, blue: 1, alpha: 0.92)]
        NSGradient(colors: colors)?.draw(in: bounds, angle: 65)
    }
}

final class ShelfPreview: NSView {
    init(content: NSView) {
        super.init(frame: .zero)
        let panel: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 22
            glass.contentView = content
            panel = glass
        } else {
            let material = NSVisualEffectView()
            material.blendingMode = .withinWindow
            material.state = .active
            material.material = .popover
            material.wantsLayer = true
            material.layer?.cornerRadius = 22
            material.layer?.masksToBounds = true
            material.embed(content)
            panel = material
        }
        addSubview(panel)
        panel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 198),
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: centerYAnchor),
            panel.widthAnchor.constraint(equalToConstant: 360),
            panel.heightAnchor.constraint(equalToConstant: 122),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: bounds, xRadius: 18, yRadius: 18).addClip()
        let sky = NSGradient(colors: [
            NSColor(srgbRed: 0.35, green: 0.47, blue: 0.94, alpha: 1),
            NSColor(srgbRed: 0.69, green: 0.61, blue: 0.98, alpha: 1),
            NSColor(srgbRed: 1, green: 0.69, blue: 0.67, alpha: 1),
            NSColor(srgbRed: 1, green: 0.87, blue: 0.59, alpha: 1),
        ])
        sky?.draw(in: bounds, angle: -32)
        NSColor.white.withAlphaComponent(0.79).setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.width - 58, y: 113, width: 32, height: 32)).fill()
        for ridge in 0..<4 {
            let path = NSBezierPath()
            path.move(to: .zero)
            for x in stride(from: 0.0, through: bounds.width + 2, by: 2) {
                let t = x + 81 * CGFloat(ridge)
                let y = 100 - CGFloat(ridge) * 21 + 15 * sin(t / 47) + 6 * sin(t / 13) + 2 * cos(t)
                path.line(to: NSPoint(x: x, y: y))
            }
            path.line(to: NSPoint(x: bounds.width, y: 0))
            NSColor(srgbRed: 0.09, green: 0.13, blue: 0.42, alpha: 0.19 + CGFloat(ridge) * 0.13).setFill()
            path.fill()
        }
    }
}
