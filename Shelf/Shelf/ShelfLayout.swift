import CoreGraphics

/// The saved layout is a maximum. Fitting it beside the pointer never changes the saved choice.
struct ShelfLayout: Equatable {
    enum CardSize: String, CaseIterable {
        case tiny, small, standard, large

        var label: String {
            switch self {
            case .tiny: "極小"
            case .small: "小"
            case .standard: "標準"
            case .large: "大"
            }
        }

        var size: CGSize {
            switch self {
            case .tiny: CGSize(width: 108, height: 134)
            case .small: CGSize(width: 148, height: 168)
            case .standard: CGSize(width: 188, height: 202)
            case .large: CGSize(width: 228, height: 236)
            }
        }
    }

    static let columnRange = 2...6
    static let inset: CGFloat = 16
    static let spacing: CGFloat = 4
    static let defaultSize = ShelfLayout().size

    var columns = 4
    var cardSize = CardSize.standard

    var step: CGFloat { cardSize.size.width + Self.spacing }
    var size: CGSize {
        CGSize(width: Self.inset * 2 + CGFloat(columns) * step - Self.spacing,
               height: cardSize.size.height + 74)
    }

    // Four small cards can leave less room for tools than three large ones.
    var wideTools: Bool { size.width >= Self.defaultSize.width }
    var compactTools: Bool { size.width < 520 }
    var toolWidth: CGFloat { size.width - (wideTools ? 340 : 36) }
    var narrowTools: Bool { toolWidth < 280 }

    func fitting(width: CGFloat) -> ShelfLayout {
        var result = self
        while result.columns > Self.columnRange.lowerBound && result.size.width > width {
            result.columns -= 1
        }
        if result.size.width > width {
            result.cardSize = CardSize.allCases.last { size in
                ShelfLayout(columns: result.columns, cardSize: size).size.width <= width
            } ?? .tiny
        }
        return result
    }
}
