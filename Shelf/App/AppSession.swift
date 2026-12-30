import AppKit

/// The objects that live together from a successful launch to termination.
@MainActor
struct AppSession {
    let shelf: ShelfController
    let menu: StatusItemController
    let updater: AppUpdater
    let shelfHotKey: GlobalHotKey
    let keyboardHotKey: GlobalHotKey
    let escapeShortcut: EscapeShortcut
    let dragMonitor: GlobalDragMonitor

    static func start(storage: TemporaryStorage, termination: AppTermination, clipboard: @escaping () -> any ShelfClipboard,
                      preferences: Preferences = Preferences(), store: WorkspaceStore? = makeWorkspaceStore(),
                      clock: MainClock = MainClock(), makeHotKey: (UInt32) -> GlobalHotKey = { GlobalHotKey(id: $0) },
                      dragChangeCount: (() -> Int)? = nil) -> Self {
        NSApp.appearance = preferences.appearance.value
        let shelf = ShelfController(storage: storage, transfers: termination.transfers, store: store, clock: clock,
                                    previewFolders: preferences.previewFolders, clipboard: clipboard)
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
        dragMonitor.onDragLocation = { shelf.followDrag(at: $0) }
        dragMonitor.onShake = { point in shelf.showForDrag(near: point) }
        dragMonitor.onShakenDragEnd = { point in shelf.dragEnded(at: point) }
        dragMonitor.onReset = { shelf.resetDrag() }
        dragMonitor.isOverShelf = { point in shelf.contains(point) }
        if preferences.isShakeEnabled { dragMonitor.start() }

        let menu = StatusItemController(shelf: shelf, shelfHotKey: shelfHotKey, updater: updater) {
            SettingsWindow(preferences: preferences, shelf: shelf, shelfHotKey: shelfHotKey,
                           keyboardHotKey: keyboardHotKey, updater: updater) { enabled in
                enabled ? dragMonitor.start() : dragMonitor.stop()
            }
        }
        let escape = EscapeShortcut(shelf: shelf, shortcut: makeHotKey(3))
        shelf.onChange = { [weak menu, weak escape] in
            escape?.update()
            menu?.update()
        }
        return Self(shelf: shelf, menu: menu, updater: updater, shelfHotKey: shelfHotKey, keyboardHotKey: keyboardHotKey,
                    escapeShortcut: escape, dragMonitor: dragMonitor)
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
