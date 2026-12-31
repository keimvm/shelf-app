import AppKit
import Sparkle

extension CatDesign {
    func menuBarImage(asleep: Bool) -> NSImage {
        switch self {
        case .classic: NSImage(resource: asleep ? .statusCatSleeping : .statusCatAwake)
        case .wool: NSImage(resource: asleep ? .statusWoolCatSleeping : .statusWoolCatAwake)
        case .crayon: NSImage(resource: asleep ? .statusCrayonCatSleeping : .statusCrayonCatAwake)
        case .matte: NSImage(resource: asleep ? .statusMatteCatSleeping : .statusMatteCatAwake)
        }
    }
}

/// The menu bar cat (F1) counts only items at hand. The same scope applies to Clear and Undo (F33).
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    var openPage: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private(set) lazy var menu = makeMenu()

    private let updater: AppUpdater
    private let shelfHotKey: GlobalHotKey
    private let shelf: ShelfController
    private let makeSettings: () -> SettingsWindow
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let toggleItem = NSMenuItem(title: "", action: #selector(toggleShelf(_:)), keyEquivalent: "")
    private let clearItem = NSMenuItem(title: "シェルフを空にする", action: #selector(clearShelf(_:)), keyEquivalent: "")
    private let undoItem = NSMenuItem(title: "外した項目を元に戻す", action: #selector(undoRemoval(_:)), keyEquivalent: "")
    private let checkItem = NSMenuItem(
        title: "アップデートを確認…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
    private(set) var settings: SettingsWindow?

    init(shelf: ShelfController, shelfHotKey: GlobalHotKey, updater: AppUpdater, makeSettings: @escaping () -> SettingsWindow) {
        self.updater = updater
        self.shelfHotKey = shelfHotKey
        self.shelf = shelf
        self.makeSettings = makeSettings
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
        statusItem.button?.image = shelf.catDesign.menuBarImage(asleep: isEmpty)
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

        func add(_ item: NSMenuItem, symbol: String, target: AnyObject? = nil) {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
            #endif
            item.target = target ?? self
            menu.addItem(item)
        }

        add(toggleItem, symbol: "tray")
        add(clearItem, symbol: "xmark.circle")
        add(undoItem, symbol: "arrow.uturn.backward")
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "設定…", action: #selector(showSettings), keyEquivalent: ",")
        add(settingsItem, symbol: "gearshape")
        add(checkItem, symbol: "arrow.down.circle", target: updater.controller)
        let help = NSMenuItem(title: "ヘルプ", action: nil, keyEquivalent: "")
        help.submenu = makeHelpMenu()
        add(help, symbol: "questionmark.circle")
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Okineko を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(quit, symbol: "power", target: NSApp)
        return menu
    }

    private func makeHelpMenu() -> NSMenu {
        let menu = NSMenu(title: "ヘルプ")
        // Nothing about the app or the Mac is added to the addresses (F38).
        for (title, page) in [
            ("使い方", "#readme"),
            ("不具合を報告…", "/issues/new?template=bug_report.yml"),
        ] {
            let item = menu.addItem(withTitle: title, action: #selector(showPage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = URL(string: "https://github.com/keimvm/shelf-app" + page)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Okineko について", action: #selector(showAbout), keyEquivalent: "").target = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        toggleItem.title = shelf.isVisible ? "シェルフを隠す" : "シェルフを表示"
        toggleItem.image = NSImage(systemSymbolName: shelf.isVisible ? "minus.circle" : "tray", accessibilityDescription: nil)
        // With workspaces it has to be clear that they are not meant.
        let hasWorkspaces = shelf.cats.count > 1
        clearItem.title = hasWorkspaces ? "手元を空にする" : "シェルフを空にする"
        undoItem.title = hasWorkspaces ? "外した項目を手元に戻す" : "外した項目を元に戻す"
        for (item, count) in [(clearItem, shelf.hand.shelf.items.count), (undoItem, shelf.hand.undoCount)] {
            item.isHidden = count == 0
            item.badge = count == 0 ? nil : NSMenuItemBadge(string: "\(count)件")
        }
        // Shown only; the global shortcut is what toggles the shelf. Only a registered one is shown.
        let hotKey = shelfHotKey.hotKey
        toggleItem.keyEquivalent = hotKey?.keyEquivalent ?? ""
        toggleItem.keyEquivalentModifierMask = hotKey?.modifiers ?? []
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
        let window = makeSettings()
        settings = window
        return window
    }

    @objc private func showPage(_ sender: NSMenuItem) {
        guard let page = sender.representedObject as? URL else { return }
        openPage(page)
    }
}
