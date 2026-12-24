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
        guard restart != .confirming else { return false }
        let updating = restart == .requested
        defer { restart = .idle }
        shelf.finishNaming()
        let saved = shelf.save(reporting: false)
        let temporary = !shelf.hand.shelf.items.isEmpty || shelf.cats.contains(where: { $0.reader.pendingFileCount > 0 })
        guard !saved || updating && temporary else { return true }

        restart = .confirming
        let alert = NSAlert()
        if !saved {
            alert.messageText = "作業場の変更を保存できませんでした"
            alert.informativeText = "このまま終了すると、保存できなかった変更が失われることがあります。"
                + (temporary ? "手元の項目と受信中のファイルも失われます。" : "")
                + "キャンセルして保存先や Mac の空き容量を確認してください。"
        } else {
            let hasWorkspaces = shelf.cats.count > 1
            alert.messageText = hasWorkspaces ? "手元を空にして Okineko を再起動しますか？" : "シェルフを空にして Okineko を再起動しますか？"
            alert.informativeText = hasWorkspaces
                ? "アップデートのために再起動すると、手元の項目と受信中のファイルは失われます。作業場の項目と元のファイルは残ります。"
                : "アップデートのために再起動すると、シェルフの項目と受信中のファイルは失われます。元のファイルは残ります。"
        }
        alert.addButton(withTitle: "キャンセル").keyEquivalent = "\r"
        alert.addButton(withTitle: updating ? "再起動してアップデート" : "このまま終了")
        return present(alert) == .alertSecondButtonReturn
    }
}
