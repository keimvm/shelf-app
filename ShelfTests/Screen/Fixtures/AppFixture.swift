import AppKit
import Testing
@testable import Shelf

/// The app as a launch starts it, with settings, shortcuts and workspaces of its own (N8). Nothing watches the mouse
/// unless a test turns the shake on, so the drags in other apps are told to `session.dragMonitor`.
@MainActor
class AppFixture {
    let files = TestFiles()
    let clipboard = TestClipboard()
    let time = TestClock()
    let termination = AppTermination()
    let shortcuts: Shortcuts
    let defaults = TestDefaults()
    let preferences: Preferences
    let session: AppSession
    /// What the next launch finds of the workspaces.
    var reopenedStore: WorkspaceStore { WorkspaceStore(folder: Self.workspaces(in: files)) }
    /// Where the shake happens.
    let point = CGPoint(x: testScreen.minX + 80, y: testScreen.midY)
    var controller: ShelfController { session.shelf }
    var shelf: Shelf { controller.current.shelf }
    var pocket: PocketView { controller.viewController!.pocket }
    var overShelf: CGPoint { CGPoint(x: point.x + ShelfController.gap + 60, y: point.y) }

    /// `choose` makes the settings that the app finds, and other apps already have the shortcuts in `taken`.
    init(taken: [HotKey] = [], _ choose: (Preferences) -> Void = { _ in }) {
        shortcuts = Shortcuts(taken: taken)
        preferences = Preferences(defaults: defaults)
        preferences.isShakeEnabled = false
        choose(preferences)
        session = AppSession.start(
            storage: files.storage, termination: termination, clipboard: { [clipboard] in clipboard }, preferences: preferences,
            store: WorkspaceStore(folder: Self.workspaces(in: files)), clock: time.clock,
            makeHotKey: shortcuts.makeHotKey, dragChangeCount: { [clipboard] in clipboard.board.changeCount })
        controller.motion.reducesMotion = { true }
    }

    private static func workspaces(in files: TestFiles) -> URL { files.storage.root.appendingPathComponent("Okineko") }

    isolated deinit {
        session.dragMonitor.stop()
        session.menu.settings?.close()
        controller.hide()
        controller.cats.forEach { $0.shelf.releaseAccess() }
        NSApp.appearance = nil
    }

    /// Stands in for the shortcuts of the system, where a combination can be registered only once.
    @MainActor
    final class Shortcuts {
        private(set) var taken: [HotKey]

        init(taken: [HotKey]) { self.taken = taken }

        func makeHotKey(id: UInt32) -> GlobalHotKey {
            let globalHotKey = GlobalHotKey(id: id)
            globalHotKey.claim = { [self] hotKey, _ in
                guard !taken.contains(hotKey) else { return nil }
                taken.append(hotKey)
                return { [self] in taken.removeAll { $0 == hotKey } }
            }
            return globalHotKey
        }
    }

    // MARK: Drags in other apps

    /// Presses the button in another app and drags `item`, or a text, from there. The shake ends at `point`.
    func beginDrag(of item: NSPasteboardItem? = nil, shaking: Bool = true) {
        let monitor = session.dragMonitor
        monitor.handle(.down, at: point, time: 0, inThisApp: false)
        clipboard.board.clearContents()
        if let item {
            #expect(clipboard.board.writeObjects([item]))
        } else {
            clipboard.board.setString("Dropped", forType: .string)
        }
        for step in 1...(shaking ? 6 : 1) {
            monitor.handle(.dragged, at: CGPoint(x: point.x - CGFloat(step % 2) * 60, y: point.y), time: Double(step) * 0.05, inThisApp: false)
        }
    }

    func release(at point: CGPoint) {
        session.dragMonitor.handle(.up, at: point, time: 1, inThisApp: false)
    }

    /// What AppKit tells the cat about that drag.
    func drag(over point: CGPoint, sequence: Int = 1) -> TestDrag {
        TestDrag(clipboard.board, at: pocket.window!.convertPoint(fromScreen: point), sequence: sequence)
    }
}
