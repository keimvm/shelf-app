import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

@MainActor
final class ShelfKeyboardTests: ShelfKeyboardFixture {
    private func card(_ index: Int) -> NSView? { try? view.cell(index).view }

    private var focusedButtons: [ShelfButton] {
        view.view.descendants(of: ShelfButton.self).filter(\.isFocused)
    }
    private var focusedTitle: String? {
        let button = focusedButtons.first
        return button.map { $0.title.isEmpty ? $0.accessibilityLabel() ?? "" : $0.title }
    }

    @Test func theMarkMovesWithoutChangingTheSelectionAndStaysInView() throws {
        let ids = try add("1.txt", "2.txt", "3.txt", "4.txt", "5.txt", "6.txt")
        #expect(marked.isEmpty)
        // Adding items has scrolled to the end.
        view.startKeyboard()
        try #require(panel.isKeyWindow)
        #expect(marked == [ids[2]] && view.selectedIDs.isEmpty)
        view.select(ids[4], command: true)
        try press(kVK_RightArrow)
        #expect(marked == [ids[3]])
        for _ in 1...3 { try press(kVK_LeftArrow, repeating: true) }
        #expect(marked == [ids[0]])
        #expect(view.strip.indexesInView.first == 0)
        try press(kVK_LeftArrow)
        #expect(marked == [ids[0]])
        for _ in 1...8 { try press(kVK_RightArrow) }
        #expect(marked == [ids[5]] && view.strip.indexesInView.last == 5)
        for flags in [NSEvent.ModifierFlags.shift, .command, .option, .control] { try press(kVK_LeftArrow, flags) }
        #expect(marked == [ids[5]])
        #expect(view.selectedIDs == [ids[4]])
    }

    @Test func returnAddsToTheEndOfTheSelectionAndTakesAway() throws {
        let ids = try add("1.txt", "2.txt", "3.txt")
        view.startKeyboard()
        try press(kVK_RightArrow)
        try press(kVK_Return)
        try press(kVK_LeftArrow)
        try press(kVK_ANSI_KeypadEnter, .numericPad)
        #expect(view.selectedIDs == [ids[1], ids[0]])
        #expect(try view.cell(0).view.accessibilityValue() as? String == "選択順 2")
        try press(kVK_Return, repeating: true)
        try press(kVK_Return, .shift)
        try press(kVK_Return, .command)
        #expect(view.selectedIDs == [ids[1], ids[0]])
        try press(kVK_Return)
        #expect(view.selectedIDs == [ids[1]] && marked == [ids[0]])
        #expect(try view.cell(0).view.accessibilityValue() == nil)
        // Nothing takes an item off the shelf.
        try press(kVK_Delete)
        try press(kVK_ForwardDelete, .function)
        #expect(shelf.items.map(\.id) == ids)
    }

    @Test func commandASelectsEverythingThatCanBeHandedOverAndClears() async throws {
        let missing = try add("gone.txt")
        let ids = try add("1.txt", "2.txt")
        try FileManager.default.removeItem(at: shelf.items[0].url)
        try await shelf.refreshFilesAndWait()
        try press(kVK_ANSI_A, .command)
        #expect(view.selectedIDs.isEmpty)
        view.startKeyboard()
        try press(kVK_ANSI_A, [.command, .shift])
        #expect(view.selectedIDs.isEmpty)
        try press(kVK_ANSI_A, .command)
        #expect(view.selectedIDs == ids)
        try press(kVK_ANSI_A, .command, repeating: true)
        #expect(view.selectedIDs == ids)
        // Not the one that is gone, as with the button.
        view.select(missing[0], command: true)
        try press(kVK_ANSI_A, .command)
        #expect(view.selectedIDs.isEmpty)
    }

    @Test func aClickHidesTheMarkButTheKeysGoOnFromThere() throws {
        let ids = try add("1.txt", "2.txt", "3.txt")
        try view.cell(1).onSelect?(ids[1], false)
        try #require(panel.isKeyWindow)
        #expect(marked.isEmpty && view.focusedElement == nil)
        // Without a mark Return does nothing, as it may have been meant for the other app.
        try press(kVK_Return)
        #expect(view.selectedIDs == [ids[1]])
        try press(kVK_Space)
        #expect(view.quickLookPanel?.item.id == ids[1])
        try press(kVK_Escape)
        #expect(view.quickLookPanel == nil && panel.isKeyWindow)
        try press(kVK_RightArrow)
        #expect(marked == [ids[2]] && view.focusedElement === card(2))
        try view.cell(0).onSelect?(ids[0], true)
        #expect(marked.isEmpty && folds == 0)
        try press(kVK_Escape)
        #expect(folds == 1 && view.selectedIDs == [ids[1], ids[0]])
    }

    /// The button with the focus can be gone after a click, and Return must not go to a card that has no mark then.
    @Test(arguments: [NSEvent.EventType.leftMouseDown, .rightMouseDown])
    func aClickAnywhereHidesTheMarkOfAButton(type: NSEvent.EventType) throws {
        let ids = try add("1.txt", "2.txt")
        // A secondary click would wait for its menu.
        view.view.menu = nil
        view.startKeyboard()
        try press(kVK_ANSI_A, .command)
        try press(kVK_Tab)
        try press(kVK_Tab)
        try #require(focusedButtons.count == 1)
        panel.sendEvent(try event(type, in: view.strip, x: 2, y: view.strip.bounds.midY))
        #expect(focusedButtons.isEmpty && marked.isEmpty && panel.isKeyWindow)
        try view.press("選択解除")
        try press(kVK_Return)
        #expect(view.selectedIDs.isEmpty && marked.isEmpty)
        try press(kVK_RightArrow)
        #expect(marked == [ids[1]])
    }

    @Test func escapeGoesBackOneStepAtATimeAndThenFoldsTheShelf() async throws {
        let ids = try add("note.text", "1.txt")
        view.startKeyboard()
        try press(kVK_Return)
        try await view.showText()
        try press(kVK_RightArrow)
        try press(kVK_Space)
        try #require(view.quickLookPanel != nil && view.textPreview != nil)
        try press(kVK_Escape)
        #expect(view.quickLookPanel == nil && view.textPreview != nil)
        try press(kVK_Escape, repeating: true)
        #expect(view.textPreview != nil)
        try press(kVK_Escape)
        #expect(view.textPreview == nil && panel.isKeyWindow && marked == [ids[1]])
        try press(kVK_Escape, repeating: true)
        for flags in [NSEvent.ModifierFlags.shift, .command, .option, .control] { try press(kVK_Escape, flags) }
        #expect(folds == 0)
        try press(kVK_Escape)
        #expect(folds == 1 && view.selectedIDs == [ids[0]] && shelf.items.count == 2)
    }

    @Test func onlyAClickOrTheShortcutTakesTheKeyboardAgain() throws {
        let front = NSWorkspace.shared.frontmostApplication
        let ids = try add("note.text", "1.txt")
        view.startKeyboard()
        try press(kVK_Return)
        try press(kVK_RightArrow)
        panel.releaseKeyboard()
        #expect(!panel.isKeyWindow && NSApp.keyWindow == nil && !NSApp.isActive)
        #expect(panel.isVisible && marked.isEmpty && view.focusedElement == nil)
        #expect(view.selectedIDs == [ids[0]] && shelf.items.count == 2)
        #expect(NSWorkspace.shared.frontmostApplication == front)
        panel.makeKeyAndOrderFront(nil)
        #expect(!panel.isKeyWindow)
        try press(kVK_Return)
        #expect(view.selectedIDs == [ids[0]])
        view.startKeyboard()
        #expect(panel.isKeyWindow && marked == [ids[1]])
        panel.releaseKeyboard()
        try #require(!panel.isKeyWindow)
        try click(view.cell(0).view)
        #expect(panel.isKeyWindow && marked.isEmpty)
        try press(kVK_Tab)
        #expect(focusedButtons.count == 1 && marked.isEmpty)
    }

    @Test func escapeCancelsAnArchiveBeingMadeAndLeavesAResult() async throws {
        try add("1.txt", "2.txt")
        let resume = DispatchSemaphore(value: 0)
        view.cat.workbench.makeArchive = { items in
            resume.wait()
            return try ZIPArchive.make(items)
        }
        view.startKeyboard()
        try press(kVK_ANSI_A, .command)
        try view.press("ZIP にまとめる")
        let task = try #require(view.cat.workbench.task)
        try press(kVK_Escape)
        #expect(task.isCancelled && view.cat.workbench.task == nil && panel.isKeyWindow)
        resume.signal()
        await task.value
        view.cat.workbench.makeArchive = ZIPArchive.make
        try view.press("ZIP にまとめる")
        await view.cat.workbench.task?.value
        try #require(view.button("中身") != nil)
        view.startKeyboard()
        try press(kVK_Escape)
        #expect(view.button("中身") == nil && panel.isKeyWindow && view.selectedIDs.count == 2 && folds == 0)
        try press(kVK_Escape)
        #expect(folds == 1)
    }

    @Test func tabGoesThroughEveryButtonThatCanBePressedAndBackToTheCards() throws {
        let ids = try add("note.text", "2.txt")
        view.startKeyboard()
        try press(kVK_Return)
        view.cat.remove(try add("removed.txt"))
        func stops(_ flags: NSEvent.ModifierFlags) throws -> [String?] {
            try (1...10).map { _ in
                try press(kVK_Tab, flags, repeating: true)
                #expect(focusedButtons.count + marked.count == 1)
                return focusedTitle
            }
        }
        let forward = ["選択解除", "テキストにする", "PDF にする", "ZIP にまとめる", "隠す", "ペースト", "渡しても残す", "1件を元に戻す", "全選択", nil]
        let stopped = try stops([])
        #expect(stopped == forward)
        #expect(marked == [ids[0]] && view.selectedIDs == [ids[0]])
        let back = try stops(.shift)
        #expect(back == forward.dropLast().reversed() + [nil])
        #expect(marked == [ids[0]])
        try press(kVK_Tab, .option)
        try press(kVK_Tab, .control)
        #expect(marked == [ids[0]])
        // An arrow key goes back to the cards from anywhere.
        try press(kVK_Tab)
        try press(kVK_RightArrow)
        #expect(focusedButtons.isEmpty && marked == [ids[1]])
        // A button that is no longer there leaves the focus to the cards.
        try press(kVK_Tab, .shift)
        try press(kVK_Tab, .shift)
        #expect(focusedTitle == "1件を元に戻す")
        view.cat.finishRemoval()
        try press(kVK_Return)
        #expect(focusedButtons.isEmpty && marked == [ids[1]])
    }

    @Test func toolsCanBeUsedWithTheKeysAloneAndTheFocusFollowsThem() async throws {
        try add("note.text", "1.html")
        clipboard.board.clearContents()
        view.startKeyboard()
        func tab(to title: String) throws {
            for _ in 1...12 where focusedTitle != title { try press(kVK_Tab) }
            try #require(focusedTitle == title)
        }
        try press(kVK_Return)
        try tab(to: "テキストにする")
        try press(kVK_Space)
        await view.cat.workbench.task?.value
        #expect(view.textPreview?.string == "本文" && focusedTitle == "コピー")
        try press(kVK_Return)
        #expect(clipboard.board.string(forType: .string) == "本文")
        #expect(view.textPreview == nil && focusedTitle == "テキストにする")
        try press(kVK_Return)
        await view.cat.workbench.task?.value
        try tab(to: "HTML ファイルにする")
        try press(kVK_Return)
        #expect(view.htmlOrigin != nil && focusedTitle == "戻る")
        try press(kVK_Escape)
        #expect(focusedTitle == "テキストにする")

        try press(kVK_ANSI_A, .command)
        #expect(view.selectedIDs.count == 2)
        try tab(to: "テキストにする")
        try press(kVK_Return)
        await view.cat.workbench.task?.value
        try tab(to: "Markdown")
        try press(kVK_Return)
        try tab(to: "コピー")
        try press(kVK_Return)
        #expect(clipboard.board.string(forType: .string)?.contains("本文") == true)
        try tab(to: "ZIP にまとめる")
        try press(kVK_Return)
        #expect(focusedTitle == "キャンセル")
        await view.cat.workbench.task?.value
        #expect(focusedTitle == "戻る")
        try press(kVK_Tab, .shift)
        #expect(focusedTitle == "中身")
        try press(kVK_Return)
        #expect(focusedTitle == "中身" && view.textPreview?.string.contains("1.html") == true)
        try press(kVK_Tab, .shift)
        try press(kVK_Return)
        #expect(view.selectedIDs.isEmpty && focusedButtons.isEmpty && marked.count == 1)
    }

    @Test func theMarkStaysWithItsItemAndPassesOnWhenThatIsTakenOff() throws {
        let ids = try add("1.txt", "2.txt", "3.txt")
        view.startKeyboard()
        try press(kVK_RightArrow)
        let added = try add("4.txt")
        #expect(marked == [ids[1]])
        shelf.remove([ids[0]])
        #expect(marked == [ids[1]])
        shelf.remove([ids[1]])
        #expect(marked == [ids[2]])
        shelf.remove([ids[2], added[0]])
        #expect(marked.isEmpty && focusedTitle == "ペースト")
        let last = try add("5.txt", "6.txt")
        try press(kVK_LeftArrow)
        #expect(marked == [last[0]])
        try press(kVK_RightArrow)
        shelf.remove([last[1]])
        #expect(marked == [last[0]])
    }

    @Test func anEmptyShelfStartsAtTheButtonThatPutsSomethingOnIt() throws {
        view.startKeyboard()
        #expect(focusedTitle == "ペースト")
        try press(kVK_Tab)
        #expect(focusedTitle == "渡しても残す")
        try press(kVK_Return)
        #expect(view.cat.keepsItems)
        try press(kVK_Tab)
        #expect(focusedTitle == "隠す")
        try press(kVK_Tab, .shift)
        try press(kVK_Tab, .shift)
        #expect(focusedTitle == "ペースト")
        clipboard.board.clearContents()
        clipboard.board.setString("Note", forType: .string)
        try press(kVK_Return)
        #expect(shelf.items.map(\.name) == ["Note.txt"] && panel.isKeyWindow)
        try press(kVK_RightArrow)
        #expect(marked == shelf.items.map(\.id))
    }

    @Test func controlReturnOpensTheMenuOfTheMarkedCard() throws {
        let ids = try add("1.txt", "2.txt")
        var menus: [(NSMenu, NSView)] = []
        view.popUpMenu = { menus.append(($0, $1)) }
        try view.cell(1).onSelect?(ids[1], false)
        try press(kVK_Return, .control)
        #expect(menus.isEmpty)
        view.startKeyboard()
        try press(kVK_Return, .control)
        let (menu, place) = try #require(menus.first)
        #expect(menus.count == 1 && place === card(1))
        #expect(menu.items.map(\.title) == ["開く", "クイックルック", "Finder に表示", "ファイル名をコピー", "シェルフから外す", "", "渡しても残す", "シェルフを空にする"])
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "シェルフから外す"))
        #expect(shelf.items.map(\.id) == ids.filter { $0 != ids[1] } && view.cat.undoCount == 1)
        view.cat.undoRemoval()
        #expect(shelf.items.map(\.id) == ids)
        // Another combination chosen in System Settings arrives like this.
        NSApp.sendAction(#selector(NSResponder.showContextMenuForSelection(_:)), to: panel.firstResponder, from: nil)
        #expect(menus.count == 2)
        try press(kVK_Tab)
        try press(kVK_Return, .control)
        #expect(focusedButtons.count == 1 && menus.count == 2)
    }

    @Test func voiceOverIsToldWhatTheKeysActOn() async throws {
        try add("1.txt", "2.txt")
        try FileManager.default.removeItem(at: shelf.items[1].url)
        try await shelf.refreshFilesAndWait()
        #expect(view.focusedElement == nil)
        view.startKeyboard()
        try press(kVK_RightArrow)
        try press(kVK_Return)
        let element = try #require(panel.accessibilityFocusedUIElement as? NSView)
        #expect(element === card(1))
        #expect(element.accessibilityLabel() == "2.txt\n原本（\(ItemProblem.missing.title)）")
        #expect(element.accessibilityValue() as? String == "選択順 1" && element.isAccessibilitySelected())
        try press(kVK_Tab)
        #expect(panel.accessibilityFocusedUIElement as? NSView === focusedButtons.first && focusedButtons.count == 1)
    }

    /// With keyboard navigation on in System Settings, a button would take the keys for itself.
    @Test func buttonsLeaveTheKeysToTheShelf() throws {
        try add("1.txt")
        view.startKeyboard()
        try press(kVK_Return)
        let buttons = view.view.descendants(of: ShelfButton.self)
        try #require(buttons.count > 4)
        #expect(buttons.allSatisfy { !$0.acceptsFirstResponder })
        #expect(panel.firstResponder === view)
    }
}
