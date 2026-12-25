import AppKit

/// The objects that live together from a successful launch to termination.
@MainActor
struct AppSession {
    let shelf: ShelfController
    let menu: StatusItemController
    let updater: AppUpdater
    let shelfHotKey: GlobalHotKey
    let keyboardHotKey: GlobalHotKey
    let dragMonitor: GlobalDragMonitor

    static func start(storage: TemporaryStorage, termination: AppTermination, clipboard: @escaping () -> any ShelfClipboard,
                      preferences: Preferences = Preferences(), store: WorkspaceStore? = makeWorkspaceStore(),
                      clock: MainClock = MainClock(), makeHotKey: (UInt32) -> GlobalHotKey = { GlobalHotKey(id: $0) },
                      dragChangeCount: (() -> Int)? = nil) -> Self {
        NSApp.appearance = preferences.appearance.value
        let shelf = ShelfController(storage: storage, transfers: termination.transfers, store: store, clock: clock,
                                    clipboard: clipboard)
        preferences.apply(to: shelf)
        let updater = AppUpdater(termination: termination)
        let shelfHotKey = makeHotKey(1)
        shelfHotKey.onPress = { shelf.toggle(near: NSEvent.mouseLocation) }
        shelfHotKey.register(preferences.shelfHotKey)
        let keyboardHotKey = makeHotKey(2)
        keyboardHotKey.onPress = { shelf.toggleKeyboard(near: NSEvent.mouseLocation) }
        keyboardHotKey.register(preferences.keyboardHotKey)

        let dragMonitor = GlobalDragMonitor(sensitivity: { preferences.shakeSensitivity }, dragChangeCount: dragChangeCount)
        dragMonitor.onExternalDrag = { shelf.spreadCompany() }
        dragMonitor.onShake = { point in shelf.showForDrag(near: point) }
        dragMonitor.onShakenDragEnd = { point in shelf.dragEnded(at: point) }
        dragMonitor.onReset = { shelf.resetDrag() }
        dragMonitor.isOverShelf = { point in shelf.contains(point) }
        if preferences.isShakeEnabled { dragMonitor.start() }

        let menu = StatusItemController(
            preferences: preferences, shelfHotKey: shelfHotKey, keyboardHotKey: keyboardHotKey, shelf: shelf, updater: updater)
        menu.onShakeChanged = { enabled in
            enabled ? dragMonitor.start() : dragMonitor.stop()
        }
        shelf.onChange = { [weak menu] in menu?.update() }
        return Self(shelf: shelf, menu: menu, updater: updater, shelfHotKey: shelfHotKey, keyboardHotKey: keyboardHotKey,
                    dragMonitor: dragMonitor)
    }

    /// Without a place for them the app works as it does for someone who has no workspaces.
    static func makeWorkspaceStore() -> WorkspaceStore? {
        do {
            return try WorkspaceStore()
        } catch {
            DiagnosticLog("app").error("Could not find a place for the workspaces", error)
            return nil
        }
    }
}
