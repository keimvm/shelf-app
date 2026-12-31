import AppKit
import Testing
@testable import Shelf

/// The shelf folded into the cat (F31).
@MainActor
final class PocketTests: ShelfControllerFixture {
    private func add(_ names: String...) throws -> [ShelfItem] {
        let items = try names.map { ShelfItem.file(FileReference(url: try files.makeFile($0))) }
        shelf.append(items)
        return items
    }

    private enum Mark { case progress, success }

    /// What stands beside the text below the cat.
    private var marks: [Mark] {
        pocket.descendants(of: BackedStack.self).filter { !$0.isHiddenOrHasHiddenAncestor }.flatMap(\.arrangedSubviews)
            .filter { !$0.isHidden && !($0 is NSTextField) }.map { $0 is ProgressMark ? .progress : .success }
    }

    /// Between the eyes.
    private var nose: NSPoint { NSPoint(x: pocket.face.center.x, y: pocket.face.center.y - 10) }

    @Test func theFaceOpensAndFoldsTheShelfWithoutTakingTheKeyboard() throws {
        _ = try add("1.txt")
        controller.show(near: point)
        #expect(controller.isVisible && !controller.isOpen)
        #expect(pocket.window?.canBecomeKey == false && pocket.face.acceptsFirstMouse(for: nil))
        let front = NSWorkspace.shared.frontmostApplication
        try click(pocket.face, at: nose)
        #expect(controller.isOpen && content.view.window?.isKeyWindow == false)
        #expect(pocket.papers.isHidden)
        try click(pocket.face, at: nose)
        #expect(!controller.isOpen && controller.isVisible && !pocket.papers.isHidden)
        #expect(NSWorkspace.shared.frontmostApplication == front)
        #expect(pocket.face.accessibilityPerformPress() && controller.isOpen)
    }

    @Test func theCornersBesideTheHeadBelongToWhatIsBehind() {
        controller.show(near: point)
        for corner in [NSPoint(x: 1, y: 1), NSPoint(x: 147, y: 1), NSPoint(x: 74, y: 125), NSPoint(x: 2, y: 170)] {
            #expect(pocket.hitTest(corner) == nil, "\(corner)")
        }
        #expect(pocket.hitTest(nose) === pocket.face)
    }

    @Test func theFoldedEarsBelongToTheFaceAndLeaveRoomForThePaper() throws {
        _ = try add("1.txt")
        controller.show(near: point)
        for x in [18, 130] {
            #expect(pocket.hitTest(NSPoint(x: x, y: 122)) === pocket.face)
        }
        #expect(pocket.hitTest(NSPoint(x: 74, y: 122)) === pocket.papers)
        #expect(pocket.hitTest(NSPoint(x: 74, y: 108)) === pocket.face)
        // Below the fold in the cheek, the corner is transparent.
        #expect(pocket.hitTest(NSPoint(x: 26, y: 46)) == nil)
    }

    @Test(arguments: CatDesign.allCases.filter { $0 != .classic })
    func theWideCheeksAndEarsLeaveThePaperAndBackgroundClickable(design: CatDesign) throws {
        _ = try add("1.txt")
        controller.catDesign = design
        controller.show(near: point)
        #expect(pocket.hitTest(NSPoint(x: 26, y: 46)) === pocket.face)
        #expect(pocket.hitTest(NSPoint(x: 18, y: 122)) == nil)
        #expect(pocket.hitTest(NSPoint(x: 34, y: 122)) === pocket.face)
        #expect(pocket.hitTest(NSPoint(x: 74, y: 122)) === pocket.papers)
        try click(pocket.face, at: NSPoint(x: 26, y: 46))
        #expect(controller.isOpen)
    }

    @Test(arguments: [false, true])
    func theHideButtonClearsTheRoundEar(onRight: Bool) throws {
        controller.catDesign = .matte
        _ = try add("1.txt")
        controller.show(near: point)
        pocket.hidesOnRight = onRight
        pocket.isHovered = true
        let button = pocket.hideButton.frame
        for step in 0..<32 {
            let angle = CGFloat(step) * .pi / 16
            let edge = CGPoint(x: button.midX + cos(angle) * button.width / 2,
                               y: button.midY + sin(angle) * button.height / 2)
            #expect(pocket.picture(at: edge) == nil)
        }
        #expect(pocket.hitTest(NSPoint(x: onRight ? 114 : 34, y: 122)) === pocket.face)
        #expect(pocket.hitTest(NSPoint(x: 74, y: 142)) === pocket.papers)
    }

    @Test func aDragFromThePapersTakesEverythingLeftWhateverIsSelected() throws {
        let items = try add("1.txt", "2.txt", "3.txt", "4.txt", "5.txt")
        controller.unfold(near: point)
        content.select(items[1].id, command: true)
        controller.fold()
        #expect(content.selectedIDs == [items[1].id])
        #expect(pocket.papers.subviews.count == 4)
        let drag = try content.drag(pocket.papers)
        #expect(drag.writers as? [URL] == items.map(\.url))
        #expect(drag.image.accessibilityDescription == "全5件をコピー、1.txt")
        drag.end([])
        #expect(shelf.items.count == 5)
        drag.end(.copy)
        #expect(shelf.items.isEmpty && !controller.isVisible)
    }

    @Test func aBundleTakenFromTheOpenShelfFoldsItAndTheRestStaysInTheCat() throws {
        let items = try add("1.txt", "2.txt", "3.txt")
        controller.unfold(near: point)
        content.select(items[2].id, command: true)
        content.select(items[0].id, command: true)
        let origin = try #require(try content.cell(0).view as? ShelfDragOriginView)
        let cancelled = try content.drag(origin)
        cancelled.end([])
        #expect(controller.isOpen)
        let drag = try content.drag(origin)
        #expect(drag.writers as? [URL] == [items[2].url, items[0].url])
        drag.end(.copy)
        #expect(!controller.isOpen && controller.isVisible)
        #expect(shelf.items == [items[1]])
        #expect(pocket.face.count == 1 && pocket.sheet(for: items[1].id) != nil)
    }

    /// The next place gets the same bundle from the same spot, so nothing moves away in between.
    @Test func keptItemsLeaveTheCatAndTheShelfAsTheyWere() throws {
        let items = try add("1.txt", "2.txt", "3.txt")
        controller.show(near: point)
        content.cat.keepsItems = true
        for _ in 1...2 {
            let drag = try content.drag(pocket.papers)
            #expect(drag.writers as? [URL] == items.map(\.url))
            drag.end(.copy)
            #expect(shelf.items == items && controller.isVisible && !controller.isOpen)
            #expect(!pocket.papers.isHidden && pocket.papers.subviews.count == 3 && pocket.face.count == 3)
        }
        controller.open()
        content.select(items[2].id, command: true)
        content.select(items[0].id, command: true)
        for _ in 1...2 {
            let drag = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
            #expect(drag.writers as? [URL] == [items[2].url, items[0].url])
            drag.end(.copy)
            #expect(controller.isOpen && content.selectedIDs == [items[2].id, items[0].id])
        }
        content.cat.keepsItems = false
        controller.fold()
        try content.drag(pocket.papers).end(.copy)
        #expect(shelf.items.isEmpty && !controller.isVisible)
    }

    @Test func theShelfStaysOpenWhileTheKeysAreInUse() throws {
        let items = try add("1.txt", "2.txt")
        controller.unfold(near: point)
        content.startKeyboard()
        try #require(content.focus.isShown)
        controller.current.takeOut([items[0].id])
        #expect(controller.isOpen)
    }

    @Test func aFailureOpensTheShelfToTellWhatToDo() throws {
        let items = try add("1.txt", "2.txt")
        controller.show(near: point)
        let drag = try content.drag(pocket.papers)
        try FileManager.default.removeItem(at: items[0].url)
        drag.end(.copy)
        #expect(controller.isOpen && pocket.face.hasProblem)
        #expect(content.view.texts.contains { $0.contains("渡せたか未確認") })
        controller.fold()
        #expect(!pocket.face.hasProblem)
    }

    @Test func aFileThatDidNotArriveMarksTheCatWithoutOpeningIt() async throws {
        controller.show(near: point)
        let receiver = try controller.current.reader.receive(["late.txt"], into: shelf)
        #expect(pocket.texts == ["受信待ち 1件"] && !pocket.face.showsBell && marks == [.progress])
        await receiver.deliver(to: controller.current.reader, error: CocoaError(.fileWriteUnknown))
        #expect(!controller.isOpen && pocket.face.hasProblem && pocket.face.showsBell && pocket.texts.isEmpty)
        #expect(pocket.face.accessibilityHelp()?.contains("確認が必要") == true)
        #expect(pocket.hitTest(CGPoint(x: 74, y: 20)) === pocket.face)
        try click(pocket.face, at: NSPoint(x: 74, y: 20))
        #expect(controller.isOpen)
    }

    @Test(arguments: CatDesign.allCases)
    func dropsOnTheCatAreConfirmedThereAndCanBeUndone(design: CatDesign) throws {
        controller.catDesign = design
        controller.hidesWhenEmpty = false
        controller.show(near: point)
        clipboard.board.clearContents()
        clipboard.board.setString("メモ", forType: .string)
        #expect(pocket.onDrop?(clipboard.board) == true)
        #expect(shelf.items.count == 1 && pocket.face.count == 1 && !controller.isOpen)
        #expect(pocket.texts == ["1件追加しました"] && marks == [.success])
        time.advance(by: MainClock.confirmation)
        #expect(pocket.texts.isEmpty && marks.isEmpty)
        controller.current.clear()
        #expect(pocket.papers.isHidden && !pocket.undoButton.isHidden)
        pocket.isHovered = true
        pocket.layoutSubtreeIfNeeded()
        #expect(!pocket.hideButton.frame.intersects(pocket.undoButton.frame))
        #expect(pocket.undoButton.accessibilityLabel() == "外した1件を元に戻す")
        pocket.undoButton.performClick(nil)
        #expect(shelf.items.count == 1 && pocket.undoButton.isHidden)
    }

    @Test func theMenuOfTheCatHasWhatTheFoldedShelfHasNoButtonsFor() throws {
        controller.show(near: point)
        let menu = try #require(pocket.menu)
        #expect(menu.items.map(\.title) == ["ペースト", "隠す", "", "渡しても残す", "シェルフを空にする"])
        #expect(pocket.face.menu === menu && pocket.papers.onMenu?() === menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items.map(\.isEnabled) == [true, true, false, true, false])
        _ = try add("1.txt")
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(menu.items[4].isEnabled)
        for isOn in [true, false] {
            menu.performActionForItem(at: 3)
            menu.delegate?.menuNeedsUpdate?(menu)
            #expect(content.cat.keepsItems == isOn && menu.items[3].state == (isOn ? .on : .off))
            #expect(pocket.face.isPinned == isOn && pocket.papers.toolTip?.contains("残ります") == isOn)
            #expect(menu.items.count == 5)
        }
        menu.performActionForItem(at: 1)
        #expect(!controller.isVisible && shelf.items.count == 1)
    }

    @Test(arguments: CatDesign.allCases)
    func theButtonThatHidesTheCatIsOnlyThereUnderThePointer(design: CatDesign) throws {
        controller.catDesign = design
        let items = try add("1.txt")
        controller.show(near: point)
        let window = try #require(pocket.window)
        func movePointer(to place: NSPoint) throws {
            content.pointer = { [unowned window] in window.convertPoint(toScreen: place) }
            content.mouseMoved(with: try event(.mouseMoved, in: pocket))
        }
        let button = pocket.hideButton
        let middle = NSPoint(x: button.frame.midX, y: button.frame.midY)
        #expect(pocket.bounds.contains(button.frame))
        #expect(button.isHidden && pocket.hitTest(middle) == nil)
        try movePointer(to: nose)
        #expect(!button.isHidden && !button.isPointed && pocket.hitTest(nose) === pocket.face)
        // On the way there the pointer can leave the head.
        let corner = NSPoint(x: 1, y: 1)
        try movePointer(to: corner)
        #expect(!button.isHidden && pocket.hitTest(corner) == nil)
        try movePointer(to: middle)
        #expect(pocket.hitTest(middle) === button && button.isPointed && button.acceptsFirstMouse(for: nil))

        // The open shelf has a button of its own.
        controller.open()
        #expect(button.isHidden && !content.footer.hideButton.isHidden)
        controller.fold()
        #expect(!button.isHidden)
        try movePointer(to: NSPoint(x: -1, y: middle.y))
        #expect(button.isHidden && !button.isPointed)

        try movePointer(to: middle)
        let front = NSWorkspace.shared.frontmostApplication
        button.performClick(nil)
        #expect(!controller.isVisible && shelf.items == items)
        #expect(NSWorkspace.shared.frontmostApplication == front)
        controller.show(near: point)
        #expect(controller.isVisible && !controller.isOpen && button.isHidden)
    }

    @Test func toolsStayAboveTheCardsWithoutMovingThem() async throws {
        let items = try add("1.html", "2.html")
        controller.unfold(near: controller.useRoomyScreen().center)
        let panel = try #require(content.view.window)
        let card = try content.cell(0).view
        func place() -> CGRect {
            content.view.layoutSubtreeIfNeeded()
            return panel.convertToScreen(card.convert(card.bounds, to: nil))
        }
        let before = place()
        let height = panel.frame.height
        content.select(items[0].id, command: true)
        let selectedHeight = panel.frame.height
        #expect(selectedHeight > height)
        #expect(place() == before)
        content.select(items[1].id, command: true)
        #expect(panel.frame.height == selectedHeight)
        #expect(place() == before)
        try content.press("ZIP にまとめる")
        await content.cat.workbench.task?.value
        #expect(place() == before)
        try content.press("選択解除")
        #expect(panel.frame.height == height && place() == before)
    }

    @Test func aDoubleClickOpensTheOriginalAndLeavesTheSelectionAsItWas() throws {
        let items = try add("1.txt", "2.txt")
        controller.unfold(near: point)
        var opened: [URL] = []
        content.openFile = { opened.append($0); $1(true) }
        content.select(items[1].id, command: true)
        for index in [0, 1] {
            try content.cell(index).onSelect?(items[index].id, false)
            try content.cell(index).onOpen?(items[index].id)
            #expect(content.selectedIDs == [items[1].id])
        }
        #expect(opened == items.map(\.url))
    }

    @Test(arguments: [false, true])
    func aDoubleClickAtTheSameScreenPointOpensTheOriginal(nearTop: Bool) throws {
        let items = try add("original.txt")
        let area = testScreen
        controller.unfold(near: CGPoint(x: area.midX - 100, y: nearTop ? area.maxY - 30 : area.minY + 120))
        let panel = try #require(content.view.window)
        let card = try content.cell(0).view
        var opened: [URL] = []
        content.openFile = { opened.append($0); $1(true) }
        let frame = panel.convertToScreen(card.convert(card.bounds, to: nil))
        let at = NSPoint(x: frame.midX, y: frame.maxY - 48)
        func target() -> NSView? {
            content.view.hitTest(content.view.superview!.convert(panel.convertPoint(fromScreen: at), from: nil))
        }
        try #require(target() === card)
        func clickAtOriginalPoint(_ count: Int) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let here = content.view.convert(panel.convertPoint(fromScreen: at), from: nil)
                panel.sendEvent(try event(type, in: content.view, x: here.x, y: here.y, count: count))
            }
            content.view.layoutSubtreeIfNeeded()
        }
        try clickAtOriginalPoint(1)
        try #require(content.selectedIDs == [items[0].id])
        try #require(target() === card)
        try clickAtOriginalPoint(2)
        #expect(opened == [items[0].url])
        #expect(content.selectedIDs.isEmpty)
    }

    @Test func aSingleClickAtTheTopStillRevealsTheTools() throws {
        let items = try add("single.txt")
        let area = testScreen
        controller.unfold(near: CGPoint(x: area.midX - 100, y: area.maxY - 30))
        let panel = try #require(content.view.window)
        let card = try content.cell(0).view
        try click(card)
        #expect(content.selectedIDs == [items[0].id])
        // A second click could still follow at the same place.
        #expect(content.toolsHeight > 0)
        time.advance(by: NSEvent.doubleClickInterval)
        #expect(content.toolsHeight > 0 && area.contains(panel.frame))
    }

    @Test(arguments: [600, 620, 640, 660, 700, 750])
    func thePagerStaysAboveTheCatOnShortScreens(height: Int) async throws {
        let bounds = CGRect(x: -10000, y: -10000, width: 1280, height: CGFloat(height))
        controller.screens = { [ScreenArea(frame: bounds, visibleFrame: bounds)] }
        for i in 0...5 { _ = try clipboard.dropText("sample \(i)", into: shelf, using: controller.current.reader) }
        controller.unfold(near: CGPoint(x: bounds.midX - 106, y: bounds.midY))
        content.footer.selectAllButton.performClick(nil)
        try await content.showText(.markdown)
        content.view.layoutSubtreeIfNeeded()
        let panel = try #require(content.view.window)
        let cat = try #require(pocket.window)
        #expect(bounds.contains(panel.frame) && bounds.contains(cat.frame))
        #expect(panel.frame.minY == cat.frame.minY + PocketView.shelfLine)
        let copy = try #require(content.tools.button(for: .copyPreview))
        copy.scrollToVisible(copy.bounds)
        #expect(copy.visibleRect.contains(copy.bounds))
        let buttons = content.strip.pager.arrangedSubviews.compactMap { $0 as? NSButton }
        try #require(buttons.count == 2)
        for button in buttons {
            let point = panel.convertPoint(toScreen: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
            let pt = cat.convertPoint(fromScreen: point)
            let hit = pocket.hitTest(pt)
            #expect(hit == nil, "height \(height) \(button.accessibilityLabel() ?? button.title) \(pt) panel=\(panel.frame) cat=\(cat.frame)")
        }
    }
}

extension PocketTests {
    @Test(arguments: [false, true], CatDesign.allCases)
    func theCatLeansOnlyForAnAcceptedDragAndStopsAfterReceivingIt(reduced: Bool, design: CatDesign) throws {
        controller.catDesign = design
        controller.show(near: point)
        controller.motion.reducesMotion = { reduced }
        defer { controller.motion.reducesMotion = { true } }
        clipboard.board.clearContents()
        clipboard.board.setString("メモ", forType: .string)
        let frame = pocket.frame
        let drag = TestDrag(clipboard.board, at: CGPoint(x: 116, y: 78))
        try #require(pocket.draggingEntered(drag) == .copy)
        pocket.advanceMotion(by: 1)
        // The lines of a drawing keep changing while something is held over it.
        #expect(pocket.isMoving == (design.isRedrawn && !reduced) && pocket.face.isTargeted)
        let longerReception = !reduced && (design == .wool || design == .crayon)
        #expect(pocket.face.act.attention == (longerReception ? 1 : 0))
        #expect((pocket.face.pose.tilt > 0) == !reduced)
        #expect(drag.pasteboardUses == 0 && pocket.frame == frame)
        try #require(pocket.performDragOperation(drag))
        #expect(pocket.isMoving == !reduced && !pocket.face.isTargeted)
        #expect((pocket.face.flight != nil) == !reduced)
        let item = try #require(shelf.items.last)
        let sheet = try #require(pocket.sheet(for: item.id))
        #expect(sheet.alphaValue == (reduced ? 1 : 0))
        pocket.advanceMotion(by: 0.3)
        #expect(sheet.alphaValue == 1 && pocket.face.flight == nil && pocket.isMoving == !reduced)
        #expect(pocket.papers.layer?.affineTransform().isIdentity == reduced)
        #expect((pocket.face.act.landed != nil) == longerReception)
        pocket.advanceMotion(by: 0.55)
        #expect(pocket.face.pose == .still && pocket.isMoving == longerReception)
        pocket.advanceMotion(by: 0.3 + design.settling)
        #expect(!pocket.isMoving && pocket.face.pose == .still && pocket.face.act == .rest && pocket.frame == frame)
        #expect(pocket.papers.layer?.affineTransform().isIdentity == true)
    }

    /// Wool and crayon are busy with a paper for longer than it takes to come back with the next one.
    @Test(arguments: [CatDesign.wool, .crayon])
    func anotherDragOrDesignDuringTheReceptionLeavesNothingInTheAir(design: CatDesign) throws {
        controller.catDesign = design
        controller.show(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        clipboard.board.clearContents()
        clipboard.board.setString("メモ", forType: .string)
        let drag = TestDrag(clipboard.board, at: nose)
        try #require(pocket.draggingEntered(drag) == .copy && pocket.performDragOperation(drag))
        let item = try #require(shelf.items.last)
        let sheet = try #require(pocket.sheet(for: item.id))
        pocket.advanceMotion(by: 0.1)
        #expect(pocket.face.flight != nil && pocket.face.act.isReceiving && sheet.alphaValue == 0)
        let place = sheet.frame.origin

        try #require(pocket.draggingEntered(TestDrag(clipboard.board, at: nose, sequence: 2)) == .copy)
        pocket.advanceMotion(by: 0.05)
        #expect(pocket.face.flight == nil && !pocket.face.act.isReceiving && sheet.alphaValue == 1)
        #expect(pocket.face.act.landed != nil && pocket.face.act.attention > 0)
        pocket.draggingExited(nil)
        pocket.advanceMotion(by: 0.05)
        #expect(pocket.isMoving)

        controller.catDesign = .classic
        #expect(!pocket.isMoving && pocket.face.act == .rest && pocket.face.pose == .still)
        #expect(sheet.frame.origin == place && sheet.alphaValue == 1)
    }

    /// Files of one drag can arrive one after the other.
    @Test(arguments: [CatDesign.wool, .crayon])
    func aLaterPaperOnlyRocksACatThatIsBusy(design: CatDesign) throws {
        controller.catDesign = design
        controller.show(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        _ = try add("1.txt")
        pocket.advanceMotion(by: 0.5)
        let landed = try #require(pocket.face.act.landed)
        _ = try add("2.txt")
        #expect(abs(try #require(pocket.face.act.landed) - landed) < 0.001)
        pocket.advanceMotion(by: 0.12)
        #expect(abs(try #require(pocket.face.act.landed) - landed - 0.12) < 0.001 && pocket.face.pose != .still)
        pocket.advanceMotion(by: design.settling)
        #expect(!pocket.isMoving && pocket.face.act == .rest && pocket.face.pose == .still)
    }

    @Test func leavingOrFoldingMidTurnResetsThePicture() throws {
        controller.show(near: point)
        controller.motion.reducesMotion = { false }
        defer { controller.motion.reducesMotion = { true } }
        let drag = TestDrag(clipboard.board, at: CGPoint(x: 36, y: 56))
        try #require(pocket.draggingEntered(drag) == .copy)
        pocket.advanceMotion(by: 0.1)
        #expect(pocket.face.pose.tilt < 0)
        pocket.draggingExited(nil)
        pocket.advanceMotion(by: 0.16)
        #expect(!pocket.isMoving && pocket.face.pose == .still && drag.pasteboardUses == 0)
        clipboard.board.clearContents()
        clipboard.board.setString("連続", forType: .string)
        for sequence in 2...3 {
            let next = TestDrag(clipboard.board, at: nose, sequence: sequence)
            try #require(pocket.draggingEntered(next) == .copy && pocket.performDragOperation(next))
            pocket.advanceMotion(by: 0.04)
            #expect(pocket.face.flight?.paper.inFront == true)
        }
        #expect(shelf.items.count == 2)
        pocket.isOpen = true
        #expect(!pocket.isMoving && pocket.face.flight == nil && pocket.face.pose == .still)
        #expect(pocket.papers.subviews.allSatisfy { $0.alphaValue == 1 })
    }
}
