import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var storage: TemporaryStorage?
    private let termination = AppTermination()
    typealias Launch = @MainActor (TemporaryStorage, AppTermination) -> AppSession?
    private let launch: Launch
    var session: AppSession?

    init(launch: @escaping Launch) {
        self.launch = launch
    }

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

        session = launch(storage, termination)
        session?.updater.controller.startUpdater()
    }

    /// Opening the app again while it runs. This reaches the settings when the menu bar has no room for the cat (F19).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        session?.menu.showSettings()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isHostingTests { return .terminateNow }
        return termination.requestQuit(with: session?.shelf)
    }

    func applicationWillTerminate(_ notification: Notification) {
        session?.shelf.workspaces.finish()
        storage?.removeAll()
    }
}
