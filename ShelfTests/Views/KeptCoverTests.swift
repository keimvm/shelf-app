import AppKit
import Testing
@testable import Shelf

/// Which files are read again to draw the cards and the papers of the cat, and when their covers are given up.
final class KeptCoverTests: ShelfControllerFixture {
    private let covers = CardCover.Store.shared
    private let readFile = CardCover.Store.shared.read
    /// The names of the files that were read since the last look at them.
    private var read: [String] = []

    init() {
        super.init()
        covers.read = { [unowned self] url, identity in
            read.append(url.lastPathComponent)
            return await readFile(url, identity)
        }
        controller.unfold(near: point)
    }

    isolated deinit { covers.read = readFile }

    private func excerpt(_ paper: CardPaper?) -> String? {
        if case .excerpt(let text) = paper?.cover { text } else { nil }
    }

    /// What the cards and then the papers of the cat show of their files.
    private var shown: [String?] {
        content.view.layoutSubtreeIfNeeded()
        let cards = shelf.items.indices.compactMap { index in
            content.collectionView.item(at: IndexPath(item: index, section: 0)) as? ShelfItemView
        }
        return cards.map { excerpt($0.paper) } + shelf.items.suffix(4).map { excerpt(pocket.sheet(for: $0.id)?.paper) }
    }

    /// Adds files that hold their own names, and waits until all that can be seen show it.
    private func addFiles(_ names: String...) async throws {
        for name in names { try addFile(name, contents: name) }
        try await waitUntil { !shown.contains(nil) }
    }

    /// As an app that does not save safely, and puts the date back.
    private func overwrite(_ url: URL, with text: String) throws {
        let handle = try FileHandle(forWritingTo: url)
        var info = stat()
        try #require(fstat(handle.fileDescriptor, &info) == 0)
        try handle.write(contentsOf: Data(text.utf8))
        // A `Date` would lose the last digits.
        try #require(futimens(handle.fileDescriptor, [info.st_atimespec, info.st_mtimespec]) == 0)
        try handle.close()
    }

    @Test func onlyANewFileIsRead() async throws {
        try await addFiles("a.txt", "b.txt", "c.txt")
        read = []
        try await addFiles("d.txt")
        #expect(Set(read) == ["d.txt"])

        // The covers are there before anything could be read.
        read = []
        controller.current.remove([shelf.items[1].id])
        #expect(shown == ["a.txt", "c.txt", "d.txt", "a.txt", "c.txt", "d.txt"])
        controller.current.undoRemoval()
        #expect(shown == ["a.txt", "b.txt", "c.txt", "d.txt", "a.txt", "b.txt", "c.txt", "d.txt"])
        controller.current.clear()
        controller.current.undoRemoval()
        #expect(shown.count == 8 && !shown.contains(nil))
        shelf.refreshFiles()
        await drainMainQueue()
        #expect(read.isEmpty)
    }

    @Test func aFileWrittenToIsReadAgainWithoutTheOthers() async throws {
        try await addFiles("a.txt", "b.txt")
        read = []
        try overwrite(shelf.items[0].url, with: "A.TXT")
        // The date and the size are the same as before.
        shelf.refreshFiles()
        #expect(shown == [nil, "b.txt", nil, "b.txt"])
        try await waitUntil { !shown.contains(nil) }
        #expect(shown == ["A.TXT", "b.txt", "A.TXT", "b.txt"] && Set(read) == ["a.txt"])

        // Dropping it once more adds nothing, but looks at it.
        read = []
        try overwrite(shelf.items[0].url, with: "again")
        shelf.append([.file(FileReference(url: shelf.items[0].url))])
        try await waitUntil { !shown.contains(nil) }
        #expect(shown == ["again", "b.txt", "again", "b.txt"] && Set(read) == ["a.txt"])
    }

    /// Making the cards anew would lose the press, the preview and the result.
    @Test func aWriteLeavesWhatTheUserIsDoingAlone() async throws {
        try await addFiles("a.txt", "b.txt")
        content.toggleQuickLook(shelf.items[0].id)
        let preview = try #require(content.quickLookPanel)
        let bench = controller.current.workbench
        bench.select(shelf.items.map(\.id))
        bench.makeZIP()
        await bench.zipTask?.value
        let result = try #require(bench.selection?.body.result?.id)

        let card = try content.cell(0).view
        let press = try event(.leftMouseDown, in: card), release = try event(.leftMouseUp, in: card)
        card.mouseDown(with: press)
        try overwrite(shelf.items[0].url, with: "A.TXT")
        shelf.refreshFiles()
        #expect(bench.selection?.body.result?.id == result && content.quickLookPanel === preview)
        #expect(try content.cell(0).view === card)
        card.mouseUp(with: release)
        #expect(bench.selectedIDs == [shelf.items[1].id])
        preview.close()
    }

    @Test func aCoverGoesWithTheLastChanceToSeeItsItem() async throws {
        try await addFiles("a.txt", "b.txt")
        let items = shelf.items
        controller.current.remove([items[0].id])
        #expect(items.allSatisfy { covers.cover(of: $0) != nil })
        time.advance(by: Cat.undoInterval)
        #expect(covers.cover(of: items[0]) == nil && covers.cover(of: items[1]) != nil)

        // What the file held before goes as well.
        try overwrite(items[1].url, with: "B.TXT")
        shelf.refreshFiles()
        #expect(covers.cover(of: items[1]) == nil)
        try await waitUntil { !shown.contains(nil) }
        let rewritten = shelf.items[0]
        #expect(covers.cover(of: rewritten) != nil)
        controller.current.takeOut([rewritten.id])
        #expect(covers.cover(of: rewritten) == nil)
    }

    @Test func theCoversUsedLeastRecentlyMakeRoom() throws {
        let context = try #require(CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 4096,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let room = CardCover.Store.limit / (4096 * 1024)
        let items = try (0...room).map { ShelfItem.file(FileReference(url: try files.makeFile("\($0).png"))) }
        let store = CardCover.Store()
        for item in items.dropLast() {
            // The same one twice takes its room only once.
            store.keep(.image(image), of: item)
            store.keep(.image(image), of: item)
        }
        #expect(items.dropLast().reversed().allSatisfy { store.cover(of: $0) != nil })
        store.keep(.image(image), of: items[room])
        #expect(items.indices.filter { store.cover(of: items[$0]) == nil } == [room - 1])

        // A file that could not be read is tried again.
        let other = ShelfItem.file(FileReference(url: try files.makeFile("other.png")))
        store.keep(.file, of: other)
        #expect(store.cover(of: other) == nil)
    }
}
