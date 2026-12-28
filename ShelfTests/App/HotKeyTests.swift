import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

@MainActor
struct HotKeyTests {
    private let defaults = TestDefaults()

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

    @Test func thereIsNoKeyboardShortcutUntilOneIsChosen() {
        #expect(Preferences(defaults: defaults).keyboardHotKey == nil)
        let chosen = HotKey(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option, .command])
        Preferences(defaults: defaults).keyboardHotKey = chosen
        #expect(Preferences(defaults: defaults).keyboardHotKey == chosen)
        #expect(Preferences(defaults: defaults).shelfHotKey == .shelfDefault)
        Preferences(defaults: defaults).keyboardHotKey = nil
        #expect(Preferences(defaults: defaults).keyboardHotKey == nil)
        defaults.set(["keyCode": kVK_ANSI_N, "modifiers": 0], forKey: "keyboardHotKey")
        #expect(Preferences(defaults: defaults).keyboardHotKey == nil)
    }

    /// Sends what the system sends for a registered shortcut. Nothing is registered.
    private func press(_ id: UInt32, signature: OSType = 0x5368_6C66, released: Bool = false) throws -> OSStatus {
        var event: EventRef?
        let kind = released ? kEventHotKeyReleased : kEventHotKeyPressed
        try #require(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), 0, 0, &event) == noErr)
        defer { ReleaseEvent(event) }
        var pressed = EventHotKeyID(signature: signature, id: id)
        try #require(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       MemoryLayout<EventHotKeyID>.size, &pressed) == noErr)
        return SendEventToEventTarget(event, GetApplicationEventTarget())
    }

    @Test func eachShortcutAnswersOnlyToItself() throws {
        var presses: [UInt32] = [], releases: [UInt32] = []
        var hotKeys = [UInt32(101), 102].map { GlobalHotKey(id: $0) }
        for (id, hotKey) in zip([UInt32(101), 102], hotKeys) {
            hotKey.onPress = { presses.append(id) }
            hotKey.onRelease = { releases.append(id) }
        }
        #expect(try press(101) == noErr)
        #expect(try press(101, released: true) == noErr)
        #expect(try press(102) == noErr)
        #expect(presses == [101, 102] && releases == [101])
        #expect(try press(103) == OSStatus(eventNotHandledErr))
        #expect(try press(101, signature: 0) == OSStatus(eventNotHandledErr))
        hotKeys.removeFirst()
        #expect(try press(101) == OSStatus(eventNotHandledErr))
        #expect(try press(102) == noErr)
        #expect(presses == [101, 102, 102])
    }

    @Test func shortcutChosenInVersion01CarriesOver() {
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
        defaults.set(["keyCode": keyCode, "modifiers": modifiers], forKey: "newShelfHotKey")
        #expect(Preferences(defaults: defaults).shelfHotKey == nil)
    }

    @Test func storedBooleansAreNotKeyCodesOrModifiers() {
        defaults.set(["keyCode": true, "modifiers": NSEvent.ModifierFlags.command.rawValue], forKey: "newShelfHotKey")
        #expect(Preferences(defaults: defaults).shelfHotKey == nil)
        defaults.set(["keyCode": kVK_F6, "modifiers": false], forKey: "newShelfHotKey")
        #expect(Preferences(defaults: defaults).shelfHotKey == nil)
    }

    @Test func retiredSettingsAreRemoved() {
        defaults.set(true, forKey: "placesFinderSelection")
        _ = Preferences(defaults: defaults)
        #expect(defaults.object(forKey: "placesFinderSelection") == nil)
    }
}
