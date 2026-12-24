import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var storage: TemporaryStorage?
    private let resultTermination = ResultTermination()
    private let updater = AppUpdater()
    private weak var shelf: ShelfController?
    var statusItemController: StatusItemController?
    /// The unit tests run inside this app. The app then leaves the user's shortcut and the
    /// files of another instance using the same container alone.
    private let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isHostingTests else { return }
        let log = DiagnosticLog("app")
        let storage: TemporaryStorage
        do {
            storage = try TemporaryStorage()
        } catch {
            log.error("Could not claim the shelf directory", error)
            NSApp.terminate(nil)
            return
        }
        self.storage = storage
        storage.removeAll()
        log.info("Launched")

        let preferences = Preferences()
        NSApp.appearance = preferences.appearance.value
        let shelf = ShelfController(storage: storage, transfers: resultTermination.transfers, store: makeWorkspaceStore(log))
        self.shelf = shelf
        shelf.layout = preferences.shelfLayout
        shelf.toolSettings = preferences.toolSettings
        shelf.hidesWhenEmpty = preferences.hidesWhenEmpty
        let shelfHotKey = GlobalHotKey(id: 1)
        shelfHotKey.onPress = { shelf.toggle(near: NSEvent.mouseLocation) }
        shelfHotKey.register(preferences.shelfHotKey)
        let keyboardHotKey = GlobalHotKey(id: 2)
        keyboardHotKey.onPress = { shelf.toggleKeyboard(near: NSEvent.mouseLocation) }
        keyboardHotKey.register(preferences.keyboardHotKey)

        let dragMonitor = GlobalDragMonitor(sensitivity: { preferences.shakeSensitivity })
        dragMonitor.onExternalDrag = { shelf.spreadCompany() }
        dragMonitor.onShake = { point in shelf.showForDrag(near: point) }
        dragMonitor.onShakenDragEnd = { point in shelf.dragEnded(at: point) }
        dragMonitor.onReset = { shelf.resetDrag() }
        dragMonitor.isOverShelf = { point in shelf.contains(point) }
        if preferences.isShakeEnabled { dragMonitor.start() }

        let statusItemController = StatusItemController(
            preferences: preferences, shelfHotKey: shelfHotKey, keyboardHotKey: keyboardHotKey, shelf: shelf, updater: updater)
        statusItemController.onShakeChanged = { enabled in
            enabled ? dragMonitor.start() : dragMonitor.stop()
        }
        shelf.onChange = { [weak statusItemController] in statusItemController?.update() }
        self.statusItemController = statusItemController
        updater.controller.startUpdater()
    }

    /// Without a place for them the app works as it does for someone who has no workspaces.
    private func makeWorkspaceStore(_ log: DiagnosticLog) -> WorkspaceStore? {
        do {
            return try WorkspaceStore()
        } catch {
            log.error("Could not find a place for the workspaces", error)
            return nil
        }
    }

    /// Opening the app again while it runs. This reaches the settings when the menu bar has no room for the cat (F19).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        statusItemController?.showSettings()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isHostingTests { return .terminateNow }
        if let shelf, !updater.allowsQuit(with: shelf) {
            return .terminateCancel
        }
        shelf?.cats.forEach { $0.content?.cancelZIPCreation() }
        return resultTermination.requestQuit()
    }

    func applicationWillTerminate(_ notification: Notification) {
        shelf?.finishWorkspaces()
        storage?.removeAll()
    }
}
