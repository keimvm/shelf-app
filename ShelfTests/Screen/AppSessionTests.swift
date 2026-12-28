import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// What a launch connects: the settings, the shortcuts and the mouse with the shelf, and the shelf with the end of the app.
@MainActor
struct AppSessionTests {
    private static let keyboard = HotKey(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option, .command])

    @Test func eachShortcutCallsTheShelfInItsOwnWay() throws {
        let app = AppFixture { $0.keyboardHotKey = Self.keyboard }
        #expect(app.shortcuts.taken == [.shelfDefault, Self.keyboard])
        let (session, controller) = (app.session, app.controller)
        session.shelfHotKey.onPress?()
        #expect(controller.isVisible && !controller.isOpen && NSApp.keyWindow == nil)
        session.shelfHotKey.onPress?()
        #expect(!controller.isVisible)
        session.keyboardHotKey.onPress?()
        #expect(controller.isOpen && controller.viewController?.focus.isShown == true && controller.panel?.isKeyWindow == true)
        session.keyboardHotKey.onPress?()
        #expect(NSApp.keyWindow == nil)
    }

    @Test func aShortcutOfAnotherAppIsLeftToItAndTheSettingsSaySo() throws {
        let app = AppFixture(taken: [.shelfDefault]) { $0.keyboardHotKey = Self.keyboard }
        #expect(app.session.shelfHotKey.hotKey == nil && app.session.keyboardHotKey.hotKey == Self.keyboard)
        app.session.menu.showSettings()
        let settings = try #require(app.session.menu.settings?.window?.contentView)
        #expect(settings.button("表示のショートカット")?.title == HotKey.shelfDefault.displayName + "（未登録）")
        #expect(settings.button("キーボード操作のショートカット")?.title == Self.keyboard.displayName)
    }

    @Test func theSettingsApplyFromTheStart() {
        let layout = ShelfLayout(columns: 2, cardSize: .small)
        let app = AppFixture {
            $0.shelfLayout = layout
            $0.hidesWhenEmpty = false
            $0.toolSettings.setVisible(false, tool: .zip, for: .multiple)
            $0.appearance = .dark
        }
        #expect(app.controller.layout == layout && !app.controller.hidesWhenEmpty)
        #expect(app.controller.toolSettings.visible(for: .multiple) == [.markdown])
        #expect(NSApp.appearance?.name == .darkAqua)
        #expect(app.session.dragMonitor.monitors.isEmpty)
        let shaken = AppFixture { $0.isShakeEnabled = true }
        #expect(!shaken.session.dragMonitor.monitors.isEmpty)
    }

    /// The cats behind the one in use come out for whatever is picked up in another app, without a shake (F35).
    @Test func aDragInAnotherAppBringsTheOtherCatsOut() throws {
        let app = AppFixture()
        app.controller.show(near: app.point)
        try #require(app.controller.register() != nil)
        app.controller.fold()
        try #require(app.controller.row.isStacked)
        app.beginDrag(shaking: false)
        #expect(!app.controller.row.isStacked)
    }

    /// The workspaces are there after the next launch. What was at hand is not (F34).
    @Test func quittingKeepsOnlyTheWorkspaces() throws {
        let app = AppFixture()
        let delegate = AppDelegate { _, _ in nil }
        delegate.session = app.session
        app.controller.show(near: app.point)
        let cat = try #require(app.controller.register())
        let kept = try app.clipboard.dropText("残す", into: cat.shelf, using: cat.reader)
        let removed = try app.clipboard.dropText("外す", into: cat.shelf, using: cat.reader)
        cat.remove([removed.id])
        #expect(FileManager.default.fileExists(atPath: removed.url.path))
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(!FileManager.default.fileExists(atPath: removed.url.path))
        let next = try #require(app.reopenedStore.load().entries.first)
        #expect(next.workspace.id == cat.id && next.items.count == 1)
        #expect(try String(contentsOf: kept.url, encoding: .utf8) == "残す")
    }
}
