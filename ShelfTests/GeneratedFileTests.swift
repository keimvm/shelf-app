import AppKit
import Testing
@testable import Shelf

@MainActor
final class GeneratedFileTests {
    private let files = TestFiles()
    private let pasteboard = NSPasteboard.withUniqueName()
    private let controller: ShelfController
    private let manager = FileManager.default
    private var shelf: Shelf { controller.shelf }

    init() {
        controller = ShelfController(storage: files.storage)
    }

    isolated deinit {
        pasteboard.releaseGlobally()
    }

    private func put(_ text: String) throws -> URL {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let accepted = controller.reader.read(pasteboard) { [shelf] in shelf.append($0) }
        try #require(accepted)
        return try #require(shelf.items.last?.url)
    }

    @Test func removingMovedTextKeepsTheNewNote() throws {
        let old = try put("Note\nfirst")
        let moved = old.deletingLastPathComponent().appendingPathComponent("moved.txt")
        try manager.moveItem(at: old, to: moved)
        let new = try put("Note\nsecond")
        try #require(old == new)
        shelf.refreshFiles()
        #expect(shelf.items.map(\.isAvailable) == [false, true])

        let view = ShelfViewController(shelf: shelf, reader: controller.reader)
        let window = NSWindow(contentViewController: view)
        defer { window.close() }
        window.setContentSize(ShelfController.size)
        view.view.layoutSubtreeIfNeeded()
        view.onRemove = { [controller] in controller.remove($0, keepingFilesFor: 0) }
        let first = try #require(view.collectionViewInGrid?.item(at: IndexPath(item: 0, section: 0)) as? ShelfItemView)
        let menu = try #require(first.onMenu?(first))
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
        controller.clear()
        #expect(try String(contentsOf: url, encoding: .utf8) == "unrelated")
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

private extension ShelfViewController {
    var collectionViewInGrid: NSCollectionView? {
        func collection(in view: NSView) -> NSCollectionView? {
            if let grid = view as? NSCollectionView { return grid }
            return view.subviews.compactMap(collection(in:)).first
        }
        return collection(in: view)
    }
}
