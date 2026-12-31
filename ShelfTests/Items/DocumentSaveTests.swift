import Foundation
import Testing
@testable import Shelf

@MainActor
final class DocumentSaveTests: ShelfFixture {
    @Test func movingOpenedOriginalsKeepsObservingTheCardsAlreadyThere() async throws {
        let source = Shelf(followsSaves: true)
        let urls = try ["one.txt", "two.txt"].map { try files.makeFile($0, contents: "before") }
        let opened = urls.map { FileReference(url: $0) }
        let existing = urls.map { FileReference(url: $0) }
        shelf.append(existing.map(ShelfItem.file))
        source.append(opened.map(ShelfItem.file))
        for reference in opened { source.observeSaves(of: reference) }
        try #require(urls.allSatisfy { presenterCount(at: $0) == 1 })
        let removal = try #require(source.removeForUndo(opened.map(\.id)))
        shelf.append(removal.items, takingOver: removal)
        #expect(shelf.items.map(\.id) == existing.map(\.id))
        try #require(urls.allSatisfy { presenterCount(at: $0) == 1 })

        let draft = try files.makeFile("draft.txt", contents: "after")
        try await coordinatedWrite(to: urls[1]) { url in
            _ = try FileManager.default.replaceItemAt(url, withItemAt: draft)
        }
        try await waitUntil { shelf.items.last?.identity == FileIdentity(urls[1]) }
        let saved = try #require(shelf.refreshedItem(id: existing[1].id))
        #expect(saved.isAvailable && saved.identity != opened[1].identity)
        #expect(try String(contentsOf: saved.url, encoding: .utf8) == "after")
    }

    @Test(arguments: [false, true])
    func copyingAnOpenedOriginalFollowsSavesOnBothCards(alreadyPresent: Bool) async throws {
        let store = WorkspaceStore(folder: files.storage.root.appendingPathComponent("workspaces"))
        let manager = WorkspaceController(storage: files.storage, store: store)
        let source = try #require(manager.register())
        let hand = manager.hand.shelf
        let url = try files.makeFile("report.txt", contents: "before")
        let opened = FileReference(url: url)
        let existing = FileReference(url: url)
        source.shelf.append([.file(opened)])
        source.shelf.observeSaves(of: opened)
        if alreadyPresent { hand.append([.file(existing)]) }
        try #require(manager.transfer(.copy(source.shelf.items), from: source, to: manager.hand))
        let id = try #require(hand.items.first?.id)
        #expect(id != opened.id && hand.items.count == 1)
        if alreadyPresent { #expect(id == existing.id) }
        try #require(presenterCount(at: url) == 2)

        for contents in ["first", "second"] {
            let draft = try files.makeFile("draft.txt", contents: contents)
            try await coordinatedWrite(to: url) { _ = try FileManager.default.replaceItemAt($0, withItemAt: draft) }
            try await waitUntil { hand.items.first?.identity == FileIdentity(url) }
            let saved = try #require(hand.refreshedItem(id: id))
            #expect(saved.isAvailable && saved.identity != opened.identity)
            #expect(try String(contentsOf: saved.url, encoding: .utf8) == contents)
            if contents == "first" {
                try await waitUntil { source.shelf.items.first?.identity == saved.identity }
                #expect(source.shelf.refreshedItem(id: opened.id)?.isAvailable == true)
                try #require(manager.rest(source))
                #expect(presenterCount(at: url) == 1)
            }
        }
        let other = try files.makeFile("other.txt")
        _ = try FileManager.default.replaceItemAt(url, withItemAt: other)
        #expect(hand.refreshedItem(id: id)?.isAvailable == false)
    }

    @Test func consecutiveSavesKeepTheOpenedCardAndRefreshItsContents() async throws {
        let original = FileReference(url: try files.makeFile("report.html"))
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        var changes = 0
        shelf.onChange = { changes += 1 }

        for (index, contents) in ["FIRST", "SECOND"].enumerated() {
            let replacement = try files.makeFile("new.html", contents: contents)
            let previous = shelf.items.first?.identity
            try await coordinatedWrite(to: original.url) { url in
                _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
            }
            try await waitUntil { changes > index }
            #expect(changes == index + 1)
            #expect(shelf.items.map(\.id) == [original.id])
            let item = try #require(shelf.refreshedItem(id: original.id))
            try #require(item.isAvailable)
            #expect(item.identity != previous)
            #expect(item.identity == FileIdentity(original.url))
            #expect(try String(contentsOf: item.url, encoding: .utf8) == contents)
            #expect(try TextProduct.make(shelf.refreshedInOrder([original.id])).body(.markdown).contains(contents))
        }
        let moved = files.storage.root.appendingPathComponent("moved.html")
        try FileManager.default.moveItem(at: original.url, to: moved)
        try Data("OTHER".utf8).write(to: original.url)
        let latest = try #require(shelf.refreshedItem(id: original.id))
        #expect(latest.name == "moved.html")
        #expect(try String(contentsOf: latest.url, encoding: .utf8) == "SECOND")
    }

    /// The second one asks for the file before the shelf has looked at what the first one left.
    @Test func savesWithoutAPauseAreAllFollowed() async throws {
        let original = FileReference(url: try files.makeFile("report.txt"))
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        let drafts = try (1...4).map { try files.makeFile("draft\($0).txt", contents: "\($0)") }
        for draft in drafts {
            try await coordinatedWrite(to: original.url) { _ = try FileManager.default.replaceItemAt($0, withItemAt: draft) }
        }
        try await waitUntil { shelf.items.first?.identity == FileIdentity(original.url) }
        let saved = try #require(shelf.refreshedItem(id: original.id))
        #expect(saved.isAvailable && presenterCount(at: original.url) == 1)
        #expect(try String(contentsOf: saved.url, encoding: .utf8) == "4")
    }

    @Test func aLaterWriteCannotAdoptAnUncoordinatedReplacement() async throws {
        let original = FileReference(url: try files.makeFile("report.txt"))
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        try FileManager.default.removeItem(at: original.url)
        try Data("OTHER".utf8).write(to: original.url)
        try await coordinatedWrite(to: original.url) { url in
            try Data("STILL OTHER".utf8).write(to: url)
        }
        #expect(shelf.refreshedItem(id: original.id)?.isAvailable == false)
    }

    @Test(arguments: [false, true])
    func coordinatedSwapCannotReplaceAMovedOrDeletedOriginal(move: Bool) async throws {
        let original = FileReference(url: try files.makeFile("report.txt", contents: "ORIGINAL"))
        let moved = files.storage.root.appendingPathComponent("moved.txt")
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        try await coordinatedWrite(to: original.url) { url in
            if move {
                try FileManager.default.moveItem(at: url, to: moved)
                try FileManager.default.copyItem(at: moved, to: url)
                let created = try #require(moved.resourceValues(forKeys: [.creationDateKey]).creationDate)
                try #require(url.resourceValues(forKeys: [.creationDateKey]).creationDate == created)
            } else {
                try FileManager.default.removeItem(at: url)
            }
            try Data("OTHER".utf8).write(to: url)
        }
        try await waitUntil { presenterCount(at: original.url) == 0 }
        let item = try #require(shelf.refreshedItem(id: original.id))
        #expect(item.identity == original.identity)
        #expect(item.isAvailable == move)
        if move { #expect(try String(contentsOf: item.url, encoding: .utf8) == "ORIGINAL") }
    }

    /// A safe save keeps the date as Foundation reads it. A file made less than a microsecond later is another one.
    @Test func aCoordinatedReplacementNeedsExactlyTheSameCreationDate() async throws {
        let original = FileReference(url: try files.makeFile("report.txt", contents: "ORIGINAL"))
        let created = try #require(original.identity).creationDate
        #expect(try original.url.resourceValues(forKeys: [.creationDateKey]).creationDate == created)
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        let seconds = created.timeIntervalSinceReferenceDate
        let other = Date(timeIntervalSinceReferenceDate: seconds + 5 * seconds.ulp)
        try await coordinatedWrite(to: original.url) { url in
            try FileManager.default.removeItem(at: url)
            try Data("OTHER".utf8).write(to: url)
            try FileManager.default.setAttributes([.creationDate: other], ofItemAtPath: url.path)
        }
        try await waitUntil { presenterCount(at: original.url) == 0 }
        #expect(FileIdentity(original.url)?.creationDate == other)
        #expect(shelf.refreshedItem(id: original.id)?.isAvailable == false)
    }

    @Test func deletionNoticeRejectsEvenAReplacementWithTheSameCreationDate() async throws {
        let original = FileReference(url: try files.makeFile("report.txt"))
        let replacement = try files.makeFile("other.txt", contents: "OTHER")
        shelf.append([.file(original)])
        shelf.observeSaves(of: original)
        try await coordinatedWrite(to: original.url, options: .forReplacing) { url in
            _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        }
        #expect(presenterCount(at: original.url) == 0)
        #expect(shelf.refreshedItem(id: original.id)?.isAvailable == false)
    }

    /// The app can have the file while the shelf still waits for the server.
    @Test func savesOfAnOriginalWithALateServerAreFollowed() async throws {
        let original = FileReference(url: try files.makeFile("report.txt", contents: "FIRST"))
        shelf.append([.file(original)])
        let answered = DispatchSemaphore(value: 0)
        defer { answered.signal() }
        let work = shelf.volumes.start(on: shelf.volumeOf(original)) { answered.wait() }
        try #require(work != nil)
        let late = try #require(shelf.refreshedItem(id: original.id)?.original)
        shelf.observeSaves(of: late)
        answered.signal()
        #expect(late.problem == .unanswered && presenterCount(at: original.url) == 1)
        try await waitUntil { shelf.items.first?.isAvailable == true }

        let draft = try files.makeFile("draft.txt", contents: "SECOND")
        try await coordinatedWrite(to: original.url) { _ = try FileManager.default.replaceItemAt($0, withItemAt: draft) }
        try await waitUntil { shelf.items.first?.identity == FileIdentity(original.url) }
        #expect(shelf.refreshedItem(id: original.id)?.isAvailable == true)
    }

    @Test func observesOnlyOpenedRegularFilesUntilRemoval() throws {
        let first = FileReference(url: try files.makeFile("first.txt"))
        let last = FileReference(url: try files.makeFile("last.txt"))
        let folder = FileReference(url: files.storage.root)
        shelf.append([.file(first), .file(last), .file(folder)])
        shelf.observeSaves(of: first)
        shelf.observeSaves(of: first)
        shelf.observeSaves(of: folder)
        #expect(presenterCount(at: first.url) == 1)
        #expect(presenterCount(at: last.url) == 0)
        #expect(presenterCount(at: folder.url) == 0)

        shelf.observeSaves(of: last)
        shelf.remove([first.id])
        shelf.observeSaves(of: first)
        #expect(presenterCount(at: first.url) == 0)
        #expect(presenterCount(at: last.url) == 1)
        shelf.remove(shelf.items.map(\.id))
        #expect(presenterCount(at: last.url) == 0)
    }
}
