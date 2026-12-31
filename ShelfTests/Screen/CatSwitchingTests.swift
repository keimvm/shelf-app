import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// The cats beside each other and behind the one in use, and going from one to another (F34).
@MainActor
final class CatSwitchingTests: CatsFixture {
    @Test func aloneTheBlackCatIsAsItWas() throws {
        let point = controller.useRoomyScreen().center
        setPointer(point)
        controller.show(near: point)
        #expect(seats == ["手元"] && controller.rowPanel == nil && controller.watch == nil)
        controller.open()
        #expect(seats == ["手元", "+"])
        #expect(row.newcomer.accessibilityLabel() == "新しい作業場" && row.box.superview == nil)
        #expect(row.subviews.allSatisfy { !($0 is NameTag) })
        #expect(content.view.window?.frame.midX == pocket.window?.frame.midX)
        controller.fold()
        #expect(seats == ["手元"] && controller.rowPanel?.isVisible == false)

        let item = try original("a.txt")
        controller.current.shelf.append([item])
        let drag = try content.drag(pocket.papers)
        drag.end(.copy)
        #expect(hand.shelf.items.isEmpty && !controller.isVisible)
        #expect(controller.workspaces.save() && !FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func theLastOneUsedComesLargeAndTheOthersBehindIt() throws {
        let cats = try ["会社案内", "見積", "撮影"].map(makeCat)
        controller.use(cats[1])
        controller.hide()
        controller.toggle(near: point)
        #expect(seats == ["見積", "手元", "会社案内", "撮影"] && !controller.isOpen)
        #expect(controller.spots[.cat(cats[1].id)]?.scale == 1)
        #expect(controller.spots[.cat(cats[0].id)]?.scale == PocketView.smallScale)
        // They are behind it, each with an edge to press, and only the name of the big one is there.
        #expect(controller.row.isStacked && controller.watch == nil)
        #expect(row.subviews.compactMap { $0 as? PocketView } == [cats[2], cats[0], hand].map({ controller.small(of: $0) }))
        #expect(row.subviews.compactMap { $0 as? NameTag } == [controller.tag(of: cats[1])])
        #expect(controller.small(of: cats[0]).papers.isHidden && !controller.small(of: cats[0]).face.showsBell && !pocket.papers.isHidden)
        #expect(controller.small(of: cats[0]).face.toolTip?.contains(cats[0].name) == true, "名札のない猫は、ポインタを置くと名前が分かる")
        for cat in [hand, cats[0], cats[2]] {
            let x = try #require(controller.spots[.cat(cat.id)]).x + 34
            let face = controller.small(of: cat).face
            #expect(row.view(at: CGPoint(x: x, y: try middle(of: face).y)) === face)
        }
        #expect(controller.contains(try middle(of: controller.small(of: cats[2]))))
        // The space beside the head belongs to what is behind.
        let corner = controller.small(of: cats[2]).convert(NSPoint(x: controller.small(of: cats[2]).bounds.maxX - 2, y: 2), to: nil)
        #expect(!controller.contains(try #require(controller.rowPanel).convertPoint(toScreen: corner)))

        #expect(controller.small(of: cats[2]).face.accessibilityPerformPress())
        #expect(controller.current === cats[2] && controller.isOpen)
        #expect(pocket.window?.isVisible == true && content.view.window?.isKeyWindow == false)
        #expect(seats == ["手元", "会社案内", "見積", "撮影", "+", "箱"])
        #expect(!controller.small(of: hand).isBehind && controller.tag(of: hand).superview === row)
        controller.fold()
        #expect(seats == ["撮影", "手元", "会社案内", "見積"] && controller.row.isStacked && controller.isVisible)
        controller.toggle(near: point)
        #expect(!controller.isVisible && controller.rowPanel?.isVisible == false)
    }

    /// A click that is meant for a cat behind the one in use must not hide them all.
    @Test(arguments: CatDesign.allCases)
    func theButtonThatHidesThemStaysOffTheCatsBehind(design: CatDesign) throws {
        controller.catDesign = design
        let cats = try ["会社案内", "見積"].map(makeCat)
        let bounds = controller.useRoomyScreen()
        for toRight in [true, false, true] {
            controller.show(near: CGPoint(x: toRight ? bounds.minX + 100 : bounds.maxX - 50, y: bounds.midY))
            try #require(controller.company == .stacked(toRight: toRight))
            let button = pocket.hideButton
            #expect((button.frame.midX < pocket.bounds.midX) == toRight)
            #expect(row.view(at: try middle(of: button)) == nil)
            // It stays on that side for whichever cat is in front, and while the others are side by side.
            controller.use(hand, opening: false)
            #expect(pocket.hidesOnRight == !toRight)
            controller.spreadCompany()
            #expect(pocket.hidesOnRight == !toRight)
            controller.use(cats[1], opening: false)
            controller.hide()
        }
        controller.show(near: CGPoint(x: bounds.maxX - 50, y: bounds.midY))
        #expect(pocket.hidesOnRight)
        cats.forEach(controller.rest)
        #expect(controller.current === hand && controller.isVisible && !pocket.hidesOnRight)
    }

    @Test func theOpenShelfStaysWhereItIsWhileTheCatsChange() throws {
        let cats = try ["会社案内", "見積", "撮影"].map(makeCat)
        controller.unfold(near: CGPoint(x: point.x * 2, y: point.y))
        let frame = try #require(controller.panel).frame
        for cat in [cats[0], hand, cats[2], cats[1]] {
            controller.use(cat)
            #expect(seats == ["手元", "会社案内", "見積", "撮影", "+", "箱"])
            #expect(abs(try #require(controller.panel).frame.midX - frame.midX) <= 1)
            #expect(controller.panel?.contentViewController === controller.views[cat.id]?.content)
        }
        controller.switchCat(by: 1)
        #expect(controller.current === cats[2])
        controller.switchCat(by: 1)
        #expect(controller.current === hand)
        controller.switchCat(by: -1)
        #expect(controller.current === cats[2])
    }

    @Test func theKeysStayOnTheShelfWhileTheCatsChange() throws {
        let cat = try makeCat("会社案内")
        controller.use(hand)
        controller.hide()
        controller.toggleKeyboard(near: point)
        try #require(controller.panel?.isKeyWindow == true)
        try press(kVK_Tab, .control)
        #expect(controller.current === cat && controller.panel?.isKeyWindow == true)
        #expect(content.focus.isShown && controller.panel?.contentViewController === content)
        try press(kVK_Tab, [.control, .shift])
        #expect(controller.current === hand && controller.panel?.isKeyWindow == true)
    }

    @Test func theOthersGoBackBehindItWhenThePointerHasLeft() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        controller.spreadCompany()
        #expect(controller.watch != nil && !controller.row.isStacked)
        #expect(!controller.small(of: hand).isBehind && controller.tag(of: hand).superview === row)
        time.advance(by: 10)
        #expect(!controller.row.isStacked)
        setPointer(CGPoint(x: point.x, y: point.y + 600))
        time.advance(by: 0.5)
        #expect(!controller.row.isStacked)
        time.advance(by: 0.5)
        #expect(seats == ["会社案内", "手元"] && controller.row.isStacked && controller.isVisible && controller.watch == nil)
        // A name can be changed there, too, but only where it can be seen.
        controller.rename(cat)
        #expect(controller.tag(of: cat).isEditing && !controller.isOpen)
        controller.finishNaming()
        // The row under the open shelf stays.
        controller.open()
        time.advance(by: 100)
        #expect(seats == ["手元", "会社案内", "+", "箱"])
    }

    @Test(arguments: [false, true])
    func theOutlineAndBoxShareOneColumnWithoutNameTags(onLeft: Bool) throws {
        let cat = try makeCat("会社案内")
        let area = controller.useRoomyScreen()
        controller.unfold(near: CGPoint(x: onLeft ? area.maxX - 20 : area.midX, y: area.midY))
        let outline = row.newcomer.frame, box = row.box.frame
        #expect(outline.midX == box.midX && outline.minY >= box.maxY)
        #expect(outline.maxY <= CatRowView.below + PocketView.shelfLine && box.minY >= 0)
        #expect((box.midX < controller.small(of: hand).frame.midX) == onLeft)
        #expect(Set(row.subviews.compactMap { $0 as? NameTag }) == [controller.tag(of: hand), controller.tag(of: cat)])
        #expect(row.box.accessibilityLabel() == "箱、空")
        #expect(row.view(at: try middle(of: row.newcomer)) === row.newcomer)
        #expect(row.view(at: try middle(of: row.box)) === row.box)
    }

    @Test func everythingInTheRowTakesAClickWithoutTakingTheKeyboard() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        try click(controller.small(of: hand).face, at: controller.small(of: hand).face.center)
        #expect(controller.current === hand && controller.isOpen)
        try click(controller.tag(of: cat))
        #expect(controller.current === cat && !controller.tag(of: cat).isEditing)
        try click(row.box)
        #expect(content.cover != nil)
        try click(row.box)
        #expect(content.cover == nil && NSApp.keyWindow == nil)
        try click(controller.tag(of: cat))
        #expect(controller.tag(of: cat).isEditing && controller.rowPanel?.isKeyWindow == true)
        try click(row.newcomer)
        #expect(!controller.tag(of: cat).isEditing && controller.cats.count == 3 && controller.current === controller.cats[2])
        #expect(controller.tag(of: controller.current).isEditing)
        controller.finishNaming()
        #expect(NSApp.keyWindow == nil)
    }

    /// The cats behind the one in use come out for whatever is picked up, wherever that is.
    @Test func aFilePickedUpBringsTheOthersOut() async throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        let drag = try content.drag(pocket.papers)
        #expect(!controller.row.isStacked && seats == ["会社案内", "手元"] && controller.watch != nil)
        drag.end([])
        controller.stackCompany()

        // A drag from another app, while the monitor for shakes is off.
        clipboard.board.clearContents()
        clipboard.board.setString("追加", forType: .string)
        #expect(pocket.draggingEntered(TestDrag(clipboard.board, at: pocket.face.center)) == .copy)
        await drainMainQueue()
        #expect(!controller.row.isStacked)
        controller.stackCompany()

        // The open shelf has them side by side already, and a hidden one stays hidden.
        controller.open()
        _ = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        #expect(controller.isOpen && seats == ["手元", "会社案内", "+", "箱"])
        controller.hide()
        controller.spreadCompany()
        #expect(!controller.isVisible && controller.watch == nil && controller.current === cat)
    }

    @Test func theSmallHandReportsTheSameKeepSettingAsTheBigOne() throws {
        let cat = try makeCat("作業")
        hand.shelf.append([try original("note.txt")])
        controller.use(hand)
        controller.unfold(near: point)
        for keeps in [true, false] {
            content.footer.keepButton.performClick(nil)
            try #require(pocket.keepsItems == keeps)
            controller.use(cat)
            #expect(controller.small(of: hand).keepsItems == keeps)
            #expect(controller.small(of: hand).papers.toolTip?.contains("渡した項目は残ります") == keeps)
            controller.use(hand)
        }
    }

    @Test func theFirstWindowShowsAnExistingSelectionResultAndUndo() async throws {
        let a = try clipboard.dropText("表示する本文", into: hand.shelf, using: hand.reader)
        let b = try clipboard.dropText("取り消し", into: hand.shelf, using: hand.reader)
        hand.remove([b.id])
        hand.workbench.select([a.id])
        hand.workbench.make(.text)
        await hand.workbench.task?.value
        hand.workbench.makeHTML(filename: .index)
        try #require(controller.viewController == nil)
        controller.unfold(near: point)
        #expect(content.selectedIDs == [a.id] && content.htmlOrigin != nil)
        #expect(content.footer.undoButton.toolTip == "外した1件を元に戻す")
        controller.fold()
        #expect(!pocket.undoButton.isHidden)
        pocket.undoButton.performClick(nil)
        #expect(hand.shelf.items.map(\.id) == [a.id, b.id])
        #expect(content.htmlOrigin != nil && hand.undoCount == 0)
    }

    /// The menu bar shows and empties what is at hand, whichever cat is in use.
    @Test func whatIsAtHandCanBeEmptiedBesideAWorkspace() throws {
        let cat = try makeCat("会社案内")
        hand.shelf.append([try original("a.txt")])
        controller.unfold(near: point)
        hand.clear()
        #expect(hand.shelf.items.isEmpty && hand.undoCount == 1 && cat.shelf.items.count == 1)
        #expect(controller.isOpen && controller.current === cat && controller.current.undoCount == 0)
        hand.undoRemoval()
        #expect(hand.shelf.items.count == 1)
    }
}
