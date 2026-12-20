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
        shelf = ShelfController(storage: files.storage)
        settings = SettingsWindow(preferences: Preferences(defaults: defaults.defaults), shelf: shelf, registeredShortcut: { nil })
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

    @Test func settingsShowTheAppName() {
        #expect(settings.window?.title == "Okineko 設定")
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains("Okineko"))
    }

    @Test func settingsReopenAndControlAnExistingSelection() throws {
        let file = try files.storage.write(Data("テキスト".utf8), named: "Note.txt")
        shelf.shelf.append([.generated(file, .text)])
        shelf.show(near: .zero)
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
