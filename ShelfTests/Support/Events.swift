import AppKit
import Carbon.HIToolbox
import Testing

/// The part of the main screen that windows can use.
@MainActor
var testScreen: CGRect { NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900) }

/// A mouse event at a point of `view`.
@MainActor
func event(
    _ type: NSEvent.EventType, in view: NSView, x: CGFloat = 20, y: CGFloat = 20, flags: NSEvent.ModifierFlags = [],
    count: Int = 1
) throws -> NSEvent {
    let window = try #require(view.window)
    let point = view.convert(NSPoint(x: x, y: y), to: nil)
    return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: count, pressure: 1))
}

/// A click as it comes from the screen while another app is in front. It lands in the middle of `view`, unless told
/// otherwise, and can move on while the button is down.
@MainActor
func click(_ view: NSView, at point: NSPoint? = nil, dragging distance: CGFloat = 0) throws {
    let point = point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
    #expect(view.acceptsFirstMouse(for: nil))
    for (type, x) in [(NSEvent.EventType.leftMouseDown, point.x), (.leftMouseUp, point.x + distance)] {
        view.window?.sendEvent(try event(type, in: view, x: x, y: point.y))
    }
}

/// Sends a key press to whichever window of the app has the keyboard, as AppKit does. AppKit raises an exception for some
/// keys that come without their character.
@MainActor
func press(_ code: Int, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws {
    let characters = [
        kVK_LeftArrow: "\u{F702}", kVK_RightArrow: "\u{F703}", kVK_ForwardDelete: "\u{F728}", kVK_Delete: "\u{7F}",
        kVK_Return: "\r", kVK_ANSI_KeypadEnter: "\u{3}", kVK_Tab: flags.contains(.shift) ? "\u{19}" : "\t", kVK_Space: " ",
        kVK_Escape: "\u{1B}", kVK_ANSI_A: "a", kVK_ANSI_O: "o", kVK_ANSI_V: "v", kVK_ANSI_W: "w",
    ]
    // The arrow keys report these by themselves.
    let flags = [kVK_LeftArrow, kVK_RightArrow].contains(code) ? flags.union([.function, .numericPad]) : flags
    try press(code, characters: #require(characters[code]), flags, repeating: repeating)
}

/// The same for a key whose character depends on the input source, or that needs none.
@MainActor
func press(_ code: Int, characters: String, ignoringModifiers: String? = nil, _ flags: NSEvent.ModifierFlags,
           repeating: Bool = false) throws {
    NSApp.sendEvent(try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: characters,
        charactersIgnoringModifiers: ignoringModifiers ?? characters, isARepeat: repeating, keyCode: UInt16(code))))
}

/// Runs what a finished transfer left for the main run loop.
@MainActor
func runMainLoopOnce(in mode: RunLoop.Mode = .default) {
    RunLoop.main.run(mode: mode, before: Date())
}

/// Runs what the app left on the main queue because AppKit was not done yet.
@MainActor
func drainMainQueue() async {
    await withCheckedContinuation { drained in DispatchQueue.main.async { drained.resume() } }
}

/// For what only the system can report, such as the end of an animation or a change on the disk.
@MainActor
func waitUntil(at location: SourceLocation = #_sourceLocation, _ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(ready(), "Condition was not met within five seconds", sourceLocation: location)
}
