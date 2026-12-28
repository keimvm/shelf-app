import Carbon.HIToolbox

/// A system-wide shortcut. `RegisterEventHotKey` works in the sandbox and needs no Accessibility
/// permission (N3), unlike a global key-down monitor.
@MainActor
final class GlobalHotKey {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// The registered combination. Nil when none is set or the system refused it.
    private(set) var hotKey: HotKey?

    private let id: UInt32
    private static let signature = OSType(0x5368_6C66) // "Shlf"
    private var release: (() -> Void)?
    private var handler: EventHandlerRef?

    /// `id` tells the shortcuts of the app apart.
    init(id: UInt32) {
        self.id = id
        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var key = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &key)
            let globalHotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData!).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            return MainActor.assumeIsolated {
                // Every shortcut of the app comes to every handler until one takes it.
                guard key.signature == GlobalHotKey.signature, key.id == globalHotKey.id else {
                    return OSStatus(eventNotHandledErr)
                }
                if pressed { globalHotKey.onPress?() } else { globalHotKey.onRelease?() }
                return noErr
            }
        }, events.count, events, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    isolated deinit {
        register(nil)
        RemoveEventHandler(handler)
    }

    /// Asks the system for a combination and returns how to give it back, or nil when it was refused. The tests replace
    /// this and leave the shortcuts of the user alone (N8).
    var claim: (HotKey, EventHotKeyID) -> (() -> Void)? = { hotKey, id in
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(hotKey.keyCode), hotKey.carbonModifiers, id, GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return nil }
        return { UnregisterEventHotKey(reference) }
    }

    /// Replaces the registered combination. Returns false when the system refuses `hotKey` (for example,
    /// another app has registered it); nothing is registered then.
    @discardableResult
    func register(_ hotKey: HotKey?) -> Bool {
        release?()
        release = nil
        self.hotKey = nil
        guard let hotKey else { return true }

        release = claim(hotKey, EventHotKeyID(signature: Self.signature, id: id))
        guard release != nil else { return false }
        self.hotKey = hotKey
        return true
    }
}
