import AppKit

/// One series supplies both the shelf faces and the menu bar icons. Each cat keeps its own coat.
enum CatDesign: String, CaseIterable {
    case classic, round

    var title: String {
        switch self {
        case .classic: "きりりシリーズ"
        case .round: "もっちりシリーズ"
        }
    }

    /// Hit testing follows the chosen silhouette at rest, even while the cat turns.
    @MainActor private static let classicHead = CatShape(design: .classic).outline
    @MainActor private static let roundHead = CatShape(design: .round).outline

    @MainActor var head: NSBezierPath {
        switch self {
        case .classic: Self.classicHead
        case .round: Self.roundHead
        }
    }
}
