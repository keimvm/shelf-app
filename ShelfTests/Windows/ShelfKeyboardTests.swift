import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// The keys on the shelf's own panel, with a clipboard of the test.
@MainActor
final class ShelfKeyboardTests {
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private let shelf: Shelf
    private let reader: InboundReader
    private let view: ShelfViewController
    private let panel: ShelfPanel
    /// How often the shelf has asked to be hidden.
    private var hides = 0

    init() {
        let cat = Cat(storage: files.storage)
        shelf = cat.shelf
        reader = cat.reader
        view = ShelfViewController(testing: cat, clipboard: clipboard)
        panel = ShelfPanel(contentRect: view.view.frame)
        panel.contentViewController = view
        panel.delegate = view
        view.onSizeChange = { [weak panel, weak view] in
            if let view { panel?.setContentSize(view.panelSize) }
        }
        view.onHide = { [weak self] in self?.hides += 1 }
        panel.orderFrontRegardless()
    }

    isolated deinit {
        panel.close()
        shelf.releaseAccess()
    }

    @discardableResult
    private func add(_ names: String...) throws -> [ShelfItem.ID] {
        let items = try names.map { name in
            name.hasSuffix(".text")
                ? ShelfItem.generated(try files.storage.write(Data("本文".utf8), named: name), .text)
                : .file(FileReference(url: try files.makeFile(name)))
        }
        shelf.append(items)
        return items.map(\.id)
    }

    /// The cards that show the mark, which can only be one.
    private var marked: [ShelfItem.ID] {
        view.collectionView.visibleItems().compactMap { $0 as? ShelfItemView }.filter(\.isMarked).compactMap { $0.item?.id }
    }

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

    @Test func spaceLooksAtTheMarkedCard() throws {
        let ids = try add("1.txt", "note.text", "2.txt")
        view.select(ids[2], command: true)
        view.startKeyboard()
        try press(kVK_Space)
        let preview = try #require(view.quickLookPanel)
        #expect(preview.item.id == ids[0] && panel.isKeyWindow)
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil && marked == [ids[0]])
        #expect(view.selectedIDs == [ids[2]])
        // There is nothing to look at in a text.
        try press(kVK_RightArrow)
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil && marked == [ids[1]])
    }

    @Test func theArrowsTakeThePreviewAlong() throws {
        let ids = try add("1.txt", "note.text", "2.txt", "3.txt", "4.txt", "5.txt")
        view.select(ids[3], command: true)
        view.select(ids[0], command: true)
        view.startKeyboard()
        try press(kVK_Space)
        let preview = try #require(view.quickLookPanel)
        try press(kVK_LeftArrow)
        #expect(preview.item.id == ids[0] && marked == [ids[0]])
        // The text has no preview.
        try press(kVK_RightArrow)
        #expect(view.quickLookPanel === preview && preview.item.id == ids[2] && marked == [ids[2]])
        try press(kVK_LeftArrow)
        #expect(preview.item.id == ids[0] && marked == [ids[0]])
        for id in ids.dropFirst(2) {
            try press(kVK_RightArrow, repeating: true)
            #expect(preview.item.id == id && marked == [id])
        }
        #expect(view.strip.indexesInView.contains(5))
        try press(kVK_RightArrow)
        #expect(preview.item.id == ids[5] && preview.isVisible && panel.isKeyWindow)
        #expect(view.selectedIDs == [ids[3], ids[0]])
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil && marked == [ids[5]])
    }

    @Test func theArrowsPassOverAnOriginalThatIsGone() throws {
        let ids = try add("1.txt", "2.txt", "3.txt")
        view.startKeyboard()
        try press(kVK_Space)
        try FileManager.default.removeItem(at: shelf.items[1].url)
        try press(kVK_RightArrow)
        #expect(view.quickLookPanel?.item.id == ids[2] && marked == [ids[2]])
        #expect(!shelf.items[1].isAvailable)
        try FileManager.default.removeItem(at: shelf.items[0].url)
        try press(kVK_LeftArrow)
        #expect(view.quickLookPanel?.item.id == ids[2] && marked == [ids[2]])
    }

    @Test func theArrowsAndSpaceFindAnOriginalBackFromTheTrash() async throws {
        let ids = try add("A.txt", "B.txt", "C.txt")
        let original = shelf.items[1].url
        let trash = files.storage.root.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let removed = trash.appendingPathComponent("B.txt")
        view.startKeyboard()
        try press(kVK_Space)
        try FileManager.default.moveItem(at: original, to: removed)
        try press(kVK_RightArrow)
        try #require(view.quickLookPanel?.item.id == ids[2] && shelf.items[1].problem == .trashed)
        try FileManager.default.moveItem(at: removed, to: original)
        try press(kVK_LeftArrow)
        #expect(view.quickLookPanel?.item.url == original && marked == [ids[1]])
        try press(kVK_Escape)
        try FileManager.default.moveItem(at: original, to: removed)
        try await shelf.refreshFilesAndWait()
        try #require(shelf.items[1].problem == .trashed)
        try FileManager.default.moveItem(at: removed, to: original)
        try press(kVK_Space)
        #expect(view.quickLookPanel?.item.url == original)
    }

    @Test func oneArrowSharesTheWaitAcrossUnresponsiveVolumes() throws {
        let ids = try add("A.txt", "B.txt", "C.txt", "D.txt")
        view.startKeyboard()
        try press(kVK_Space)
        // Give each file its own queue and hold up two of them without blocking a real disk.
        shelf.volumeOf = { $0.url.path }
        let gate = NSLock()
        gate.lock()
        defer { gate.unlock() }
        for item in shelf.items[1...2] {
            let work = shelf.volumes.start(on: item.url.path) { gate.withLock {} }
            try #require(work != nil)
        }
        let start = ContinuousClock.now
        try press(kVK_RightArrow)
        let elapsed = ContinuousClock.now - start
        #expect(view.quickLookPanel?.item.id == ids[3] && marked == [ids[3]])
        #expect(shelf.items[1].problem == .unanswered && shelf.items[2].problem == .unanswered)
        // Allow for scheduling and AppKit layout. A fresh timeout per volume takes at least two seconds.
        #expect(elapsed < .milliseconds(1200))
    }

    @Test func changingAPathDuringReloadCannotPreviewItsReplacement() throws {
        let ids = try add("A.txt", "B.txt", "C.txt")
        view.startKeyboard()
        try press(kVK_Space)
        let url = shelf.items[2].url
        try FileManager.default.removeItem(at: shelf.items[1].url)
        let reload = shelf.onChange
        var replaced = false
        shelf.onChange = {
            reload?()
            guard !replaced else { return }
            replaced = true
            do {
                try FileManager.default.removeItem(at: url)
                try Data("OTHER".utf8).write(to: url)
            } catch {
                Issue.record(error)
            }
        }
        try press(kVK_RightArrow)
        #expect(replaced && !shelf.items[2].isAvailable)
        #expect(view.quickLookPanel?.item.id == ids[0] && marked == [ids[0]])
    }

    @Test func aMarkScrolledOutByAnArrivalCannotOpenAnUnseenOriginal() throws {
        let ids = try add("A.txt", "B.txt", "C.txt", "D.txt")
        var opened: [String] = []
        view.openFile = { opened.append($0.lastPathComponent); $1(true) }
        view.select(ids[3], command: true)
        view.startKeyboard()
        try #require(marked == [ids[0]])
        try add("E.txt", "F.txt")
        try #require(!view.strip.indexesInView.contains(0) && view.strip.indexesInView.contains(3))
        #expect(view.markedCard == nil && view.selectedIDs == [ids[3]])
        try press(kVK_ANSI_O, .command)
        #expect(opened == ["D.txt"])
    }

    @Test func onlyThePreviewCanOpenACardOutsideTheVisibleStrip() throws {
        let ids = try add("A.txt", "B.txt", "C.txt", "D.txt", "E.txt", "F.txt")
        var opened: [String] = []
        view.openFile = { opened.append($0.lastPathComponent); $1(true) }
        view.startKeyboard()
        try press(kVK_RightArrow)
        try press(kVK_RightArrow)
        try press(kVK_Return)
        try press(kVK_Space)
        try #require(view.quickLookPanel?.item.id == ids[4])
        view.strip.reveal(at: 0)
        try #require(!view.strip.indexesInView.contains(4))
        #expect(view.markedCard == nil)
        try press(kVK_ANSI_O, .command)
        #expect(opened == ["E.txt"])
        view.takeKeyboard()
        try press(kVK_ANSI_O, .command)
        #expect(opened == ["E.txt"] && panel.isKeyWindow)
    }

    /// The card that was clicked last can be another one.
    @Test func theKeysStartFromTheCardInThePreview() throws {
        let ids = try add("1.txt", "2.txt", "3.txt", "4.txt")
        var opened: [String] = []
        view.openFile = { opened.append($0.lastPathComponent); $1(true) }
        view.startKeyboard()
        try view.cell(2).onQuickLook?(ids[2])
        try press(kVK_ANSI_O, .command)
        #expect(opened == ["3.txt"] && view.quickLookPanel == nil)
        try view.cell(2).onQuickLook?(ids[2])
        view.startKeyboard()
        #expect(marked == [ids[2]])
        try view.cell(0).onSelect?(ids[0], false)
        try press(kVK_RightArrow)
        #expect(view.quickLookPanel?.item.id == ids[3] && marked == [ids[3]])
        #expect(view.selectedIDs == [ids[0]])
    }

    @Test func commandOOpensTheCardThatTheKeysAreAbout() throws {
        let ids = try add("1.txt", "note.text", "2.txt")
        var opened: [String] = []
        view.openFile = { opened.append($0.lastPathComponent); $1(true) }
        view.startKeyboard()
        try press(kVK_ANSI_O, .command, repeating: true)
        try press(kVK_ANSI_O, [.command, .shift])
        try press(kVK_ANSI_O, [.command, .function])
        #expect(opened.isEmpty && panel.isKeyWindow)
        try press(kVK_ANSI_O, .command)
        // What is typed next is meant for the app that opens the file.
        #expect(opened == ["1.txt"] && !panel.isKeyWindow && NSApp.keyWindow == nil && marked.isEmpty)
        // Edits to a file that Okineko made would be lost with it.
        view.startKeyboard()
        try press(kVK_RightArrow)
        try press(kVK_ANSI_O, .command)
        #expect(opened == ["1.txt"] && view.selectedIDs.isEmpty && panel.isKeyWindow)
        // A click leaves no mark, so the only selected card counts.
        try view.cell(2).onSelect?(ids[2], false)
        try press(kVK_ANSI_O, .command)
        #expect(opened == ["1.txt", "2.txt"] && view.selectedIDs == [ids[2]])
        try view.cell(0).onSelect?(ids[0], false)
        try press(kVK_ANSI_O, .command)
        #expect(opened == ["1.txt", "2.txt"] && view.selectedIDs == [ids[2], ids[0]])
    }

    @Test func aFileThatDoesNotOpenStaysInThePreview() throws {
        let ids = try add("1.txt", "2.txt")
        let reason = "開けませんでした。右クリックで Finder に表示し、そこから開いてください"
        view.openFile = { $1(false) }
        view.startKeyboard()
        try press(kVK_Space)
        try press(kVK_ANSI_O, .command)
        #expect(view.quickLookPanel?.item.id == ids[0] && view.view.texts.contains(reason) && panel.isKeyWindow)
        // Looking at the next one is the next operation.
        try press(kVK_RightArrow)
        #expect(view.quickLookPanel?.item.id == ids[1] && !view.view.texts.contains(reason))
    }

    /// The keys still work the shelf while a server or a starting app takes its time.
    @Test func thePreviewAndTheKeysStayUntilTheFileIsOpen() throws {
        let ids = try add("1.txt", "2.txt")
        var finish: [@MainActor (Bool) -> Void] = []
        view.openFile = { finish.append($1) }
        view.startKeyboard()
        try press(kVK_Space)
        try press(kVK_ANSI_O, .command)
        #expect(view.quickLookPanel?.item.id == ids[0] && panel.isKeyWindow)
        try #require(finish.count == 1)
        finish[0](true)
        #expect(view.quickLookPanel == nil && !panel.isKeyWindow)
        // By then the preview can be about another file.
        view.startKeyboard()
        try press(kVK_Space)
        try press(kVK_ANSI_O, .command)
        let opening = try #require(view.quickLookPanel?.item.id)
        try press(opening == ids[0] ? kVK_RightArrow : kVK_LeftArrow)
        try #require(finish.count == 2)
        finish[1](true)
        #expect(view.quickLookPanel != nil && view.quickLookPanel?.item.id != opening && !panel.isKeyWindow)
    }

    /// The panel never gets the keyboard, so AppKit treats every click on it like the first one on a window behind.
    @Test func theButtonInThePreviewOpensTheFileWithOneClick() throws {
        try add("1.txt", "2.txt")
        let received = ShelfItem.generated(try files.storage.write(Data("x".utf8), named: "received.txt"), .promise)
        shelf.append([received])
        var opened: [String] = []
        view.openFile = { opened.append($0.lastPathComponent); $1(true) }
        view.startKeyboard()
        try press(kVK_Space)
        try press(kVK_RightArrow)
        let preview = try #require(view.quickLookPanel)
        let button = preview.openButton
        preview.layoutIfNeeded()
        let accessory = try #require(button.superview)
        let width = min(button.intrinsicContentSize.width, 170)
        #expect(button.frame.width == width && accessory.frame.width == width + 8)
        #expect(!button.isHidden && button.title.hasSuffix("開く") && button.toolTip == "\(button.title)（⌘O）")
        // A received file goes away with its card.
        try press(kVK_RightArrow)
        preview.layoutIfNeeded()
        #expect(preview.item.id == received.id && button.isHidden && accessory.frame.width == 0)
        try press(kVK_ANSI_O, .command)
        #expect(opened.isEmpty && view.quickLookPanel === preview)
        try press(kVK_LeftArrow)
        preview.layoutIfNeeded()
        #expect(!button.isHidden && button.frame.width == width && accessory.frame.width == width + 8)
        try click(button)
        #expect(opened == ["2.txt"])
        #expect(view.quickLookPanel == nil && !preview.isVisible)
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
        #expect(marked.isEmpty && hides == 0)
        try press(kVK_Escape)
        #expect(hides == 1 && view.selectedIDs == [ids[1], ids[0]])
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

    @Test func escapeGoesBackOneStepAtATimeAndThenHidesTheShelf() throws {
        let ids = try add("note.text", "1.txt")
        view.startKeyboard()
        try press(kVK_Return)
        try view.press("本文を確認")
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
        #expect(hides == 0)
        try press(kVK_Escape)
        #expect(hides == 1 && view.selectedIDs == [ids[0]] && shelf.items.count == 2)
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
        let task = try #require(view.cat.workbench.zipTask)
        try press(kVK_Escape)
        #expect(task.isCancelled && view.cat.workbench.zipTask == nil && panel.isKeyWindow)
        resume.signal()
        await task.value
        view.cat.workbench.makeArchive = ZIPArchive.make
        try view.press("ZIP にまとめる")
        await view.cat.workbench.zipTask?.value
        try #require(view.button("中身") != nil)
        view.startKeyboard()
        try press(kVK_Escape)
        #expect(view.button("中身") == nil && panel.isKeyWindow && view.selectedIDs.count == 2 && hides == 0)
        try press(kVK_Escape)
        #expect(hides == 1)
    }

    @Test func tabGoesThroughEveryButtonThatCanBePressedAndBackToTheCards() throws {
        let ids = try add("note.text", "2.txt")
        view.startKeyboard()
        try press(kVK_Return)
        view.cat.remove(try add("removed.txt"))
        func stops(_ flags: NSEvent.ModifierFlags) throws -> [String?] {
            try (1...9).map { _ in
                try press(kVK_Tab, flags, repeating: true)
                #expect(focusedButtons.count + marked.count == 1)
                return focusedTitle
            }
        }
        let forward = ["選択解除", "本文を確認", "HTML ファイルにする", "隠す", "ペースト", "渡しても残す", "1件を元に戻す", "全選択", nil]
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
        try tab(to: "本文を確認")
        try press(kVK_Space)
        #expect(view.textPreview?.string == "本文" && focusedTitle == "コピー")
        try press(kVK_Return)
        #expect(clipboard.board.string(forType: .string) == "本文")
        #expect(view.textPreview == nil && focusedTitle == "本文を確認")
        try press(kVK_Tab)
        #expect(focusedTitle == "HTML ファイルにする")
        try press(kVK_Return)
        #expect(view.htmlOrigin != nil && focusedTitle == "戻る")
        try press(kVK_Escape)
        #expect(focusedTitle == "HTML ファイルにする")

        try press(kVK_ANSI_A, .command)
        #expect(view.selectedIDs.count == 2)
        try tab(to: "Markdown にまとめる")
        try press(kVK_Return)
        #expect(focusedTitle?.hasSuffix("コピー") == true)
        try press(kVK_Return)
        #expect(clipboard.board.string(forType: .string)?.contains("本文") == true)
        try tab(to: "ZIP にまとめる")
        try press(kVK_Return)
        #expect(focusedTitle == "キャンセル")
        await view.cat.workbench.zipTask?.value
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
        #expect(menu.items.map(\.title) == ["開く", "クイックルック", "Finder に表示", "シェルフから外す", "", "渡しても残す", "シェルフを空にする"])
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

    @Test(arguments: ShelfLayout.CardSize.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func theMarkTheSelectionAndBothLookDifferent(size: ShelfLayout.CardSize, look: NSAppearance.Name) throws {
        let card = ShelfCardPreview(frame: NSRect(origin: .zero, size: size.size))
        card.appearance = NSAppearance(named: look)
        func pixels() throws -> Data {
            let bitmap = try #require(card.bitmapImageRepForCachingDisplay(in: card.bounds))
            card.cacheDisplay(in: card.bounds, to: bitmap)
            return Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerPlane)
        }
        defer { DisplayOption.simulate(nil) }
        for options in [Set<DisplayOption>(), [.contrast]] {
            DisplayOption.simulate(options)
            var looks: Set<Data> = []
            for (isMarked, isSelected) in [(false, false), (true, false), (false, true), (true, true)] {
                card.isMarked = isMarked
                card.isSelected = isSelected
                looks.insert(try pixels())
            }
            #expect(looks.count == 4)
        }
    }
}
