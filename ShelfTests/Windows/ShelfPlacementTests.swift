import AppKit
import Testing
@testable import Shelf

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

/// Where the shelf and its preview go on the screens (F4).
@MainActor
final class ShelfPlacementTests: ShelfControllerFixture {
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

    private nonisolated static let screen = CGRect(x: 0, y: 0, width: 1800, height: 1144)
    /// A second display to the left of the main one, below the menu bar.
    private nonisolated static let secondary = CGRect(x: -1440, y: 0, width: 1440, height: 875)

    @Test(arguments: [
        // To the right when it fits, else to the left.
        (CGPoint(x: 900, y: 500), screen, CGPoint(x: 932, y: 400)), (CGPoint(x: 1700, y: 500), screen, CGPoint(x: 1408, y: 400)),
        // In the corners it stays inside and beside the pointer.
        (CGPoint(x: 5, y: 5), screen, CGPoint(x: 37, y: 0)), (CGPoint(x: 1795, y: 1140), screen, CGPoint(x: 1503, y: 944)),
        (CGPoint(x: 5, y: 1140), screen, CGPoint(x: 37, y: 944)), (CGPoint(x: 1795, y: 5), screen, CGPoint(x: 1503, y: 0)),
        (CGPoint(x: -1430, y: 870), secondary, CGPoint(x: -1398, y: 675)),
    ])
    func aFrameGoesBesideThePointer(cursor: CGPoint, screen: CGRect, expected: CGPoint) {
        let size = CGSize(width: 260, height: 200)
        #expect(ShelfController.frame(for: size, beside: cursor, gap: 32, in: screen) == CGRect(origin: expected, size: size))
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
                    let view = content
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
        let view = content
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
        let view = content
        let panel = try shelfPanel()
        for index in items.indices { try view.cell(index).onSelect?(items[index].id, true) }
        let selected = panel.frame.size
        func openMarkdown() throws {
            try view.press("Markdown にまとめる")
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
        controller.motion.reducesMotion = { false }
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
        try addFile("original.txt")
        controller.layout = ShelfLayout(columns: 2, cardSize: .tiny)
        controller.screens = { screens }
        controller.unfold(near: CGPoint(x: halves[0].minX, y: halves[0].midY))
        let view = content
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
