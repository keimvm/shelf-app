import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// Starting and ending through the shortcut, on the shelf of the app.
@MainActor
final class KeyboardShortcutTests: ShelfControllerFixture {
    private func panel() throws -> ShelfPanel { try #require(content.view.window as? ShelfPanel) }

    @Test func theShortcutShowsTheShelfTakesTheKeyboardAndGivesItBack() throws {
        try addFile("1.txt")
        try addFile("2.txt")
        let front = NSWorkspace.shared.frontmostApplication
        controller.toggleKeyboard(near: point)
        let panel = try panel()
        #expect(controller.isVisible && panel.isKeyWindow)
        #expect(content.markedCard == shelf.items[0].id)
        let frame = panel.frame
        try press(kVK_RightArrow)
        controller.toggleKeyboard(near: CGPoint(x: point.x + 300, y: point.y))
        #expect(controller.isVisible && !panel.isKeyWindow && NSApp.keyWindow == nil)
        #expect(content.markedCard == nil && panel.frame == frame)
        for _ in 1...3 {
            // The shelf is already shown and stays where it is.
            controller.toggleKeyboard(near: CGPoint(x: point.x + 300, y: point.y))
            #expect(panel.isKeyWindow && panel.frame == frame)
            #expect(content.markedCard == shelf.items[1].id)
            controller.toggleKeyboard(near: point)
            #expect(!panel.isKeyWindow && NSApp.keyWindow == nil && controller.isVisible)
        }
        #expect(NSWorkspace.shared.frontmostApplication == front)
        #expect(content.selectedIDs.isEmpty)
    }

    @Test func showingTheShelfNeverTakesTheKeyboard() throws {
        controller.toggle(near: point)
        let panel = try panel()
        #expect(controller.isVisible && !panel.isKeyWindow)
        controller.toggleKeyboard(near: point)
        #expect(panel.isKeyWindow)
        // The other shortcut still hides the shelf, and shows it again without the keyboard.
        controller.toggle(near: point)
        #expect(!controller.isVisible && NSApp.keyWindow == nil)
        controller.toggle(near: point)
        #expect(controller.isVisible && NSApp.keyWindow == nil)
    }

    @Test func hidingGivesTheKeyboardBackBeforeTheAnimationEnds() throws {
        try addFile("1.txt")
        controller.motion.reducesMotion = { false }
        controller.motion.clock = { 0 }
        controller.toggleKeyboard(near: point)
        let panel = try panel()
        let view = content
        controller.motion.finish()
        try press(kVK_Space)
        try #require(view.quickLookPanel != nil)
        controller.hide()
        #expect(panel.isVisible && !controller.isVisible)
        #expect(!panel.isKeyWindow && NSApp.keyWindow == nil && view.quickLookPanel == nil)
        try press(kVK_Return)
        #expect(view.selectedIDs.isEmpty)
        // Taken up again while it is still closing.
        controller.toggleKeyboard(near: point)
        #expect(controller.isVisible && panel.isKeyWindow)
        controller.hide()
        controller.motion.finish()
        #expect(!panel.isVisible && NSApp.keyWindow == nil)
    }

    /// After a click the shelf has the keyboard as well, so Esc ends that in the same way.
    @Test(arguments: [true, false])
    func escapeHidesTheShelfWithItsCatAndGivesTheKeyboardBack(afterClick: Bool) throws {
        let file = ShelfItem.file(try addFile("1.txt"))
        let front = NSWorkspace.shared.frontmostApplication
        controller.motion.reducesMotion = { false }
        controller.motion.clock = { 0 }
        if afterClick {
            controller.unfold(near: point)
            controller.motion.finish()
            try content.cell(0).onSelect?(file.id, false)
        } else {
            controller.toggleKeyboard(near: point)
            controller.motion.finish()
            try press(kVK_Return)
        }
        let panel = try panel()
        let cat = try #require(pocket.window)
        try press(kVK_Space)
        try #require(panel.isKeyWindow && content.quickLookPanel != nil)
        try press(kVK_Escape)
        #expect(content.quickLookPanel == nil && controller.isOpen && panel.isKeyWindow)
        try press(kVK_Escape)
        #expect(!controller.isVisible && !controller.isOpen && !panel.isKeyWindow && NSApp.keyWindow == nil)
        #expect(NSWorkspace.shared.frontmostApplication == front)
        controller.motion.finish()
        #expect(!panel.isVisible && !cat.isVisible && NSApp.keyWindow == nil)
        controller.unfold(near: point)
        #expect(shelf.items == [file] && content.selectedIDs == [file.id])
        #expect(controller.isOpen && NSApp.keyWindow == nil)
    }

    /// Otherwise the Return meant for the undo button would go to the app behind the shelf.
    @Test(arguments: [true, false])
    func anEmptiedShelfStaysWhileTheKeysAreAtWork(startsBefore: Bool) throws {
        let item = ShelfItem.generated(try files.storage.write(Data("本文".utf8), named: "note.txt"), .text)
        shelf.append([item])
        startsBefore ? controller.toggleKeyboard(near: point) : controller.show(near: point)
        controller.current.clear()
        if !startsBefore { controller.toggleKeyboard(near: point) }
        time.advance(by: 25)
        #expect(controller.isVisible)
        for _ in 1...5 where content.focusedButton !== content.footer.undoButton { try press(kVK_Tab) }
        try press(kVK_Return)
        #expect(shelf.items == [item])

        controller.current.clear()
        content.focus.hide()
        time.advance(by: 10)
        #expect(!controller.isVisible)
    }

    @Test func theHideButtonAndAnEmptiedShelfGiveTheKeyboardBack() throws {
        for hides in [true, false] {
            let item = ShelfItem.file(try addFile("\(hides).txt"))
            controller.toggleKeyboard(near: point)
            try #require(try panel().isKeyWindow)
            if hides {
                try press(kVK_Tab)
                try press(kVK_Return)
                #expect(shelf.items == [item])
            } else {
                controller.current.clear()
            }
            #expect(!controller.isVisible && NSApp.keyWindow == nil)
        }
    }
}
