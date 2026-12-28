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
        let waiting = lost.with(.unanswered)
        #expect(waiting.location == lost.location)
        #expect(waiting.location != reference.with(.unanswered).location)
        #expect(refresh(waiting).problem == lost.problem)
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

    /// What a shelf keeps for days is saved many times. At hand, a file in the place of another is still not the one that
    /// was dropped (F10).
    @Test func aSavedDocumentIsFollowedOnlyWhenAsked() throws {
        let original = try files.makeFile("a.txt")
        let reference = FileReference(url: original)
        let draft = try files.makeFile("draft.txt", contents: "saved")
        _ = try FileManager.default.replaceItemAt(original, withItemAt: draft)
        #expect(refresh(reference).problem == .unverified)
        let saved = reference.refreshed(followingSaves: true) { _ in }
        #expect(saved.isAvailable && saved.id == reference.id && saved.identity != reference.identity)
        #expect(try String(contentsOf: saved.url, encoding: .utf8) == "saved")

        try FileManager.default.removeItem(at: original)
        try Data("OTHER".utf8).write(to: original)
        #expect(saved.refreshed(followingSaves: true) { _ in }.problem == .unverified)
    }

    @Test func aRecordLeadsBackToTheFileOnly() throws {
        let original = try files.makeFile("a.txt")
        let record = FileReference(url: original).record
        let data = try JSONEncoder().encode(record)
        let back = FileReference(try JSONDecoder().decode(FileReference.Record.self, from: data))
        #expect(back.problem == .unanswered && back.record == record)
        #expect(refresh(back).isAvailable && refresh(back).id == record.id)

        // The bookmark leads to the file that has the place now.
        let moved = directory.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: original, to: moved)
        try Data("OTHER".utf8).write(to: original)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: original.path)
        let lost = refresh(back)
        #expect(lost.problem == .unverified && lost.record == record)
        try FileManager.default.removeItem(at: original)
        #expect(refresh(lost).url.lastPathComponent == "moved.txt")
    }

    /// Beyond the limit of access, a file has no bookmark until it is dropped again (verification.md §64).
    @Test func aFileThatCanBeReadAgainGetsABookmark() throws {
        let original = try files.makeFile("a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: original.path)
        let unreadable = refresh(FileReference(unchecked: original))
        try #require(unreadable.problem == .unreadable && unreadable.bookmark == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: original.path)
        let readable = refresh(unreadable)
        #expect(readable.isAvailable && readable.isFoundByBookmark)
    }

    @Test func aRecordKeepsItsBookmarkWhileTheFileCannotBeRead() throws {
        let original = try files.makeFile("a.txt")
        let record = FileReference(url: original).record
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: original.path)
        let unreadable = refresh(FileReference(record))
        #expect(unreadable.problem == .unreadable && unreadable.record.bookmark != nil)
    }

    @Test func accessIsStartedOnTheResolvedURL() throws {
        let reference = FileReference(url: try files.makeFile("a.txt"))
        var accessed: [URL] = []
        _ = reference.refreshed { accessed.append($0) }
        #expect(accessed.map(\.lastPathComponent) == ["a.txt"])
    }
}
