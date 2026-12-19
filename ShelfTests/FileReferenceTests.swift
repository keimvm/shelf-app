import Foundation
import Testing
@testable import Shelf

struct FileReferenceTests {
    private let files = TestFiles()
    private var directory: URL { files.storage.root }

    private func refresh(_ reference: FileReference) -> FileReference {
        reference.refreshed { _ in }
    }

    @Test func bookmarkIsMadeAtDropTime() throws {
        let reference = FileReference(url: try files.makeFile("a.txt"))
        #expect(reference.bookmark != nil)
        #expect(!reference.isMissing)
    }

    @Test(arguments: ["b.txt", "moved/a.txt"])
    func followsOriginalAfterMove(destination: String) throws {
        let original = try files.makeFile("a.txt")
        let reference = FileReference(url: original)
        let moved = directory.appendingPathComponent(destination)
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: original, to: moved)

        let refreshed = refresh(reference)
        #expect(!refreshed.isMissing)
        #expect(refreshed.url.standardizedFileURL.resolvingSymlinksInPath() == moved.standardizedFileURL.resolvingSymlinksInPath())
        #expect(try String(contentsOf: refreshed.url, encoding: .utf8) == "x")
    }

    @Test func followsAnotherMoveWhileStartingAccess() throws {
        let original = try files.makeFile("report.txt")
        let reference = FileReference(url: original)
        let moved = directory.appendingPathComponent("moved.txt")
        let final = directory.appendingPathComponent("final.txt")
        try FileManager.default.moveItem(at: original, to: moved)

        let refreshed = reference.refreshed { _ in
            do {
                try FileManager.default.moveItem(at: moved, to: final)
                try Data("OTHER".utf8).write(to: moved)
            } catch {
                Issue.record(error)
            }
        }

        #expect(!refreshed.isMissing)
        #expect(refreshed.url.lastPathComponent == "final.txt")
        let contents = try String(contentsOf: refreshed.url, encoding: .utf8)
        #expect(contents == "x")
    }

    @Test func deletedFileIsMissing() throws {
        let original = try files.makeFile("a.txt")
        let reference = FileReference(url: original)
        try FileManager.default.removeItem(at: original)

        #expect(refresh(reference).isMissing)
    }

    @Test func fileAbsentAtDropCannotBeReplacedByName() throws {
        let url = try files.storage.directory().appendingPathComponent("report.txt")
        let reference = FileReference(url: url)
        try Data("OTHER".utf8).write(to: url)

        #expect(refresh(reference).isMissing)
    }

    @Test(arguments: [".Trash", ".Trashes"])
    func fileIsMissingOnlyWhileInTrash(folder: String) throws {
        let original = try files.makeFile("a.txt")
        let reference = FileReference(url: original)
        let trash = directory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let trashed = trash.appendingPathComponent("a.txt")
        try FileManager.default.moveItem(at: original, to: trashed)
        let missing = refresh(reference)
        #expect(missing.isMissing)
        try FileManager.default.moveItem(at: trashed, to: original)

        let restored = refresh(missing)
        #expect(!restored.isMissing)
        #expect(restored.url == original)
        #expect(try String(contentsOf: restored.url, encoding: .utf8) == "x")
    }

    @Test func accessIsStartedOnTheResolvedURL() throws {
        let reference = FileReference(url: try files.makeFile("a.txt"))
        var accessed: [URL] = []
        _ = reference.refreshed { accessed.append($0) }
        #expect(accessed.map(\.lastPathComponent) == ["a.txt"])
    }
}
