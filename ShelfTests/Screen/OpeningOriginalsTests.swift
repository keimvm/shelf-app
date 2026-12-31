import AppKit
import Testing
@testable import Shelf

/// Originals that take long to open, while the user goes on with the cats (F28).
@MainActor
final class OpeningOriginalsTests: CatsFixture {
    private var asked: [URL] = []
    private var answers: [@MainActor (Bool) -> Void] = []

    /// Opens the original from the shelf of the cat, which comes into use. Nothing answers yet.
    private func open(_ item: ShelfItem, on cat: Cat) {
        controller.use(cat)
        content.openFile = { [unowned self] url, answer in
            asked.append(url)
            answers.append(answer)
        }
        content.openOriginal(item.id)
    }

    private func answer(_ index: Int, _ isOpen: Bool) throws {
        try #require(answers.indices.contains(index))
        answers[index](isOpen)
    }

    @Test func anOriginalOnItsWayToAnotherCatOpensOnceAndIsFollowedThere() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        let page = try original("a.txt")
        let other = try original("b.txt")
        hand.shelf.append([other, page])
        open(page, on: hand)
        try #require(controller.transfer(.move([page]), from: hand, to: cat))
        open(page, on: cat)
        #expect(asked == [page.url])
        try answer(0, true)
        #expect(presenterCount(at: page.url) == 1 && presenterCount(at: other.url) == 0)
        cat.shelf.remove([page.id])
        #expect(presenterCount(at: page.url) == 0)
    }

    /// Another card can stand for the same file, and stays when the first one joins it.
    @Test func theCardThatWasThereAlreadyIsToldAboutTheFile() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        let page = try original("a.txt")
        let same = ShelfItem.file(FileReference(url: page.url))
        hand.shelf.append([page])
        cat.shelf.append([same])
        open(page, on: hand)
        open(same, on: cat)
        #expect(asked == [page.url])
        try #require(controller.transfer(.move([page]), from: hand, to: cat))
        #expect(!cat.shelf.items.contains { $0.id == page.id })
        try answer(0, false)
        #expect(cat.failure == ShelfNotice(failedToOpen: "a.txt") && hand.failure == nil)
    }

    /// The news is about something from before. It waits with its cat until the user comes back to it.
    @Test(arguments: [false, true])
    func lateNewsLeavesTheUserWithTheCatInUse(isInUse: Bool) throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        controller.opening.canKeepWaiting = { _ in true }
        let page = try original("a.txt")
        cat.shelf.append([page])
        open(page, on: cat)
        if !isInUse { controller.use(hand) }
        recordAnnouncements()
        time.advance(by: 1)
        #expect(cat.failure == ShelfNotice(waitingToOpen: "a.txt"))
        try answer(0, false)
        #expect(cat.failure == ShelfNotice(failedToOpen: "a.txt"))
        #expect(controller.current === (isInUse ? cat : hand) && announcements.count == (isInUse ? 2 : 0))
        controller.use(cat)
        #expect(content.view.texts.contains { $0.hasPrefix("開けませんでした") })

        // The next drop on this cat fails immediately. Only the earlier operation was late.
        controller.use(hand)
        let before = announcements.count
        cat.failure = ShelfNotice(refusedDrop: .full)
        #expect(controller.current === cat && announcements.count == before + 1)
    }

    @Test func theNoticeStaysWhileAnotherOriginalWithItsNameIsOpening() throws {
        controller.unfold(near: point)
        controller.opening.canKeepWaiting = { _ in true }
        let namesake = try files.storage.makeFolder().appendingPathComponent("a.txt")
        try Data().write(to: namesake)
        let pages = [try original("a.txt"), .file(FileReference(url: namesake))]
        hand.shelf.append(pages)
        for page in pages { open(page, on: hand) }
        try #require(asked == pages.map(\.url))
        time.advance(by: 1)
        try answer(0, true)
        #expect(hand.failure == ShelfNotice(waitingToOpen: "a.txt"))
        try answer(1, true)
        #expect(hand.failure == nil)
    }
}
