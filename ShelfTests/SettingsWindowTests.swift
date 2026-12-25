import AppKit
import Testing
@testable import Shelf

@MainActor
final class SettingsWindowTests {
    private let files = TestFiles()
    private let defaults = TestDefaults()
    private let shelf: ShelfController
    private let settings: SettingsWindow

    init() {
        shelf = ShelfController(testing: files.storage)
        settings = SettingsWindow(preferences: Preferences(defaults: defaults.defaults), shelf: shelf, registeredShortcut: { nil },
                                  registeredKeyboardShortcut: { nil })
    }

    isolated deinit {
        settings.close()
        shelf.hide()
    }

    private var views: [NSView] {
        settings.window?.contentView?.descendants ?? []
    }

    private func press(_ name: String) throws {
        let button = try #require(views.compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == name || $0.title == name
        }, "Missing button \(name)")
        try #require(button.isEnabled)
        button.performClick(nil)
    }

    private func toggle(_ name: String) throws {
        let control = try #require(views.compactMap { $0 as? NSSwitch }.first { $0.accessibilityLabel() == name })
        control.state = control.state == .on ? .off : .on
        #expect(control.sendAction(control.action, to: control.target))
    }

    private func choose(_ label: String, _ value: String) throws {
        let control = try #require(views.compactMap { $0 as? NSSegmentedControl }.first { $0.accessibilityLabel() == label })
        let index = try #require((0..<control.segmentCount).first { control.label(forSegment: $0) == value })
        control.selectedSegment = index
        #expect(control.sendAction(control.action, to: control.target))
    }

    @Test func shelfSizesApplyBeforeShowingAndResetWithoutChangingTheSelection() throws {
        let saved = Preferences(defaults: defaults.defaults)
        #expect(saved.shelfLayout.size == NSSize(width: 636, height: 252))
        try press("シェルフ")
        try choose("シェルフの幅", "2枚")
        try choose("カードのサイズ", "小")
        #expect(!shelf.isVisible)
        #expect(saved.shelfLayout == ShelfLayout(columns: 2, cardSize: .small))
        let file = try files.storage.write(Data("本文".utf8), named: "ノート.txt")
        shelf.current.shelf.append([.generated(file, .text)])
        shelf.unfold(near: .zero)
        let view = try #require(shelf.viewController)
        let panel = try #require(view.view.window)
        #expect(panel.frame.size == NSSize(width: 284, height: 226))
        try choose("カードのサイズ", "極小")
        #expect(saved.shelfLayout == ShelfLayout(columns: 2, cardSize: .tiny))
        #expect(defaults.defaults.string(forKey: "cardSize") == "tiny")
        #expect(panel.frame.size == NSSize(width: 252, height: 210))
        #expect(try view.cell(0).view.bounds.size == NSSize(width: 108, height: 134))
        try view.cell(0).onSelect?(file.id, false)
        try view.press("本文を確認")
        #expect(panel.isKeyWindow)
        settings.showWindow(nil)
        try #require(settings.window?.isKeyWindow == true)
        try choose("カードのサイズ", "大")
        #expect(try view.cell(0).view.bounds.size == NSSize(width: 188, height: 216))
        #expect(panel.frame.width == 412)
        try choose("シェルフの幅", "6枚")
        #expect(saved.shelfLayout == ShelfLayout(columns: 6, cardSize: .large))
        #expect(try #require(panel.screen).visibleFrame.contains(panel.frame))
        try press("標準に戻す")
        #expect(saved.shelfLayout == ShelfLayout())
        #expect(panel.frame.width == 636)
        #expect(try view.cell(0).view.bounds.size == NSSize(width: 148, height: 176))
        #expect(view.selectedIDs == [file.id])
        #expect(view.textPreview?.string == "本文")
        #expect(!panel.isKeyWindow)
        #expect(settings.window?.isKeyWindow == true)
    }

    @Test func invalidSizeSettingsFallBackIndividually() {
        let stored = defaults.defaults
        let preferences = Preferences(defaults: stored)
        stored.set("small", forKey: "cardSize")
        for invalid in [0, 1, 7, 2.5, true, "3"] as [Any] {
            stored.set(invalid, forKey: "shelfColumns")
            #expect(preferences.shelfLayout == ShelfLayout(columns: 4, cardSize: .small))
        }
        stored.set(3, forKey: "shelfColumns")
        stored.set("unknown", forKey: "cardSize")
        #expect(preferences.shelfLayout == ShelfLayout(columns: 3, cardSize: .standard))
    }

    @Test func settingsShowTheAppName() {
        #expect(settings.window?.title == "Okineko 設定")
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains("Okineko"))
    }

    @Test func displayShortcutButtonOpensTheRecorderWithoutChangingTheKey() throws {
        var requests = 0
        settings.changeShortcut = { requests += 1 }
        settings.showWindow(nil)
        try press("表示のショートカット")
        #expect(requests == 1)
        #expect(Preferences(defaults: defaults.defaults).shelfHotKey == .shelfDefault)
    }

    /// Stands in for the shortcuts of the system, where a combination can be registered only once.
    private final class Shortcuts {
        var taken: [HotKey] = []

        @MainActor func makeHotKey(id: UInt32) -> GlobalHotKey {
            let globalHotKey = GlobalHotKey(id: id)
            globalHotKey.claim = { hotKey, _ in
                guard !self.taken.contains(hotKey) else { return nil }
                self.taken.append(hotKey)
                return { self.taken.removeAll { $0 == hotKey } }
            }
            return globalHotKey
        }
    }

    @Test func bothShortcutsRestWhileOneIsRecordedAndCannotBeTheSame() throws {
        let preferences = Preferences(defaults: defaults.defaults)
        let shortcuts = Shortcuts()
        let hotKeys = [shortcuts.makeHotKey(id: 201), shortcuts.makeHotKey(id: 202)]
        hotKeys[0].register(preferences.shelfHotKey)
        let others = NSApp.windows
        func window(_ title: String) -> NSWindow? {
            NSApp.windows.first { $0.title == title && $0.isVisible && !others.contains($0) }
        }
        func press(_ name: String, in window: NSWindow?) throws {
            let buttons = try #require(window?.contentView).descendants.compactMap { $0 as? NSButton }
            try #require(buttons.first { $0.accessibilityLabel() == name || $0.title == name }).performClick(nil)
        }
        func record(_ hotKey: HotKey) throws {
            NSApp.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: hotKey.modifiers, timestamp: 0,
                windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: hotKey.keyCode)))
        }
        let controller = StatusItemController(preferences: preferences, shelfHotKey: hotKeys[0], keyboardHotKey: hotKeys[1],
                                              shelf: shelf, updater: AppUpdater(termination: AppTermination()))
        controller.showSettings()
        let settings = try #require(window("Okineko 設定"))
        defer { settings.close() }
        let (display, keyboard) = ("シェルフを表示するショートカット", "キーボード操作のショートカット")

        try press(keyboard, in: settings)
        #expect(window(keyboard) != nil && window(display) == nil)
        #expect(shortcuts.taken.isEmpty)
        try record(.shelfDefault)
        try press("OK", in: window(keyboard))
        #expect(window(keyboard) != nil && preferences.keyboardHotKey == nil)
        let messages = window(keyboard)?.contentView?.descendants.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(messages?.contains { $0.contains("は使えません") } == true)

        let chosen = HotKey(keyCode: 40, modifiers: [.control, .option, .command]) // K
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

    @Test func hidingTheShelfDoesNotLeaveTheKeyboardToTheOpenSettings() throws {
        settings.showWindow(nil)
        NSApp.deactivate()
        try #require(settings.window?.isVisible == true && NSApp.keyWindow == nil)
        shelf.motion.reducesMotion = { true }
        for endsFirst in [true, false] {
            shelf.toggleKeyboard(near: .zero)
            try #require(shelf.viewController?.view.window?.isKeyWindow == true)
            if endsFirst {
                shelf.toggleKeyboard(near: .zero)
                #expect(NSApp.keyWindow == nil)
            }
            shelf.hide()
            #expect(!shelf.isVisible && NSApp.keyWindow == nil)
        }
        // Settings that are in use keep the keyboard.
        shelf.unfold(near: .zero)
        settings.showWindow(nil)
        shelf.hide()
        #expect(settings.window?.isKeyWindow == true)
    }

    @Test func openingSystemSettingsLowersThePanelEvenWithoutAnAppSwitch() throws {
        settings.showWindow(nil)
        let panel = try #require(settings.window)
        try #require(panel.isKeyWindow)
        settings.yieldToSystemSettings()
        #expect(panel.level == .normal)
        settings.showWindow(nil)
        #expect(panel.isKeyWindow)
        #expect(panel.level == .floating)
    }

    @Test func generalSettingsFitInThePanel() throws {
        settings.showWindow(nil)
        let root = try #require(settings.window?.contentView)
        root.layoutSubtreeIfNeeded()
        let appearance = try #require(views.compactMap { $0 as? NSSegmentedControl }.first {
            $0.accessibilityLabel() == "表示モード"
        })
        #expect(root.bounds.contains(appearance.convert(appearance.bounds, to: root)))
    }

    @Test func settingsComeInFrontOfTheShelfEachTimeAndYieldWhenFocusChanges() throws {
        shelf.unfold(near: .zero)
        let shelfPanel = try #require(shelf.viewController?.view.window)
        let panel = try #require(settings.window)
        for _ in 0..<2 {
            settings.showWindow(nil)
            try #require(panel.isKeyWindow)
            let windows = try #require(NSWindow.windowNumbers(options: []))
            let settingsIndex = try #require(windows.firstIndex(of: NSNumber(value: panel.windowNumber)))
            let shelfIndex = try #require(windows.firstIndex(of: NSNumber(value: shelfPanel.windowNumber)))
            #expect(settingsIndex < shelfIndex)
            shelfPanel.makeKey()
            #expect(!panel.isKeyWindow)
            #expect(panel.level == .normal)
        }
    }

    @Test func showingMinimizedSettingsRestoresThePanel() async throws {
        settings.showWindow(nil)
        let panel = try #require(settings.window)
        #expect(panel.collectionBehavior.contains(.canJoinAllApplications))
        try #require(panel.isKeyWindow)
        func waitForMiniaturization(_ minimized: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while panel.isMiniaturized != minimized, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(panel.isMiniaturized == minimized)
        }
        panel.miniaturize(nil)
        try await waitForMiniaturization(true)
        #expect(!panel.isKeyWindow)
        #expect(panel.level == .normal)
        // The screen it was on is gone.
        panel.setFrameOrigin(CGPoint(x: 90_000, y: 300))
        settings.showWindow(nil)
        try await waitForMiniaturization(false)
        #expect(panel.isVisible)
        #expect(NSScreen.screens.contains { $0.visibleFrame.contains(panel.frame.center) })
        #expect(panel.isKeyWindow)
        #expect(panel.level == .floating)
    }

    @Test func openSettingsMoveOnlyWhenTheyAreOutOfReach() throws {
        settings.showWindow(nil)
        let panel = try #require(settings.window)
        let screen = try #require(NSScreen.main).visibleFrame
        // Partly off the screen, as a user can leave it.
        panel.setFrameTopLeftPoint(CGPoint(x: screen.maxX - panel.frame.width * 0.6, y: screen.maxY - 40))
        let place = panel.frame
        settings.showWindow(nil)
        #expect(panel.frame == place)
        for origin in [CGPoint(x: 90_000, y: 300), CGPoint(x: -90_000, y: -90_000)] {
            panel.setFrameOrigin(origin)
            settings.showWindow(nil)
            let shown = try #require(NSScreen.screens.first { $0.visibleFrame.contains(panel.frame.center) }).visibleFrame
            // The buttons at the top stay in reach even on a screen lower than the panel.
            #expect(shown.minX <= panel.frame.minX && panel.frame.maxX <= shown.maxX && panel.frame.maxY <= shown.maxY)
            #expect(panel.isKeyWindow)
        }
    }

    @Test func openingTheRunningAppAgainShowsTheSettings() throws {
        // Other tests can have their own settings open.
        let others = NSApp.windows
        func shown() -> [NSWindow] { NSApp.windows.filter { $0.title == "Okineko 設定" && $0.isVisible && !others.contains($0) } }
        let delegate = AppDelegate { _, _ in nil }
        // The app that finds another one running quits before it has a menu bar item.
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        #expect(shown().isEmpty)
        let shelfHotKey = GlobalHotKey(id: 1)
        let keyboardHotKey = GlobalHotKey(id: 2)
        let updater = AppUpdater(termination: AppTermination())
        let menu = StatusItemController(
            preferences: Preferences(defaults: defaults.defaults), shelfHotKey: shelfHotKey, keyboardHotKey: keyboardHotKey,
            shelf: shelf, updater: updater)
        delegate.session = AppSession(shelf: shelf, menu: menu, updater: updater, shelfHotKey: shelfHotKey, keyboardHotKey: keyboardHotKey,
                                      dragMonitor: GlobalDragMonitor(sensitivity: { .standard }))
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        let window = try #require(shown().first)
        #expect(window.isKeyWindow)
        window.close()
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
        #expect(shown() == [window] && window.isKeyWindow)
        window.close()
    }

    @Test func menuShowsTheVersionAndTheLicensesAndOpensThePages() throws {
        let others = NSApp.windows
        let controller = StatusItemController(
            preferences: Preferences(defaults: defaults.defaults), shelfHotKey: GlobalHotKey(id: 1), keyboardHotKey: GlobalHotKey(id: 2),
            shelf: shelf, updater: AppUpdater(termination: AppTermination()))
        var opened: [String] = []
        controller.openPage = { opened.append($0.absoluteString) }
        func choose(_ title: String) throws {
            let index = controller.menu.indexOfItem(withTitle: title)
            try #require(index >= 0, "Missing item \(title)")
            controller.menu.performActionForItem(at: index)
        }
        try choose("Okineko について")
        let window = try #require(NSApp.windows.first { $0.title == "Okineko 設定" && $0.isVisible && !others.contains($0) })
        defer { window.close() }
        #expect(window.isKeyWindow)
        let root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        let info = try #require(Bundle.main.infoDictionary)
        let version = try "\(#require(info["CFBundleShortVersionString"]))（ビルド \(#require(info["CFBundleVersion"]))）"
        #expect(root.descendants.contains { ($0 as? NSTextField)?.stringValue == version })
        let licenses = root.descendants.compactMap { $0 as? NSTextView }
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

    @Test func settingsReopenAndControlAnExistingSelection() throws {
        let file = try files.storage.write(Data("テキスト".utf8), named: "Note.txt")
        shelf.current.shelf.append([.generated(file, .text)])
        shelf.unfold(near: .zero)
        let view = try #require(shelf.viewController)
        try view.cell(0).onSelect?(file.id, false)
        for _ in 0..<2 {
            settings.showWindow(nil)
            try #require(settings.window?.isVisible == true)
            #expect(views.compactMap { $0 as? NSButton }.contains { $0.title.contains("未登録") })
            try toggle("空になったら隠す")
            #expect(!shelf.hidesWhenEmpty)
            #expect(!Preferences(defaults: defaults.defaults).hidesWhenEmpty)
            try toggle("空になったら隠す")
            settings.close()
        }
        settings.showWindow(nil)
        try press("テキスト")
        try press("「HTML ファイルにする」を上へ移動")
        try toggle("「本文を確認」を表示")
        #expect(view.button("本文を確認") == nil)
        #expect(view.button("HTML ファイルにする") != nil)
        #expect(view.selectedIDs == [file.id])
        let saved = Preferences(defaults: defaults.defaults).toolSettings
        #expect(saved.order(for: .text) == [.html, .text])
        #expect(saved.visible(for: .text) == [.html])
        try press("標準に戻す")
        #expect(view.button("本文を確認") != nil)
        #expect(Preferences(defaults: defaults.defaults).toolSettings.visible(for: .text) == [.text, .html])
    }

    @Test func zipCatalogAndMultipleSelectionShareTheSavedOrderAndVisibility() throws {
        try press("ツール管理")
        try press("ZIP にまとめる")
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains("Okineko.zip"))
        try press("複数選択")
        try press("「ZIP にまとめる」を上へ移動")
        try toggle("「ZIP にまとめる」を表示")
        let saved = Preferences(defaults: defaults.defaults).toolSettings
        #expect(saved.order(for: .multiple) == [.zip, .markdown])
        #expect(saved.visible(for: .multiple) == [.markdown])
        try press("標準に戻す")
        #expect(shelf.toolSettings.visible(for: .multiple) == [.markdown, .zip])
    }

    @Test func searchingForAFileExtensionOnlyShowsApplicableTools() throws {
        try press("ツール管理")
        let search = try #require(views.compactMap { $0 as? NSSearchField }.first)
        for query in ["TXT", "jpg", ".jpeg", "PNG", ".htm"] {
            search.stringValue = query
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: search)
            let buttons = views.compactMap { ($0 as? NSButton)?.accessibilityLabel() }
            #expect(buttons.contains("ファイル名をコピー"))
            #expect(!buttons.contains("本文を確認"))
            #expect(!buttons.contains("HTML ファイルにする"))
        }
    }

    @Test func commandKeysSelectSearchTextAndCloseOnlyTheSettingsPanel() throws {
        settings.showWindow(nil)
        try press("ツール管理")
        let panel = try #require(settings.window)
        let search = try #require(views.compactMap { $0 as? NSSearchField }.first)
        try #require(panel.makeFirstResponder(search))
        let editor = try #require(search.currentEditor())
        editor.string = ".jpg"
        editor.selectedRange = NSRange(location: 4, length: 0)
        func command(_ key: String, code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code))
            #expect(panel.performKeyEquivalent(with: event))
        }
        try command("a", code: 0)
        #expect(editor.selectedRange == NSRange(location: 0, length: 4))
        try command("w", code: 13)
        #expect(!panel.isVisible)
    }

    @Test func catalogLinksToMatchingFormatAndKeepsCommonSettingsSeparate() throws {
        try press("ツール管理")
        try press("ファイル名をコピー")
        try toggle("拡張子を含める")
        try press("JPEG")
        try toggle("「ファイル名をコピー」を表示")
        let saved = Preferences(defaults: defaults.defaults).toolSettings
        #expect(saved.visible(for: .jpeg) == [.copyName])
        #expect(saved.visible(for: .png).isEmpty)
        #expect(!saved.includesExtension)
        try press("標準に戻す")
        #expect(shelf.toolSettings.visible(for: .jpeg).isEmpty)
        #expect(!shelf.toolSettings.includesExtension)
        try press("ファイル名をコピーの詳細")
        try press("標準に戻す")
        #expect(shelf.toolSettings.includesExtension)
    }
}
