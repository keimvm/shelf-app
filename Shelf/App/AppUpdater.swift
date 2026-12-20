import AppKit
import Sparkle

@MainActor
final class AppUpdater: NSObject, SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    private(set) lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    var onChange: (() -> Void)?
    private(set) var availableVersion: String? {
        didSet { if availableVersion != oldValue { onChange?() } }
    }

    private enum Restart { case idle, requested, confirming }
    private var restart = Restart.idle

    var checksAutomatically: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        if !handleShowingUpdate { availableVersion = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        availableVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
        if restart == .requested { restart = .idle }
    }

    // Sparkle asks again on retry, but sends updaterWillRelaunchApplication only once.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        guard restart == .idle else { return false }
        restart = .requested
        return true
    }

    func allowsQuit(
        with shelf: ShelfController, present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    ) -> Bool {
        guard restart == .requested else { return restart == .idle }
        defer { restart = .idle }
        guard !shelf.shelf.items.isEmpty || shelf.reader.pendingFileCount > 0 else { return true }

        restart = .confirming
        let alert = NSAlert()
        alert.messageText = "シェルフを空にして Okineko を再起動しますか？"
        alert.informativeText = "アップデートのために再起動すると、シェルフの項目と受信中のファイルは失われます。元のファイルは残ります。"
        alert.addButton(withTitle: "キャンセル").keyEquivalent = "\r"
        alert.addButton(withTitle: "再起動してアップデート")
        return present(alert) == .alertSecondButtonReturn
    }
}
