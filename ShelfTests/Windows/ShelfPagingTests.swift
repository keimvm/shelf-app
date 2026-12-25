import AppKit
import Testing
@testable import Shelf

/// Many cards on the open shelf: which can be seen, and whether the controls stay in reach.
@MainActor
final class ShelfPagingTests: ShelfControllerFixture {
    @Test func previewKeepsTheGridAndControlsOnScreenAcrossHideAndShow() throws {
        let item = try putText("first\nsecond")
        let view = content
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
        let view = content
        let items = try (0...view.shelfLayout.columns).map { index in
            try putText("資料 \(index)")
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
            let button = try #require(view.button(name))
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
        #expect(shelf.items == items)
    }

    @Test(arguments: [false, true])
    func resizingAtTheEndKeepsTheLastCardAndItsControlsOnScreen(original: Bool) throws {
        let items = try (0..<7).map { index in
            let name = "調べもの\(index).webloc"
            if original { return ShelfItem.file(FileReference(url: try files.makeFile(name))) }
            return ShelfItem.generated(try files.storage.write(Data(), named: name), .webURL)
        }
        shelf.append(items)
        controller.unfold(near: point)
        let view = content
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
            #expect(view.view.texts.contains("6〜7 / 7"))
            let caption = try #require(cell.textField?.stringValue)
            #expect(caption.replacingOccurrences(of: "\n", with: "") == "調べもの6.webloc")
            #expect(caption.hasSuffix("6.webloc"))
        }
        controller.layout = ShelfLayout(columns: 6, cardSize: .tiny)
        #expect(shelf.items == items)
        #expect(view.selectedIDs == [items[6].id])
        for index in 1...6 {
            let card = try view.cell(index).view
            #expect(card.visibleRect.contains(card.bounds))
        }
    }

    @Test func reorderingAcrossScrollAndRemovalKeepsShelfOrder() throws {
        let items = try (1...15).map { try putText("テキスト \($0)") }
        let view = content
        let grid = try #require(view.view.descendants(of: NSCollectionView.self).first)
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
        let last = try #require(view.view.descendants(of: NSButton.self).first { $0.title == "↑" && $0.tag == 14 })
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
        #expect(shelf.items == items)
        #expect(try view.cell(14).selectionNumber == 14)
        let moved = try #require(view.view.descendants(of: NSTextField.self).first { $0.stringValue == "14. テキスト 15.txt" })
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
}
