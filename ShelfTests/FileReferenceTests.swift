import AppKit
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
        #expect(reference.isAvailable)
    }

    @Test(arguments: ["b.txt", "moved/a.txt"])
    func followsOriginalAfterMove(destination: String) throws {
        let original = try files.makeFile("a.txt")
        let reference = FileReference(url: original)
        let moved = directory.appendingPathComponent(destination)
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: original, to: moved)

        let refreshed = refresh(reference)
        #expect(refreshed.isAvailable)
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

        #expect(refreshed.isAvailable)
        #expect(refreshed.url.lastPathComponent == "final.txt")
        let contents = try String(contentsOf: refreshed.url, encoding: .utf8)
        #expect(contents == "x")
    }

    @Test func deletedFileIsMissing() throws {
        let original = try files.makeFile("a.txt")
        let reference = FileReference(url: original)
        try FileManager.default.removeItem(at: original)

        #expect(refresh(reference).problem == .missing)
    }

    @Test func fileAbsentAtDropCannotBeReplacedByName() throws {
        let url = try files.storage.directory().appendingPathComponent("report.txt")
        let reference = FileReference(url: url)
        #expect(reference.problem == .missing)
        try Data("OTHER".utf8).write(to: url)

        #expect(refresh(reference).problem == .unverified)
    }

    @Test(arguments: [".Trash", ".Trashes"])
    func fileIsUnavailableOnlyWhileInTrash(folder: String) throws {
        let original = try files.makeFile("a.txt")
        let reference = FileReference(url: original)
        let trash = directory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let trashed = trash.appendingPathComponent("a.txt")
        try FileManager.default.moveItem(at: original, to: trashed)
        let missing = refresh(reference)
        #expect(missing.problem == .trashed)
        try FileManager.default.moveItem(at: trashed, to: original)

        let restored = refresh(missing)
        #expect(restored.isAvailable)
        #expect(restored.url == original)
        #expect(try String(contentsOf: restored.url, encoding: .utf8) == "x")
    }

    @Test(arguments: [false, true])
    func aFileAtTheOldPlaceMakesTheLostOriginalUnverified(sameName: Bool) throws {
        let original = try files.makeFile("a.txt", contents: "ORIGINAL")
        let reference = FileReference(url: original)
        try FileManager.default.removeItem(at: original)
        _ = try files.makeFile(sameName ? "a.txt" : "b.txt", contents: "OTHER")
        let lost = refresh(reference)
        #expect(lost.problem == (sameName ? .unverified : .missing))
        #expect(lost.identity == reference.identity)
        #expect(refresh(lost).problem == lost.problem)
    }

    @MainActor @Test func aDragFollowsTheOriginalUntilTheDestinationReadsIt() throws {
        let original = try files.makeFile("a.txt", contents: "ORIGINAL")
        let reference = FileReference(url: original)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.writeObjects([reference.draggingURL]))
        let moved = directory.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: original, to: moved)
        try Data("OTHER".utf8).write(to: original)
        func received() throws -> URL? {
            let urls = try #require(board.readObjects(forClasses: [NSURL.self]) as? [NSURL])
            #expect(urls.count == 1)
            return urls.first?.filePathURL
        }
        let url = try #require(try received())
        #expect(url.lastPathComponent == "moved.txt")
        #expect(try String(contentsOf: url, encoding: .utf8) == "ORIGINAL")
        try FileManager.default.removeItem(at: moved)
        #expect(try received() == nil)
    }

    @Test func aDroppedFileIsNotLookedAtUntilItIsRefreshed() throws {
        let original = try files.makeFile("a.txt")
        let dropped = FileReference(unchecked: original)
        #expect(!dropped.isChecked && dropped.problem == .unanswered)
        let checked = refresh(dropped)
        #expect(checked.id == dropped.id)
        #expect(checked.isChecked && checked.isAvailable && checked.bookmark != nil)
    }

    /// iCloud Drive can shift the times of a file it downloads by a few nanoseconds (verification.md §46).
    @Test func onlyTimesLessThanAMicrosecondApartAreTheSame() {
        let time = timespec(tv_sec: 1_000, tv_nsec: 999_999_995)
        #expect(time.isSame(as: timespec(tv_sec: 1_000, tv_nsec: 999_999_987)))
        #expect(time.isSame(as: timespec(tv_sec: 1_001, tv_nsec: 3)))
        #expect(!time.isSame(as: timespec(tv_sec: 1_000, tv_nsec: 999_998_995)))
        #expect(!time.isSame(as: timespec(tv_sec: 1_001, tv_nsec: 999_999_995)))
        #expect(!time.isSame(as: timespec(tv_sec: 0, tv_nsec: 0)))
    }

    @Test func accessIsStartedOnTheResolvedURL() throws {
        let reference = FileReference(url: try files.makeFile("a.txt"))
        var accessed: [URL] = []
        _ = reference.refreshed { accessed.append($0) }
        #expect(accessed.map(\.lastPathComponent) == ["a.txt"])
    }
}
