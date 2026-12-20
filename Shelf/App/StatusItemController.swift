import AppKit
import ServiceManagement

/// Menu bar item (F1). Its icon shows whether the shelf holds anything and how many items, so hidden
/// items are not forgotten. The menu shows or hides the shelf, empties it, and holds the settings.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    /// Called with the new value when shaking is turned on or off.
    var onShakeChanged: ((Bool) -> Void)?

    private let preferences: Preferences
    private let shelfHotKey: GlobalHotKey
    private let finderShortcut: FinderShortcut
    private let shelf: ShelfController
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let toggleItem = NSMenuItem(title: "", action: #selector(toggleShelf(_:)), keyEquivalent: "")
    private let clearItem = NSMenuItem(title: "シェルフを空にする", action: #selector(clearShelf(_:)), keyEquivalent: "")
    private let shakeItem = NSMenuItem(title: "シェイクで開く", action: #selector(toggleShake), keyEquivalent: "")
    private var sensitivityItems: [NSMenuItem] = []
    private let loginItem = NSMenuItem(title: "ログイン時に開く", action: #selector(toggleOpenAtLogin), keyEquivalent: "")
    private var shortcutRecorder: HotKeyRecorder?
    private var settings: SettingsWindow?

    init(preferences: Preferences, shelfHotKey: GlobalHotKey, shelf: ShelfController) {
        self.preferences = preferences
        self.shelfHotKey = shelfHotKey
        self.shelf = shelf
        finderShortcut = FinderShortcut(preferences: preferences)
        super.init()

        statusItem.button?.imagePosition = .imageLeading
        finderShortcut.refresh()
        statusItem.menu = makeMenu()
        update()
    }

    /// Shows the number of items on the shelf. Call after it changes.
    func update() {
        let count = shelf.shelf.items.count
        let isEmpty = count == 0
        statusItem.button?.image = NSImage(resource: isEmpty ? .statusCatSleeping : .statusCatAwake)
        statusItem.button?.title = isEmpty ? "" : "\(count)"
        statusItem.button?.setAccessibilityLabel(isEmpty ? "Okineko" : "Okineko（\(count) 項目）")
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        func add(_ item: NSMenuItem, symbol: String, to parent: NSMenu) {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
            #endif
            item.target = self
            parent.addItem(item)
        }

        add(toggleItem, symbol: "tray", to: menu)
        add(clearItem, symbol: "xmark.circle", to: menu)
        menu.addItem(.separator())

        let shortcuts = NSMenu()
        let shortcutItem = NSMenuItem(title: "表示のショートカット…", action: #selector(changeShortcut), keyEquivalent: "")
        add(shortcutItem, symbol: "keyboard", to: shortcuts)
        let finderItem = NSMenuItem(title: "Finder から追加するショートカット…",
                                    action: #selector(changeFinderShortcut), keyEquivalent: "")
        add(finderItem, symbol: "folder.badge.plus", to: shortcuts)
        add(loginItem, symbol: "power", to: shortcuts)
        shortcuts.addItem(.separator())
        add(shakeItem, symbol: "cursorarrow.motionlines", to: shortcuts)
        shortcuts.addItem(.sectionHeader(title: "シェイクの感度"))
        for sensitivity in ShakeSensitivity.allCases {
            let item = NSMenuItem(title: sensitivity.title, action: #selector(selectSensitivity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = sensitivity.rawValue
            shortcuts.addItem(item)
            sensitivityItems.append(item)
        }
        let triggers = NSMenuItem(title: "呼び出しと起動", action: nil, keyEquivalent: "")
        triggers.submenu = shortcuts
        add(triggers, symbol: "cursorarrow.motionlines", to: menu)
        let settingsItem = NSMenuItem(title: "設定…", action: #selector(showSettings), keyEquivalent: ",")
        add(settingsItem, symbol: "gearshape", to: menu)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Okineko を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(quit, symbol: "power", to: menu)
        quit.target = NSApp
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        toggleItem.title = shelf.isVisible ? "シェルフを隠す" : "シェルフを表示"
        toggleItem.image = NSImage(systemSymbolName: shelf.isVisible ? "minus.circle" : "tray", accessibilityDescription: nil)
        let count = shelf.shelf.items.count
        clearItem.badge = count == 0 ? nil : NSMenuItemBadge(string: "\(count)件")
        // Shown only; the global shortcut is what toggles the shelf. Only a registered one is shown.
        let hotKey = shelfHotKey.hotKey
        toggleItem.keyEquivalent = hotKey?.keyEquivalent ?? ""
        toggleItem.keyEquivalentModifierMask = hotKey?.modifiers ?? []
        shakeItem.state = preferences.isShakeEnabled ? .on : .off
        let current = preferences.shakeSensitivity.rawValue
        for item in sensitivityItems {
            item.state = (item.representedObject as? String) == current ? .on : .off
        }
        // The system owns this setting (the user can also change it in System Settings), so it is not stored in Preferences.
        loginItem.state = switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .mixed
        default: .off
        }
    }

    @objc private func toggleShelf(_ sender: NSMenuItem) {
        shelf.toggle(near: NSEvent.mouseLocation)
    }

    @objc private func clearShelf(_ sender: NSMenuItem) {
        shelf.clear()
    }

    @objc private func showSettings() {
        if settings == nil {
            let window = SettingsWindow(preferences: preferences, shelf: shelf, registeredShortcut: { [shelfHotKey] in
                shelfHotKey.hotKey
            })
            window.changeShortcut = { [unowned self] in changeShortcut() }
            window.finderShortcutState = { [finderShortcut] in finderShortcut.state }
            window.changeFinderShortcut = { [unowned self] in changeFinderShortcut() }
            window.toggleShake = { [unowned self] in toggleShake() }
            window.toggleLogin = { [unowned self] in toggleOpenAtLogin() }
            settings = window
        }
        finderShortcut.refresh()
        settings?.refreshGeneral()
        settings?.showWindow(nil)
    }

    func offerFinderSetup() {
        if preferences.takeFinderSetupOffer() { changeFinderShortcut() }
    }

    @objc private func changeShortcut() { record(.display) }
    @objc private func changeFinderShortcut() { record(.finder) }

    private enum Shortcut { case display, finder }

    private func record(_ shortcut: Shortcut) {
        if let shortcutRecorder {
            shortcutRecorder.show()
            return
        }
        finderShortcut.refresh()
        let recorder: HotKeyRecorder
        switch shortcut {
        case .display:
            recorder = HotKeyRecorder(title: "シェルフを表示するショートカット", hotKey: preferences.shelfHotKey)
        case .finder:
            let title = "Finder から追加するショートカット"
            if case .installed(let key) = finderShortcut.state {
                recorder = HotKeyRecorder(title: title, hotKey: key,
                    message: "英字か数字に ⌃・⌥・⌘ のどれかを組み合わせます。⇧ も使えます。")
            } else {
                recorder = HotKeyRecorder(title: title, hotKey: FinderShortcut.initialKey,
                    message: "Finder の選択をシェルフにまとめて追加できます。\nキーを選び、初回だけサービスを保存します。\n後から「設定」→「一般」でも設定できます。",
                    setup: true)
            }
        }
        // Both combinations must reach the recorder, even if they conflict.
        shelfHotKey.register(nil)
        recorder.onCommit = { [unowned self] key in
            switch shortcut {
            case .display:
                if case .installed(let finder) = finderShortcut.state {
                    try FinderShortcut.validate(finder: finder, display: key)
                }
                guard shelfHotKey.register(key) else { throw FinderShortcut.SetupError.unavailable }
                preferences.shelfHotKey = key
            case .finder:
                try finderShortcut.save(key)
            }
        }
        recorder.onClose = { [unowned self] in
            shelfHotKey.register(preferences.shelfHotKey)
            shortcutRecorder = nil
            settings?.refreshGeneral()
        }
        shortcutRecorder = recorder
        recorder.show()
    }

    @objc private func toggleShake() {
        preferences.isShakeEnabled.toggle()
        onShakeChanged?(preferences.isShakeEnabled)
        settings?.refreshGeneral()
    }

    @objc private func selectSensitivity(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let sensitivity = ShakeSensitivity(rawValue: raw) else { return }
        preferences.shakeSensitivity = sensitivity
        settings?.refreshGeneral()
    }

    @objc private func toggleOpenAtLogin() {
        defer { settings?.refreshGeneral() }
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: break
            default: try service.register()
            }
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
            return
        }
        // Registered but turned off in System Settings: only the user can allow it there.
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}

extension StatusItemController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(clearShelf(_:)) {
            return !shelf.shelf.items.isEmpty
        }
        if menuItem.action == #selector(selectSensitivity(_:)) {
            return preferences.isShakeEnabled
        }
        return true
    }
}
