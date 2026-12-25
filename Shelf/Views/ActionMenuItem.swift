import AppKit

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void
    /// Asked again each time the menu opens.
    private let isAvailable: (() -> Bool)?
    /// The same for the check mark.
    private let isOn: (() -> Bool)?

    init(title: String, isAvailable: (() -> Bool)? = nil, isOn: (() -> Bool)? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        self.isAvailable = isAvailable
        self.isOn = isOn
        super.init(title: title, action: #selector(run(_:)), keyEquivalent: "")
        target = self
        update()
    }

    func update() {
        if let isAvailable { isEnabled = isAvailable() }
        if let isOn { state = isOn() ? .on : .off }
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

/// A menu that stays while what it is about changes. Each of its items knows by itself whether it can be used.
final class ActionMenu: NSMenu, NSMenuDelegate {
    init() {
        super.init(title: "")
        autoenablesItems = false
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for case let item as ActionMenuItem in menu.items { item.update() }
    }
}
