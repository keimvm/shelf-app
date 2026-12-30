import AppKit

private final class SettingsPanel: NSPanel {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            if event.charactersIgnoringModifiers == "w" {
                performClose(nil)
                return true
            }
            if event.charactersIgnoringModifiers == "a", let editor = firstResponder as? NSTextView {
                editor.selectAll(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class SettingsWindow: NSWindowController, NSWindowDelegate {
    enum Page: CaseIterable {
        case general, cats, shelf, catalog, about

        var title: String {
            switch self {
            case .general: "一般"
            case .cats: "ねこ"
            case .shelf: "シェルフ"
            case .catalog: "渡す形"
            case .about: "Okineko について"
            }
        }

        var icon: (String, NSColor) {
            switch self {
            case .general: ("gearshape", .secondaryLabelColor)
            case .cats: ("cat", .systemOrange)
            case .shelf: ("tray", .systemBlue)
            case .catalog: ("square.grid.2x2", .systemIndigo)
            case .about: ("info.circle", .secondaryLabelColor)
            }
        }

    }

    let preferences: Preferences
    let shelf: ShelfController
    let shelfHotKey: GlobalHotKey
    let keyboardHotKey: GlobalHotKey
    let updater: AppUpdater
    let onShakeChanged: (Bool) -> Void
    var shortcutRecorder: HotKeyRecorder?
    weak var sensitivityControl: NSSegmentedControl?
    private let sidebar = NSStackView.column([], spacing: 4)
    let content = NSStackView.column([], spacing: 16)
    private(set) var page = Page.general

    init(preferences: Preferences, shelf: ShelfController, shelfHotKey: GlobalHotKey, keyboardHotKey: GlobalHotKey,
         updater: AppUpdater, onShakeChanged: @escaping (Bool) -> Void) {
        self.preferences = preferences
        self.shelf = shelf
        self.shelfHotKey = shelfHotKey
        self.keyboardHotKey = keyboardHotKey
        self.updater = updater
        self.onShakeChanged = onShakeChanged
        let panel = SettingsPanel(
            contentRect: NSRect(x: 0, y: 0, width: 768, height: 600),
            styleMask: [.nonactivatingPanel, .titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        super.init(window: panel)
        panel.title = "Okineko 設定"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        // Stage Manager can put the panel aside without releasing its keyboard (verification.md §51).
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        let root = NSView()
        let background = NSVisualEffectView()
        background.material = .sidebar
        background.state = .active
        background.blendingMode = .behindWindow
        background.embed(SettingsSidebar())
        for view in [background, content] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(sidebar)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: root.topAnchor),
            background.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            background.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            background.widthAnchor.constraint(equalToConstant: 184),
            sidebar.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            sidebar.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),
            sidebar.topAnchor.constraint(equalTo: background.topAnchor, constant: 48),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 32),
            content.leadingAnchor.constraint(equalTo: background.trailingAnchor, constant: 26),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -26),
        ])
        panel.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.12, green: 0.13, blue: 0.17, alpha: 1)
                : NSColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1)
        }
        panel.contentView = root
        panel.center()
        shelf.previewFolders.onChange = { [weak self] in
            if self?.page == .shelf { self?.render() }
        }
        navigate(to: .general)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func showWindow(_ sender: Any?) {
        guard let window else { return }
        // All series are shown side by side on the page of the cats.
        CatDesign.allCases.forEach { $0.prepare() }
        moveWithinReach(window)
        if window.isMiniaturized { window.deminiaturize(sender) }
        window.level = .floating
        super.showWindow(sender)
        window.orderFrontRegardless()
    }

    /// AppKit moves a closed window back onto a screen, but of a minimized or open one it can leave only 40 points in
    /// view (verification.md §51). A window whose center is in view stays where the user put it.
    private func moveWithinReach(_ window: NSWindow) {
        let screens = ScreenArea.current
        guard !screens.contains(where: { $0.visibleFrame.contains(window.frame.center) }),
              let screen = screens.showing(window.frame) else { return }
        let frame = window.frame.fitted(in: screen.visibleFrame)
        window.setFrameTopLeftPoint(CGPoint(x: frame.minX, y: frame.maxY))
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshGeneral()
    }

    func windowDidResignKey(_ notification: Notification) {
        window?.level = .normal
    }

    func yieldToSystemSettings() {
        guard let window, window.isKeyWindow else { return }
        window.level = .normal
        window.orderBack(nil)
    }

    func updateShelf(_ change: (Preferences) -> Void) {
        change(preferences)
        preferences.apply(to: shelf)
    }

    func refreshGeneral() {
        if page == .general { render() }
    }

    func navigate(to destination: Page) {
        page = destination
        sidebar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 44).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let brand = NSStackView.row([icon, settingsLabel("Okineko", size: 21, weight: .bold)], spacing: 6)
        sidebar.addArrangedSubview(brand)
        sidebar.setCustomSpacing(18, after: brand)
        for item in Page.allCases {
            if item == .about, let previous = sidebar.arrangedSubviews.last {
                let divider = NSBox()
                divider.boxType = .separator
                sidebar.setCustomSpacing(10, after: previous)
                sidebar.addRow(divider)
                sidebar.setCustomSpacing(10, after: divider)
            }
            let selected = page == item
            let row = NSStackView.row([
                settingsIcon(item.icon.0, color: selected ? .white : item.icon.1),
                settingsLabel(item.title, weight: selected ? .semibold : .medium, color: selected ? .white : .labelColor),
                NSView(),
            ])
            let button = SettingsButton(item.title, content: row, fill: selected ? .systemBlue : nil, padding: 10) {
                [unowned self] in navigate(to: item)
            }
            button.setAccessibilityValue(selected)
            sidebar.addRow(button)
        }
        render()
    }

    func render() {
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch page {
        case .general: showGeneral()
        case .cats: showCats()
        case .shelf: showShelf()
        case .catalog: showCatalog()
        case .about: showAbout()
        }
    }

    func heading(_ title: String, control: NSView? = nil) {
        var views: [NSView] = []
        views += [settingsLabel(title, size: 23, weight: .bold), NSView()]
        if let control { views.append(control) }
        let row = NSStackView.row(views)
        row.heightAnchor.constraint(equalToConstant: 34).isActive = true
        content.addRow(row)
        content.setCustomSpacing(22, after: row)
    }

    func section(_ title: String, trailing: NSView? = nil) {
        var views: [NSView] = [settingsLabel(title, size: 14, weight: .bold), NSView()]
        if let trailing { views.append(trailing) }
        let row = NSStackView.row(views)
        content.addRow(row)
        content.setCustomSpacing(10, after: row)
    }

    func group(_ rows: [NSView], rowHeight: CGFloat = 56) {
        let stack = NSStackView.column([], spacing: 0)
        for row in rows {
            if !stack.arrangedSubviews.isEmpty {
                let separator = NSBox()
                separator.boxType = .separator
                stack.addRow(separator)
            }
            row.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
            stack.addRow(row)
        }
        content.addRow(SettingsCard(stack))
    }

    func resetButton(enabled: Bool, action: Selector) -> NSButton {
        let button = NSButton(title: "標準に戻す", target: self, action: action)
        button.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.isEnabled = enabled
        return button
    }

    func note(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = 524
        content.addRow(label)
    }

    func option(_ label: String, icon: String, control: NSControl, hint: String? = nil) -> NSStackView {
        control.setAccessibilityLabel(label)
        var views: [NSView] = [settingsIcon(icon), settingsLabel(label)]
        if let hint {
            control.setAccessibilityHelp(hint)
            views.append(settingsLabel(hint, size: 12, color: .secondaryLabelColor))
        }
        return .row(views + [NSView(), control])
    }

    func toggle(isOn: Bool, action: Selector) -> NSSwitch {
        let control = NSSwitch()
        control.state = isOn ? .on : .off
        control.target = self
        control.action = action
        return control
    }
}
