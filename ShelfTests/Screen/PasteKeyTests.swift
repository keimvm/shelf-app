import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// Command-V pastes only on a shelf that was clicked, and never takes the keyboard from the app in front (F8).
@MainActor
final class PasteKeyTests: ShelfControllerFixture {
    // The characters are what a real key press reports.
    private func commandV(_ characters: String = "v", _ ignoringModifiers: String = "v",
                         flags: NSEvent.ModifierFlags = .command, repeating: Bool = false) throws {
        try press(kVK_ANSI_V, characters: characters, ignoringModifiers: ignoringModifiers, flags, repeating: repeating)
    }

    /// Another window that has the keyboard, in place of the app in front.
    private lazy var other = ShelfPanel(contentRect: NSRect(origin: point, size: CGSize(width: 50, height: 50)))

    isolated deinit { other.close() }

    private func open() throws -> ShelfPanel {
        controller.unfold(near: point)
        return try #require(content.view.window as? ShelfPanel)
    }

    /// At a point of the window.
    private func click(_ location: NSPoint, in panel: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try event(type, in: #require(panel.contentView), x: location.x, y: location.y))
        }
    }

    @Test func openingAndSelectingDoesNotRequestAClipboard() async throws {
        var requests = 0
        weak var pastingPanel: NSWindow?
        var canTakeKeys: [Bool] = []
        let shelf = ShelfController(storage: files.storage, clipboard: { [clipboard] in
            requests += 1
            if let pastingPanel { canTakeKeys.append(pastingPanel.canBecomeKey) }
            return clipboard
        })
        defer { shelf.hide() }
        let file = try files.storage.write(Data("note".utf8), named: "Note.txt")
        shelf.hand.shelf.append([.generated(file, .text)])
        shelf.unfold(near: point)
        let content = try #require(shelf.viewController)
        content.select(file.id, command: true)
        try await content.showText()
        #expect(requests == 0)
        try content.press("コピー")
        #expect(requests == 1 && clipboard.board.string(forType: .string) == "note")

        // macOS can ask for permission as soon as the clipboard is requested.
        let panel = try #require(content.view.window)
        pastingPanel = panel
        for recipient in [other, panel] {
            recipient.makeKeyAndOrderFront(nil)
            try #require(recipient.isKeyWindow)
            try content.press("ペースト")
            #expect(recipient.isKeyWindow && panel.canBecomeKey)
        }
        #expect(canTakeKeys == [false, true])
        #expect(requests == 3 && shelf.hand.shelf.items.count == 3)
    }

    @Test func pressingTheBackgroundLetsCommandVPasteOnce() throws {
        let panel = try open()
        let view = content
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("Note", forType: .string))
        let button = try #require(view.button("ペースト"))

        /// Moves the keyboard to another window, then clicks the shelf.
        func takesKeyboard(at location: NSPoint) throws -> Bool {
            other.makeKeyAndOrderFront(nil)
            try #require(!panel.isKeyWindow)
            let hit = try #require(view.view.hitTest(location))
            #expect(hit.acceptsFirstMouse(for: nil))
            try click(location, in: panel)
            return panel.isKeyWindow
        }

        other.makeKeyAndOrderFront(nil)
        try commandV()
        #expect(shelf.items.isEmpty && clipboard.metadataReads == 0)

        let bounds = view.view.bounds
        let center = NSPoint(x: bounds.midX, y: (bounds.height - ShelfFooter.height) / 2 + ShelfFooter.height)
        #expect(try takesKeyboard(at: center))
        #expect(try takesKeyboard(at: NSPoint(x: 5, y: center.y)))
        #expect(clipboard.metadataReads == 0)
        try commandV("v", "V", flags: [.command, .shift])
        try commandV("√", flags: [.command, .option])
        #expect(shelf.items.isEmpty)
        try commandV()
        try commandV(repeating: true)
        #expect(shelf.items.map(\.name) == ["Note.txt"])
        // A Kana layout, with Caps Lock on.
        try commandV("v", "ひ", flags: [.command, .capsLock])
        #expect(shelf.items.map(\.name) == ["Note.txt", "Note 2.txt"])
        #expect(view.selectedIDs.isEmpty)

        view.view.layoutSubtreeIfNeeded()
        let first = try view.cell(0).view
        let last = try view.cell(1).view
        func location(_ x: CGFloat, in card: NSView) -> NSPoint { card.convert(NSPoint(x: x, y: card.bounds.midY), to: nil) }
        try click(location(first.bounds.midX, in: first), in: panel)
        #expect(view.selectedIDs == [shelf.items[0].id])
        #expect(try takesKeyboard(at: location(first.bounds.maxX + ShelfLayout.spacing / 2, in: first)))
        #expect(try takesKeyboard(at: location(last.bounds.maxX + 40, in: last)))
        #expect(view.selectedIDs == [shelf.items[0].id])

        other.makeKeyAndOrderFront(nil)
        button.performClick(nil)
        #expect(shelf.items.count == 3 && !panel.isKeyWindow && panel.canBecomeKey)

        // After the system has asked about a paste, only a click gives the shelf the keyboard.
        panel.canTakeKeyboard = false
        panel.makeKeyAndOrderFront(nil)
        #expect(!panel.isKeyWindow)
        #expect(try takesKeyboard(at: NSPoint(x: 5, y: center.y)))
    }

    @Test func cardClicksTakeTheKeyboardForPasteButToolPaneClicksDoNot() throws {
        let panel = try open()
        let view = content

        let text = try clipboard.dropText("Note", into: shelf, using: controller.current.reader)
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("https://example.org/", forType: .URL))
        let link = try controller.current.reader.readPaste(clipboard.board).get()
        shelf.append([link])
        let file = ShelfItem.file(try addFile("file.txt"))
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("Pasted", forType: .string))

        for (index, item) in [text, link, file].enumerated() {
            other.makeKeyAndOrderFront(nil)
            try #require(!panel.isKeyWindow)
            let card = try view.cell(index).view
            let center = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
            let reads = clipboard.metadataReads
            let earlier = view.selectedIDs
            try click(center, in: panel)
            #expect(panel.isKeyWindow)
            #expect(clipboard.metadataReads == reads)
            #expect(view.selectedIDs == earlier + [item.id])
            try commandV()
            #expect(shelf.items.count == 4 + index)
            #expect(view.selectedIDs == earlier + [item.id])
            let pasted = try #require(shelf.items.last)
            #expect(try Data(contentsOf: pasted.url) == Data("Pasted".utf8))
        }

        other.makeKeyAndOrderFront(nil)
        view.view.layoutSubtreeIfNeeded()
        let tools = try #require(view.view.descendants(of: ToolPane.self).first)
        let padding = tools.convert(NSPoint(x: 12, y: 9), to: nil)
        try #require(view.view.hitTest(padding)?.isDescendant(of: tools) == true)
        let reads = clipboard.metadataReads
        try click(padding, in: panel)
        #expect(other.isKeyWindow)
        try commandV()
        #expect(clipboard.metadataReads == reads)
        #expect(shelf.items.count == 6)
    }
}
