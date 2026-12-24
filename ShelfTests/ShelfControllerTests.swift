import AppKit
import Carbon.HIToolbox
import Quartz
import Testing
@testable import Shelf

struct ShelfPlacementTests {
    private let size = CGSize(width: 260, height: 200)
    private let gap: CGFloat = 32
    private let screen = CGRect(x: 0, y: 0, width: 1800, height: 1144)

    @Test func fitUsesWholeCardsAndOnlyShrinksThemWhenTwoDoNotFit() {
        let preferred = ShelfLayout(columns: 6, cardSize: .large)
        #expect(preferred.fitting(width: 1600) == preferred)
        #expect(preferred.fitting(width: 604) == ShelfLayout(columns: 3, cardSize: .large))
        #expect(preferred.fitting(width: 603) == ShelfLayout(columns: 2, cardSize: .large))
        #expect(preferred.fitting(width: 411) == ShelfLayout(columns: 2, cardSize: .standard))
        #expect(preferred.fitting(width: 331) == ShelfLayout(columns: 2, cardSize: .small))
        let minimum = ShelfLayout(columns: 2, cardSize: .tiny)
        #expect(preferred.fitting(width: 284) == ShelfLayout(columns: 2, cardSize: .small))
        #expect(preferred.fitting(width: 283) == minimum)
        #expect(preferred.fitting(width: 252) == minimum)
        #expect(preferred.fitting(width: 251) == minimum)
        #expect(minimum.fitting(width: 251) == minimum)
        #expect(preferred.size == CGSize(width: 1180, height: 292))
    }

    @Test func besideCursorOnTheRightWhenItFits() {
        let frame = ShelfController.frame(for: size, beside: CGPoint(x: 900, y: 500), gap: gap, in: screen)
        #expect(frame == CGRect(x: 932, y: 400, width: 260, height: 200))
    }

    @Test func onTheLeftWhenTheRightHasNoRoom() {
        let frame = ShelfController.frame(for: size, beside: CGPoint(x: 1700, y: 500), gap: gap, in: screen)
        #expect(frame == CGRect(x: 1408, y: 400, width: 260, height: 200))
    }

    @Test(arguments: [
        CGPoint(x: 5, y: 5),
        CGPoint(x: 1795, y: 1140),
        CGPoint(x: 5, y: 1140),
        CGPoint(x: 1795, y: 5),
    ])
    func keptInsideScreenNearEdges(cursor: CGPoint) {
        let frame = ShelfController.frame(for: size, beside: cursor, gap: gap, in: screen)
        #expect(screen.contains(frame))
        #expect(frame.size == size)
        #expect(!frame.contains(cursor))
    }

    @Test func respectsScreenOrigin() {
        // A second display to the left of the main one, below the menu bar.
        let secondary = CGRect(x: -1440, y: 0, width: 1440, height: 875)
        let frame = ShelfController.frame(for: size, beside: CGPoint(x: -1430, y: 870), gap: gap, in: secondary)
        #expect(frame.origin == CGPoint(x: -1398, y: 675))
    }

    @Test func quickLookUsesFreeSpaceOnTheSameScreen() {
        let secondary = CGRect(x: -1440, y: -220, width: 1440, height: 875)
        for origin in [CGPoint(x: -1440, y: -220), CGPoint(x: -800, y: 350), CGPoint(x: -1110, y: 60)] {
            let shelf = CGRect(origin: origin, size: ShelfLayout().size)
            let preview = ShelfQuickLookPanel.placement(near: shelf, in: secondary)
            #expect(secondary.contains(preview))
            #expect(!preview.intersects(shelf))
        }
    }
}

// These tests show real panels that share the key window and the main run loop.
@Suite(.serialized)
@MainActor
final class ShelfControllerTests {
    private let files = TestFiles()
    private let transfers = ResultTransfers()
    private let controller: ShelfController
    private let clipboard = TestClipboard()
    /// A point on the main screen, away from its edges.
    private let point: CGPoint

    init() {
        controller = ShelfController(storage: files.storage, transfers: transfers, clipboard: { [clipboard] in clipboard })
        let frame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        point = CGPoint(x: frame.minX + frame.width * 0.15, y: frame.midY)
    }

    isolated deinit {
        controller.hide()
    }

    /// A point just inside the shelf shown beside `cursor`, which has room on its right.
    private func beside(_ cursor: CGPoint) -> CGPoint {
        CGPoint(x: cursor.x + ShelfController.gap + 1, y: cursor.y)
    }

    /// Drops a text on the open shelf.
    private func putText(_ text: String) throws -> ShelfItem {
        if !controller.isOpen { controller.unfold(near: point) }
        return try clipboard.dropText(text, into: controller.current.shelf, using: controller.current.reader)
    }

    @Test func toggleShowsAndHides() {
        #expect(!controller.isVisible)
        controller.toggle(near: point)
        #expect(controller.isVisible)
        #expect(controller.contains(beside(point)))
        #expect(!controller.contains(point))
        controller.toggle(near: point)
        #expect(!controller.isVisible)
        #expect(!controller.contains(beside(point)))
    }

    @Test func showingAgainBringsTheShelfOver() throws {
        controller.show(near: point)
        let elsewhere = CGPoint(x: try #require(NSScreen.main).visibleFrame.minX, y: point.y)
        #expect(!controller.contains(beside(elsewhere)))
        controller.show(near: elsewhere)
        #expect(controller.contains(beside(elsewhere)))
        #expect(!controller.contains(beside(point)))
    }

    @Test func reopeningDuringHideLeavesOneInteractiveShelf() async throws {
        var visibility: [Bool] = []
        controller.onChange = { [unowned controller] in visibility.append(controller.isVisible) }
        controller.show(near: point)
        let pocket = try #require(controller.viewController?.pocket)
        let cat = try #require(pocket.window)
        let frame = cat.frame
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func waitForMotion() async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while controller.motion.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!controller.motion.isRunning)
        }

        controller.hide()
        #expect(!controller.contains(beside(point)))
        #expect(cat.isVisible == !reduced)

        controller.toggle(near: point)
        #expect(controller.contains(beside(point)))
        try await waitForMotion()
        #expect(cat.isVisible && !cat.ignoresMouseEvents)
        #expect(cat.frame == frame)
        #expect(pocket.layer?.affineTransform().isIdentity == true)
        #expect(pocket.layer?.opacity == 1)

        controller.hide()
        try await waitForMotion()
        #expect(!cat.isVisible)
        #expect(visibility == [true, false, true, false])
    }

    @Test func hidingKeepsTheItems() throws {
        _ = try putText("keep me")
        #expect(controller.isVisible)
        controller.hide()
        #expect(controller.current.shelf.items.map(\.name) == ["keep me.txt"])
    }

    @Test func fileClickEnablesSpaceAndEscapeUntilTheShelfLosesFocus() throws {
        let file = FileReference(url: try files.makeFile("file.txt"))
        let text = try putText("Note")
        controller.current.shelf.append([.file(file)])
        let view = try #require(controller.viewController)
        let panel = try #require(view.view.window)
        func press(_ code: Int, flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws {
            let characters = code == kVK_Space ? " " : "\u{1b}"
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: repeating, keyCode: UInt16(code)))
            panel.sendEvent(event)
        }
        #expect(!panel.isKeyWindow)
        try view.cell(0).onSelect?(text.id, true)
        try view.cell(1).onSelect?(file.id, true)
        #expect(!panel.isKeyWindow)
        try view.cell(0).onSelect?(text.id, false)
        try #require(panel.isKeyWindow && view.selectedIDs == [file.id])
        try press(kVK_Space, flags: .shift)
        #expect(view.quickLookPanel == nil)
        try press(kVK_Space)
        let preview = try #require(view.quickLookPanel)
        #expect(preview.item.id == file.id && panel.isKeyWindow)
        try press(kVK_Space, repeating: true)
        #expect(view.quickLookPanel === preview)
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil)
        try press(kVK_Space, repeating: true)
        #expect(view.quickLookPanel == nil)
        try press(kVK_Space)
        try #require(view.quickLookPanel != nil)
        try press(kVK_Escape)
        #expect(view.quickLookPanel == nil && controller.isVisible)
        #expect(view.selectedIDs == [file.id])
        try view.cell(0).onSelect?(text.id, true)
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil)
        try view.cell(0).onSelect?(text.id, true)
        controller.hide()
        controller.unfold(near: point)
        #expect(!panel.isKeyWindow)
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil)
        try view.cell(1).onSelect?(file.id, false)
        try view.cell(1).onSelect?(file.id, false)
        try #require(panel.isKeyWindow && view.selectedIDs == [file.id])
        try press(kVK_Space)
        #expect(view.quickLookPanel?.item.id == file.id)
    }

    // The characters are what a real key press reports.
    private func commandV(_ characters: String = "v", _ ignoringModifiers: String = "v",
                         flags: NSEvent.ModifierFlags = .command, repeating: Bool = false) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: ignoringModifiers, isARepeat: repeating, keyCode: UInt16(kVK_ANSI_V)))
        NSApp.sendEvent(event)
    }

    private func click(_ location: NSPoint, in panel: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
    }

    private func pastePanels() -> (ShelfViewController, ShelfPanel, ShelfPanel) {
        let view = controller.content(of: controller.current)
        let panel = ShelfPanel(contentRect: view.view.frame)
        panel.contentViewController = view
        view.onSizeChange = { [weak panel, weak view] in
            if let view { panel?.setContentSize(view.panelSize) }
        }
        panel.setFrameOrigin(point)
        panel.orderFrontRegardless()
        let other = ShelfPanel(contentRect: NSRect(origin: point, size: CGSize(width: 50, height: 50)))
        return (view, panel, other)
    }

    @Test func openingAndSelectingDoesNotRequestAClipboard() throws {
        var requests = 0
        let shelf = ShelfController(storage: files.storage, clipboard: { [clipboard] in
            requests += 1
            return clipboard
        })
        defer { shelf.hide() }
        let file = try files.storage.write(Data("note".utf8), named: "Note.txt")
        shelf.hand.shelf.append([.generated(file, .text)])
        shelf.unfold(near: point)
        let content = try #require(shelf.viewController)
        content.select(file.id, command: true)
        try content.press("本文を確認")
        #expect(requests == 0)
        try content.press("コピー")
        #expect(requests == 1 && clipboard.board.string(forType: .string) == "note")
        try content.press("ペースト")
        #expect(requests == 2 && shelf.hand.shelf.items.count == 2)
    }

    @Test func pressingTheBackgroundLetsCommandVPasteOnce() throws {
        let shelf = controller.current.shelf
        let (view, panel, other) = pastePanels()
        defer {
            other.close()
            panel.close()
        }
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
        let center = NSPoint(x: bounds.midX, y: (bounds.height - ShelfViewController.footerHeight) / 2 + ShelfViewController.footerHeight)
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
        let shelf = controller.current.shelf
        let (view, panel, other) = pastePanels()
        defer {
            other.close()
            panel.close()
        }

        let text = try clipboard.dropText("Note", into: shelf, using: controller.current.reader)
        clipboard.board.clearContents()
        try #require(clipboard.board.setString("https://example.org/", forType: .URL))
        let link = try controller.current.reader.readPaste(clipboard.board).get()
        let file = ShelfItem.file(FileReference(url: try files.makeFile("file.txt")))
        shelf.append([link, file])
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
        let tools = try #require(view.view.descendants.compactMap { $0 as? ToolPane }.first)
        let padding = tools.convert(NSPoint(x: 12, y: 9), to: nil)
        try #require(view.view.hitTest(padding) === tools)
        let reads = clipboard.metadataReads
        try click(padding, in: panel)
        #expect(other.isKeyWindow)
        try commandV()
        #expect(clipboard.metadataReads == reads)
        #expect(shelf.items.count == 6)
    }

    @Test func quickLookSwitchesFilesWithoutChangingSelectionAndClosesWithItsItemOrShelf() throws {
        let original = FileReference(url: try files.makeFile("original.txt"))
        let received = try files.storage.write(Data("received".utf8), named: "received.txt")
        controller.current.shelf.append([.file(original), .generated(received, .promise)])
        controller.unfold(near: point)
        let view = try #require(controller.viewController)
        let file = try view.cell(0)
        file.onSelect?(original.id, false)
        file.isHovered = true
        let button = try #require(file.view.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "クイックルック" })
        button.performClick(nil)
        let panel = try #require(view.quickLookPanel)
        let preview = try #require(panel.contentView as? QLPreviewView)
        #expect(panel.isVisible && !panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.becomesKeyOnlyIfNeeded)
        #expect(preview.previewItem?.previewItemURL == original.url)
        // The title bar with the button is part of the height that was planned.
        let place = ShelfQuickLookPanel.placement(
            near: try #require(controller.pocketPanel).frame.union(try #require(view.view.window).frame),
            in: try #require(panel.screen).visibleFrame)
        #expect(panel.frame.size == place.size && place.insetBy(dx: -1, dy: -1).contains(panel.frame))
        let menu = try #require(try view.cell(1).onMenu?(received.id))
        let action = try #require(menu.item(withTitle: "クイックルック"))
        menu.performActionForItem(at: menu.index(of: action))
        #expect(view.quickLookPanel === panel)
        #expect(preview.previewItem?.previewItemURL == received.url)
        #expect(view.selectedIDs == [original.id])
        controller.current.remove([received.id])
        controller.current.finishRemoval()
        #expect(view.quickLookPanel == nil && !panel.isVisible)
        #expect(!FileManager.default.fileExists(atPath: received.url.path))
        let origin = try #require(try view.cell(0).view as? ShelfDragOriginView)
        origin.onQuickLook?()
        let reopened = try #require(view.quickLookPanel)
        controller.hide()
        #expect(view.quickLookPanel == nil && !reopened.isVisible)
        #expect(view.selectedIDs == [original.id])
        #expect(controller.current.shelf.items == [.file(original)])
    }

    @Test func previewKeepsTheGridAndControlsOnScreenAcrossHideAndShow() throws {
        let item = try putText("first\nsecond")
        let view = try #require(controller.viewController)
        let panel = try #require(view.view.window as? ShelfPanel)
        let screen = try #require(panel.screen?.visibleFrame)
        let bottom = CGPoint(x: screen.minX, y: screen.minY)
        controller.unfold(near: bottom)
        let cell = try view.cell(0)
        let grid = try #require(cell.view.enclosingScrollView)
        let original = grid.frame.size
        #expect(panel.becomesKeyOnlyIfNeeded)
        cell.onSelect?(item.id, true)
        view.view.layoutSubtreeIfNeeded()
        #expect(grid.frame.size == original)
        #expect(screen.contains(panel.frame))
        let selectedSize = panel.frame.size
        #expect(selectedSize.height > ShelfLayout.defaultSize.height)

        try view.press("本文を確認")
        let previewSize = panel.frame.size
        #expect(previewSize.height > selectedSize.height)
        #expect(screen.contains(panel.frame))
        #expect(grid.frame.size == original)
        #expect(!panel.isKeyWindow)
        let body = try #require(view.textPreview)
        #expect(!body.needsPanelToBecomeKey)
        #expect(body.registeredDraggedTypes.isEmpty)
        for title in ["キャンセル", "コピー", "選択解除"] {
            let button = try #require(view.button(title))
            let frame = button.convert(button.bounds, to: view.view)
            #expect(view.view.bounds.contains(frame))
            #expect(button.acceptsFirstMouse(for: nil))
            #expect(!button.needsPanelToBecomeKey)
        }
        controller.hide()
        controller.unfold(near: CGPoint(x: screen.minX, y: screen.maxY))
        #expect(panel.frame.size == previewSize)
        #expect(screen.contains(panel.frame))
        #expect(view.selectedIDs == [item.id])
        try view.press("キャンセル")
        #expect(panel.frame.size == selectedSize)
        try view.press("選択解除")
        #expect(panel.frame.size == ShelfLayout.defaultSize)
        #expect(grid.frame.size == original)
    }

    @Test func addedCardsAreRevealedAndTheCornerButtonsToggleSelectionAcrossPages() throws {
        controller.unfold(near: point)
        let view = try #require(controller.viewController)
        let items = try (0...view.shelfLayout.columns).map { index in
            try clipboard.dropText("資料 \(index)", into: controller.current.shelf, using: controller.current.reader)
        }
        let last = try view.cell(view.shelfLayout.columns)
        #expect(last.view.visibleRect.contains(last.view.bounds))

        /// The card picks, and its number takes it back.
        func toggle(_ cell: ShelfItemView) throws {
            if cell.showsSelection {
                let number = try #require(cell.view.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "選択から外す" })
                let point = cell.view.convert(NSPoint(x: number.frame.midX, y: number.frame.midY), to: cell.view.superview)
                #expect(cell.view.hitTest(point) === number)
                #expect(number.acceptsFirstMouse(for: nil))
                number.performClick(nil)
            } else {
                try cell.onSelect?(#require(cell.item).id, true)
            }
            view.view.layoutSubtreeIfNeeded()
        }
        func page(_ name: String) throws {
            let button = try #require(view.view.descendants.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == name })
            #expect(button.isEnabled)
            button.performClick(nil)
            view.view.layoutSubtreeIfNeeded()
        }
        try toggle(last)
        #expect(view.view.window?.isKeyWindow == false)
        try page("前のカード")
        let first = try view.cell(0)
        #expect(first.view.visibleRect.contains(first.view.bounds))
        try toggle(first)
        #expect(view.selectedIDs == [items[view.shelfLayout.columns].id, items[0].id])
        #expect(first.selectionNumber == 2)
        try view.press("選択順")
        #expect(view.view.descendants.contains { $0 is SelectionList })
        try view.press("選択順")
        #expect(!view.view.descendants.contains { $0 is SelectionList })
        try page("次のカード")
        try toggle(view.cell(view.shelfLayout.columns))
        #expect(view.selectedIDs == [items[0].id])
        #expect(controller.current.shelf.items == items)
    }

    @Test(arguments: [false, true])
    func resizingAtTheEndKeepsTheLastCardAndItsControlsOnScreen(original: Bool) throws {
        let items = try (0..<7).map { index in
            let name = "調べもの\(index).webloc"
            if original { return ShelfItem.file(FileReference(url: try files.makeFile(name))) }
            return ShelfItem.generated(try files.storage.write(Data(), named: name), .webURL)
        }
        controller.current.shelf.append(items)
        controller.unfold(near: point)
        let view = try #require(controller.viewController)
        try view.cell(6).onSelect?(items[6].id, false)
        for size in ShelfLayout.CardSize.allCases {
            controller.layout = ShelfLayout(columns: 2, cardSize: size)
            let cell = try view.cell(6)
            #expect(cell.view.visibleRect.contains(cell.view.bounds))
            #expect(cell.view.bounds.size == size.size)
            #expect(cell.selectionNumber == 1)
            cell.isHovered = true
            let buttons = cell.view.subviews.compactMap { $0 as? NSButton }
            try #require(buttons.count == (original ? 3 : 2))
            if original {
                let eye = try #require(buttons.first { $0.toolTip == "クイックルック" })
                #expect(!eye.frame.intersects(buttons[0].frame))
                #expect(!eye.frame.intersects(buttons[1].frame))
                #expect(eye.acceptsFirstMouse(for: nil))
            }
            for button in buttons {
                #expect(cell.view.bounds.contains(button.frame))
                let point = cell.view.convert(NSPoint(x: button.frame.midX, y: button.frame.midY), to: cell.view.superview)
                #expect(cell.view.hitTest(point) === button)
            }
            #expect(view.view.descendants.contains { ($0 as? NSTextField)?.stringValue == "6〜7 / 7" })
            let caption = try #require(cell.textField?.stringValue)
            #expect(caption.replacingOccurrences(of: "\n", with: "") == "調べもの6.webloc")
            #expect(caption.hasSuffix("6.webloc"))
        }
        controller.layout = ShelfLayout(columns: 6, cardSize: .tiny)
        #expect(controller.current.shelf.items == items)
        #expect(view.selectedIDs == [items[6].id])
        for index in 1...6 {
            let card = try view.cell(index).view
            #expect(card.visibleRect.contains(card.bounds))
        }
    }

    @Test func reorderingAcrossScrollAndRemovalKeepsShelfOrder() throws {
        let items = try (1...15).map { index in
            let text = "テキスト \(index)"
            return ShelfItem.generated(try files.storage.write(Data(text.utf8), named: "\(text).txt"), .text)
        }
        controller.current.shelf.append(items)
        controller.unfold(near: point)
        let view = try #require(controller.viewController)
        let grid = try #require(view.view.descendants.compactMap { $0 as? NSCollectionView }.first)
        view.view.layoutSubtreeIfNeeded()
        let size = grid.enclosingScrollView?.frame.size
        func scroll(to index: Int) throws {
            let frame = try #require(grid.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame)
            grid.scrollToVisible(frame)
            view.view.layoutSubtreeIfNeeded()
        }
        for index in items.indices {
            try scroll(to: index)
            try view.cell(index).onSelect?(items[index].id, true)
        }
        view.view.layoutSubtreeIfNeeded()
        #expect(!view.view.descendants.contains { $0 is SelectionList })
        try view.press("選択順")
        let last = try #require(view.view.descendants.compactMap { $0 as? NSButton }.first { $0.title == "↑" && $0.tag == 14 })
        let list = try #require(last.enclosingScrollView)
        let document = try #require(list.documentView)
        #expect(document.frame.height > list.contentSize.height)
        #expect(!last.visibleRect.intersects(last.bounds))
        last.scrollToVisible(last.bounds)
        #expect(last.visibleRect.intersects(last.bounds))
        #expect(!last.needsPanelToBecomeKey)
        #expect(last.acceptsFirstMouse(for: nil))
        last.performClick(nil)
        last.performClick(nil)
        var reordered = items.map(\.id)
        reordered.swapAt(13, 14)
        #expect(view.selectedIDs == reordered)
        #expect(controller.current.shelf.items == items)
        #expect(try view.cell(14).selectionNumber == 14)
        let moved = try #require(view.view.descendants.compactMap { $0 as? NSTextField }.first { $0.stringValue == "14. テキスト 15.txt" })
        #expect(moved.visibleRect.contains(moved.bounds))
        try scroll(to: 0)
        #expect(try view.cell(0).selectionNumber == 1)
        #expect(grid.enclosingScrollView?.frame.size == size)
        view.cat.takeOut([items[0].id])
        #expect(view.selectedIDs == Array(reordered.dropFirst()))
        #expect(try view.cell(0).selectionNumber == 1)
        #expect(view.button("↑") != nil)
        view.cat.remove(Array(reordered.dropFirst(2)))
        #expect(view.selectedIDs == [items[1].id])
        #expect(view.button("↑") == nil)
        #expect(view.button("本文を確認") != nil)
        controller.current.clear()
        #expect(view.selectedIDs.isEmpty)
        #expect(view.toolsHeight == 0)
    }

    @Test func takingOutAnotherItemKeepsSelectionUntilRemovalOrClear() throws {
        let first = try putText("selected")
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(first.id, false)
        try view.press("本文を確認")
        let other = try putText("other")
        let dragAll = try #require(view.dragAllOrigin)
        #expect(dragAll.accessibilityLabel() == "ドラッグで渡せる全2件をコピー")
        view.cat.takeOut([other.id])
        #expect(controller.current.shelf.items == [first])
        #expect(view.selectedIDs == [first.id])
        #expect(view.button("コピー") != nil)
        #expect(dragAll.accessibilityLabel() == "ドラッグで渡せる全1件をコピー")
        let next = try putText("next")
        let selected = try view.cell(0)
        selected.isHovered = true
        let remove = try #require(selected.view.subviews.compactMap { $0 as? NSButton }.first)
        remove.performClick(nil)
        #expect(view.selectedIDs.isEmpty)
        #expect(view.toolsHeight == 0)
        #expect(controller.current.shelf.items == [next])
        try view.cell(0).onSelect?(next.id, false)
        controller.current.clear()
        controller.current.finishRemoval()
        #expect(view.selectedIDs.isEmpty)
        #expect(view.toolsHeight == 0)
        #expect(!controller.isVisible)
    }

    @Test func takingOutTheLastItemHidesTheShelf() throws {
        let item = try putText("hello")
        controller.current.takeOut([item.id])
        #expect(controller.current.shelf.items.isEmpty)
        #expect(!controller.isVisible)
        #expect(controller.current.undoCount == 0)
    }

    @Test func disablingAutoHideKeepsAnEmptiedShelfOpenUntilTheNextEnabledRemoval() throws {
        controller.hidesWhenEmpty = false
        let item = try putText("first")
        controller.current.takeOut([item.id])
        #expect(controller.isVisible)
        _ = try putText("second")
        controller.current.clear()
        #expect(controller.isVisible)
        controller.hidesWhenEmpty = true
        #expect(controller.isVisible)
        controller.current.finishRemoval()
        #expect(controller.isVisible)
        _ = try putText("last")
        controller.current.clear()
        controller.current.finishRemoval()
        #expect(!controller.isVisible)
    }

    @Test func takenOutFileOutlivesItsItemForAWhile() throws {
        let item = try putText("hello")
        controller.current.takeOut([item.id])
        #expect(FileManager.default.fileExists(atPath: item.url.path))
    }

    enum LocalUse: CaseIterable { case none, preview, archive, previewThenDeliverAgain }

    /// A receiver can wait to open the URL until after the user has worked with the same item and removed it.
    @Test(arguments: LocalUse.allCases)
    func aKeptFileSurvivesLocalReadsAndRemoval(use: LocalUse) async throws {
        let controller = ShelfController(testing: files.storage, waits: .init(handedOut: 0.05))
        defer { controller.hide() }
        controller.motion.reducesMotion = { true }
        controller.show(near: point)
        let item = try clipboard.dropText("note", into: controller.current.shelf, using: controller.current.reader)
        let view = try #require(controller.viewController)
        view.cat.keepsItems = true
        let drag = try view.drag(view.pocket.papers)
        let url = try #require(drag.writers.first as? URL)
        drag.end(.copy)
        try #require(controller.current.shelf.items == [item] && controller.isVisible)
        controller.open()
        view.select(item.id, command: true)
        switch use {
        case .none: break
        case .preview, .previewThenDeliverAgain:
            view.perform(.tool(.text))
            try #require(view.textPreview?.string == "note")
        case .archive:
            let other = try clipboard.dropText("other", into: controller.current.shelf, using: controller.current.reader)
            view.select(other.id, command: true)
            view.perform(.tool(.zip))
            await (try #require(view.cat.workbench.zipTask)).value
            try #require(view.resultOrigin(named: "Okineko.zip") != nil)
        }
        if use == .previewThenDeliverAgain {
            view.cat.keepsItems = false
            let card = try #require(try view.cell(0).view as? ShelfDragOriginView)
            let again = try view.drag(card)
            again.end(.copy)
            #expect(try String(contentsOf: #require(again.writers.first as? URL), encoding: .utf8) == "note")
        } else {
            controller.current.clear()
            controller.current.finishRemoval()
        }
        try #require(controller.current.shelf.items.isEmpty)
        try await Task.sleep(for: .milliseconds(350))
        #expect(try String(contentsOf: url, encoding: .utf8) == "note")
        files.storage.removeAll()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func removedFileIsDeletedOnceItCannotComeBack() throws {
        let removed = try putText("first")
        let kept = try putText("second")
        controller.current.remove([removed.id])
        #expect(FileManager.default.fileExists(atPath: removed.url.path))
        controller.current.finishRemoval()
        #expect(!FileManager.default.fileExists(atPath: removed.url.path))
        #expect(FileManager.default.fileExists(atPath: kept.url.path))
        #expect(controller.isVisible)
    }

    @Test func staleRemovalDoesNotDiscardAReplacement() throws {
        let old = try putText("Note\nfirst")
        controller.current.remove([old.id])
        controller.current.finishRemoval()
        let new = try putText("Note\nsecond")
        #expect(new.url == old.url)

        controller.current.remove([old.id])
        #expect(controller.current.shelf.items == [new])
        #expect(controller.current.undoCount == 0)
        #expect(try String(contentsOf: new.url, encoding: .utf8) == "Note\nsecond")
        #expect(controller.isVisible)
    }

    @Test func clearRemovesEverythingButTheOriginals() throws {
        let original = try files.storage.makeFolder().appendingPathComponent("original.txt")
        try Data("x".utf8).write(to: original)
        let generated = try putText("note")
        controller.current.shelf.append([.file(FileReference(url: original))])

        controller.current.clear()
        #expect(controller.current.shelf.items.isEmpty)
        controller.current.finishRemoval()
        #expect(!controller.isVisible)
        #expect(!FileManager.default.fileExists(atPath: generated.url.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(ready())
    }

    @Test func undoButtonRestoresAClearedShelfAlongWithLaterItems() throws {
        let note = try putText("note")
        let original = ShelfItem.file(FileReference(url: try files.makeFile("original.txt")))
        controller.current.shelf.append([original])
        let view = try #require(controller.viewController)
        #expect(view.button("2件を元に戻す") == nil)
        controller.current.clear()
        #expect(controller.isVisible)
        let undo = try #require(view.button("2件を元に戻す"))
        view.view.layoutSubtreeIfNeeded()
        #expect(!undo.isHiddenOrHasHiddenAncestor)
        #expect(view.view.bounds.contains(undo.convert(undo.bounds, to: view.view)))
        #expect(view.view.hitTest(undo.convert(NSPoint(x: undo.bounds.midX, y: undo.bounds.midY), to: nil)) === undo)
        #expect(undo.acceptsFirstMouse(for: nil) && !undo.needsPanelToBecomeKey)
        let late = try putText("late")

        try view.press("2件を元に戻す")
        #expect(controller.current.shelf.items == [note, original, late])
        #expect(controller.current.undoCount == 0)
        #expect(undo.isHiddenOrHasHiddenAncestor)
        #expect(try String(contentsOf: note.url, encoding: .utf8) == "note")
        #expect(view.view.descendants.contains { ($0 as? NSTextField)?.stringValue == "2件を戻しました" && !$0.isHiddenOrHasHiddenAncestor })
        controller.current.finishRemoval()
        #expect(FileManager.default.fileExists(atPath: note.url.path))
        #expect(controller.isVisible)
    }

    @Test func onlyTheLastRemovalCanBeUndone() throws {
        let items = try ["first", "second", "third"].map(putText)
        controller.current.remove([items[0].id])
        controller.current.remove([items[0].id, UUID()])
        #expect(controller.current.undoCount == 1)
        controller.current.remove([items[2].id])
        #expect(!FileManager.default.fileExists(atPath: items[0].url.path))
        #expect(FileManager.default.fileExists(atPath: items[2].url.path))
        controller.current.takeOut([items[1].id])
        #expect(!controller.isVisible)
        controller.current.undoRemoval()
        #expect(controller.current.shelf.items == [items[2]])
        #expect(!controller.isVisible)
        controller.current.clear()
        controller.current.clear()
        #expect(controller.current.undoCount == 1)
        files.storage.removeAll()
        #expect(!FileManager.default.fileExists(atPath: items[2].url.path))
        controller.current.undoRemoval()
        #expect(controller.current.shelf.items.map(\.isAvailable) == [false])
    }

    @Test func anEmptiedShelfOffersTheUndoAndHidesOnceThePointerLeaves() async throws {
        let controller = ShelfController(testing: files.storage, waits: .init(emptied: 0.05))
        defer { controller.hide() }
        var pointer = beside(point)
        controller.pointer = { pointer }
        controller.show(near: point)
        let original = ShelfItem.file(FileReference(url: try files.makeFile("original.txt")))
        controller.current.shelf.append([original])
        controller.current.clear()
        #expect(!controller.isVisible)
        #expect(controller.current.undoCount == 1)

        controller.show(near: point)
        _ = try clipboard.dropText("note", into: controller.current.shelf, using: controller.current.reader)
        controller.current.clear()
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.isVisible)
        pointer = point
        try await waitUntil { !controller.isVisible }
        #expect(controller.current.undoCount == 1)

        controller.current.undoRemoval()
        controller.show(near: point)
        controller.current.clear()
        controller.show(near: point)
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.isVisible)
    }

    @Test func expiredUndoDeletesOnlyTheGeneratedFiles() async throws {
        let controller = ShelfController(testing: files.storage, waits: .init(undo: 0.05))
        defer { controller.hide() }
        controller.show(near: point)
        let original = try files.makeFile("original.txt", contents: "original")
        let note = try clipboard.dropText("note", into: controller.current.shelf, using: controller.current.reader)
        controller.current.shelf.append([.file(FileReference(url: original))])
        controller.current.clear()
        #expect(controller.isVisible)
        try await waitUntil { controller.current.undoCount == 0 }
        #expect(!controller.isVisible)
        #expect(!FileManager.default.fileExists(atPath: note.url.path))
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        controller.current.undoRemoval()
        #expect(controller.current.shelf.items.isEmpty)
    }

    @Test(arguments: [ShelfLayout.CardSize.tiny, .small, .standard])
    func undoButtonFitsBesideTheOtherTools(size: ShelfLayout.CardSize) throws {
        for columns in 2...4 {
            controller.layout = ShelfLayout(columns: columns, cardSize: size)
            let items = try ["first", "second"].map(putText)
            let view = try #require(controller.viewController)
            controller.current.remove([items[0].id])
            for title in ["1件を元に戻す", "2件を元に戻す"] {
                view.view.layoutSubtreeIfNeeded()
                let undo = try #require(view.button(title))
                #expect(undo.accessibilityLabel() == "外した" + title)
                #expect(undo.frame.width >= undo.intrinsicContentSize.width)
                let frame = undo.convert(undo.bounds, to: view.view)
                #expect(view.view.bounds.contains(frame))
                for other in [view.button("ペースト"), view.keepButton, view.selectAllButton].compactMap({ $0 }) where !other.isHidden {
                    #expect(!frame.intersects(other.convert(other.bounds, to: view.view)))
                }
                controller.current.undoRemoval()
                controller.current.clear()
            }
            controller.current.finishRemoval()
        }
    }

    @Test func onChangeReportsItemsAndVisibility() throws {
        var changes = 0
        controller.onChange = { changes += 1 }
        controller.show(near: point)
        #expect(changes == 1)
        _ = try putText("hello")
        #expect(changes == 2)
        controller.hide()
        #expect(changes == 3)
    }
}

extension ShelfControllerTests {
    @Test func settingsApplyBeforeFirstShowAndUpdateTheSelectionWithoutClosingAPreview() throws {
        controller.toolSettings.move(.html, to: 0, for: .text)
        let item = try putText("note")
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(item.id, false)
        view.view.layoutSubtreeIfNeeded()
        let html = try #require(view.button("HTML ファイルにする"))
        let text = try #require(view.button("本文を確認"))
        #expect(html.convert(html.bounds, to: view.view).maxX < text.convert(text.bounds, to: view.view).minX)
        controller.toolSettings.setVisible(false, tool: .html, for: .text)
        #expect(view.button("HTML ファイルにする") == nil)
        html.performClick(nil)
        #expect(view.htmlOrigin == nil)
        try view.press("本文を確認")
        let preview = try #require(view.textPreview)
        controller.toolSettings.setVisible(false, tool: .text, for: .text)
        #expect(view.textPreview === preview)
        try view.press("キャンセル")
        #expect(view.selectedIDs == [item.id])
        #expect(view.button("本文を確認") == nil)
        #expect(view.button("HTML ファイルにする") == nil)
        controller.toolSettings.reset(.text)
        #expect(view.button("本文を確認") != nil)
    }

    @Test func htmlFilenameStaysWithTheResultAndItsPendingProvider() throws {
        let item = try putText("<p>page</p>")
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(item.id, false)
        controller.toolSettings.htmlFilename = .page
        try view.press("HTML ファイルにする")
        controller.toolSettings.htmlFilename = .preview
        controller.toolSettings.setVisible(false, tool: .html, for: .text)
        let old = try view.dragResult(named: "page.html")
        old.end(.copy)
        try view.press("戻る")
        #expect(view.button("HTML ファイルにする") == nil)
        controller.toolSettings.reset(.text)
        try view.press("HTML ファイルにする")
        let new = try view.dragResult(named: "preview.html")
        new.end(.copy)
        let recipients = TestFiles()
        for (provider, name) in [(new.provider, "preview.html"), (old.provider, "page.html")] {
            let delegate = try #require(provider.delegate)
            let offered = delegate.filePromiseProvider(provider, fileNameForType: provider.fileType)
            #expect(offered == name)
            let destination = try recipients.storage.directory().appendingPathComponent(offered)
            try provider.write(to: destination)
            #expect(try Data(contentsOf: destination) == Data("<p>page</p>".utf8))
        }
    }

    @Test func htmlControlsFitThePanelAndLetTheUserReturnOrClearSelection() throws {
        let input = try putText("page")
        let view = try #require(controller.viewController)
        let grid = try #require(try view.cell(0).view.enclosingScrollView)
        let gridSize = grid.frame.size
        try view.cell(0).onSelect?(input.id, false)
        view.view.layoutSubtreeIfNeeded()
        #expect(view.htmlOrigin == nil)
        for title in ["本文を確認", "HTML ファイルにする", "選択解除"] {
            let button = try #require(view.button(title))
            #expect(button.frame.width >= button.fittingSize.width)
            #expect(view.view.bounds.contains(button.convert(button.bounds, to: view.view)))
            #expect(button.acceptsFirstMouse(for: nil))
            #expect(!button.needsPanelToBecomeKey)
        }
        try view.press("HTML ファイルにする")
        let origin = try #require(view.htmlOrigin)
        let icon = try #require(origin.descendants.compactMap { $0 as? NSImageView }.first)
        let name = try #require(origin.descendants.compactMap { $0 as? NSTextField }.first { $0.stringValue == "index.html" })
        #expect(icon.image != nil)
        #expect(icon.registeredDraggedTypes.isEmpty)
        for part in [icon, name] {
            #expect(!part.visibleRect.isEmpty)
            let center = part.convert(NSPoint(x: part.bounds.midX, y: part.bounds.midY), to: origin.superview)
            #expect(origin.hitTest(center) === origin)
        }
        #expect(view.view.bounds.contains(origin.convert(origin.bounds, to: view.view)))
        #expect(grid.frame.size == gridSize)
        #expect(transfers.counts == (waiting: 0, writing: 0))
        try view.press("戻る")
        #expect(view.htmlOrigin == nil)
        #expect(view.selectedIDs == [input.id])
        try view.press("HTML ファイルにする")
        try view.press("選択解除")
        #expect(view.htmlOrigin == nil)
        #expect(view.selectedIDs.isEmpty)
    }

    @Test func htmlDragsReuseTheBytesFromTheButtonPress() throws {
        let body = String(repeating: "x", count: 1_000_000)
        let input = try putText("before selection\n" + body)
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(input.id, false)
        let bytes = Data(("\u{FEFF}<p>棚 🗂️</p>\r\n" + body + "\n末尾\r").utf8)
        try bytes.write(to: input.url)
        try view.press("HTML ファイルにする")
        let recipients = TestFiles()
        try Data("after generation".utf8).write(to: input.url)
        view.reload()
        for _ in 1...10 {
            let (provider, end) = try view.dragResult()
            end(.copy)
            #expect(transfers.counts == (waiting: 1, writing: 0))
            let copy = try recipients.storage.makeFolder().appendingPathComponent("index.html")
            try provider.write(to: copy)
            #expect(try Data(contentsOf: copy) == bytes)
            #expect(transfers.counts == (waiting: 0, writing: 0))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.storage.root.path) == [input.name])
        #expect(controller.current.shelf.items == [input])
        #expect(view.selectedIDs == [input.id])
        #expect(view.htmlOrigin != nil)
        let all = try #require(view.dragAllOrigin)
        #expect(all.accessibilityLabel() == "ドラッグで渡せる全1件をコピー")
        let direct = try view.drag(all)
        #expect(direct.writers as? [URL] == [input.url])
        direct.end([])
    }

    @Test func dragAllSkipsMissingOriginalsAndKeepsItemsAddedDuringTheDrag() throws {
        let original = try files.makeFile("report.txt", contents: "original")
        let missing = ShelfItem.file(FileReference(url: original))
        let first = try putText("first")
        controller.current.shelf.append([missing])
        let second = try putText("second")
        let view = try #require(controller.viewController)
        let all = try #require(view.dragAllOrigin)
        try FileManager.default.removeItem(at: original)
        try Data("replacement".utf8).write(to: original)

        let drag = try view.drag(all)
        #expect(drag.writers as? [URL] == [first.url, second.url])
        let late = try putText("late")
        drag.end(.copy)

        #expect(controller.current.shelf.items.map(\.id) == [missing.id, late.id])
        #expect(controller.current.shelf.items.map(\.isAvailable) == [false, true])
        #expect(try String(contentsOf: original, encoding: .utf8) == "replacement")
    }

    @Test func onlyAnAcceptedDirectDragTakesTheMaterialOut() throws {
        let input = try putText("<p>日本語</p>\n")
        let view = try #require(controller.viewController)
        var deliveries = 0
        let update = controller.current.onChange
        controller.current.onChange = { change in
            if case .handedOut = change { deliveries += 1 }
            update?(change)
        }
        try view.cell(0).onSelect?(input.id, false)
        try view.press("HTML ファイルにする")
        let target = try files.storage.makeFolder().appendingPathComponent("index.html")
        let cancelled = try view.dragResult()
        cancelled.end([])
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try cancelled.provider.write(to: target) }
        let failed = try view.dragResult()
        try Data("keep".utf8).write(to: target)
        #expect(throws: POSIXError(.EEXIST)) { try failed.provider.write(to: target) }
        failed.end(.copy)
        #expect(try Data(contentsOf: target) == Data("keep".utf8))
        #expect(transfers.counts == (waiting: 0, writing: 0))
        let retry = try view.dragResult()
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        try retry.provider.write(to: copy)
        retry.end(.copy)
        #expect(try Data(contentsOf: copy) == Data("<p>日本語</p>\n".utf8))
        let cell = try #require(try view.cell(0).view as? ShelfDragOriginView)
        let cancelledDirect = try view.drag(cell)
        #expect(cancelledDirect.writers as? [URL] == [input.url])
        cancelledDirect.end([])
        #expect(deliveries == 0)
        #expect(controller.current.shelf.items == [input])
        #expect(view.selectedIDs == [input.id])
        #expect(view.htmlOrigin != nil)
        let direct = try view.drag(cell)
        #expect(direct.writers as? [URL] == [input.url])
        direct.end(.copy)
        #expect(deliveries == 1)
        #expect(controller.current.shelf.items.isEmpty)
        #expect(view.selectedIDs.isEmpty)
        #expect(view.htmlOrigin == nil)
    }

    @Test func delayedDragCompletionAndWritesKeepTheirOwnHTMLAfterASelectionChange() throws {
        let first = try putText("first")
        let second = try putText("second")
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(first.id, false)
        try view.press("HTML ファイルにする")
        let old = try view.dragResult()
        view.pickOnly(second.id)
        #expect(view.htmlOrigin == nil)
        try view.press("HTML ファイルにする")
        old.end(.copy)
        #expect(controller.current.shelf.items == [first, second])
        #expect(view.selectedIDs == [second.id])
        let next = try view.dragResult()
        next.end(.copy)
        controller.current.clear()
        #expect(view.htmlOrigin == nil)
        #expect(transfers.counts == (waiting: 2, writing: 0))
        for (provider, text) in [(next.provider, "second"), (old.provider, "first")] {
            let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
            try provider.write(to: copy)
            #expect(try Data(contentsOf: copy) == Data(text.utf8))
        }
        #expect(transfers.counts == (waiting: 0, writing: 0))
    }
}

/// Screens far away from the real ones. The shelf goes there like to any other place, without the opening motion.
struct ScreenArrangement: CustomTestStringConvertible, Sendable {
    let testDescription: String
    let screens: [ScreenArea]

    /// Insets are the space for the menu bar at the top and the Dock at one side.
    private static func screen(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, top: CGFloat = 25,
                               left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) -> ScreenArea {
        let frame = CGRect(x: x - 60_000, y: y - 60_000, width: width, height: height)
        return ScreenArea(frame: frame, visibleFrame: CGRect(
            x: frame.minX + left, y: frame.minY + bottom, width: width - left - right, height: height - top - bottom))
    }

    static let all = [
        ScreenArrangement(testDescription: "ノッチのある画面の上に広い画面", screens: [
            screen(0, 0, 1800, 1169, top: 39, bottom: 70), screen(-419, 1169, 2560, 1440, top: 30)]),
        // The visible width is 4 points short of six large cards, which would fit beside a pointer over the Dock.
        ScreenArrangement(testDescription: "左に縦長、右に小さい画面、Dock は左右", screens: [
            screen(0, 0, 1512, 982, top: 38, left: 96), screen(-1080, -300, 1080, 1920, right: 90), screen(1512, 400, 1024, 640)]),
        ScreenArrangement(testDescription: "角だけが接する画面", screens: [
            screen(0, 0, 1280, 720, bottom: 90), screen(1280, 720, 1920, 1080)]),
        ScreenArrangement(testDescription: "幅が足りない画面", screens: [screen(0, 0, 480, 800), screen(480, 0, 220, 800)]),
        ScreenArrangement(testDescription: "ツールより低い画面", screens: [screen(0, 0, 1024, 640, bottom: 80)]),
    ]
}

extension ShelfPlacementTests {
    @Test func pointersOnAnyEdgeStayOnTheirScreen() throws {
        let lower = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1800, height: 1169), visibleFrame: .zero)
        let upper = ScreenArea(frame: CGRect(x: -419, y: 1169, width: 2560, height: 1440), visibleFrame: .zero)
        let right = ScreenArea(frame: CGRect(x: 1800, y: -200, width: 1000, height: 900), visibleFrame: .zero)
        let screens = [lower, upper, right]
        let cases: [(CGPoint, ScreenArea)] = [
            // The top row of a screen is reported at its maxY, the leftmost column at its minX.
            (CGPoint(x: 900, y: 1169), lower), (CGPoint(x: 900, y: 1169.01), upper),
            (CGPoint(x: 1799.99, y: 500), lower), (CGPoint(x: 1800, y: 500), right),
            // No screen claims the points at the very bottom and right.
            (CGPoint(x: 900, y: 0), lower), (.zero, lower), (CGPoint(x: 2800, y: 300), right),
            (CGPoint(x: 2141, y: 2609), upper), (CGPoint(x: 1800, y: -200), right),
            // Where a screen was removed, or between screens that do not touch.
            (CGPoint(x: 3500, y: 100), right), (CGPoint(x: -800, y: 200), lower), (CGPoint(x: 2500, y: 1000), right),
        ]
        for (point, screen) in cases { #expect(screens.containing(point) == screen, "\(point)") }
        #expect([ScreenArea]().containing(.zero) == nil && [ScreenArea]().showing(.zero) == nil)
        #expect(screens.showing(CGRect(x: 1700, y: 100, width: 300, height: 200)) == right)
        #expect(screens.showing(CGRect(x: 1600, y: 1000, width: 300, height: 200)) == lower)
        #expect(screens.showing(CGRect(x: 5000, y: 100, width: 300, height: 200)) == right)
    }
}

extension ShelfControllerTests {
    private func changeScreens(to screens: [ScreenArea]) {
        controller.screens = { screens }
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
    }

    private func shelfPanel() throws -> NSWindow {
        try #require(controller.viewController?.view.window)
    }

    @Test(arguments: ScreenArrangement.all)
    func theShelfFitsTheScreenOfThePointerAtEveryEdge(arrangement: ScreenArrangement) throws {
        controller.screens = { arrangement.screens }
        for layout in [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout(), ShelfLayout(columns: 6, cardSize: .large)] {
            controller.layout = layout
            for screen in arrangement.screens {
                let frame = screen.frame
                let xs = [frame.minX, frame.minX + 0.4, frame.midX, frame.maxX - 0.004]
                let ys = [frame.minY + 0.004, frame.minY + 1, frame.midY, frame.maxY]
                for pointer in xs.flatMap({ x in ys.map { CGPoint(x: x, y: $0) } }) {
                    controller.hide()
                    controller.show(near: pointer)
                    let cat = try #require(controller.viewController?.pocket.window)
                    #expect(screen.visibleFrame.contains(cat.frame), "\(pointer) \(cat.frame)")
                    // The narrowest screen has no room beside a pointer in its middle.
                    if frame.width >= 400 { #expect(!cat.frame.contains(pointer)) }
                    controller.open()
                    let panel = try shelfPanel()
                    #expect(screen.visibleFrame.contains(cat.frame), "\(pointer) \(cat.frame)")
                    #expect(screen.visibleFrame.contains(panel.frame), "\(pointer) \(panel.frame)")
                    let view = try #require(controller.viewController)
                    #expect(view.shelfLayout.columns <= layout.columns && view.shelfLayout.size.width <= layout.size.width)
                    if frame.width >= 600 {
                        #expect(panel.frame.size == view.panelSize)
                        // On the head of the cat, whose ears reach over the edge.
                        #expect(panel.frame.minY == cat.frame.minY + PocketView.shelfLine)
                    }
                }
            }
        }
    }

    @Test func removingItsScreenBringsTheShelfOverAndShowingItAgainRestoresItsSize() throws {
        let item = try putText("first\nsecond")
        let narrow = ScreenArrangement.all[1].screens[0], wide = ScreenArrangement.all[1].screens[1]
        let small = CGRect(origin: narrow.frame.origin, size: CGSize(width: 800, height: 600))
        controller.layout = ShelfLayout(columns: 4, cardSize: .large)
        controller.screens = { [narrow, wide] }
        controller.unfold(near: CGPoint(x: wide.frame.minX, y: wide.frame.midY))
        let view = try #require(controller.viewController)
        let panel = try shelfPanel()
        #expect(wide.visibleFrame.contains(panel.frame))
        #expect(view.shelfLayout == controller.layout)
        try view.cell(0).onSelect?(item.id, true)
        try view.press("本文を確認")
        let front = NSApp.keyWindow

        // Unplugged: the same size fits the screen that is left.
        let size = panel.frame.size
        changeScreens(to: [narrow])
        #expect(narrow.visibleFrame.contains(panel.frame))
        #expect(panel.frame.size == size)
        let place = panel.frame
        changeScreens(to: [narrow])
        #expect(panel.frame == place)

        // A lower resolution takes a card off and makes the others smaller. Going back, or plugging the screen in again, does not enlarge the shelf.
        changeScreens(to: [ScreenArea(frame: small, visibleFrame: small.insetBy(dx: 60, dy: 20))])
        #expect(small.insetBy(dx: 60, dy: 20).contains(panel.frame))
        #expect(view.shelfLayout.columns == 3 && view.shelfLayout.cardSize != .large)
        #expect(panel.frame.size == view.panelSize)
        changeScreens(to: [narrow, wide])
        #expect(view.shelfLayout.columns == 3)
        #expect(controller.isVisible && NSApp.keyWindow === front)
        #expect(view.selectedIDs == [item.id] && view.textPreview?.string == "first\nsecond")

        // Without any screen, as with a closed lid, there is nothing to fit into.
        let last = panel.frame
        changeScreens(to: [])
        #expect(controller.isVisible && panel.frame == last)
        changeScreens(to: [narrow, wide])
        #expect(panel.frame == last)

        controller.unfold(near: CGPoint(x: wide.frame.minX, y: wide.frame.midY))
        #expect(view.shelfLayout == controller.layout)
        #expect(controller.layout == ShelfLayout(columns: 4, cardSize: .large))
        #expect(view.selectedIDs == [item.id] && view.textPreview?.string == "first\nsecond")
    }

    @Test func onlyAScreenTooLowForTheOpenToolsMakesTheCardsSmaller() throws {
        let items = try ["first", "second", "third"].map(putText)
        let tall = ScreenArrangement.all[2].screens[1]
        controller.screens = { [tall] }
        controller.layout = ShelfLayout(columns: 3, cardSize: .large)
        controller.unfold(near: CGPoint(x: tall.frame.minX, y: tall.frame.midY))
        let view = try #require(controller.viewController)
        let panel = try shelfPanel()
        for index in items.indices { try view.cell(index).onSelect?(items[index].id, true) }
        let selected = panel.frame.size
        func openMarkdown() throws {
            try #require(view.view.descendants.compactMap { $0 as? NSButton }.first {
                $0.accessibilityLabel()?.hasPrefix("Markdown にまとめる") == true || $0.title.hasPrefix("Markdown にまとめる")
            }).performClick(nil)
        }
        try openMarkdown()
        #expect(view.shelfLayout == controller.layout)
        let opened = panel.frame.height
        try view.press("キャンセル")

        // The shelf fits as long as the preview is closed.
        try #require(selected.height < opened)
        let screen = ScreenArea(frame: tall.frame, visibleFrame: CGRect(
            origin: tall.frame.origin, size: CGSize(width: 1280, height: opened + PocketView.shelfLine - 1)))
        changeScreens(to: [screen])
        #expect(view.shelfLayout == controller.layout)
        #expect(panel.frame.size == selected)
        // A previous screen should not constrain tools opened for the first time on the taller one.
        changeScreens(to: [tall])
        try openMarkdown()
        #expect(view.shelfLayout == controller.layout)
        try view.press("キャンセル")
        changeScreens(to: [screen])
        try openMarkdown()
        #expect(view.textPreview != nil)
        #expect(view.shelfLayout.columns == 3 && view.shelfLayout.cardSize != .large)
        #expect(screen.visibleFrame.contains(panel.frame))
        #expect(panel.frame.size == view.panelSize)
        view.view.layoutSubtreeIfNeeded()
        let card = try view.cell(0).view
        #expect(card.visibleRect.contains(card.bounds))
        let reduced = panel.frame.size
        changeScreens(to: [tall])
        #expect(panel.frame.size == reduced)
        controller.fold()
        controller.unfold(near: CGPoint(x: tall.frame.minX, y: tall.frame.midY))
        #expect(view.shelfLayout == controller.layout)
        #expect(panel.frame.height == opened)
        changeScreens(to: [screen])
        #expect(panel.frame.size == reduced)
        try view.press("キャンセル")
        #expect(view.shelfLayout == controller.layout)
        #expect(panel.frame.size == selected)

        // Wide tools are lower than narrow ones. Smaller cards would only make this shelf taller.
        let wide = ShelfLayout(columns: 6, cardSize: .small)
        try #require(wide.wideTools && !ShelfLayout(columns: 6, cardSize: .tiny).wideTools)
        changeScreens(to: [tall])
        controller.layout = wide
        try openMarkdown()
        let low = ScreenArea(frame: screen.frame, visibleFrame: CGRect(
            origin: screen.frame.origin, size: CGSize(width: 1280, height: panel.frame.height + PocketView.shelfLine - 10)))
        changeScreens(to: [low])
        #expect(low.visibleFrame.contains(panel.frame))
        #expect(view.shelfLayout == wide)
    }

    @Test func aScreenChangeEndsTheMotionThatItsDisplayDrives() throws {
        controller.unfold(near: point)
        let panel = try shelfPanel()
        changeScreens(to: ScreenArea.current)
        #expect(panel.isVisible && !controller.motion.isRunning && !panel.ignoresMouseEvents)
        controller.hide()
        changeScreens(to: ScreenArea.current)
        #expect(!panel.isVisible && !controller.isVisible && !controller.motion.isRunning)
        // A hidden shelf stays hidden.
        changeScreens(to: ScreenArea.current)
        #expect(!panel.isVisible)
    }

    @Test func thePreviewFollowsTheShelfWhenItsScreenGoesAway() throws {
        let real = try #require(NSScreen.main).visibleFrame
        let halves = [CGRect(x: real.minX, y: real.minY, width: (real.width / 2).rounded(.down), height: real.height),
                      CGRect(x: real.maxX - (real.width / 2).rounded(.down), y: real.minY,
                             width: (real.width / 2).rounded(.down), height: real.height)]
        let screens = halves.map { ScreenArea(frame: $0, visibleFrame: $0) }
        let original = FileReference(url: try files.makeFile("original.txt"))
        controller.current.shelf.append([.file(original)])
        controller.layout = ShelfLayout(columns: 2, cardSize: .tiny)
        controller.screens = { screens }
        controller.unfold(near: CGPoint(x: halves[0].minX, y: halves[0].midY))
        let view = try #require(controller.viewController)
        try #require(try view.cell(0).view as? ShelfDragOriginView).onQuickLook?()
        let preview = try #require(view.quickLookPanel)
        preview.setFrame(CGRect(x: halves[0].minX + 10, y: halves[0].minY + 10, width: 320, height: 240), display: false)
        let placed = preview.frame
        changeScreens(to: screens)
        #expect(preview.frame == placed)
        try #require(try shelfPanel().isKeyWindow)
        changeScreens(to: [screens[1]])
        #expect(halves[1].contains(preview.frame))
        #expect(halves[1].contains(try shelfPanel().frame))
        #expect(try shelfPanel().isKeyWindow && !preview.isKeyWindow)
        #expect(view.quickLookPanel === preview && preview.isVisible)
        // Called up elsewhere, the shelf folds and the preview goes with it.
        controller.show(near: CGPoint(x: halves[1].maxX - 1, y: halves[1].maxY - 1))
        #expect(!controller.isOpen && view.quickLookPanel == nil)
    }
}
