import AppKit

/// The app that macOS starts for a file of the `network` trial. It stays in the background, reads the file in its own
/// sandbox, and leaves the text on a pasteboard for Probe.
@main @MainActor
final class Opener: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = Opener()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // Quitting while a server keeps a read waiting is not possible, so nothing else shares this process.
        let text = urls.map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "unreadable" }.joined(separator: "\n")
        let board = NSPasteboard(name: .init(Bundle.main.bundleIdentifier!))
        board.clearContents()
        board.setString(text, forType: .string)
        application.terminate(nil)
    }
}
