import AppKit

/// What surrounds the product: an app that takes keys, a crowded menu bar, or one more screen. Everything here is gone
/// once the process ends.
@main @MainActor
enum Stage {
    static func main() {
        let arguments = CommandLine.arguments
        switch arguments.dropFirst().first {
        case "crowd": Crowd.start(count: Int(arguments[2])!)
        case "screen": Screen.start(scale: Int(arguments[2])!)
        default: Desk.start()
        }
        NSApp.run()
    }
}

/// A window with a text field, like the app that the user works in.
@MainActor
private enum Desk {
    private static let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)

    static func start() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let field = NSTextField(string: "")
        field.placeholderString = "Okineko の検証中です。数分お待ちください"
        field.frame = NSRect(x: 20, y: 100, width: 380, height: 40)
        window.title = ProcessInfo.processInfo.processName
        window.contentView?.addSubview(field)
        window.collectionBehavior = .fullScreenPrimary
        window.isReleasedWhenClosed = false
        let visible = NSScreen.screens[0].visibleFrame
        window.setFrameTopLeftPoint(CGPoint(x: visible.minX + 40, y: visible.maxY - 40))
        window.initialFirstResponder = field
        window.makeKeyAndOrderFront(nil)
        Commands.countKeys()
        Commands.listen { command in
            if let on = command["fullScreen"] as? Bool, on != window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            var state = Commands.describe(window)
            state["fullScreen"] = window.styleMask.contains(.fullScreen)
            state["active"] = app.isActive
            state["keys"] = Commands.keys
            return state
        }
    }
}

/// Status items that leave no room for one more.
@MainActor
private enum Crowd {
    private static var items: [NSStatusItem] = []

    static func start(count: Int) {
        NSApplication.shared.setActivationPolicy(.accessory)
        Commands.listen { command in
            while items.count < command["count"] as? Int ?? count {
                let item = NSStatusBar.system.statusItem(withLength: 90)
                item.button?.title = "検証 \(items.count + 1)"
                items.append(item)
            }
            return ["items": items.map { Commands.describe($0.button?.window) }]
        }
    }
}

/// A virtual screen of 1280 × 800 points that can also be 800 × 600.
@MainActor
private enum Screen {
    private static var display: CGVirtualDisplay?

    static func start(scale: Int) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let problem = connect(scale: scale)
        Commands.listen { command in
            guard let display, problem == nil else { return ["problem": problem ?? "仮想ディスプレイがない"] }
            var error = CGError.success
            if let origin = command["origin"] as? [Int] {
                error = configure { config in
                    // macOS can start with a new screen mirroring another one.
                    CGConfigureDisplayMirrorOfDisplay(config, display.displayID, kCGNullDirectDisplay)
                    return CGConfigureDisplayOrigin(config, display.displayID, Int32(origin[0]), Int32(origin[1]))
                }
            }
            if let size = command["size"] as? [Int] {
                let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
                let modes = CGDisplayCopyAllDisplayModes(display.displayID, options) as? [CGDisplayMode] ?? []
                guard let mode = modes.first(where: { $0.width == size[0] && $0.height == size[1] && $0.pixelWidth == size[0] * scale }) else {
                    return ["problem": "\(size) の表示モードがない \(modes.map { "\($0.width)x\($0.height)/\($0.pixelWidth)" })"]
                }
                error = configure { CGConfigureDisplayWithDisplayMode($0, display.displayID, mode, nil) }
            }
            let bounds = CGDisplayBounds(display.displayID)
            return ["id": Int(display.displayID), "bounds": Commands.numbers(bounds), "error": Int(error.rawValue),
                    "online": CGDisplayIsOnline(display.displayID) != 0, "active": CGDisplayIsActive(display.displayID) != 0]
        }
    }

    private static func connect(scale: Int) -> String? {
        guard NSClassFromString("CGVirtualDisplay") != nil else { return "この macOS には CGVirtualDisplay がない" }
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = .main
        descriptor.name = "Okineko 検証用"
        descriptor.maxPixelsWide = UInt32(1280 * scale)
        descriptor.maxPixelsHigh = UInt32(800 * scale)
        descriptor.sizeInMillimeters = CGSize(width: 338, height: 211)
        descriptor.vendorID = 0x4F4B
        descriptor.productID = UInt32(0x4E00 + scale)
        descriptor.serialNum = 78
        guard let display = CGVirtualDisplay(descriptor: descriptor) else { return "仮想ディスプレイを作れない" }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = scale == 1 ? 0 : 1
        // At 2x, macOS derives the 2x mode of a size from the mode with twice its pixels.
        settings.modes = Set([1, UInt32(scale)]).sorted().reversed().flatMap { factor in
            [CGVirtualDisplayMode(width: 1280 * factor, height: 800 * factor, refreshRate: 60),
             CGVirtualDisplayMode(width: 800 * factor, height: 600 * factor, refreshRate: 60)]
        }
        guard display.apply(settings) else { return "仮想ディスプレイの設定を適用できない" }
        self.display = display
        return nil
    }

    /// The arrangement lasts only as long as this process.
    private static func configure(_ change: (CGDisplayConfigRef?) -> CGError) -> CGError {
        var config: CGDisplayConfigRef?
        let begun = CGBeginDisplayConfiguration(&config)
        guard begun == .success else { return begun }
        let changed = change(config)
        guard changed == .success else {
            CGCancelDisplayConfiguration(config)
            return changed
        }
        return CGCompleteDisplayConfiguration(config, .forAppOnly)
    }
}
