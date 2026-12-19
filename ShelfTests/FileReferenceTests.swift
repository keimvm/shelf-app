import Foundation
import Testing
@testable import Shelf

struct FileReferenceTests {
    private let files = TestFiles()
    private var directory: URL { files.storage.root }

    private func makeFile(_ name: String) throws -> URL {
        let url = try files.storage.directory().appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func refresh(_ reference: FileReference) -> FileReference {
        reference.refreshed { _ in }
    }

    @Test func bookmarkIsMadeAtDropTime() throws {
        let reference = FileReference(url: try makeFile("a.txt"))
        #expect(reference.bookmark != nil)
        #expect(!reference.isMissing)
    }

    @Test func followsRename() throws {
        let original = try makeFile("a.txt")
        let reference = FileReference(url: original)
        let renamed = directory.appendingPathComponent("b.txt")
        try FileManager.default.moveItem(at: original, to: renamed)

        let refreshed = refresh(reference)
        #expect(!refreshed.isMissing)
        #expect(refreshed.url.standardizedFileURL.resolvingSymlinksInPath() == renamed.standardizedFileURL.resolvingSymlinksInPath())
    }

    @Test func followsMoveToAnotherFolder() throws {
        let original = try makeFile("a.txt")
        let reference = FileReference(url: original)
        let folder = directory.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let moved = folder.appendingPathComponent("a.txt")
        try FileManager.default.moveItem(at: original, to: moved)

        let refreshed = refresh(reference)
        #expect(!refreshed.isMissing)
        #expect(refreshed.url.lastPathComponent == "a.txt")
        #expect(refreshed.url.deletingLastPathComponent().lastPathComponent == "moved")
    }

    @Test func followsAnotherMoveWhileStartingAccess() throws {
        let original = try makeFile("report.txt")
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
        let original = try makeFile("a.txt")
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

    @Test func fileInTrashIsMissing() throws {
        let original = try makeFile("a.txt")
        let reference = FileReference(url: original)
        let trash = directory.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: original, to: trash.appendingPathComponent("a.txt"))

        #expect(refresh(reference).isMissing)
    }

    @Test func fileIsFoundAgainWhenItComesBack() throws {
        let original = try makeFile("a.txt")
        let reference = FileReference(url: original)
        let trash = directory.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let trashed = trash.appendingPathComponent("a.txt")
        try FileManager.default.moveItem(at: original, to: trashed)
        let missing = refresh(reference)
        try FileManager.default.moveItem(at: trashed, to: original)

        let restored = refresh(missing)
        #expect(!restored.isMissing)
        #expect(restored.url.lastPathComponent == "a.txt")
    }

    @Test func accessIsStartedOnTheResolvedURL() throws {
        let reference = FileReference(url: try makeFile("a.txt"))
        var accessed: [URL] = []
        _ = reference.refreshed { accessed.append($0) }
        #expect(accessed.map(\.lastPathComponent) == ["a.txt"])
    }
}
