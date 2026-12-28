import AppKit
import Carbon.HIToolbox

/// A folded cat never takes the keyboard. While it is visible and another app has the keys,
/// ask the system for Esc alone. A key window of our own handles Esc in its responder chain.
@MainActor
final class EscapeShortcut {
    private weak var shelf: ShelfController?
    private let shortcut: GlobalHotKey
    private var isDown = false
    private var trackingMenu = false
    private var monitors: [Any] = []
    var isLeftButtonDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }

    init(shelf: ShelfController, shortcut: GlobalHotKey) {
        self.shelf = shelf
        self.shortcut = shortcut
        shortcut.onPress = { [weak self] in self?.press() }
        shortcut.onRelease = { [weak self] in
            guard let self, isDown else { return }
            isDown = false
            update()
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
    }

    isolated deinit {
        stop()
    }

    @objc private func changed(_ notification: Notification) {
        switch notification.name {
        case NSMenu.didBeginTrackingNotification: trackingMenu = true
        case NSMenu.didEndTrackingNotification: trackingMenu = false
        default: break
        }
        update()
    }

    private var needed: Bool {
        shelf?.isVisible == true && NSApp.keyWindow == nil && !trackingMenu
    }

    private func press() {
        guard !isDown, shortcut.hotKey != nil, needed, !isLeftButtonDown(), let shelf else { return }
        isDown = true
        if shelf.isOpen { shelf.viewController?.escape() } else { shelf.hide() }
    }

    func update() {
        guard needed else { return stop() }
        if monitors.isEmpty { watchButton() }
        // Without both monitors a drag could lose its Esc to the cat.
        guard monitors.count == 2 else { return stop() }
        let register = isDown || !isLeftButtonDown()
        guard register != (shortcut.hotKey != nil) else { return }
        // After a refusal, wait for a change of shelf or window state before trying again.
        if !shortcut.register(register ? HotKey(keyCode: UInt16(kVK_Escape), modifiers: []) : nil) { stop() }
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        NotificationCenter.default.removeObserver(self, name: NSApplication.didUpdateNotification, object: NSApp)
        // Giving Esc back before key-up can send repeats of the same press to the app in front.
        if !isDown { shortcut.register(nil) }
    }

    /// Esc must cancel a drag even if shaking is off or the cat was already there at mouse-down.
    /// Some controls and drag sessions consume mouse-up themselves. Check again when AppKit finishes tracking.
    private func watchButton() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.update() }
            return event
        }) { monitors.append(local) }
        NotificationCenter.default.addObserver(self, selector: #selector(changed),
                                               name: NSApplication.didUpdateNotification, object: NSApp)
    }
}
