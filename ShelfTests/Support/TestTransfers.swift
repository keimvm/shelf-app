import AppKit
import Testing
@testable import Shelf

@MainActor
extension NSFilePromiseProvider {
    func write(to url: URL, duringCompletion: @escaping @MainActor () -> Void = {}) throws {
        let delegate = try #require(self.delegate)
        var replies: [Error?] = []
        delegate.filePromiseProvider(self, writePromiseTo: url) { error in
            MainActor.assumeIsolated {
                replies.append(error)
                duringCompletion()
            }
        }
        try #require(replies.count == 1)
        if let error = replies[0] { throw error }
    }
}

extension TemporaryStorage {
    func checkZIP(at archive: URL, contents expected: [String: Data]) throws {
        let output = try makeFolder()
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-xk", archive.path, output.path]
        try ditto.run()
        ditto.waitUntilExit()
        try #require(ditto.terminationStatus == 0)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: output.path)) == Set(expected.keys))
        for (name, bytes) in expected {
            #expect(try Data(contentsOf: output.appendingPathComponent(name)) == bytes)
        }
    }
}
