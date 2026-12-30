import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

@MainActor
final class KeyboardPreviewTests: ShelfKeyboardFixture {
    @Test func spaceLooksAtTheMarkedCard() throws {
        let ids = try add("1.txt", "link.webloc", "2.txt")
        view.select(ids[2], command: true)
        view.startKeyboard()
        try press(kVK_Space)
        let preview = try #require(view.quickLookPanel)
        #expect(preview.item.id == ids[0] && panel.isKeyWindow)
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil && marked == [ids[0]])
        #expect(view.selectedIDs == [ids[2]])
        // To show the page of a link, the system would go to the network.
        try press(kVK_RightArrow)
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil && marked == [ids[1]])
    }

    @Test func theArrowsTakeThePreviewAlong() throws {
        let ids = try add("1.txt", "link.webloc", "2.text", "3.txt", "4.txt", "5.txt")
        view.select(ids[3], command: true)
        view.select(ids[0], command: true)
        view.startKeyboard()
        try press(kVK_Space)
        let preview = try #require(view.quickLookPanel)
        try press(kVK_LeftArrow)
        #expect(preview.item.id == ids[0] && marked == [ids[0]])
        // The link has no preview, but a text that was pasted has.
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
}
