import AppKit
import Testing
@testable import Shelf

/// What an app can still take from a workspace after the user moves on (F34, F35).
@MainActor
final class CatHandoverTests: CatsFixture {
    @Test func aWorkspaceKeepsWhatItHandsOver() throws {
        let cat = try makeCat("会社案内")
        cat.shelf.append([try original("a.txt")])
        controller.show(near: point)
        for _ in 1...2 {
            let drag = try content.drag(pocket.papers)
            #expect(drag.writers.count == 2)
            drag.end(.copy)
            #expect(cat.shelf.items.count == 2 && cat.shelf.items.allSatisfy { $0.isAvailable } && controller.isVisible)
        }
        // A small cat gives what it has, too, and does not have to be opened for that.
        controller.use(hand, opening: false)
        controller.hide()
        controller.show(near: point)
        let drag = try content.drag(controller.small(of: cat).papers)
        #expect(drag.writers.count == 2)
        drag.end(.copy)
        #expect(cat.shelf.items.count == 2 && controller.current === hand)
    }

    @Test func aReceiverCanReadAfterTheCatHasSleptAndTheCardIsGone() throws {
        let cat = try makeCat("first")
        controller.show(near: point)
        let drag = try content.drag(pocket.papers)
        let url = try #require((drag.writers.first as? NSURL) as URL?)
        drag.end(.copy)
        controller.rest(cat)
        controller.wake(cat.id)
        try #require(controller.current.id == cat.id)
        try #require(controller.current.shelf.items.first?.url == url)
        try #require(FileManager.default.fileExists(atPath: url.path))
        controller.current.clear()
        controller.current.finishRemoval()
        #expect(try String(contentsOf: url, encoding: .utf8) == "first")
        controller.workspaces.finish()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func switchingKeepsTheResultAndRestingReleasesItWithoutCancellingDelivery() async throws {
        let cat = try makeCat("本文")
        controller.unfold(near: point)
        let id = try #require(cat.shelf.items.first?.id)
        content.select(id, command: true)
        try await content.showHTMLResult()
        let drag = try content.dragResult()
        drag.end(.copy)
        controller.use(hand)
        controller.use(cat)
        #expect(content.selectedIDs == [id] && content.htmlOrigin != nil)
        controller.rest(cat)
        controller.wake(cat.id)
        #expect(content.selectedIDs.isEmpty && content.htmlOrigin == nil)
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        try drag.provider.write(to: copy)
        #expect(try Data(contentsOf: copy) == Data("本文".utf8))
    }
}
