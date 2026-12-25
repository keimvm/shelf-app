import AppKit
import Carbon.HIToolbox

/// Added to a copy of the product. Lets the driver call what the pointer and the menu would, without touching them.
@MainActor
enum Remote {
    private static var shelf: ShelfController!
    private static var menu: StatusItemController!
    private static let shortcut = HotKey(keyCode: UInt16(kVK_F19), modifiers: [.control, .option, .command])
    private static var registered = false
    private static var presses = 0

    /// Every launch starts from the same settings. ⌃⌥⌘F19 stays clear of the shortcut of an installed Okineko.
    static func prepare(_ preferences: Preferences) {
        preferences.isShakeEnabled = false
        preferences.shelfHotKey = shortcut
        preferences.shelfLayout = ShelfLayout()
    }

    static func start(_ shelf: ShelfController, _ menu: StatusItemController, _ hotKey: GlobalHotKey) {
        // A copy opened through Launch Services has no input and runs like the product.
        guard ProcessInfo.processInfo.environment["OKINEKO_DISPLAYS"] != nil else { return }
        self.shelf = shelf
        self.menu = menu
        registered = hotKey.hotKey == shortcut
        let toggle = hotKey.onPress
        hotKey.onPress = {
            presses += 1
            toggle?()
        }
        Commands.countKeys()
        Commands.listen(answer)
    }

    private static func answer(_ command: [String: Any]) -> [String: Any] {
        func number(_ key: String) -> CGFloat { command[key] as? CGFloat ?? 0 }
        let point = CGPoint(x: number("x"), y: number("y"))
        let settings = menu.settings?.window
        switch command["do"] as? String {
        case "show": shelf.show(near: point)
        case "toggleAtPointer": shelf.toggle(near: NSEvent.mouseLocation)
        case "hide": shelf.hide()
        case "layout":
            shelf.layout = ShelfLayout(columns: Int(number("columns")), cardSize: .init(rawValue: command["size"] as! String)!)
        case "fill": fill()
        case "selectAll":
            shelf.open()
            if shelf.viewController?.footer.selectAllButton.title == "全選択" { shelf.viewController?.footer.selectAllButton.performClick(nil) }
        case "press": press(command["title"] as! String)
        case "quickLook": find(ShelfDragOriginView.self) { $0.onQuickLook != nil }?.onQuickLook?()
        case "open": shelf.open()
        case "opacity": for window in windows { window.alphaValue = number("value") }
        case "settings": menu.showSettings()
        case "placeSettings": settings?.setFrameOrigin(point)
        case "minimizeSettings": settings?.performMiniaturize(nil)
        case "closeSettings": settings?.close()
        case "sweep": return sweep()
        default: break
        }
        return state()
    }

    /// The cat and the shelf that opens from it.
    private static var windows: [NSWindow] {
        [shelf.viewController?.pocket.window, shelf.viewController?.view.window].compactMap(\.self)
    }

    private static func state() -> [String: Any] {
        var shown = Commands.describe(shelf.isOpen ? shelf.viewController?.view.window : shelf.viewController?.pocket.window)
        shown["visible"] = shelf.isVisible
        if let view = shelf.viewController {
            shown["columns"] = view.shelfLayout.columns
            shown["size"] = view.shelfLayout.cardSize.rawValue
            shown["needs"] = [view.panelSize.width, view.panelSize.height].map(Double.init)
            shown["selected"] = view.selectedIDs.count
            shown["text"] = find(NSTextView.self) { _ in true }?.string ?? ""
        }
        let item = menu.statusItem.button?.window
        return [
            "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "", "active": NSApp.isActive,
            "screens": NSScreen.screens.map { screen in
                ["name": screen.localizedName, "id": screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int ?? 0,
                 "frame": Commands.numbers(screen.frame), "visible": Commands.numbers(screen.visibleFrame),
                 "scale": Double(screen.backingScaleFactor), "notch": Double(screen.safeAreaInsets.top)] as [String: Any]
            },
            "separateSpaces": NSScreen.screensHaveSeparateSpaces,
            "main": NSScreen.main.map { Commands.numbers($0.frame) } ?? [],
            "pointer": [NSEvent.mouseLocation.x, NSEvent.mouseLocation.y].map(Double.init),
            "keys": Commands.keys, "shelf": shown, "preview": Commands.describe(shelf.viewController?.quickLookPanel),
            "shortcutRegistered": registered, "shortcutPresses": presses,
            "settings": Commands.describe(menu.settings?.window), "menuItem": Commands.describe(item),
            "saved": [shelf.layout.columns, shelf.layout.cardSize.rawValue] as [Any],
        ]
    }

    private static func fill() {
        guard shelf.current.shelf.items.isEmpty else { return }
        let storage = shelf.current.storage
        shelf.current.shelf.append((1...3).map { .generated(try! storage.write(Data("資料 \($0)\n本文".utf8), named: "資料 \($0).txt"), .text) })
        shelf.current.shelf.append([.generated(try! storage.write(Data("受信".utf8), named: "受信.txt"), .promise)])
    }

    private static func press(_ title: String) {
        find(NSButton.self) { ($0.accessibilityLabel() ?? "").hasPrefix(title) || $0.title.hasPrefix(title) }?.performClick(nil)
    }

    private static func find<View: NSView>(_ type: View.Type, where matches: @escaping (View) -> Bool) -> View? {
        func search(_ view: NSView) -> View? {
            if let view = view as? View, !view.isHidden, matches(view) { return view }
            return view.subviews.lazy.compactMap(search).first
        }
        return shelf.viewController.flatMap { search($0.view) }
    }

    /// Shows the shelf at the edges of every screen and checks that it stays in the visible part of that screen.
    /// It is transparent meanwhile.
    private static func sweep() -> [String: Any] {
        let saved = shelf.layout
        shelf.show(near: NSScreen.screens[0].visibleFrame.center)
        let windows = windows
        guard windows.count == 2 else { return ["count": 0, "misses": ["シェルフがない"]] }
        let opacity = windows[0].alphaValue
        for window in windows { window.alphaValue = 0 }
        defer {
            shelf.hide()
            shelf.motion.finish()
            for window in windows { window.alphaValue = opacity }
            shelf.layout = saved
        }
        var count = 0, misses: [String] = [], outside: [String] = []
        for layout in [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout(), ShelfLayout(columns: 6, cardSize: .large)] {
            shelf.layout = layout
            for screen in NSScreen.screens {
                let frame = screen.frame
                for x in [frame.minX, frame.minX + 0.5, frame.midX, frame.maxX - 0.5, frame.maxX] {
                    for y in [frame.minY, frame.minY + 0.5, frame.midY, frame.maxY - 0.5, frame.maxY] {
                        let point = CGPoint(x: x, y: y)
                        shelf.hide()
                        shelf.show(near: point)
                        // The edges themselves can belong to the next screen or to none.
                        let owner = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
                        let allowed = owner.map { [$0] } ?? NSScreen.screens.filter { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
                        count += 1
                        if owner == nil { outside.append("\(point)") }
                        func fits(_ window: NSWindow) -> Bool { allowed.contains { $0.visibleFrame.contains(window.frame) } }
                        if !fits(windows[0]) { misses.append("たたんだ状態 \(point) \(windows[0].frame)") }
                        shelf.open()
                        for window in windows where !fits(window) {
                            misses.append("\(layout.columns) \(layout.cardSize.rawValue) \(point) \(window.frame)")
                        }
                    }
                }
            }
        }
        return ["count": count, "misses": misses, "outside": outside]
    }
}
