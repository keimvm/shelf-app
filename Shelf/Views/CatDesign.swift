import AppKit

/// The shelf and menu bar can each use either design. Each cat keeps its own coat.
enum CatDesign: String, CaseIterable {
    case classic, round

    var title: String {
        switch self {
        case .classic: "きりり"
        case .round: "もっちり"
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
