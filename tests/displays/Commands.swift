import AppKit

/// Answers each line of standard input, a JSON object, with one on standard output. The app ends with its input, so
/// nothing is left behind when the driver is gone.
@MainActor
enum Commands {
    static func listen(_ answer: @escaping @MainActor ([String: Any]) -> [String: Any]) {
        Thread.detachNewThread {
            while let line = readLine() {
                DispatchQueue.main.async {
                    let command = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                    let reply = try! JSONSerialization.data(withJSONObject: answer(command ?? [:]))
                    FileHandle.standardOutput.write(reply + Data("\n".utf8))
                }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
            sleep(3)
            exit(1)
        }
    }

    /// The key that shows where the keyboard is. F18 does nothing in most apps, should it end up elsewhere.
    private(set) static var keys = 0
    static func countKeys() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 79 { keys += 1 }
            return event
        }
    }

    static func describe(_ window: NSWindow?) -> [String: Any] {
        guard let window else { return ["exists": false] }
        return ["exists": true, "number": window.windowNumber, "frame": numbers(window.frame), "visible": window.isVisible,
                "minimized": window.isMiniaturized, "key": window.isKeyWindow, "activeSpace": window.isOnActiveSpace,
                "seen": window.occlusionState.contains(.visible), "level": window.level.rawValue]
    }

    static func numbers(_ rect: CGRect) -> [Double] { [rect.minX, rect.minY, rect.width, rect.height].map(Double.init) }
}
