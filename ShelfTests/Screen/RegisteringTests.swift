import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// Making a workspace out of what is at hand, and its name (F33).
@MainActor
final class RegisteringTests: CatsFixture {
    @Test func whatIsOnTheShelfBecomesTheWorkspace() throws {
        let front = NSWorkspace.shared.frontmostApplication
        controller.unfold(near: point)
        let items = [try original("a.txt"), try original("b.txt")]
        hand.shelf.append(items)
        let text = try clipboard.dropText("本文", into: hand.shelf, using: hand.reader)
        #expect(row.newcomer.label.text == "作業場にする")
        #expect(row.newcomer.accessibilityPerformPress())

        let cat = controller.current
        #expect(cat.isWorkspace && controller.cats.count == 2 && hand.shelf.items.isEmpty)
        #expect(cat.shelf.items.map(\.id) == items.map(\.id) + [text.id])
        #expect(cat.name == files.storage.root.lastPathComponent)
        #expect(controller.isOpen && content.cat.isWorkspace && content.cat.keepsItems)
        #expect(seats == ["手元", cat.name, "+", "箱"])
        // The text now belongs to the workspace, and nothing of it is left at hand.
        let copy = try #require(cat.shelf.items.last?.generatedFile)
        #expect(try copy.readText() == "本文")
        #expect(copy.url.path.hasPrefix(cat.storage.root.path))
        runMainLoopOnce()
        #expect(!FileManager.default.fileExists(atPath: text.url.path))
        #expect(controller.tag(of: cat).isEditing && NSWorkspace.shared.frontmostApplication == front)
    }

    @Test func registeringKeepsDistinctOriginalsLastSeenAtTheSamePath() async throws {
        controller.unfold(near: point)
        let old = try original("report.txt")
        hand.shelf.append([old])
        try FileManager.default.removeItem(at: old.url)
        let replacement = try original("report.txt")
        hand.shelf.append([replacement])
        try #require(hand.shelf.items.count == 2 && old.identity != replacement.identity)
        try FileManager.default.removeItem(at: replacement.url)
        try await hand.shelf.refreshFilesAndWait()
        try #require(hand.shelf.items.map(\.problem) == [.missing, .missing])
        let new = try #require(controller.register())
        #expect(hand.shelf.items.isEmpty)
        #expect(new.shelf.items.map(\.id) == [old.id, replacement.id])
        restart()
        #expect(controller.cats[1].shelf.items.map(\.id) == [old.id, replacement.id])
    }

    @Test(arguments: [(kVK_Return, "秋の案内"), (kVK_Escape, nil)] as [(Int, String?)])
    func returnGivesTheNameAndEscapeKeepsIt(key: Int, expected: String?) throws {
        controller.unfold(near: point)
        let cat = try #require(controller.register())
        let suggested = cat.name
        #expect(suggested == "作業場 1")
        try #require(controller.rowPanel?.isKeyWindow == true)
        let editor = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        #expect(editor.selectedRange() == NSRange(location: 0, length: (suggested as NSString).length))
        editor.insertText("秋の案内", replacementRange: editor.selectedRange())
        try press(key)
        #expect(!controller.tag(of: cat).isEditing && cat.name == expected ?? suggested && controller.tag(of: cat).text == cat.name)
        #expect(pocket.title.contains(cat.name))
        #expect(controller.rowPanel?.isKeyWindow == false && controller.isOpen)
    }

    /// Someone who does not care about the name goes on working elsewhere.
    @Test func leavingTheNameTakesWhatIsThere() throws {
        controller.unfold(near: point)
        let cat = try #require(controller.register())
        let editor = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        editor.insertText("秋の案内", replacementRange: editor.selectedRange())
        controller.fold()
        #expect(cat.name == "秋の案内" && !controller.tag(of: cat).isEditing)
        controller.open()
        controller.rename(cat)
        let again = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        again.insertText("  ", replacementRange: again.selectedRange())
        controller.finishNaming()
        #expect(cat.name == "秋の案内")
        controller.rename(cat)
        let last = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        last.insertText("冬の案内", replacementRange: last.selectedRange())
        #expect(controller.small(of: hand).face.accessibilityPerformPress())
        #expect(cat.name == "冬の案内" && !controller.tag(of: cat).isEditing && controller.current === hand && controller.rowPanel?.isKeyWindow == false)
    }

    @Test func aWorkspaceThatCannotTakeTheFilesLeavesThemAtHand() throws {
        controller.unfold(near: point)
        let item = try original("a.txt")
        hand.shelf.append([item])
        let text = try clipboard.dropText("本文", into: hand.shelf, using: hand.reader)
        try Data().write(to: folder)
        #expect(controller.register() == nil)
        #expect(controller.cats.count == 1 && hand.shelf.items == [item, text])
        #expect(try text.generatedFile?.readText() == "本文")
        #expect(content.view.texts.contains { $0.contains("作業場") })
    }

    @Test(arguments: [false, true])
    func filesOnTheirWayComeFirst(alreadyHasItems: Bool) async throws {
        func checkHover(_ button: NewcomerView, enabled: Bool) throws {
            // Only the outline takes a click.
            button.mouseEntered(with: try event(.mouseMoved, in: button, x: 4, y: 60))
            #expect(!button.label.isPointed)
            let move = try event(.mouseMoved, in: button, x: button.bounds.midX, y: 30)
            button.mouseExited(with: move)
            let idle = try pixels(button)
            button.mouseMoved(with: move)
            #expect((try pixels(button) != idle) == enabled)
            #expect(button.label.isPointed == enabled)
            button.mouseExited(with: move)
            #expect(!button.label.isPointed)
        }

        controller.unfold(near: point)
        if alreadyHasItems { hand.shelf.append([try original("a.txt")]) }
        let pending = try hand.reader.receive(["late.txt"], into: hand.shelf)
        try checkHover(row.newcomer, enabled: false)
        #expect(!row.newcomer.accessibilityPerformPress())
        #expect(!row.newcomer.isEnabled && controller.register() == nil)
        _ = try pending.writeNextFile()
        await pending.deliver(to: hand.reader)
        try checkHover(row.newcomer, enabled: true)
        #expect(row.newcomer.isEnabled)
        #expect(controller.register()?.shelf.items.count == (alreadyHasItems ? 2 : 1))
    }
}
