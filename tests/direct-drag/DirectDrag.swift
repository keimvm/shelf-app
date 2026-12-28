import AppKit
import CryptoKit

/// Hands generated files to another process the way a drag does, without the pointer. `run.py` starts one
/// process that sends every scenario and one that receives for each of them.
///
/// The product's own drag code writes the URLs to a pasteboard of this run and hears how the drag ended.
@main @MainActor
private enum DirectDrag {
    static let start = ContinuousClock.now

    static func main() throws {
        setlinebuf(stdout)
        guard let id = Bundle.main.bundleIdentifier, id.hasPrefix("dev.keimvm.DirectDrag."),
              FileManager.default.temporaryDirectory.pathComponents.contains(id) else { fatalError("unexpected sandbox") }
        let arguments = CommandLine.arguments
        let run = arguments[2]
        if arguments[1] == "send" {
            let sender = try Sender(run: run)
            withExtendedLifetime(sender) { NSApplication.shared.run() }
        } else {
            let scenario = scenarios.first { $0.name == arguments[3] }!
            let board = NSPasteboard(name: .init(run + "." + scenario.name))
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as! [URL]
            precondition(urls.count == scenario.files)
            // The copies count, not only what was read.
            do {
                let copies = try scenario.receive(urls)
                print(try copies.map(digest).joined(separator: " "))
                for copy in copies { try FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
            } catch let error as NSError {
                FileHandle.standardError.write(Data("\(error.domain) \(error.code)".utf8))
                exit(1)
            }
        }
    }

    static func digest(of url: URL) throws -> String {
        var hash = SHA256()
        for path in [""] + (FileManager.default.subpaths(atPath: url.path) ?? []).sorted() {
            let file = path.isEmpty ? url : url.appendingPathComponent(path)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            hash.update(data: Data(path.utf8))
            hash.update(data: try Data(contentsOf: file))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Receiving

    struct Scenario {
        let name: String
        var files = 1
        var isPackage = false
        var operation = NSDragOperation.copy
        /// Returns the copies. Times count from the end of the drag.
        let receive: ([URL]) throws -> [URL]
    }

    static let parts = 8

    static let scenarios = [
        Scenario(name: "within30") { try [copy($0[0], at: 20)] },
        Scenario(name: "after45") { try [copy($0[0], at: 45)] },
        // The sender reads its own copy and removes the card before the receiver starts.
        Scenario(name: "kept") { try [copy($0[0], at: 120)] },
        Scenario(name: "after150") { try [copy($0[0], at: 150)] },
        // One descriptor from 1 to 71 seconds.
        Scenario(name: "slow") { try [copy($0[0], at: 1, pause: 10)] },
        // A new descriptor every 10 seconds, as uploads in parts do.
        Scenario(name: "reopening") { try [copy($0[0], at: 1, pause: 10, reopening: true)] },
        Scenario(name: "sequence", files: 5) { urls in
            try urls.enumerated().map { try copy($1, at: 1 + Double($0) * 20) }
        },
        Scenario(name: "package", isPackage: true) { urls in
            let target = try destination(urls[0])
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            for (index, name) in try FileManager.default.contentsOfDirectory(atPath: urls[0].path).sorted().enumerated() {
                try copy(urls[0].appendingPathComponent(name), to: target.appendingPathComponent(name), at: 1 + Double(index) * 40)
            }
            return [target]
        },
        Scenario(name: "clone") { urls in
            wait(until: 45)
            let target = try destination(urls[0])
            guard clonefile(urls[0].path, target.path, 0) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno)!) }
            return [target]
        },
        Scenario(name: "coordinated") { urls in
            wait(until: 45)
            var error: NSError?
            var result: Result<URL, Error>?
            NSFileCoordinator().coordinate(readingItemAt: urls[0], options: [], error: &error) { url in
                result = Result { try copy(url, at: 45) }
            }
            if let error { throw error }
            return [try result!.get()]
        },
        // Killed by run.py while it copies.
        Scenario(name: "killed") { try [copy($0[0], at: 1, pause: 10)] },
        Scenario(name: "cancelled", operation: []) { _ in [] },
        Scenario(name: "unread") { _ in [] },
        // Reads the beginning on the drop and all of it much later. Nothing tells the sender about the second time.
        Scenario(name: "peeking") { urls in
            let handle = try FileHandle(forReadingFrom: urls[0])
            guard try handle.read(upToCount: 16)?.count == 16 else { throw CocoaError(.fileReadCorruptFile) }
            try handle.close()
            return try [copy(urls[0], at: 120)]
        },
    ]

    static func wait(until seconds: Double) {
        let left = start + .seconds(seconds) - .now
        if left > .zero { Thread.sleep(forTimeInterval: left / .seconds(1)) }
    }

    static func destination(_ url: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder.appendingPathComponent(url.lastPathComponent)
    }

    static func copy(_ url: URL, at seconds: Double, pause: Double = 0, reopening: Bool = false) throws -> URL {
        let target = try destination(url)
        try copy(url, to: target, at: seconds, pause: pause, reopening: reopening)
        return target
    }

    static func copy(_ url: URL, to target: URL, at seconds: Double, pause: Double = 0, reopening: Bool = false) throws {
        wait(until: seconds)
        try Data().write(to: target)
        let output = try FileHandle(forWritingTo: target)
        var input = try FileHandle(forReadingFrom: url)
        let size = try input.seekToEnd()
        for part in 0..<parts {
            if part > 0, pause > 0 {
                wait(until: seconds + Double(part) * pause)
                if reopening { input = try FileHandle(forReadingFrom: url) }
            }
            let range = size * UInt64(part) / UInt64(parts)..<size * UInt64(part + 1) / UInt64(parts)
            try input.seek(toOffset: range.lowerBound)
            let bytes = try input.read(upToCount: range.count) ?? Data()
            try output.write(contentsOf: bytes)
            if part == 1, pause > 0, !bytes.isEmpty {
                FileHandle.standardError.write(Data("copying\n".utf8))
            }
        }
        try output.close()
    }

    // MARK: Sending

    @MainActor final class Sender {
        private struct Sent {
            let scenario: Scenario
            let controller: ShelfController
            let urls: [URL]
            var gone: Set<URL> = []
        }
        private var sent: [Sent] = []

        init(run: String) throws {
            NSApplication.shared.setActivationPolicy(.accessory)
            for scenario in scenarios {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(run + "." + scenario.name)
                let storage = TemporaryStorage(root: root)
                let controller = ShelfController(storage: storage)
                controller.hidesWhenEmpty = false
                let files = try (0..<scenario.files).map { try Self.makeFile($0, isPackage: scenario.isPackage, in: storage) }
                controller.current.shelf.append(files.map { .generated($0, .promise) })
                let urls = files.map(\.url)
                print("sent", scenario.name, try urls.map(digest).joined(separator: " "))
                try drag(scenario, from: controller, to: NSPasteboard(name: .init(run + "." + scenario.name)))
                sent.append(Sent(scenario: scenario, controller: controller, urls: urls))
            }
            print("ready")
            let end = ContinuousClock.now
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [self] _ in
                MainActor.assumeIsolated {
                    for index in sent.indices {
                        for url in sent[index].urls where !sent[index].gone.contains(url) {
                            var info = stat()
                            guard lstat(url.path, &info) != 0 else { continue }
                            sent[index].gone.insert(url)
                            print("gone", sent[index].scenario.name, Int((.now - end) / .seconds(1)))
                        }
                    }
                }
            }
            // Closing the pipe ends the run.
            DispatchQueue.global().async { @Sendable [self] in
                _ = readLine()
                DispatchQueue.main.async { self.finish() }
            }
        }

        private static func makeFile(_ index: Int, isPackage: Bool, in storage: TemporaryStorage) throws -> GeneratedFile {
            func contents() -> Data { Data((0..<2_000_003).map { _ in UInt8.random(in: 0...255) }) }
            guard isPackage else { return try storage.write(contents(), named: "file \(index).bin") }
            let package = try storage.makeFolder().appendingPathComponent("note.rtfd", isDirectory: true)
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
            for name in ["a.bin", "b.bin", "c.bin"] { try contents().write(to: package.appendingPathComponent(name)) }
            let file = GeneratedFile(url: package)
            try storage.record(file)
            return file
        }

        /// The panel only holds the product's drag code, so it goes off the screen again at once.
        private func drag(_ scenario: Scenario, from controller: ShelfController, to board: NSPasteboard) throws {
            controller.show(near: NSEvent.mouseLocation)
            let view = controller.viewController!
            if scenario.name == "kept", let menu = view.pocket.menu, let item = menu.item(withTitle: "渡しても残す") {
                menu.performActionForItem(at: menu.index(of: item))
            }
            let window = view.pocket.window!
            window.orderOut(nil)
            var source: ShelfDragSource?
            view.startDragging = { _, items, _, dragSource in
                board.clearContents()
                precondition(board.writeObjects(items.map { $0.item as! any NSPasteboardWriting }))
                source = dragSource
            }
            view.pocket.papers.onDragOut!(NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: 1, pressure: 1)!)
            source!.end(scenario.operation)
            if scenario.name == "kept", let item = controller.current.shelf.items.first {
                _ = try Data(contentsOf: item.url)
                controller.clear()
                controller.finishRemoval()
            }
        }

        private func finish() {
            for item in sent {
                let left = item.urls.count { FileManager.default.fileExists(atPath: $0.path) }
                print("left", item.scenario.name, "cards=\(item.controller.current.shelf.items.count)", "files=\(left)")
                item.controller.current.storage.removeAll()
            }
            let remaining = sent.count { FileManager.default.fileExists(atPath: $0.controller.current.storage.root.path) }
            print("quit", remaining)
            exit(0)
        }
    }
}
