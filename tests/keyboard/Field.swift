import AppKit
import Carbon.HIToolbox

/// The other app: a text view that tells what was typed into it, including text the input method has not settled yet.
@main @MainActor
enum Field {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Okineko の検証 入力欄"
        window.setFrameTopLeftPoint(NSPoint(x: 40, y: NSScreen.screens[0].frame.maxY - 80))
        let text = Text(frame: window.contentView!.bounds)
        text.autoresizingMask = [.width, .height]
        text.font = .systemFont(ofSize: 20)
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticTextCompletionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.inlinePredictionType = .no
        window.contentView!.addSubview(text)

        let menu = NSMenu()
        let titles: [(String, Selector, String)] = [("すべてを選択", #selector(NSText.selectAll), "a"), ("合図", #selector(Text.signal), "j")]
        for title in ["Field", "編集"] {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            item.submenu = NSMenu(title: title)
        }
        for (title, action, key) in titles { menu.items[1].submenu!.addItem(withTitle: title, action: action, keyEquivalent: key) }
        app.mainMenu = menu

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            // What the user types is not written down.
            let isSent = $0.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x4F4B_4944
            line("key", isSent ? ["code": Int($0.keyCode)] : [:])
            return $0
        }
        DistributedNotificationCenter.default().addObserver(
            text, selector: #selector(Text.take), name: .init(Bundle.main.bundleIdentifier! + ".command"),
            object: nil, suspensionBehavior: .deliverImmediately)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(text)
        app.activate()
        let rect = window.convertToScreen(text.convert(text.bounds, to: nil))
        line("ready", ["x": rect.midX, "y": NSScreen.screens[0].frame.maxY - rect.midY])
        withExtendedLifetime(window) { app.run() }
    }

    nonisolated static func line(_ event: String, _ values: [String: Any] = [:]) {
        var values = values
        values["event"] = event
        values["time"] = CACurrentMediaTime()
        let data = try! JSONSerialization.data(withJSONObject: values, options: .sortedKeys)
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}

private final class Text: NSTextView {
    /// Selecting an input source from an app that has no window in front does not reach the text being typed.
    @objc func take(_ note: Notification) {
        guard let command = note.object as? String else { return }
        let words = command.split(separator: " ").map(String.init)
        switch words[0] {
        case "clear":
            inputContext?.discardMarkedText()
            unmarkText()
            string = ""
        case "source":
            let filter = [kTISPropertyInputSourceID as String: words[1]] as CFDictionary
            // Only among the enabled ones.
            if let source = (TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource])?.first {
                TISSelectInputSource(source)
            }
        default: break
        }
        report()
    }

    @objc func signal(_ sender: Any?) { Field.line("shortcut") }

    private func report() {
        let marked = markedRange()
        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let id = TISGetInputSourceProperty(current, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
        Field.line("state", [
            "text": string, "marked": hasMarkedText() ? (string as NSString).substring(with: marked) : "",
            "selected": selectedRange().length, "source": id ?? "", "active": NSApp.isActive,
        ])
    }
}
