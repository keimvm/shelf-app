import AppKit
import ServiceManagement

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
        case general, shelf, catalog, images, text, web, files, multiple

        var title: String {
            switch self {
            case .general: "一般"
            case .shelf: "シェルフ"
            case .catalog: "ツール管理"
            case .images: "画像"
            case .text: "テキスト"
            case .web: "Web リンク"
            case .files: "ファイル"
            case .multiple: "複数選択"
            }
        }

        var icon: (String, NSColor) {
            switch self {
            case .general: ("gearshape", .secondaryLabelColor)
            case .shelf: ("tray", .systemBlue)
            case .catalog: ("square.grid.2x2", .systemIndigo)
            case .images: ("photo", .systemBlue)
            case .text: ("textformat", .systemTeal)
            case .web: ("link", .systemCyan)
            case .files: ("doc", .systemOrange)
            case .multiple: ("square.stack.3d.up", .systemPurple)
            }
        }

        var inputs: [ToolInput] {
            switch self {
            case .general, .shelf, .catalog: []
            case .images: [.png, .jpeg, .heic]
            case .text: [.text]
            case .web: [.web]
            case .files: [.txt, .html, .other]
            case .multiple: [.multiple]
            }
        }
    }

    static let finderShortcutInstructions =
        "システム設定の「キーボード」→「キーボードショートカット」→「サービス」で、「ファイルとフォルダ」→「Okinekoに置く」を選んでください。"

    var changeShortcut: (() -> Void)?
    var changeFinderShortcut: (() -> Void)?
    var toggleShake: (() -> Void)?
    var toggleLogin: (() -> Void)?

    let preferences: Preferences
    let shelf: ShelfController
    private let registeredShortcut: () -> HotKey?
    private let sidebar = NSStackView.column([], spacing: 4)
    let content = NSStackView.column([], spacing: 16)
    private(set) var page = Page.general
    private var formats: [Page: ToolInput] = [:]
    var currentInput: ToolInput? { formats[page] ?? page.inputs.first }
    var detail: ShelfTool?
    let search = NSSearchField()
    let catalog = NSStackView.column([])
    var onlyConfigurable = false

    init(preferences: Preferences, shelf: ShelfController, registeredShortcut: @escaping () -> HotKey?) {
        self.preferences = preferences
        self.shelf = shelf
        self.registeredShortcut = registeredShortcut
        let panel = SettingsPanel(
            contentRect: NSRect(x: 0, y: 0, width: 768, height: 600),
            styleMask: [.nonactivatingPanel, .titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        super.init(window: panel)
        panel.title = "Okineko 設定"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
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
        search.placeholderString = "ツールを検索"
        search.setAccessibilityLabel("ツールを検索")
        search.delegate = self
        search.widthAnchor.constraint(equalToConstant: 218).isActive = true
        navigate(to: .general)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func showWindow(_ sender: Any?) {
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(sender) }
        window.level = .floating
        super.showWindow(sender)
        window.orderFrontRegardless()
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

    func refreshGeneral() {
        if page == .general { render() }
    }

    func navigate(to destination: Page, input: ToolInput? = nil) {
        page = destination
        detail = nil
        if let input { formats[page] = input }
        sidebar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 44).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let brand = NSStackView.row([icon, settingsLabel("Okineko", size: 21, weight: .bold)], spacing: 6)
        sidebar.addArrangedSubview(brand)
        sidebar.setCustomSpacing(18, after: brand)
        for item in Page.allCases {
            if item == .images {
                let heading = settingsLabel("ツールの割り当て", size: 11, weight: .semibold, color: .secondaryLabelColor)
                let row = NSStackView.row([heading])
                row.edgeInsets = NSEdgeInsets(top: 20, left: 10, bottom: 5, right: 0)
                sidebar.addArrangedSubview(row)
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
        if let detail {
            showDetails(detail)
        } else if let input = currentInput {
            showAssignment(input)
        } else if page == .catalog {
            showCatalog()
        } else if page == .shelf {
            showShelf()
        } else {
            showGeneral()
        }
    }

    func heading(_ title: String, control: NSView? = nil, back: Bool = false) {
        var views: [NSView] = []
        if back {
            let button = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "戻る")!,
                                  target: self, action: #selector(goBack))
            button.bezelStyle = .circular
            views.append(button)
        }
        views += [settingsLabel(title, size: 23, weight: .bold), NSView()]
        if let control { views.append(control) }
        let row = NSStackView.row(views)
        row.heightAnchor.constraint(equalToConstant: 34).isActive = true
        content.addRow(row)
        content.setCustomSpacing(22, after: row)
    }

    @objc private func goBack() {
        detail = nil
        render()
    }

    func section(_ title: String, trailing: NSView? = nil) {
        var views: [NSView] = [settingsLabel(title, size: 14, weight: .bold), NSView()]
        if let trailing { views.append(trailing) }
        let row = NSStackView.row(views)
        content.addRow(row)
        content.setCustomSpacing(10, after: row)
    }

    func group(_ rows: [NSView]) {
        let stack = NSStackView.column([], spacing: 0)
        for row in rows {
            if !stack.arrangedSubviews.isEmpty {
                let separator = NSBox()
                separator.boxType = .separator
                stack.addRow(separator)
            }
            row.heightAnchor.constraint(equalToConstant: page == .general ? 52 : 56).isActive = true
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

    func option(_ label: String, icon: String, control: NSControl, subtitle: String? = nil) -> NSStackView {
        control.setAccessibilityLabel(label)
        var title: NSView = settingsLabel(label)
        if let subtitle {
            let detail = settingsLabel(subtitle, size: 12, weight: .regular, color: .secondaryLabelColor)
            title = NSStackView.column([title, detail], spacing: 2)
        }
        return .row([settingsIcon(icon), title, NSView(), control])
    }

    func toggle(_ label: String, isOn: Bool, action: Selector) -> NSSwitch {
        let control = NSSwitch()
        control.setAccessibilityLabel(label)
        control.state = isOn ? .on : .off
        control.target = self
        control.action = action
        return control
    }

    private func showGeneral() {
        heading(page.title)
        section("シェルフの呼び出し")
        let savedKey = preferences.shelfHotKey
        var keyTitle = savedKey?.displayName ?? "なし"
        if savedKey != registeredShortcut() { keyTitle += "（未登録）" }
        let key = NSButton(title: keyTitle, target: self, action: #selector(record))
        key.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        let finder = NSButton(title: "システム設定…", target: self, action: #selector(openFinderShortcutSettings))
        finder.toolTip = Self.finderShortcutInstructions
        let shake = toggle("シェイクで開く", isOn: preferences.isShakeEnabled, action: #selector(shakeChanged))
        let levels = ShakeSensitivity.allCases
        let sensitivity = NSSegmentedControl(labels: levels.map(\.title), trackingMode: .selectOne,
                                             target: self, action: #selector(changeSensitivity))
        sensitivity.selectedSegment = levels.firstIndex(of: preferences.shakeSensitivity)!
        sensitivity.isEnabled = preferences.isShakeEnabled
        group([
            option("表示のショートカット", icon: "keyboard", control: key),
            option("選択したファイル・フォルダを追加して開く", icon: "folder.badge.plus", control: finder,
                   subtitle: "初期値 ⌃⇧N　「ファイルとフォルダ」→「Okinekoに置く」"),
            option("シェイクで開く", icon: "cursorarrow.motionlines", control: shake,
                   subtitle: "ドラッグ中にポインタを振ると、手元にシェルフが現れます。"),
            option("シェイクの感度", icon: "waveform.path", control: sensitivity),
        ])
        section("動作")
        let hide = toggle("空になったら隠す", isOn: preferences.hidesWhenEmpty, action: #selector(changeHiding))
        let login = SMAppService.mainApp.status
        let loginControl: NSControl = login == .requiresApproval
            ? NSButton(title: "システム設定で許可…", target: self, action: #selector(loginChanged))
            : toggle("ログイン時に開く", isOn: login == .enabled, action: #selector(loginChanged))
        group([
            option("空になったら隠す", icon: "tray", control: hide),
            option("ログイン時に開く", icon: "power", control: loginControl),
        ])
        section("外観")
        let appearance = NSSegmentedControl(labels: ["システム", "ライト", "ダーク"], trackingMode: .selectOne,
                                            target: self, action: #selector(changeAppearance))
        appearance.selectedSegment = Preferences.Appearance.allCases.firstIndex(of: preferences.appearance)!
        group([option("表示モード", icon: "circle.lefthalf.filled", control: appearance)])
    }

    @objc private func record() { changeShortcut?() }
    @objc private func openFinderShortcutSettings() { changeFinderShortcut?() }
    @objc private func shakeChanged() { toggleShake?() }
    @objc private func loginChanged() { toggleLogin?() }

    @objc private func changeSensitivity(_ sender: NSSegmentedControl) {
        preferences.shakeSensitivity = ShakeSensitivity.allCases[sender.selectedSegment]
    }

    @objc private func changeHiding(_ sender: NSSwitch) {
        preferences.hidesWhenEmpty = sender.state == .on
        shelf.hidesWhenEmpty = preferences.hidesWhenEmpty
    }

    @objc private func changeAppearance(_ sender: NSSegmentedControl) {
        preferences.appearance = Preferences.Appearance.allCases[sender.selectedSegment]
        NSApp.appearance = preferences.appearance.value
    }
}
