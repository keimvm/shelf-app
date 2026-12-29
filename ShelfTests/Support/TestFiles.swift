import Foundation
import Testing
@testable import Shelf

extension Shelf {
    /// Also wait for a check that ends without changing any item.
    func refreshFilesAndWait() async throws {
        refreshFiles()
        try await waitUntil { !volumes.hasPendingAnswers }
    }

    /// Finish a disk's queued work without giving the main queue a chance to apply its answer yet.
    func finishChecks(on volume: String) throws {
        let work = try #require(volumes.start(on: volume) { true })
        let done = volumes.finish(work, by: .now() + .seconds(5)) { _ in }
        try #require(done == true)
    }
}

/// Files of one test, which are deleted with it.
final class TestFiles {
    let storage = makeStorage()

    static func makeStorage() -> TemporaryStorage {
        // Keep test files out of Spotlight, just like Items.noindex.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfTests-\(UUID().uuidString).noindex", isDirectory: true)
        return TemporaryStorage(root: root)
    }

    func makeFile(_ name: String, contents: String = "x") throws -> URL {
        let url = try storage.directory().appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    deinit {
        try? FileManager.default.removeItem(at: storage.root)
    }
}

extension GeneratedFile {
    func readText() throws -> String {
        guard let identity else { throw CocoaError(.fileReadNoSuchFile) }
        return try identity.withVerifiedFile(at: url) { handle, _ in
            guard let data = try handle.readToEnd() else { throw CocoaError(.fileReadCorruptFile) }
            guard let text = String(validating: data, as: UTF8.self) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            return text
        }
    }
}

/// Writes as an app does that lets the others know.
func coordinatedWrite(
    to url: URL, options: NSFileCoordinator.WritingOptions = [], write: @escaping @Sendable (URL) throws -> Void
) async throws {
    try await Task.detached {
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &error) { target in
            result = Result { try write(target) }
        }
        if let error { throw error }
        try #require(result).get()
    }.value
}

/// How many cards follow the saves of the file.
func presenterCount(at url: URL) -> Int {
    NSFileCoordinator.filePresenters.count { $0.presentedItemURL == url }
}

/// Settings of one test. They stay in memory, as macOS leaves an empty file for every domain, even a removed one.
final class TestDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    private var registered: [String: Any] = [:]

    convenience init() { self.init(suiteName: "ShelfTests")! }

    // The typed accessors, such as `bool(forKey:)`, come here, too.
    override func object(forKey key: String) -> Any? { values[key] ?? registered[key] }

    override func set(_ value: Any?, forKey key: String) {
        precondition(value.map { PropertyListSerialization.propertyList($0, isValidFor: .binary) } ?? true, "Not a setting: \(key)")
        values[key] = value
    }

    override func removeObject(forKey key: String) { values[key] = nil }

    override func register(defaults: [String: Any]) { registered.merge(defaults) { $1 } }
}
