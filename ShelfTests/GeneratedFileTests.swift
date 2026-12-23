import AppKit
import Testing
@testable import Shelf

@MainActor
final class GeneratedFileTests {
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private let controller: ShelfController
    private let manager = FileManager.default
    private var shelf: Shelf { controller.shelf }

    init() {
        controller = ShelfController(storage: files.storage)
    }

    private func clear() {
        controller.clear()
        controller.finishRemoval()
    }

    private func put(_ text: String) throws -> URL {
        try clipboard.dropText(text, into: shelf, using: controller.reader).url
    }

    @Test func removingMovedTextKeepsTheNewNote() throws {
        let old = try put("Note\nfirst")
        let moved = old.deletingLastPathComponent().appendingPathComponent("moved.txt")
        try manager.moveItem(at: old, to: moved)
        let new = try put("Note\nsecond")
        try #require(old == new)
        #expect(shelf.items.map(\.isAvailable) == [false, true])

        let view = ShelfViewController(shelf: shelf, reader: controller.reader)
        let window = view.makeTestWindow()
        defer { window.close() }
        view.onRemove = { [controller] in
            controller.remove($0)
            controller.finishRemoval()
        }
        let first = try #require(try view.cell(0).view as? ShelfDragOriginView)
        let menu = try #require(first.onMenu?())
        #expect(menu.item(withTitle: "Finder に表示")?.isEnabled == false)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "シェルフから外す"))

        #expect(shelf.items.map(\.url) == [new])
        #expect(try String(contentsOf: new, encoding: .utf8) == "Note\nsecond")
        #expect(try String(contentsOf: moved, encoding: .utf8) == "Note\nfirst")
    }

    @Test func clearingPreservesAReplacement() throws {
        let url = try put("Report")
        try manager.removeItem(at: url)
        try Data("unrelated".utf8).write(to: url)
        clear()
        #expect(try String(contentsOf: url, encoding: .utf8) == "unrelated")
    }

    @Test func delayedCleanupLeavesANewFileAtTheOldPath() async throws {
        let controller = ShelfController(storage: files.storage, waits: .init(undo: 0.02))
        let old = try put("Note\nfirst")
        let control = try put("Control")
        controller.shelf.append(shelf.items)
        controller.clear()
        #expect(manager.fileExists(atPath: control.path))
        try manager.moveItem(at: old, to: files.storage.root.appendingPathComponent("moved.txt"))
        let new = try put("Note\nsecond")
        try #require(old == new)
        let deadline = ContinuousClock.now + .seconds(3)
        while manager.fileExists(atPath: control.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!manager.fileExists(atPath: control.path))
        #expect(try String(contentsOf: new, encoding: .utf8) == "Note\nsecond")
        clear()
        #expect(!manager.fileExists(atPath: new.path))
    }

    @Test func aSymbolicLinkCannotSubstituteForTheGeneratedFile() throws {
        let file = try files.storage.write(Data("Note".utf8), named: "Note.txt")
        shelf.append([.generated(file, .text)])
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        try manager.moveItem(at: file.url, to: moved)
        try manager.createSymbolicLink(at: file.url, withDestinationURL: moved)
        #expect(throws: (any Error).self) { try file.readText() }
        shelf.refreshFiles()
        #expect(shelf.items.map(\.isAvailable) == [false])
        clear()
        files.storage.removeAll()
        #expect(try manager.destinationOfSymbolicLink(atPath: file.url.path) == moved.path)
        #expect(try String(contentsOf: moved, encoding: .utf8) == "Note")
    }

    @Test func cleanupPreservesTheDestinationOfAnActiveDrop() async throws {
        let receiver = try controller.reader.receive(["one.png", "two.png"], into: shelf)
        let folder = try #require(receiver.folder)
        let first = try receiver.writeNextFile()
        await receiver.deliver(to: controller.reader)
        files.storage.removeAll()
        #expect(!manager.fileExists(atPath: first.path))
        try #require(manager.fileExists(atPath: folder.path))
        let file = try receiver.writeNextFile()
        await receiver.deliver(to: controller.reader)
        shelf.refreshFiles()
        #expect(shelf.items.filter(\.isAvailable).map(\.url) == [file])
        TemporaryStorage(root: files.storage.root).removeAll()
        #expect(!manager.fileExists(atPath: folder.path))
    }

    @Test func failureCannotIdentifyAFileByItsAnnouncedName() async throws {
        let receiver = try controller.reader.receive(["note.txt"], into: shelf)
        let other = try #require(receiver.folder).appendingPathComponent("note.txt")
        try Data("foreign".utf8).write(to: other)
        await receiver.deliver(to: controller.reader, error: CocoaError(.fileWriteUnknown))
        files.storage.removeAll()
        #expect(try String(contentsOf: other, encoding: .utf8) == "foreign")
    }

    @Test(arguments: [false, true])
    func packageCleanupOnlyDeletesTheContentsAsDelivered(replace: Bool) async throws {
        let receiver = try controller.reader.receive(["note.rtfd"], into: shelf)
        let package = try #require(receiver.folder).appendingPathComponent("note.rtfd", isDirectory: true)
        let nested = package.appendingPathComponent("contents", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let text = nested.appendingPathComponent("note.txt")
        let picture = package.appendingPathComponent("picture.jpg")
        try Data("text".utf8).write(to: text)
        try Data("picture".utf8).write(to: picture)
        await receiver.deliver(package, to: controller.reader)
        try #require(shelf.items.first?.isAvailable == true)
        if replace {
            try manager.removeItem(at: text)
            try Data("other".utf8).write(to: text)
        }
        clear()
        #expect(!manager.fileExists(atPath: picture.path))
        if replace {
            files.storage.removeAll()
            #expect(try String(contentsOf: text, encoding: .utf8) == "other")
        } else {
            #expect(!manager.fileExists(atPath: package.path))
        }
    }

    @Test(arguments: [false, true])
    func packageCleanupRemovesOnlyDeliveredHardLinks(afterRestart: Bool) async throws {
        let receiver = try controller.reader.receive(["note.rtfd"], into: shelf)
        let package = try #require(receiver.folder).appendingPathComponent("note.rtfd", isDirectory: true)
        try manager.createDirectory(at: package, withIntermediateDirectories: false)
        let first = package.appendingPathComponent("first.txt")
        let second = package.appendingPathComponent("second.txt")
        let added = package.appendingPathComponent("added.txt")
        try Data("shared".utf8).write(to: first)
        try manager.linkItem(at: first, to: second)
        await receiver.deliver(package, to: controller.reader)
        try #require(shelf.items.first?.isAvailable == true)
        try manager.linkItem(at: first, to: added)

        if afterRestart {
            TemporaryStorage(root: files.storage.root).removeAll()
        } else {
            clear()
        }

        #expect(!manager.fileExists(atPath: first.path))
        #expect(!manager.fileExists(atPath: second.path))
        #expect(try String(contentsOf: added, encoding: .utf8) == "shared")
    }

    @Test func packageLinksNeverGrantOwnershipOfTheirTargets() async throws {
        let receiver = try controller.reader.receive(["note.rtfd"], into: shelf)
        let package = try #require(receiver.folder).appendingPathComponent("note.rtfd", isDirectory: true)
        try manager.createDirectory(at: package, withIntermediateDirectories: false)
        let original = files.storage.root.appendingPathComponent("original.txt")
        let link = package.appendingPathComponent("link")
        let text = package.appendingPathComponent("text")
        try Data("original".utf8).write(to: original)
        try manager.createSymbolicLink(at: link, withDestinationURL: original)
        try Data("owned".utf8).write(to: text)
        await receiver.deliver(package, to: controller.reader)
        #expect(shelf.items.filter(\.isAvailable).map(\.url) == [package])
        clear()
        #expect(!manager.fileExists(atPath: text.path))
        #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == original.path)
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
    }

    @Test func failedDropPreservesUnrelatedAndReplacedFiles() async throws {
        let receiver = try controller.reader.receive(["partial", "second"], into: shelf)
        let partial = try receiver.writeNextFile()
        let folder = partial.deletingLastPathComponent()
        let extra = folder.appendingPathComponent("other")
        try Data("outside".utf8).write(to: extra)
        await receiver.deliver(to: controller.reader, error: CocoaError(.fileWriteUnknown))
        try manager.removeItem(at: partial)
        try Data("new".utf8).write(to: partial)
        let original = files.storage.root.appendingPathComponent("original")
        try Data("unrelated".utf8).write(to: original)
        let moved = folder.appendingPathComponent("second")
        try manager.moveItem(at: original, to: moved)
        await receiver.deliver(to: controller.reader, error: CocoaError(.fileWriteUnknown))
        files.storage.removeAll()
        #expect(try String(contentsOf: extra, encoding: .utf8) == "outside")
        #expect(try String(contentsOf: partial, encoding: .utf8) == "new")
        #expect(try String(contentsOf: moved, encoding: .utf8) == "unrelated")
    }

    @Test func freshStorageOnlyCleansUpIdentifiedFiles() throws {
        let note = try put("Note")
        let replaced = try put("Report")
        let copy = files.storage.root.appendingPathComponent("copy.txt")
        try manager.copyItem(at: note, to: copy)
        try manager.removeItem(at: replaced)
        try manager.copyItem(at: note, to: replaced)
        let folder = try files.storage.makeFolder()
        let foreign = folder.appendingPathComponent("unrelated.txt")
        try Data("other".utf8).write(to: foreign)

        TemporaryStorage(root: files.storage.root).removeAll()

        #expect(!manager.fileExists(atPath: note.path))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "Note")
        #expect(try String(contentsOf: replaced, encoding: .utf8) == "Note")
        #expect(try String(contentsOf: foreign, encoding: .utf8) == "other")
    }
}
