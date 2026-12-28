import AppKit
import Testing
@testable import Shelf

@MainActor
final class VisibleShelfTests: ShelfAppearanceFixture {
    /// In a window that the user does not see. The pointer is given by `controller.pointer`.
    private func show() {
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        controller.view.layoutSubtreeIfNeeded()
    }

    private var pointed: [NSView] {
        controller.view.descendants.filter { ($0 as? any PointedView)?.isPointed == true }
    }

    @Test func onlyTheControlUnderThePointerLooksPointedAt() throws {
        try fill()
        try select(1)
        show()
        var target = NSPoint.zero
        controller.pointer = { [unowned window] in window.convertPoint(toScreen: target) }
        func point(at view: NSView) { target = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }

        let zip = try #require(controller.button("ZIP にまとめる") as? ShelfButton)
        point(at: zip)
        controller.viewDidAppear()
        #expect(pointed == [zip])

        // The tools are replaced under a pointer that does not move.
        controller.toolSettings.move(.zip, to: 0, for: .multiple)
        controller.view.layoutSubtreeIfNeeded()
        point(at: try #require(controller.button("ZIP にまとめる")))
        runMainLoopOnce()
        #expect(!zip.isPointed)
        #expect(pointed == [try #require(controller.button("ZIP にまとめる"))])
        try controller.press("選択解除")
        runMainLoopOnce()
        #expect(pointed.allSatisfy { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel() != "ZIP にまとめる" })

        point(at: controller.footer.selectAllButton)
        controller.viewDidAppear()
        #expect(pointed == [controller.footer.selectAllButton])
        shelf.remove(shelf.items.map(\.id))
        controller.viewWillDisappear()
        #expect(pointed.isEmpty)
    }

    private final class RedrawSpy: NSView {
        var count = 0
        override var needsDisplay: Bool { didSet { count += 1 } }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func displayOptionsTakeEffectWhileTheShelfIsShown(look: NSAppearance.Name) throws {
        defer { DisplayOption.simulate(nil) }
        DisplayOption.simulate([])
        try fill()
        window.appearance = NSAppearance(named: look)
        show()
        let drop = try #require(controller.view.subviews.compactMap { $0 as? ShelfDropView }.first)
        let paste = try #require(controller.button("ペースト"))
        func opacity() throws -> CGFloat {
            let bitmap = try bitmap(drop)
            return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)).alphaComponent
        }
        #expect(try opacity() < 1)
        let plate = try pixels(paste)
        let spy = RedrawSpy()
        drop.addSubview(spy)
        spy.count = 0

        DisplayOption.simulate([.transparency])
        #expect(spy.count > 0)
        #expect(try opacity() == 1)
        DisplayOption.simulate([.contrast])
        #expect(try opacity() == 1)
        #expect(try pixels(paste) != plate)
        DisplayOption.simulate([])
        #expect(try opacity() < 1)
        #expect(try pixels(paste) == plate)
    }

    @Test func quickLookFromAnOldMenuFollowsRenamesAndRejectsAReplacement() throws {
        let file = try addFile("before.txt")
        window.orderFrontRegardless()
        let menu = try #require(try controller.card(named: "before.txt").onMenu?())
        let preview = try #require(menu.item(withTitle: "クイックルック"))
        let moved = files.storage.root.appendingPathComponent("after.txt")
        try FileManager.default.moveItem(at: file.url, to: moved)
        _ = try files.makeFile("before.txt", contents: "OTHER")
        menu.performActionForItem(at: menu.index(of: preview))
        let panel = try #require(controller.quickLookPanel)
        #expect(panel.item.url == moved)
        panel.performClose(nil)
        #expect(controller.quickLookPanel == nil)
        try FileManager.default.removeItem(at: moved)
        _ = try files.makeFile("after.txt", contents: "OTHER")
        menu.performActionForItem(at: menu.index(of: preview))
        #expect(controller.quickLookPanel == nil)
        #expect(controller.selectedIDs.isEmpty && opened.isEmpty)
        #expect(clipboard.metadataReads == 0)
    }

    enum Previous { case none, success, failure }

    @Test(arguments: [Previous.none, .success, .failure])
    func aPreviewThatCannotBeShownSaysWhatToDo(previous: Previous) throws {
        try fill()
        switch previous {
        case .none: break
        case .success:
            succeed()
            #expect(feedback == [Self.restored])
        case .failure:
            try refusePaste()
            #expect(feedback == [Self.refused])
        }
        show()
        controller.makeQuickLook = { _, _ in nil }
        try controller.cell(1).onQuickLook?(shelf.items[1].id)
        let reason = "プレビューを表示できませんでした。もう一度試すか、Finder に表示して確かめてください"
        #expect(feedback.isEmpty)
        #expect(messages.contains(reason))
        try select(1)
        #expect(!messages.contains(reason))
    }
}
