import AppKit
import Testing
@testable import Shelf

/// The app as a launch starts it, with settings, shortcuts and workspaces of its own (N8). Tests tell
/// `session.dragMonitor` about drags in other apps and control the button state used for Esc separately.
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
        session.escapeShortcut.isLeftButtonDown = { false }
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

    /// Simulates this app's bindings and combinations the system refuses to register.
    @MainActor
    final class Shortcuts {
        private var bindings: [(key: HotKey, owner: () -> GlobalHotKey?)]
        var taken: [HotKey] { bindings.map(\.key) }

        init(taken: [HotKey]) { bindings = taken.map { ($0, { nil }) } }

        func owner(of key: HotKey) -> GlobalHotKey? { bindings.first { $0.key == key }?.owner() }

        func press(_ key: HotKey) {
            let hotKey = owner(of: key)
            hotKey?.onPress?()
            hotKey?.onRelease?()
        }

        func makeHotKey(id: UInt32) -> GlobalHotKey {
            let globalHotKey = GlobalHotKey(id: id)
            globalHotKey.claim = { [self, weak globalHotKey] hotKey, _ in
                guard !taken.contains(hotKey) else { return nil }
                bindings.append((hotKey, { [weak globalHotKey] in globalHotKey }))
                return { [self] in bindings.removeAll { $0.key == hotKey } }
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
