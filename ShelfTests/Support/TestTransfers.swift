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
        // ditto extracts files whose checksums are wrong.
        for command in [["/usr/bin/unzip", "-tqq", archive.path], ["/usr/bin/ditto", "-xk", archive.path, output.path]] {
            let process = try Process.run(URL(fileURLWithPath: command[0]), arguments: Array(command.dropFirst()))
            process.waitUntilExit()
            try #require(process.terminationStatus == 0, "\(command[0])")
        }
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: output.path)) == Set(expected.keys))
        for (name, bytes) in expected {
            #expect(try Data(contentsOf: output.appendingPathComponent(name)) == bytes)
        }
    }
}
