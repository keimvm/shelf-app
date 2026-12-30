import AppKit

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

    func redrawAll() {
        needsDisplay = true
        subviews.forEach { $0.redrawAll() }
    }
}
