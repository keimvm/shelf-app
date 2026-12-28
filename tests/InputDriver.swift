import AppKit

/// An app started through Launch Services, as a user would, that writes a JSON object per line.
@MainActor
final class App {
    let url: URL
    let id: String
    private let log: URL

    init(_ url: URL, name: String) {
        self.url = url
        id = Bundle(url: url)?.bundleIdentifier ?? ""
        log = Driver.record.appendingPathComponent(name + ".jsonl")
    }

    var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: id).first }

    private var handle: FileHandle?
    private var rest = Data()
    private var read: [[String: Any]] = []

    /// Everything the app has written so far.
    var events: [[String: Any]] {
        guard let handle else { return read }
        do {
            guard let bytes = try handle.readToEnd() else { return read }
            rest.append(bytes)
            while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
                let line = rest[..<end]
                rest.removeSubrange(...end)
                guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      event["event"] is String else {
                    Driver.expect(false, "\(log.lastPathComponent) の操作記録に不正な行があります")
                    continue
                }
                read.append(event)
            }
        } catch {
            // A lost event could hide a pasteboard access or a change of keyboard focus.
            Driver.expect(false, "\(log.lastPathComponent) の操作記録を読めません")
        }
        return read
    }

    func events(_ name: String, from count: Int = 0) -> [[String: Any]] {
        events.dropFirst(count).filter { $0["event"] as? String == name }
    }

    func last(_ name: String, from count: Int = 0) -> [String: Any]? {
        events.dropFirst(count).last { $0["event"] as? String == name }
    }

    func launch(_ arguments: [String] = [], inBackground: Bool = false, captureErrors: Bool = false) throws {
        guard !id.isEmpty, FileManager.default.createFile(atPath: log.path, contents: nil) else {
            throw CocoaError(.executableLoad)
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var options = ["-n", "--stdout", log.path]
        if inBackground { options.append("-g") }
        if captureErrors { options += ["--stderr", log.deletingPathExtension().appendingPathExtension("err").path] }
        open.arguments = options + [url.path, "--args"] + arguments
        try open.run()
        open.waitUntilExit()
        guard open.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        handle = try FileHandle(forReadingFrom: log)
    }
}

extension Driver {
    static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    @discardableResult
    static func until(_ what: String, seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            await pause(0.005)
        }
        expect(false, "\(what) を待ったが現れない")
        return false
    }
}
