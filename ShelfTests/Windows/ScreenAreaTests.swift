import AppKit
import Testing
@testable import Shelf

@MainActor
struct ScreenAreaTests {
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
}
