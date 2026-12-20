import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

@MainActor
struct HotKeyTests {
    private let settings = TestDefaults()

    private func keyDown(_ keyCode: Int, _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(keyCode))!
    }

    @Test func carbonModifiers() {
        #expect(HotKey.shelfDefault.carbonModifiers == UInt32(controlKey | optionKey | cmdKey))
        #expect(HotKey(keyCode: 0, modifiers: [.shift, .command, .capsLock]).carbonModifiers == UInt32(shiftKey | cmdKey))
    }

    @Test func eventNeedsControlOptionOrCommand() {
        #expect(HotKey(event: keyDown(kVK_ANSI_N, [.control, .option, .command])) == .shelfDefault)
        #expect(HotKey(event: keyDown(kVK_ANSI_N, [.option])) != nil)
        #expect(HotKey(event: keyDown(kVK_ANSI_N, [])) == nil)
        #expect(HotKey(event: keyDown(kVK_ANSI_N, [.shift])) == nil)
        #expect(HotKey(event: keyDown(kVK_Return, [])) == nil)
        #expect(HotKey(event: keyDown(kVK_F5, [])) != nil)
        #expect(HotKey(event: keyDown(kVK_JIS_Kana, [.command])) == nil)
    }

    @Test func menuStrings() throws {
        let key = try #require(HotKey.shelfDefault.keyEquivalent)
        #expect(HotKey.shelfDefault.displayName == "⌃⌥⌘" + key.uppercased())
        #expect(HotKey(keyCode: UInt16(kVK_Space), modifiers: [.option]).keyEquivalent == " ")
        #expect(HotKey(keyCode: UInt16(kVK_F2), modifiers: []).displayName == "F2")
        #expect(HotKey(keyCode: UInt16(kVK_UpArrow), modifiers: [.shift, .control]).displayName == "⌃⇧↑")
    }

    @Test func preferencesKeepDefaultChangeAndNone() {
        let defaults = settings.defaults
        #expect(Preferences(defaults: defaults).shelfHotKey == .shelfDefault)
        #expect(Preferences(defaults: defaults).shakeSensitivity == .standard)

        let changed = HotKey(keyCode: UInt16(kVK_ANSI_S), modifiers: [.option, .shift])
        Preferences(defaults: defaults).shelfHotKey = changed
        Preferences(defaults: defaults).shakeSensitivity = .highest
        #expect(Preferences(defaults: defaults).shelfHotKey == changed)
        #expect(Preferences(defaults: defaults).shakeSensitivity == .highest)

        Preferences(defaults: defaults).shelfHotKey = nil
        #expect(Preferences(defaults: defaults).shelfHotKey == nil)
    }

    @Test func finderSetupIsOfferedOnlyOnceEvenWhenPostponed() {
        let defaults = settings.defaults
        #expect(Preferences(defaults: defaults).takeFinderSetupOffer())
        let nextLaunch = Preferences(defaults: defaults)
        #expect(!nextLaunch.takeFinderSetupOffer())
        let finder = FinderShortcut(preferences: nextLaunch)
        finder.refresh()
        #expect(finder.state == .notInstalled)
        #expect(nextLaunch.shelfHotKey == .shelfDefault)
    }

    @Test func inaccessibleBookmarkOffersRepairInSettingsInsteadOfRepeatingSetup() {
        let preferences = Preferences(defaults: settings.defaults)
        preferences.finderServiceBookmark = Data("invalid".utf8)
        #expect(!preferences.takeFinderSetupOffer())
        let finder = FinderShortcut(preferences: preferences)
        finder.refresh()
        #expect(finder.state == .needsRepair)
        #expect(preferences.finderServiceBookmark != nil)
    }

    @Test func finderAndDisplayMustHaveDifferentKeysButCanBeClearedIndependently() throws {
        let key = FinderShortcut.initialKey
        #expect(throws: FinderShortcut.SetupError.conflict) {
            try FinderShortcut.validate(finder: key, display: key)
        }
        let function = HotKey(keyCode: UInt16(kVK_F6), modifiers: [])
        #expect(throws: FinderWorkflow.Error.self) {
            try FinderShortcut.validate(finder: function, display: nil)
        }
        try FinderShortcut.validate(finder: key, display: function)
        try FinderShortcut.validate(finder: key, display: nil)
        try FinderShortcut.validate(finder: nil, display: key)
        try FinderShortcut.validate(finder: nil, display: nil)
    }

    @Test func shortcutChosenInVersion01CarriesOver() {
        let defaults = settings.defaults
        defaults.set(["keyCode": kVK_F6, "modifiers": 0], forKey: "newShelfHotKey")
        #expect(Preferences(defaults: defaults).shelfHotKey == HotKey(keyCode: UInt16(kVK_F6), modifiers: []))
    }

    @Test(arguments: [
        (65_536, 0), (-1, 0), (kVK_F6, -1),
        (kVK_F6, Int(NSEvent.ModifierFlags.capsLock.rawValue)),
        (kVK_ANSI_N, 0), (kVK_ANSI_N, Int(NSEvent.ModifierFlags.shift.rawValue)),
        (kVK_JIS_Kana, Int(NSEvent.ModifierFlags.command.rawValue)),
    ])
    func invalidStoredShortcutIsIgnored(keyCode: Int, modifiers: Int) {
        let defaults = settings.defaults
        defaults.set(["keyCode": keyCode, "modifiers": modifiers], forKey: "newShelfHotKey")
        #expect(Preferences(defaults: defaults).shelfHotKey == nil)
    }

    @Test func storedBooleansAreNotKeyCodesOrModifiers() {
        let defaults = settings.defaults
        defaults.set(["keyCode": true, "modifiers": NSEvent.ModifierFlags.command.rawValue], forKey: "newShelfHotKey")
        #expect(Preferences(defaults: defaults).shelfHotKey == nil)
        defaults.set(["keyCode": kVK_F6, "modifiers": false], forKey: "newShelfHotKey")
        #expect(Preferences(defaults: defaults).shelfHotKey == nil)
    }

    @Test func retiredSettingsAreRemoved() {
        let defaults = settings.defaults
        defaults.set(true, forKey: "placesFinderSelection")
        _ = Preferences(defaults: defaults)
        #expect(defaults.object(forKey: "placesFinderSelection") == nil)
    }
}
