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

    @Test func longNameStaysWritableWhenNumberGainsADigit() throws {
        let directory = try storage.directory()
        let name = String(repeating: "a", count: 300) + ".webloc"
        var urls: Set<URL> = []
        for _ in 1...12 {
            let url = TemporaryStorage.uniqueURL(for: name, in: directory)
            #expect(url.lastPathComponent.utf8.count <= 255)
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
