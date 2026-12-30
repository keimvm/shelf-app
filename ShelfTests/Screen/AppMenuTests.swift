import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// The cat in the menu bar, its menu (F1), and what is changed from there.
@MainActor
final class AppMenuTests: AppFixture {
    /// The item as the open menu shows it.
    private func item(_ title: String) throws -> NSMenuItem {
        let menu = session.menu.menu
        menu.delegate?.menuNeedsUpdate?(menu)
        let menus = [menu] + menu.items.compactMap(\.submenu)
        menus.forEach { $0.update() }
        return try #require(menus.flatMap(\.items).first { $0.title == title }, "Missing item \(title)")
    }

    private func choose(_ title: String) throws {
        let item = try item(title)
        try #require(item.isEnabled && !item.isHidden)
        item.menu?.performActionForItem(at: try #require(item.menu?.index(of: item)))
    }

    private var button: NSStatusBarButton { session.menu.statusItem.button! }

    @Test func everythingInTheMenuDoesSomething() throws {
        let menu = try #require(try item("Okineko を終了").menu)
        #expect(menu.items.map(\.title) == [
            "シェルフを表示", "シェルフを空にする", "外した項目を元に戻す", "", "呼び出しと起動", "設定…", "",
            "アップデートを確認…", "毎日アップデートを確認", "", "Okineko について", "使い方", "不具合を報告…", "", "Okineko を終了",
        ])
        let triggers = menu.items.compactMap(\.submenu).flatMap(\.items)
        #expect(triggers.map(\.title) == ["表示のショートカット…", "ログイン時に開く", "", "シェイクで開く", "シェイクの感度"]
            + ShakeSensitivity.allCases.map(\.title))
        for item in menu.items + triggers where !item.isSeparatorItem && !item.isSectionHeader && !item.hasSubmenu {
            #expect(item.action.map { NSApp.target(forAction: $0, to: item.target, from: item) != nil } == true, "\(item.title)")
        }
    }

    @Test func theMenuShowsAndHidesTheShelfBesideItsShortcut() throws {
        let show = try item("シェルフを表示")
        #expect(show.keyEquivalent == HotKey.shelfDefault.keyEquivalent && show.keyEquivalentModifierMask == [.control, .option, .command])
        try choose("シェルフを表示")
        #expect(controller.isVisible)
        // Only a shortcut that works is shown.
        session.shelfHotKey.register(nil)
        #expect(try item("シェルフを隠す").keyEquivalent.isEmpty)
        try choose("シェルフを隠す")
        #expect(!controller.isVisible)
    }

    /// What is hidden is not forgotten. The items of the workspaces stay there and are not counted.
    @Test func theCatInTheMenuBarCountsWhatIsAtHandAndTheMenuEmptiesIt() throws {
        #expect(button.title.isEmpty && button.accessibilityLabel() == "Okineko")
        let asleep = button.image?.tiffRepresentation
        #expect(try !item("シェルフを空にする").isEnabled && item("外した項目を元に戻す").isHidden)
        for name in ["a.txt", "b.txt"] { shelf.append([.file(FileReference(url: try files.makeFile(name)))]) }
        #expect(button.title == "2" && button.accessibilityLabel() == "Okineko（2 項目）" && button.image?.tiffRepresentation != asleep)
        #expect(try item("シェルフを空にする").badge?.stringValue == "2件")
        try choose("シェルフを空にする")
        #expect(shelf.items.isEmpty && button.title.isEmpty && button.image?.tiffRepresentation == asleep)
        // It outlasts the button on the shelf, which was not even in view here.
        time.advance(by: 29)
        #expect(try item("外した項目を元に戻す").badge?.stringValue == "2件")
        try choose("外した項目を元に戻す")
        #expect(shelf.items.count == 2 && button.title == "2")

        controller.show(near: point)
        let cat = try #require(controller.register())
        #expect(cat.shelf.items.count == 2 && button.title.isEmpty)
        #expect(try !item("手元を空にする").isEnabled && item("手元から外した項目を元に戻す").isHidden)
    }

    /// The settings can be open beside the menu.
    @Test func theOpenSettingsFollowTheMenu() throws {
        session.menu.showSettings()
        let root = try #require(session.menu.settings?.window?.contentView)
        func sensitivity() throws -> NSSegmentedControl {
            try #require(root.descendants(of: NSSegmentedControl.self).first { $0.accessibilityLabel() == "シェイクの感度" })
        }
        #expect(try !sensitivity().isEnabled)
        try choose("シェイクで開く")
        let shake = root.descendants(of: NSSwitch.self).first { $0.accessibilityLabel() == "シェイクで開く" }
        #expect(try shake?.state == .on && sensitivity().isEnabled)
        try choose(ShakeSensitivity.highest.title)
        #expect(try sensitivity().label(forSegment: sensitivity().selectedSegment) == ShakeSensitivity.highest.title)
    }

    @Test func theShakeIsTurnedOnAndItsSensitivityChosenFromTheMenu() throws {
        #expect(session.dragMonitor.monitors.isEmpty)
        #expect(try item("シェイクで開く").state == .off && !item(ShakeSensitivity.highest.title).isEnabled)
        try choose("シェイクで開く")
        #expect(preferences.isShakeEnabled && !session.dragMonitor.monitors.isEmpty)
        #expect(try item("シェイクで開く").state == .on && item(ShakeSensitivity.standard.title).state == .on)

        // Three turns are enough at the highest sensitivity only.
        func shakeBriefly() {
            session.dragMonitor.handle(.down, at: point, time: 0, inThisApp: false)
            clipboard.board.clearContents()
            for (step, x) in [20, 40, 60, 40, 20, 0, 20, 40, 20].enumerated() {
                let place = CGPoint(x: point.x + CGFloat(x), y: point.y)
                session.dragMonitor.handle(.dragged, at: place, time: Double(step) * 0.02, inThisApp: false)
            }
        }
        shakeBriefly()
        #expect(!controller.isVisible)
        try choose(ShakeSensitivity.highest.title)
        #expect(try item(ShakeSensitivity.highest.title).state == .on && item(ShakeSensitivity.standard.title).state == .off)
        shakeBriefly()
        #expect(controller.isVisible)

        try choose("シェイクで開く")
        #expect(!preferences.isShakeEnabled && session.dragMonitor.monitors.isEmpty)
    }

    @Test func bothShortcutsRestWhileOneIsRecordedAndCannotBeTheSame() throws {
        func window(_ title: String) -> NSWindow? { NSApp.windows.first { $0.title == title && $0.isVisible } }
        func press(_ name: String, in window: NSWindow?) throws {
            try #require(window?.contentView?.button(name), "Missing button \(name)").performClick(nil)
        }
        func record(_ hotKey: HotKey) throws {
            try ShelfTests.press(Int(hotKey.keyCode), characters: "", hotKey.modifiers)
        }
        session.menu.showSettings()
        let settings = session.menu.settings?.window
        let (display, keyboard) = ("シェルフを表示するショートカット", "キーボード操作のショートカット")

        try press(keyboard, in: settings)
        #expect(window(keyboard) != nil && window(display) == nil)
        #expect(shortcuts.taken.isEmpty)
        try record(.shelfDefault)
        try press("OK", in: window(keyboard))
        #expect(window(keyboard) != nil && preferences.keyboardHotKey == nil)
        #expect(window(keyboard)?.contentView?.texts.contains { $0.contains("は使えません") } == true)

        let chosen = HotKey(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option, .command])
        try record(chosen)
        try press("OK", in: window(keyboard))
        #expect(window(keyboard) == nil && preferences.keyboardHotKey == chosen)
        #expect(shortcuts.taken == [.shelfDefault, chosen])

        // The recorder of the other shortcut takes over, and closing it brings both back.
        try press(keyboard, in: settings)
        try press("表示のショートカット", in: settings)
        #expect(window(keyboard) == nil && window(display) != nil)
        #expect(shortcuts.taken.isEmpty)
        try record(chosen)
        try press("OK", in: window(display))
        #expect(preferences.shelfHotKey == .shelfDefault)
        try press("キャンセル", in: window(display))
        #expect(window(display) == nil && shortcuts.taken == [.shelfDefault, chosen])

        try press(keyboard, in: settings)
        try press("なしにする", in: window(keyboard))
        #expect(preferences.keyboardHotKey == nil && shortcuts.taken == [.shelfDefault])
    }

    /// This reaches the settings when the menu bar has no room for the cat (F19).
    @Test func openingTheRunningAppAgainShowsTheSettings() throws {
        let delegate = AppDelegate { _, _ in nil }
        // The app that finds another one running quits before it has a menu bar item.
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        #expect(session.menu.settings == nil)
        delegate.session = session
        for hasVisibleWindows in [false, true] {
            #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: hasVisibleWindows))
            let window = try #require(session.menu.settings?.window)
            #expect(window.isVisible && window.isKeyWindow)
            window.close()
        }
    }

    @Test func theMenuShowsTheVersionAndTheLicensesAndOpensThePages() throws {
        var opened: [String] = []
        session.menu.openPage = { opened.append($0.absoluteString) }
        try choose("Okineko について")
        let window = try #require(session.menu.settings?.window)
        #expect(window.isKeyWindow)
        let root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        let info = try #require(Bundle.main.infoDictionary)
        let version = try "\(#require(info["CFBundleShortVersionString"]))（ビルド \(#require(info["CFBundleVersion"]))）"
        #expect(root.texts.contains(version))
        let licenses = root.descendants(of: NSTextView.self)
        #expect(licenses.map { $0.string.components(separatedBy: "\n").first { $0.hasPrefix("Copyright") } }
            == ["Copyright (c) 2026 keimvm", "Copyright (c) 2006-2013 Andy Matuschak."])
        for case let view? in licenses.map(\.enclosingScrollView) + [root.descendants.last { $0 is SettingsButton }] {
            #expect(root.bounds.contains(view.convert(view.bounds, to: root)))
        }

        try choose("設定…")
        #expect(window.isVisible && !root.descendants.contains { $0 is NSTextView })
        #expect(root.descendants.contains { $0.accessibilityLabel() == "表示モード" })
        #expect(opened.isEmpty)
        try choose("使い方")
        try choose("不具合を報告…")
        #expect(opened == ["https://github.com/keimvm/shelf-app#readme",
                           "https://github.com/keimvm/shelf-app/issues/new?template=bug_report.yml"])
    }
}
