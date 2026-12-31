import AppKit

/// One series supplies both the shelf faces and the menu bar icons. Each cat keeps its own coat.
enum CatDesign: String, CaseIterable {
    case classic, wool, crayon, matte

    var title: String {
        switch self {
        case .classic: "きりりシリーズ"
        case .wool: "もこもこシリーズ"
        case .crayon: "らくがきシリーズ"
        case .matte: "さらりシリーズ"
        }
    }

    /// Hit testing follows the chosen silhouette at rest, even while the cat turns.
    @MainActor private static let heads: [CatDesign: NSBezierPath] = [
        .classic: CatShape().outline,
        .matte: MatteCat.outline(.still),
        .wool: .outline("""
            M72 23.3C64 23 54 23.2 47.5 24.4C43.5 20.5 40 15.5 36.5 12C33 8.6 26.5 8 23.5 10.5C20.8 13 20.6 19 19.6 25\
            C18.6 31 18 35 14.5 40C8.5 48.5 4.3 62 4.2 78C4.2 92 11 101.5 22 107C27 109.5 29 113 36 113.4\
            C42 113.8 47 113.4 50 113C57 113.3 65 113.4 72 113.4C79 113.4 87 113.3 94 113C97 113.4 102 113.8 108 113.4\
            C115 113 117 109.5 122 107C133 101.5 139.8 92 139.8 78C139.7 62 135.5 48.5 129.5 40C126 35 125.4 31 124.4 25\
            C123.4 19 123.2 13 120.5 10.5C117.5 8 111 8.6 107.5 12C104 15.5 100.5 20.5 96.5 24.4C90 23.2 80 23 72 23.3Z
            """),
        .crayon: .outline("""
            M4.7 84.5L4.3 74.4L6.4 61.7L10.5 49.9L15.9 38.1L21.3 14.4L23.9 10.4L28.6 7.2L31.9 6.7L35.1 7.4L39.5 10.4\
            L43.9 15.4L49.2 25.8L57.5 24.4L69.5 23.3L94.9 24.8L100.3 16.5L107.2 10.5L112.7 7.7L117.9 7.2L120.7 7.8\
            L123.4 9.4L125.2 11.8L126 14.4L128.1 33.4L129.1 37.3L134.1 46.2L138.1 56.2L139.7 65.9L139.3 78.9L137.8 92.4\
            L136 98L133.8 101.3L130.9 104L124.4 107.7L114.4 110.2L93.7 112.9L60.4 112.7L41.2 110.9L27.2 111.2L23.5 110.8\
            L17.8 108.8L14.3 106.4L10.1 101.9L6.5 94.8Z
            """),
    ]
    @MainActor var head: NSBezierPath { Self.heads[self]! }

    /// The two smooth finishes draw directly with Core Graphics.
    @MainActor var figure: (any CatFigure)? {
        switch self {
        case .classic, .matte: nil
        case .wool: WoolCat.shared
        case .crayon: CrayonCat.shared
        }
    }

    /// Makes what the first picture needs, away from the main thread.
    func prepare() {
        guard self == .wool || self == .crayon else { return }
        Task.detached(priority: .userInitiated) {
            CatStudio.prepare()
            if self == .wool { _ = WoolShaders.shared } else { _ = CrayonShaders.shared }
        }
    }

    /// How long the cat is busy with a paper after it has landed, in seconds. The others only rock (`CatLanding`).
    var settling: Double {
        switch self {
        case .classic, .matte: 0
        case .wool: WoolCat.settling
        case .crayon: CrayonCat.settling
        }
    }

    /// How far the newest paper is pushed up again, some time after it has landed.
    @MainActor func lift(after landed: Double) -> CGFloat { self == .wool ? WoolCat.lift(after: landed) : 0 }

    /// The lines of a drawing change as long as something is held over it.
    var isRedrawn: Bool { self == .crayon }
}
