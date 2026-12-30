import Foundation
import Testing
@testable import Shelf

@MainActor
struct TemporaryStorageTests {
    private let files = TestFiles()
    private var storage: TemporaryStorage { files.storage }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func write(_ url: URL) throws -> GeneratedFile {
        try Data("x".utf8).write(to: url)
        let file = GeneratedFile(url: url)
        try storage.record(file)
        return file
    }

    @Test func foldersAreMadeInsideTheDirectory() throws {
        let a = try storage.makeFolder()
        let b = try storage.makeFolder()
        #expect(a != b)
        #expect(exists(a) && exists(b))
        #expect(a.deletingLastPathComponent().standardizedFileURL == storage.root.standardizedFileURL)
    }

    @Test func discardDeletesOnlyThatFile() throws {
        let directory = try storage.directory()
        let discarded = try write(directory.appendingPathComponent("a.txt"))
        let kept = try write(directory.appendingPathComponent("b.txt"))

        storage.discard(discarded)
        #expect(!exists(discarded.url))
        #expect(exists(kept.url))
        #expect(exists(directory))
    }

    @Test func discardRemovesAFolderWithItsLastFile() throws {
        let folder = try storage.makeFolder()
        let first = try write(folder.appendingPathComponent("first.png"))
        let second = try write(folder.appendingPathComponent("second.png"))

        storage.discard(first)
        #expect(exists(folder))
        storage.discard(second)
        #expect(!exists(folder))
        #expect(exists(storage.root))
    }

    @Test func discardNeverTouchesFilesOutsideTheDirectory() throws {
        let other = TestFiles.makeStorage()
        defer { try? FileManager.default.removeItem(at: other.root) }
        let outside = try other.directory()
        let original = try other.write(Data("original".utf8), named: "original.txt")
        let sneaky = storage.root.appendingPathComponent("../\(outside.lastPathComponent)/original.txt")

        storage.discard(original)
        storage.discard(GeneratedFile(url: sneaky))
        storage.discard(GeneratedFile(url: storage.root))
        #expect(exists(original.url))
    }

    @Test func aWrittenFileDoesNotCountAsChangedAtTheNextLook() throws {
        let file = try storage.write(Data("note".utf8), named: "Note.txt")
        let version = try #require(file.identity?.version)
        #expect(FileIdentity(file.url)?.version == version)
        try Data("changed".utf8).write(to: file.url)
        #expect(FileIdentity(file.url)?.version != version)
    }

    @Test func removeAllDeletesLeftovers() throws {
        _ = try write(try storage.makeFolder().appendingPathComponent("a.txt"))
        storage.removeAll()
        #expect(!exists(storage.root))
    }

    @Test func cleanupPreservesAnUnmarkedDirectory() throws {
        try FileManager.default.createDirectory(at: storage.root, withIntermediateDirectories: false)
        let file = try storage.write(Data("note".utf8), named: "Note.txt")
        storage.removeAll()
        #expect(!exists(file.url))
        #expect(exists(storage.root))
    }

    @Test func secondLaunchCannotClearAnActiveDropOrClaimAnEmptyShelf() throws {
        let container = try storage.directory()
        let owner = try TemporaryStorage(temporaryDirectory: container)
        let folder = try owner.makeFolder(receiving: true)
        let note = try owner.write(Data("active".utf8), named: "note.txt")

        #expect(throws: POSIXError.self) { try TemporaryStorage(temporaryDirectory: container) }
        #expect(try note.readText() == "active")
        #expect(exists(folder))

        owner.finishReceiving(in: folder)
        owner.removeAll()
        #expect(!exists(folder))
        #expect(!exists(note.url))
        #expect(throws: POSIXError.self) { try TemporaryStorage(temporaryDirectory: container) }
        #expect(try owner.directory() == owner.root)
    }

    @Test func launchCannotFollowALinkToTheOldShelf() throws {
        let container = try storage.directory()
        let old = TemporaryStorage(root: container.appendingPathComponent("Shelves", isDirectory: true))
        let note = try old.write(Data("legacy".utf8), named: "note.txt")
        let link = container.appendingPathComponent("Okineko")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old.root)

        #expect(throws: (any Error).self) { try TemporaryStorage(temporaryDirectory: container) }
        #expect(try note.readText() == "legacy")
    }

    @Test func cleanupRemovesTheFilenameRecordAfterAnExternalMove() throws {
        let container = try storage.directory()
        let owner = try TemporaryStorage(temporaryDirectory: container)
        let note = try owner.write(Data("private".utf8), named: "private.txt")
        let moved = container.appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: note.url, to: moved)

        owner.removeAll()
        #expect(!exists(owner.root))
        #expect(try String(contentsOf: moved, encoding: .utf8) == "private")
        #expect(throws: POSIXError.self) { try TemporaryStorage(temporaryDirectory: container) }
    }

    @Test func movingTheLockedDirectoryDoesNotGrantOwnershipOfItsReplacement() throws {
        let container = try storage.directory()
        let owner = try TemporaryStorage(temporaryDirectory: container)
        let moved = container.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: owner.root.deletingLastPathComponent(), to: moved)
        let replacement = try TemporaryStorage(temporaryDirectory: container)
        let note = try replacement.write(Data("other".utf8), named: "note.txt")

        owner.discard(note)
        owner.removeAll()
        #expect(throws: (any Error).self) { try owner.directory() }
        #expect(try note.readText() == "other")
    }

    /// Lets files be made and deleted in `folder`, but no record be written on it.
    private func denyRecords(on folder: URL) throws {
        let process = try Process.run(URL(fileURLWithPath: "/bin/chmod"),
                                      arguments: ["+a", "everyone deny writeextattr", folder.path])
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    @Test func nothingIsLeftWithoutItsRecord() throws {
        let kept = try storage.write(Data("kept".utf8), named: "kept.txt")
        let other = try storage.directory().appendingPathComponent("other.txt")
        try Data("other".utf8).write(to: other)
        let received = try storage.makeFolder(receiving: true)
        let package = received.appendingPathComponent("note.rtfd", isDirectory: true)
        let nested = package.appendingPathComponent("contents", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("text".utf8).write(to: nested.appendingPathComponent("TXT.rtf"))
        try denyRecords(on: storage.root)

        #expect(throws: POSIXError(.EACCES)) { try storage.write(Data("note".utf8), named: "note.txt") }
        #expect(throws: POSIXError(.EACCES)) { try storage.makeFolder() }
        #expect(throws: POSIXError(.EACCES)) { try storage.record(GeneratedFile(url: package)) }
        #expect(!exists(package))
        #expect(exists(received))
        storage.finishReceiving(in: received)
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.root.path).sorted() == ["kept.txt", "other.txt"])
        #expect(try kept.readText() == "kept")
        #expect(try String(contentsOf: other, encoding: .utf8) == "other")
    }

    @Test func recordsWithADeviceNumberStillAllowCleanup() throws {
        let folder = try storage.directory()
        let file = folder.appendingPathComponent("old.txt")
        try Data("old".utf8).write(to: file)
        var info = stat()
        try #require(stat(file.path, &info) == 0)
        let birth = info.st_birthtimespec
        let name = "dev.keimvm.Shelf.\(info.st_dev).\(info.st_ino).\(birth.tv_sec).\(birth.tv_nsec)"
        let other = folder.appendingPathComponent("other.txt")
        try FileManager.default.copyItem(at: file, to: other)
        try #require(setxattr(folder.path, name, "old.txt", 7, 0, 0) == 0)
        storage.removeAll()
        #expect(!exists(file))
        #expect(try String(contentsOf: other, encoding: .utf8) == "old")
    }

    @Test func whatIsKeptSurvivesTheCleanup() throws {
        let folder = try storage.makeFolder()
        let kept = [try storage.write(Data("1".utf8), named: "a.txt"), try write(folder.appendingPathComponent("b.txt"))]
        let gone = [try storage.write(Data("2".utf8), named: "c.txt"), try write(folder.appendingPathComponent("d.txt")),
                    GeneratedFile(url: try storage.makeFolder())]
        let foreign = storage.root.appendingPathComponent("foreign.txt")
        try Data("x".utf8).write(to: foreign)

        let paths = kept.map { storage.path(of: $0.url) }
        #expect(paths == ["a.txt", folder.lastPathComponent + "/b.txt"])
        storage.removeAll(keeping: Set(paths))
        #expect(kept.allSatisfy { exists($0.url) } && exists(foreign))
        #expect(gone.allSatisfy { !exists($0.url) })
        #expect(zip(paths, kept).allSatisfy { storage.recordedFile(at: $0).identity == $1.identity })
        #expect(storage.recordedFile(at: "foreign.txt").identity == nil)
        storage.removeAll()
        #expect(kept.allSatisfy { !exists($0.url) } && exists(foreign))
    }

    @Test(arguments: [false, true])
    func aCopyBelongsToTheOtherStorage(ownFolder: Bool) throws {
        let other = TestFiles()
        let file = try storage.write(Data("本文".utf8), named: "本文.txt")
        _ = try other.makeFile("本文.txt")
        let copy = try other.storage.copy(file, ownFolder: ownFolder)
        #expect(copy.id == file.id && copy.identity != file.identity)
        #expect(copy.url.lastPathComponent == (ownFolder ? "本文.txt" : "本文 2.txt"))
        storage.removeAll()
        #expect(!exists(file.url))
        #expect(try copy.readText() == "本文")
        #expect(throws: (any Error).self) { try other.storage.copy(file, ownFolder: ownFolder) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.storage.root.path).count == 2)
        other.storage.discard(copy)
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.storage.root.path) == ["本文.txt"])
    }

    @Test func uniqueURLNumbersTakenNames() throws {
        let directory = try storage.directory()
        let first = TemporaryStorage.uniqueURL(for: "note.txt", in: directory)
        #expect(first.lastPathComponent == "note.txt")
        try Data().write(to: first)
        let second = TemporaryStorage.uniqueURL(for: "note.txt", in: directory)
        #expect(second.lastPathComponent == "note 2.txt")
        try Data().write(to: second)
        #expect(TemporaryStorage.uniqueURL(for: "note.txt", in: directory).lastPathComponent == "note 3.txt")
    }

    @Test func uniqueURLWithoutExtension() throws {
        let directory = try storage.directory()
        try Data().write(to: directory.appendingPathComponent("README"))
        #expect(TemporaryStorage.uniqueURL(for: "README", in: directory).lastPathComponent == "README 2")
    }

    @Test(arguments: [248, 300])
    func longNameStaysWritableWhenNumberGainsADigit(stemLength: Int) throws {
        let directory = try storage.directory()
        let name = String(repeating: "a", count: stemLength) + ".webloc"
        var urls: Set<URL> = []
        for _ in 1...12 {
            let url = TemporaryStorage.uniqueURL(for: name, in: directory)
            // ASCII fills the entire budget. An already valid 255-byte name must survive unchanged.
            if urls.isEmpty && stemLength == 248 { #expect(url.lastPathComponent == name) }
            #expect(url.lastPathComponent.utf8.count == 255)
            #expect(url.pathExtension == "webloc")
            #expect(urls.insert(url).inserted)
            try Data("x".utf8).write(to: url, options: .atomic)
        }
    }

    @Test func oversizedSingleCharacterStillGetsAWritableName() throws {
        let directory = try storage.directory()
        let name = "a" + String(repeating: "\u{301}", count: 300) + ".webloc"
        let url = TemporaryStorage.uniqueURL(for: name, in: directory)
        #expect(url.lastPathComponent.utf8.count <= 255)
        #expect(url.pathExtension == "webloc")
        try Data("x".utf8).write(to: url, options: .atomic)
    }
}
