import AppKit
import ServiceManagement
import Sparkle

extension CatDesign {
    func menuBarImage(asleep: Bool) -> NSImage {
        switch self {
        case .classic: NSImage(resource: asleep ? .statusCatSleeping : .statusCatAwake)
        case .round: NSImage(resource: asleep ? .statusRoundCatSleeping : .statusRoundCatAwake)
        }
    }
}

/// Menu bar item (F1). Its icon shows whether anything is at hand and how many items, so hidden
/// items are not forgotten. The menu shows or hides the shelf, empties it, and holds the settings and the way to help.
/// What the workspaces keep is not counted, as it is meant to stay (F33).
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    /// Called with the new value when shaking is turned on or off.
    var onShakeChanged: ((Bool) -> Void)?
    var openPage: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private(set) lazy var menu = makeMenu()

    private let updater: AppUpdater
    private let preferences: Preferences
    private let shelfHotKey: GlobalHotKey
    private let keyboardHotKey: GlobalHotKey
    private let shelf: ShelfController
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let toggleItem = NSMenuItem(title: "", action: #selector(toggleShelf(_:)), keyEquivalent: "")
    private let clearItem = NSMenuItem(title: "シェルフを空にする", action: #selector(clearShelf(_:)), keyEquivalent: "")
    private let undoItem = NSMenuItem(title: "外した項目を元に戻す", action: #selector(undoRemoval(_:)), keyEquivalent: "")
    private let shakeItem = NSMenuItem(title: "シェイクで開く", action: #selector(toggleShake), keyEquivalent: "")
    private var sensitivityItems: [NSMenuItem] = []
    private let loginItem = NSMenuItem(title: "ログイン時に開く", action: #selector(toggleOpenAtLogin), keyEquivalent: "")
    private let checkItem = NSMenuItem(
        title: "アップデートを確認…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
    private let automaticItem = NSMenuItem(title: "毎日アップデートを確認", action: #selector(toggleAutomaticChecks), keyEquivalent: "")
    private var shortcutRecorder: HotKeyRecorder?
    private(set) var settings: SettingsWindow?

    init(preferences: Preferences, shelfHotKey: GlobalHotKey, keyboardHotKey: GlobalHotKey, shelf: ShelfController,
         updater: AppUpdater) {
        self.updater = updater
        self.preferences = preferences
        self.shelfHotKey = shelfHotKey
        self.keyboardHotKey = keyboardHotKey
        self.shelf = shelf
        super.init()

        statusItem.button?.imagePosition = .imageLeading
        statusItem.menu = menu
        updater.onChange = { [weak self] in self?.update() }
        update()
    }

    /// Shows the chosen cat and the number of items at hand.
    func update() {
        let count = shelf.hand.shelf.items.count
        let isEmpty = count == 0
        statusItem.button?.image = preferences.menuBarCatDesign.menuBarImage(asleep: isEmpty)
        let version = updater.availableVersion
        let title = isEmpty ? "" : "\(count)"
        let label = isEmpty ? "Okineko" : "Okineko（\(count) 項目）"
        statusItem.button?.title = title + (version == nil ? "" : "↑")
        statusItem.button?.setAccessibilityLabel(label + (version == nil ? "" : "、アップデートあり"))
        checkItem.badge = version.map { NSMenuItemBadge(string: $0) }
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
        add(undoItem, symbol: "arrow.uturn.backward", to: menu)
        menu.addItem(.separator())

        let shortcuts = NSMenu()
        let shortcutItem = NSMenuItem(title: "表示のショートカット…", action: #selector(changeShortcut), keyEquivalent: "")
        add(shortcutItem, symbol: "keyboard", to: shortcuts)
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

        add(checkItem, symbol: "arrow.down.circle", to: menu)
        checkItem.target = updater.controller
        add(automaticItem, symbol: "calendar", to: menu)
        menu.addItem(.separator())

        let about = NSMenuItem(title: "Okineko について", action: #selector(showAbout), keyEquivalent: "")
        add(about, symbol: "info.circle", to: menu)
        // Nothing about the app or the Mac is added to the addresses (F38).
        for (title, symbol, page) in [
            ("使い方", "book", "#readme"),
            ("不具合を報告…", "exclamationmark.bubble", "/issues/new?template=bug_report.yml"),
        ] {
            let item = NSMenuItem(title: title, action: #selector(showPage(_:)), keyEquivalent: "")
            item.representedObject = URL(string: "https://github.com/keimvm/shelf-app" + page)
            add(item, symbol: symbol, to: menu)
        }
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Okineko を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(quit, symbol: "power", to: menu)
        quit.target = NSApp
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        toggleItem.title = shelf.isVisible ? "シェルフを隠す" : "シェルフを表示"
        toggleItem.image = NSImage(systemSymbolName: shelf.isVisible ? "minus.circle" : "tray", accessibilityDescription: nil)
        // With workspaces it has to be clear that they are not meant.
        let hasWorkspaces = shelf.cats.count > 1
        clearItem.title = hasWorkspaces ? "手元を空にする" : "シェルフを空にする"
        undoItem.title = hasWorkspaces ? "手元から外した項目を元に戻す" : "外した項目を元に戻す"
        let count = shelf.hand.shelf.items.count
        clearItem.badge = count == 0 ? nil : NSMenuItemBadge(string: "\(count)件")
        undoItem.isHidden = shelf.hand.undoCount == 0
        undoItem.badge = NSMenuItemBadge(string: "\(shelf.hand.undoCount)件")
        // Shown only; the global shortcut is what toggles the shelf. Only a registered one is shown.
        let hotKey = shelfHotKey.hotKey
        toggleItem.keyEquivalent = hotKey?.keyEquivalent ?? ""
        toggleItem.keyEquivalentModifierMask = hotKey?.modifiers ?? []
        shakeItem.state = preferences.isShakeEnabled ? .on : .off
        automaticItem.state = updater.checksAutomatically ? .on : .off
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
        shelf.hand.clear()
    }

    @objc private func undoRemoval(_ sender: NSMenuItem) {
        shelf.hand.undoRemoval()
    }

    @objc func showSettings() {
        let settings = settingsWindow()
        if settings.page == .about { settings.navigate(to: .general) }
        settings.showWindow(nil)
    }

    @objc private func showAbout() {
        let settings = settingsWindow()
        settings.navigate(to: .about)
        settings.showWindow(nil)
    }

    private func settingsWindow() -> SettingsWindow {
        if let settings { return settings }
        let window = SettingsWindow(
            preferences: preferences, shelf: shelf,
            registeredShortcut: { [shelfHotKey] in shelfHotKey.hotKey },
            registeredKeyboardShortcut: { [keyboardHotKey] in keyboardHotKey.hotKey })
        window.changeShortcut = { [unowned self] in changeShortcut() }
        window.changeKeyboardShortcut = { [unowned self] in changeKeyboardShortcut() }
        window.toggleShake = { [unowned self] in toggleShake() }
        window.toggleLogin = { [unowned self] in toggleOpenAtLogin() }
        window.onMenuBarDesignChanged = { [weak self] in self?.update() }
        settings = window
        return window
    }

    @objc private func showPage(_ sender: NSMenuItem) {
        guard let page = sender.representedObject as? URL else { return }
        openPage(page)
    }

    @objc private func changeShortcut() {
        record("シェルフを表示するショートカット", for: shelfHotKey, saved: \.shelfHotKey, other: \.keyboardHotKey)
    }

    private func changeKeyboardShortcut() {
        record("キーボード操作のショートカット", for: keyboardHotKey, saved: \.keyboardHotKey, other: \.shelfHotKey)
    }

    private func record(_ title: String, for globalHotKey: GlobalHotKey,
                        saved: ReferenceWritableKeyPath<Preferences, HotKey?>, other: KeyPath<Preferences, HotKey?>) {
        if let shortcutRecorder, shortcutRecorder.title == title { return shortcutRecorder.show() }
        shortcutRecorder?.close()
        // Released while recording so that pressing a combination of the app reaches the recorder.
        shelfHotKey.register(nil)
        keyboardHotKey.register(nil)
        let recorder = HotKeyRecorder(title: title, hotKey: preferences[keyPath: saved])
        recorder.onCommit = { [unowned self] hotKey in
            guard hotKey == nil || hotKey != preferences[keyPath: other], globalHotKey.register(hotKey) else { return false }
            preferences[keyPath: saved] = hotKey
            return true
        }
        recorder.onClose = { [unowned self] in
            shelfHotKey.register(preferences.shelfHotKey)
            keyboardHotKey.register(preferences.keyboardHotKey)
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

    @objc private func toggleAutomaticChecks() {
        updater.checksAutomatically.toggle()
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
            settings?.yieldToSystemSettings()
        }
    }
}

extension StatusItemController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(clearShelf(_:)) {
            return !shelf.hand.shelf.items.isEmpty
        }
        if menuItem.action == #selector(selectSensitivity(_:)) {
            return preferences.isShakeEnabled
        }
        return true
    }
}
