import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// What a launch connects: the settings, the shortcuts and the mouse with the shelf, and the shelf with the end of the app.
@MainActor
struct AppSessionTests {
    private static let keyboard = HotKey(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option, .command])
    private static let escape = HotKey(keyCode: UInt16(kVK_Escape), modifiers: [])

    @Test func escapeHidesTheCatWithoutTakingTheKeyboard() {
        let app = AppFixture { $0.shelfHotKey = nil }
        let front = NSWorkspace.shared.frontmostApplication
        #expect(app.shortcuts.taken.isEmpty)
        app.controller.show(near: app.point)
        #expect(app.shortcuts.taken == [Self.escape] && NSApp.keyWindow == nil)
        app.shortcuts.press(Self.escape)
        #expect(!app.controller.isVisible && app.shortcuts.taken.isEmpty)
        #expect(NSWorkspace.shared.frontmostApplication == front && NSApp.keyWindow == nil)
    }

    @Test func holdingEscapeTakesOneStepAndKeepsRepeatsOutOfTheFrontApp() throws {
        let app = AppFixture()
        app.controller.show(near: app.point)
        app.controller.open()
        let escape = try #require(app.shortcuts.owner(of: Self.escape))
        escape.onPress?()
        escape.onPress?()
        #expect(app.controller.isVisible && !app.controller.isOpen)
        app.session.escapeShortcut.isLeftButtonDown = { true }
        NotificationCenter.default.post(name: NSApplication.didUpdateNotification, object: NSApp)
        #expect(app.shortcuts.taken.contains(Self.escape))
        escape.onRelease?()
        #expect(!app.shortcuts.taken.contains(Self.escape))
        app.session.escapeShortcut.isLeftButtonDown = { false }
        NotificationCenter.default.post(name: NSApplication.didUpdateNotification, object: NSApp)
        escape.onPress?()
        #expect(!app.controller.isVisible && app.shortcuts.taken.contains(Self.escape))
        escape.onRelease?()
        #expect(!app.shortcuts.taken.contains(Self.escape))
    }

    @Test func escapeWaitsForMenusAndTheLeftButtonEvenWithShakingOff() {
        let app = AppFixture()
        let shortcut = app.session.escapeShortcut
        let center = NotificationCenter.default
        let menu = NSMenu()
        shortcut.isLeftButtonDown = { true }
        app.controller.show(near: app.point)
        #expect(!app.shortcuts.taken.contains(Self.escape))
        shortcut.isLeftButtonDown = { false }
        center.post(name: NSApplication.didUpdateNotification, object: NSApp)
        #expect(app.shortcuts.taken.contains(Self.escape))
        center.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(!app.shortcuts.taken.contains(Self.escape))
        center.post(name: NSMenu.didEndTrackingNotification, object: menu)
        #expect(app.shortcuts.taken.contains(Self.escape))
        shortcut.isLeftButtonDown = { true }
        // The shortcut can arrive before the monitor has reported the mouse-down.
        app.shortcuts.press(Self.escape)
        #expect(app.controller.isVisible)
        center.post(name: NSApplication.didUpdateNotification, object: NSApp)
        #expect(!app.shortcuts.taken.contains(Self.escape))
        app.controller.hide()
        shortcut.isLeftButtonDown = { false }
        center.post(name: NSApplication.didUpdateNotification, object: NSApp)
        #expect(!app.shortcuts.taken.contains(Self.escape))
    }

    @Test func escapeReturnsAfterRecordingIsCancelledAndSettingsClose() throws {
        let app = AppFixture()
        app.controller.show(near: app.point)
        app.session.menu.showSettings()
        let settings = try #require(app.session.menu.settings?.window)
        try #require(settings.isKeyWindow)
        #expect(!app.shortcuts.taken.contains(Self.escape))
        try #require(settings.contentView?.button("キーボード操作のショートカット")).performClick(nil)
        let recorder = try #require(NSApp.keyWindow)
        try #require(recorder !== settings && app.shortcuts.taken.isEmpty)
        try press(kVK_Escape)
        #expect(!recorder.isVisible && app.controller.isVisible)
        settings.close()
        #expect(NSApp.keyWindow == nil && app.shortcuts.taken.contains(Self.escape))
        app.shortcuts.press(Self.escape)
        #expect(!app.controller.isVisible)
    }

    @Test func localEscapeStillWorksIfRegistrationFails() throws {
        let app = AppFixture(taken: [Self.escape])
        app.controller.toggleKeyboard(near: app.point)
        try #require(app.controller.isOpen && NSApp.keyWindow === app.controller.panel)
        try press(kVK_Escape)
        #expect(app.controller.isVisible && !app.controller.isOpen)
        app.shortcuts.press(Self.escape)
        #expect(app.controller.isVisible)
    }

    @Test(arguments: [true, false])
    func twoEscapesFoldThenHideEvenDuringTheAnimation(withKeyboard: Bool) throws {
        let app = AppFixture()
        let shelf = app.controller
        shelf.motion.reducesMotion = { false }
        shelf.motion.clock = { 0 }
        let item = try app.clipboard.dropText("残す", into: app.shelf, using: shelf.current.reader)
        app.shortcuts.press(.shelfDefault)
        try #require(app.pocket.face.accessibilityPerformPress() && shelf.isOpen)
        let view = try #require(shelf.viewController)
        view.select(item.id, command: !withKeyboard)
        shelf.motion.finish()
        if withKeyboard {
            try #require(NSApp.keyWindow === shelf.panel && !app.shortcuts.taken.contains(Self.escape))
            try press(kVK_Escape)
        } else {
            try #require(NSApp.keyWindow == nil)
            app.shortcuts.press(Self.escape)
        }
        #expect(shelf.isVisible && !shelf.isOpen && NSApp.keyWindow == nil)
        #expect(shelf.panel?.isVisible == true && app.shortcuts.taken.contains(Self.escape))
        app.shortcuts.press(Self.escape)
        #expect(!shelf.isVisible && app.shortcuts.taken == [.shelfDefault])
        shelf.motion.finish()
        #expect(shelf.pocketPanel?.isVisible == false && shelf.panel?.isVisible == false)
        app.shortcuts.press(.shelfDefault)
        shelf.open()
        #expect(app.shelf.items == [item] && view.selectedIDs == [item.id])
    }

    @Test func escapeLeavesTheNameToItsEditorAndClosesTheBoxBeforeFolding() throws {
        let app = AppFixture()
        app.controller.show(near: app.point)
        let cat = try #require(app.controller.register())
        try #require(app.controller.tag(of: cat).isEditing)
        #expect(!app.shortcuts.taken.contains(Self.escape))
        try press(kVK_Escape)
        #expect(!app.controller.tag(of: cat).isEditing && app.controller.isOpen)
        app.controller.toggleBox()
        let content = try #require(app.controller.viewController)
        try #require(content.cover != nil && NSApp.keyWindow == nil)
        app.shortcuts.press(Self.escape)
        #expect(content.cover == nil && app.controller.isOpen)
        app.shortcuts.press(Self.escape)
        #expect(!app.controller.isOpen && app.controller.row.isStacked)
        app.shortcuts.press(Self.escape)
        #expect(!app.controller.isVisible && app.controller.rowPanel?.isVisible == false)
    }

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
