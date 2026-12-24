import AppKit

/// Added to the test build of the product. Writes each use of the general pasteboard to standard error.
struct ReportedClipboard: ShelfClipboard {
    private var board: NSPasteboard { .general }

    var pasteboardItems: [NSPasteboardItem]? {
        Report.line("read items")
        return board.pasteboardItems
    }

    var types: [NSPasteboard.PasteboardType]? {
        Report.line("read types")
        return board.types
    }

    func clearContents() -> Int {
        Report.line("write clear")
        return board.clearContents()
    }

    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        let ok = board.setString(string, forType: type)
        Report.line("write string=\(Report.encoded(Data(string.utf8))) ok=\(ok)")
        return ok
    }
}

@MainActor
enum Report {
    static func line(_ message: String) {
        FileHandle.standardError.write(Data("report \(message)\n".utf8))
    }

    /// The samples are the test's own, so their contents can be compared byte for byte.
    static func encoded(_ data: Data) -> String { data.base64EncodedString() }

    static func state(_ cat: Cat) -> String {
        let items = cat.shelf.items
        let selected = cat.workbench.selectedIDs.map { id in items.firstIndex { $0.id == id } ?? -1 }
        return "items=\(items.count) selected=\(selected)"
    }

    static func paste(_ state: String, read: () -> Result<ShelfItem, InboundReader.PasteError>) -> Result<ShelfItem, InboundReader.PasteError> {
        line("paste begin access=\(access) \(state) \(focus)")
        let start = ContinuousClock.now
        let result = read()
        let time = Int((ContinuousClock.now - start) / .milliseconds(1))
        let outcome = switch result {
        case .success(let item): "added=\(item.url.pathExtension) contents=\((try? Data(contentsOf: item.url)).map(encoded) ?? "nil")"
        case .failure(let error): "refused=\(error)"
        }
        line("paste end ms=\(time) access=\(access) \(outcome) \(focus)")
        return result
    }

    /// Which window takes the keyboard, and when the app comes to the front and leaves it.
    static func observe() {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                let object = note.object.map { "\(type(of: $0))" } ?? "nil"
                MainActor.assumeIsolated {
                    line("focus \(name.rawValue) \(object) event=\(NSApp.currentEvent.map { "\($0.type.rawValue)" } ?? "nil")")
                }
            }
        }
    }

    static func after(_ state: String) { line("paste after \(state) \(focus)") }

    private static var focus: String {
        "front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil") key=\(NSApp.keyWindow != nil)"
    }

    private static var access: String {
        guard #available(macOS 15.4, *) else { return "unavailable" }
        return "\(NSPasteboard.general.accessBehavior.rawValue)"
    }
}
