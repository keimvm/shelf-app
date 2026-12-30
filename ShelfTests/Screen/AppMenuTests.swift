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

    @Test func anEmptyShelfShowsFiveMenuItems() throws {
        let menu = try #require(try item("Okineko を終了").menu)
        let visible = menu.items.filter { !$0.isHidden }
        #expect(visible.map(\.title) == [
            "シェルフを表示", "", "設定…", "アップデートを確認…", "ヘルプ", "", "Okineko を終了",
        ])
        #expect(try item("設定…").keyEquivalent == ",")
        #expect(try item("Okineko を終了").keyEquivalent == "q")
        #expect(try item("アップデートを確認…").target === session.updater.controller)
        let help = try #require(try item("ヘルプ").submenu)
        #expect(help.items.map(\.title) == ["使い方", "不具合を報告…", "", "Okineko について"])
        for item in menu.items + help.items where !item.isSeparatorItem && !item.hasSubmenu {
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

    /// What is hidden is not forgotten.
    @Test func theCatInTheMenuBarCountsWhatIsAtHandAndTheMenuEmptiesIt() throws {
        #expect(button.title.isEmpty && button.accessibilityLabel() == "Okineko")
        let asleep = button.image?.tiffRepresentation
        #expect(try item("シェルフを空にする").isHidden && item("外した項目を元に戻す").isHidden)
        for name in ["a.txt", "b.txt"] { shelf.append([.file(FileReference(url: try files.makeFile(name)))]) }
        #expect(button.title == "2" && button.accessibilityLabel() == "Okineko（2 項目）" && button.image?.tiffRepresentation != asleep)
        #expect(try item("シェルフを空にする").badge?.stringValue == "2件")
        try choose("シェルフを空にする")
        #expect(shelf.items.isEmpty && button.title.isEmpty && button.image?.tiffRepresentation == asleep)
        #expect(try item("シェルフを空にする").isHidden)
        // It outlasts the button on the shelf, which was not even in view here.
        time.advance(by: 29)
        #expect(try item("外した項目を元に戻す").badge?.stringValue == "2件")
        try choose("外した項目を元に戻す")
        #expect(shelf.items.count == 2 && button.title == "2")
        #expect(try item("外した項目を元に戻す").isHidden)
    }

    @Test func theMenuOnlyClearsAndRestoresItemsAtHandBesideAWorkspace() throws {
        let kept = ShelfItem.file(FileReference(url: try files.makeFile("kept.txt")))
        shelf.append([kept])
        #expect(button.title == "1")
        controller.show(near: point)
        let cat = try #require(controller.register())
        #expect(cat.shelf.items.map(\.id) == [kept.id] && button.title.isEmpty)
        #expect(try item("手元を空にする").isHidden && item("外した項目を手元に戻す").isHidden)
        let hand = controller.hand.shelf
        let first = ShelfItem.file(FileReference(url: try files.makeFile("first.txt")))
        let later = ShelfItem.file(FileReference(url: try files.makeFile("later.txt")))
        hand.append([first])
        try choose("手元を空にする")
        #expect(hand.items.isEmpty && cat.shelf.items.map(\.id) == [kept.id])
        hand.append([later])
        #expect(try !item("手元を空にする").isHidden)
        #expect(try item("外した項目を手元に戻す").badge?.stringValue == "1件")
        try choose("外した項目を手元に戻す")
        #expect(hand.items.map(\.id) == [first.id, later.id] && cat.shelf.items.map(\.id) == [kept.id])
        try choose("手元を空にする")
        #expect(try item("外した項目を手元に戻す").badge?.stringValue == "2件")
        time.advance(by: 30)
        #expect(try item("外した項目を手元に戻す").isHidden)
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
        let keyboardButton = "キーボード操作の開始と終了"

        try press(keyboardButton, in: settings)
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
        try press(keyboardButton, in: settings)
        try press("シェルフの呼び出し", in: settings)
        #expect(window(keyboard) == nil && window(display) != nil)
        #expect(shortcuts.taken.isEmpty)
        try record(chosen)
        try press("OK", in: window(display))
        #expect(preferences.shelfHotKey == .shelfDefault)
        try press("キャンセル", in: window(display))
        #expect(window(display) == nil && shortcuts.taken == [.shelfDefault, chosen])

        try press(keyboardButton, in: settings)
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
