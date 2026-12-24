import AppKit

// No main nib: the app has no windows of its own until a shelf is opened.
let delegate = AppDelegate { storage, termination in
    AppSession.start(storage: storage, termination: termination, clipboard: { NSPasteboard.general })
}
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
