import AppKit
import Testing
@testable import Shelf

/// Showing and hiding the shelf.
@MainActor
final class ShelfVisibilityTests: ShelfControllerFixture {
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
        controller.motion.reducesMotion = { false }
        var visibility: [Bool] = []
        controller.onChange = { [unowned controller] in visibility.append(controller.isVisible) }
        controller.show(near: point)
        let pocket = try #require(controller.viewController?.pocket)
        let cat = try #require(pocket.window)
        let frame = cat.frame
        controller.hide()
        #expect(!controller.contains(beside(point)))
        #expect(cat.isVisible)

        controller.toggle(near: point)
        #expect(controller.contains(beside(point)))
        try await waitUntil { !controller.motion.isRunning }
        #expect(cat.isVisible && !cat.ignoresMouseEvents)
        #expect(cat.frame == frame)
        #expect(pocket.layer?.affineTransform().isIdentity == true)
        #expect(pocket.layer?.opacity == 1)

        controller.hide()
        try await waitUntil { !controller.motion.isRunning }
        #expect(!cat.isVisible)
        #expect(visibility == [true, false, true, false])
    }

    @Test func hidingKeepsTheItems() throws {
        _ = try putText("keep me")
        #expect(controller.isVisible)
        controller.hide()
        #expect(shelf.items.map(\.name) == ["keep me.txt"])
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

    @Test func settingsApplyBeforeFirstShowAndUpdateTheSelectionWithoutClosingAPreview() async throws {
        controller.toolSettings.htmlFilename = .page
        let item = try putText("note")
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(item.id, false)
        #expect(view.toolSettings.htmlFilename == .page)
        try await view.showText()
        let preview = try #require(view.textPreview)
        controller.toolSettings.htmlFilename = .preview
        #expect(view.textPreview === preview)
        try view.press("HTML ファイルにする")
        #expect(view.selectedIDs == [item.id])
        #expect(view.resultOrigin(named: "preview.html") != nil)
    }
}
