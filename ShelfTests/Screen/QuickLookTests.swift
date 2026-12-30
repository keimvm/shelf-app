import AppKit
import Carbon.HIToolbox
import QuickLookUI
import Testing
@testable import Shelf

/// The preview beside the open shelf.
@MainActor
final class QuickLookTests: ShelfControllerFixture {
    @Test func fileClickEnablesSpaceAndEscapeUntilTheShelfLosesFocus() throws {
        let link = ShelfItem.generated(try files.storage.write(Data(), named: "link.webloc"), .webURL)
        shelf.append([link])
        controller.unfold(near: point)
        let file = try addFile("file.txt")
        let view = content
        let panel = try #require(view.view.window)
        #expect(!panel.isKeyWindow)
        try view.cell(0).onSelect?(link.id, true)
        try view.cell(1).onSelect?(file.id, true)
        #expect(!panel.isKeyWindow)
        try view.cell(0).onSelect?(link.id, false)
        try #require(panel.isKeyWindow && view.selectedIDs == [file.id])
        try press(kVK_Space, .shift)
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
        try view.cell(0).onSelect?(link.id, true)
        try press(kVK_Space)
        #expect(view.quickLookPanel == nil)
        try view.cell(0).onSelect?(link.id, true)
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

    @Test func quickLookSwitchesFilesWithoutChangingSelectionAndClosesWithItsItemOrShelf() throws {
        let original = FileReference(url: try files.makeFile("original.txt"))
        let received = try files.storage.write(Data("received".utf8), named: "received.txt")
        let text = try files.storage.write(Data("text".utf8), named: "text.txt")
        shelf.append([.file(original), .generated(received, .promise), .generated(text, .text)])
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
        #expect(panel.level == .floating && !panel.hidesOnDeactivate)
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
        let noted = try view.cell(2)
        noted.isHovered = true
        try #require(noted.view.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "クイックルック" }).performClick(nil)
        #expect(view.quickLookPanel === panel && preview.previewItem?.previewItemURL == text.url)
        #expect(panel.openButton.isHidden && view.selectedIDs == [original.id])
        menu.performActionForItem(at: menu.index(of: action))
        try #require(preview.previewItem?.previewItemURL == received.url)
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
        #expect(shelf.items == [.file(original), .generated(text, .text)])
    }
}
