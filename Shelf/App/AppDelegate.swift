import AppKit
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let storage = TemporaryStorage()
    private let resultTermination = ResultTermination()
    private weak var shelf: ShelfController?
    private var statusItemController: StatusItemController?
    /// The unit tests run inside this app. The app then leaves the user's shortcut and the
    /// files of another instance using the same container alone.
    private let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    // At launch AppKit can deliver open requests before applicationDidFinishLaunching.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !isHostingTests else { return }
        Logger(subsystem: "dev.keimvm.Shelf", category: "app").info("Launched")

        // Files left by a previous run that did not quit normally (F9).
        storage.removeAll()

        let preferences = Preferences()
        NSApp.appearance = preferences.appearance.value
        let shelf = ShelfController(storage: storage, transfers: resultTermination.transfers)
        self.shelf = shelf
        shelf.layout = preferences.shelfLayout
        shelf.toolSettings = preferences.toolSettings
        shelf.hidesWhenEmpty = preferences.hidesWhenEmpty
        let shelfHotKey = GlobalHotKey()
        shelfHotKey.onPress = { shelf.toggle(near: NSEvent.mouseLocation) }
        shelfHotKey.register(preferences.shelfHotKey)

        let dragMonitor = GlobalDragMonitor(sensitivity: { preferences.shakeSensitivity })
        dragMonitor.onShake = { point in shelf.show(near: point) }
        dragMonitor.isOverShelf = { point in shelf.contains(point) }
        if preferences.isShakeEnabled { dragMonitor.start() }

        let statusItemController = StatusItemController(preferences: preferences, shelfHotKey: shelfHotKey, shelf: shelf)
        statusItemController.onShakeChanged = { enabled in
            enabled ? dragMonitor.start() : dragMonitor.stop()
        }
        shelf.onChange = { [weak statusItemController] in statusItemController?.update() }
        self.statusItemController = statusItemController
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isHostingTests else { return }
        let service = Bundle.main.bundleURL.appending(path: "Contents/Helpers/OkinekoFinderService.app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at: service, configuration: configuration) { _, error in
            if let error {
                Logger(subsystem: "dev.keimvm.Shelf", category: "app")
                    .error("Could not start Finder service: \((error as NSError).code)")
            }
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        shelf?.openFiles(urls, near: NSEvent.mouseLocation)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isHostingTests { return .terminateNow }
        shelf?.viewController?.cancelZIPCreation()
        return resultTermination.requestQuit()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !isHostingTests { storage.removeAll() }
    }
}
