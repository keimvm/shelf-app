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
        try #require(settings.contentView?.button("キーボード操作の開始と終了")).performClick(nil)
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
        let show = try #require(settings.button("シェルフの呼び出し"))
        let keyboard = try #require(settings.button("キーボード操作の開始と終了"))
        #expect(show.title == HotKey.shelfDefault.displayName + "（未登録）")
        #expect(keyboard.title == Self.keyboard.displayName)
        #expect(show.accessibilityValue() as? String == show.title)
        #expect(keyboard.accessibilityValue() as? String == keyboard.title)
    }

    @Test(arguments: CatDesign.allCases)
    func theSettingsApplyFromTheStart(design: CatDesign) {
        let layout = ShelfLayout(columns: 2, cardSize: .small)
        let app = AppFixture {
            $0.shelfLayout = layout
            $0.hidesWhenEmpty = false
            $0.toolSettings.htmlFilename = .page
            $0.appearance = .dark
            $0.catDesign = design
        }
        #expect(app.controller.layout == layout && !app.controller.hidesWhenEmpty)
        #expect(app.controller.toolSettings.htmlFilename == .page)
        #expect(app.controller.catDesign == design)
        #expect(app.session.menu.statusItem.button?.image?.tiffRepresentation == design.menuBarImage(asleep: true).tiffRepresentation)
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

    @Test(arguments: [false, true])
    func aDragMagnifiesTheNearbyCatWithoutSwitchingShelves(open: Bool) throws {
        let app = AppFixture()
        let shelf = app.controller
        let first = try #require(shelf.register())
        let second = try #require(shelf.register())
        shelf.use(shelf.hand, opening: false)
        shelf.show(near: app.point)
        if open { shelf.open() }
        app.beginDrag(shaking: false)
        shelf.motion.reducesMotion = { false }
        defer { shelf.motion.reducesMotion = { true } }
        let a = shelf.small(of: first), b = shelf.small(of: second)
        let views = [app.pocket, a, b]
        let frames = views.map(\.frame)
        let panel = try #require(shelf.pocketPanel)
        let feet = views.map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.floor), to: nil) }
        let x = try #require(shelf.spots[.cat(first.id)]?.x)
        let next = try #require(shelf.spots[.cat(second.id)]?.x)
        func scales() -> [CGFloat] { views.map(\.magnification) }
        func move(_ x: CGFloat, _ y: CGFloat = 0) {
            let point = CGPoint(x: x, y: app.point.y + y)
            app.session.dragMonitor.handle(.dragged, at: point, time: 0.2, inThisApp: false)
        }
        move(x)
        let overFirst = scales()
        #expect(overFirst[0] < 1 && overFirst[1] > 1 && overFirst[2] == 1)
        #expect(!a.frame.intersects(b.frame))
        for (view, foot) in zip(views, feet) {
            let now = view.convert(CGPoint(x: view.bounds.midX, y: view.floor), to: nil)
            #expect(abs(now.x - foot.x) < 0.01 && abs(now.y - foot.y) < 0.01)
        }
        move((x + next) / 2)
        let between = scales()
        #expect(between[0] == overFirst[0] && between[1] == between[2])
        #expect(between[1] > 1 && between[1] < overFirst[1])
        move(next)
        #expect(scales() == [overFirst[0], 1, overFirst[1]])
        #expect(views.map(\.frame) == frames && shelf.current === shelf.hand && shelf.isOpen == open)
        #expect(shelf.views[first.id]?.content == nil && shelf.views[second.id]?.content == nil)
        move(next, panel.frame.maxY - app.point.y - 9)
        #expect(b.magnification > 1 && b.magnification < overFirst[1])
        move(next, 250)
        #expect(scales() == [1, 1, 1])
        move(x)
        app.release(at: CGPoint(x: x, y: app.point.y))
        // When no cat gets an entry, the monitor alone must still end the enlargement.
        app.time.advance(by: 0.2)
        #expect(scales() == [1, 1, 1])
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
