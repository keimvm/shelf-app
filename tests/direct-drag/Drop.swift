import AppKit
import CryptoKit
import WebKit

/// Drops generated files, or originals, on another app through the product's own drag, without a pressed mouse button.
/// `apps.py` starts one process per drop, and the one with the web page that receives them.
@main @MainActor
private enum Drop {
    static func main() throws {
        setlinebuf(stdout)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let role: AnyObject
        if CommandLine.arguments[1] == "web" {
            role = WebReceiver()
        } else {
            guard let id = Bundle.main.bundleIdentifier, id.hasPrefix("dev.keimvm.DirectDrag."),
                  FileManager.default.temporaryDirectory.pathComponents.contains(id) else { fatalError("unexpected sandbox") }
            role = try Sender()
        }
        withExtendedLifetime(role) { app.run() }
    }

    nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Sending

    @MainActor final class Sender {
        private let controller: ShelfController
        private var files: [(path: String, url: URL, before: [Int])] = []
        private var end: ContinuousClock.Instant?
        private let pointer = CGEvent(source: nil)!.location
        private let screenHeight = NSScreen.screens[0].frame.height
        /// Stands in for the asset that the opening animation draws.
        private let paw = NSImage(size: NSSize(width: 64, height: 64))
        private let originals = FileManager.default.temporaryDirectory.appendingPathComponent("originals." + UUID().uuidString)
        private let sendsOriginals = CommandLine.arguments[2] == "originals"

        init() throws {
            paw.setName("CatPaw")
            let storage = TemporaryStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            controller = ShelfController(storage: storage)
            controller.hidesWhenEmpty = false
            func contents() -> Data { Data((0..<2_000_003).map { _ in UInt8.random(in: 0...255) }) }
            var items: [GeneratedFile] = []
            if sendsOriginals {
                try FileManager.default.createDirectory(at: originals.appendingPathComponent("third"), withIntermediateDirectories: true)
                for (name, final) in [("first.bin", "first.bin"), ("second.bin", "moved.bin"), ("third/a.bin", "third/a.bin")] {
                    let data = contents()
                    try data.write(to: originals.appendingPathComponent(name))
                    print("sent", final, Drop.digest(data))
                }
                controller.shelf.append(["first.bin", "second.bin", "third"].map {
                    .file(FileReference(url: originals.appendingPathComponent($0)))
                })
            } else {
                for name in ["first.bin", "second.bin"] {
                    items.append(try storage.write(contents(), named: name))
                    files.append((name, items.last!.url, []))
                }
            }
            if CommandLine.arguments[2] == "package" {
                let package = try storage.makeFolder().appendingPathComponent("note.rtfd", isDirectory: true)
                try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
                for name in ["a.bin", "b.bin"] {
                    try contents().write(to: package.appendingPathComponent(name))
                    files.append(("note.rtfd/" + name, package.appendingPathComponent(name), []))
                }
                items.append(GeneratedFile(url: package))
                try storage.record(items.last!)
            }
            for file in files { print("sent", file.path, Drop.digest(try Data(contentsOf: file.url))) }
            if !sendsOriginals { controller.shelf.append(items.map { .generated($0, .promise) }) }

            let earlier = Set(Self.windows().map(\.id))
            print("ready")
            DispatchQueue.global().async { @Sendable [self] in
                let owner = Int32(readLine()!)!
                DispatchQueue.main.async { self.findWindow(of: owner, except: earlier, tries: 40, last: nil) }
                // Closing the pipe ends the run.
                _ = readLine()
                DispatchQueue.main.async { self.finish() }
            }
        }

        private struct Window: Equatable {
            let id, layer: Int
            let owner: Int32
            let name: String
            let frame: CGRect
        }

        /// Front to back, in global coordinates from the top left.
        private static func windows() -> [Window] {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
            return list.map {
                Window(id: $0[kCGWindowNumber as String] as! Int, layer: $0[kCGWindowLayer as String] as! Int,
                       owner: $0[kCGWindowOwnerPID as String] as! Int32, name: $0[kCGWindowOwnerName as String] as? String ?? "",
                       frame: CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary)!)
            }
        }

        private func findWindow(of owner: Int32, except earlier: Set<Int>, tries: Int, last: Window?) {
            let windows = Self.windows()
            let window = windows.first { $0.owner == owner && !earlier.contains($0.id) && $0.layer == 0 && $0.frame.height > 150 }
            guard let window, window == last else {
                guard tries > 0 else { return fail("the window did not appear") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.findWindow(of: owner, except: earlier, tries: tries - 1, last: window) }
                return
            }
            // Away from the sidebar and the toolbar.
            let target = CGPoint(x: window.frame.minX + window.frame.width * 0.7, y: window.frame.minY + window.frame.height * 0.7)
            let front = windows.first { $0.frame.contains(target) && (0..<20).contains($0.layer) }
            guard front == window else { return fail("\(front?.name ?? "nothing") covers the window") }
            drag(to: target)
        }

        /// Starts the drag from the shelf, then moves and releases it with events of this process only.
        private func drag(to target: CGPoint) {
            controller.show(near: NSPoint(x: 0, y: 0))
            let panel = controller.viewController!.view.window!
            let origin = controller.viewController!.view.subviews.compactMap { $0 as? ShelfDragOriginView }.first!
            let before = files.map { $0.url }
            origin.onDragOut!(event(.leftMouseDragged, at: NSPoint(x: panel.frame.width / 2, y: 20), window: panel.windowNumber))
            panel.orderOut(nil)
            if sendsOriginals {
                // Another file takes the name of an original that moves before the drop.
                let second = originals.appendingPathComponent("second.bin")
                try! FileManager.default.moveItem(at: second, to: originals.appendingPathComponent("moved.bin"))
                try! Data("another file".utf8).write(to: second)
            }
            for index in files.indices { files[index].before = Self.trace(before[index]) }
            for step in 0...10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + Double(step) * 0.1) {
                    CGWarpMouseCursorPosition(target)
                    let type: NSEvent.EventType = step < 10 ? .leftMouseDragged : .leftMouseUp
                    NSApp.postEvent(self.event(type, at: NSPoint(x: target.x, y: self.screenHeight - target.y), window: 0), atStart: false)
                }
            }
            let start = ContinuousClock.now
            var used: Set<String> = [], gone: Set<String> = []
            Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [self] _ in
                MainActor.assumeIsolated {
                    if end == nil {
                        guard controller.shelf.items.isEmpty else {
                            if .now - start > .seconds(20) { fail("the drop was not accepted") }
                            return
                        }
                        end = .now
                        CGWarpMouseCursorPosition(pointer)
                        print("accepted")
                    }
                    let seconds = Int((.now - end!) / .seconds(1))
                    for file in files where !gone.contains(file.path) {
                        let now = Self.trace(file.url)
                        if now.isEmpty {
                            gone.insert(file.path)
                            print("gone", file.path, seconds)
                        } else if now != file.before, used.insert(file.path).inserted {
                            print("used", file.path, seconds, now[2] == file.before[2] ? "read" : "cloned")
                        }
                    }
                }
            }
        }

        private func event(_ type: NSEvent.EventType, at point: NSPoint, window: Int) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }

        /// The access time and the clone count, or nothing once the file is gone. Only looks, so that the product's own
        /// marks stay.
        private static func trace(_ url: URL) -> [Int] {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return [] }
            var request = attrlist()
            request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            request.forkattr = attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT)
            var clones = [UInt32](repeating: 0, count: 2)
            getattrlist(url.path, &request, &clones, 8, UInt32(FSOPT_ATTR_CMN_EXTENDED))
            return [info.st_atimespec.tv_sec, info.st_atimespec.tv_nsec, Int(clones[1])]
        }

        private func fail(_ message: String) {
            CGWarpMouseCursorPosition(pointer)
            print("failed", message)
            finish()
        }

        private func finish() {
            let storage = controller.reader.storage
            print("left", files.count { FileManager.default.fileExists(atPath: $0.url.path) })
            storage.removeAll()
            try? FileManager.default.removeItem(at: originals)
            exit(FileManager.default.fileExists(atPath: storage.root.path) ? 1 : 0)
        }
    }

    // MARK: Web page

    /// Reads the first file 45 seconds after the drop, and the second one after 5 and 120 seconds.
    @MainActor final class WebReceiver: NSObject, WKScriptMessageHandler {
        private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled],
                                      backing: .buffered, defer: false)

        override init() {
            super.init()
            let configuration = WKWebViewConfiguration()
            configuration.userContentController.add(self, name: "file")
            let view = WKWebView(frame: .zero, configuration: configuration)
            view.loadHTMLString("""
            <body style="height: 100vh; margin: 0">Okineko direct drag
            <script>
            addEventListener("dragover", event => { event.preventDefault(); event.dataTransfer.dropEffect = "copy" });
            addEventListener("drop", event => {
                event.preventDefault();
                const delays = [[45], [5, 120], []], dropped = performance.now();
                const seconds = () => Math.round((performance.now() - dropped) / 1000);
                [...event.dataTransfer.files].sort((a, b) => a.name < b.name ? -1 : 1).forEach((file, index) => {
                    for (const delay of delays[index]) setTimeout(() => {
                        const reader = new FileReader(), start = seconds();
                        reader.onload = () => webkit.messageHandlers.file.postMessage([file.name, start, reader.result.split(",")[1]]);
                        reader.onerror = () => webkit.messageHandlers.file.postMessage([file.name, start, "", reader.error.name]);
                        reader.readAsDataURL(file);
                    }, delay * 1000);
                });
            });
            </script>
            """, baseURL: nil)
            window.contentView = view
            window.title = "Okineko direct drag"
            window.center()
            window.orderFrontRegardless()
            DispatchQueue.global().async {
                _ = readLine()
                exit(0)
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let fields = message.body as! [Any]
            let result = fields.count > 3 ? "\(fields[3])" : Drop.digest(Data(base64Encoded: fields[2] as! String)!)
            print("read", fields[0], fields[1], result)
        }
    }
}
