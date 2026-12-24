import AppKit

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void
    /// Asked again each time the menu opens.
    private let isAvailable: (() -> Bool)?

    init(title: String, isAvailable: (() -> Bool)? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        self.isAvailable = isAvailable
        super.init(title: title, action: #selector(run(_:)), keyEquivalent: "")
        target = self
        update()
    }

    func update() {
        if let isAvailable { isEnabled = isAvailable() }
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run(_ sender: NSMenuItem) {
        handler()
    }
}

/// For the menus that let AppKit ask.
extension ActionMenuItem: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        update()
        return isEnabled
    }
}
