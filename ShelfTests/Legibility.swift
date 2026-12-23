import AppKit
#if canImport(Shelf)
@testable import Shelf
#endif

/// The contrast of the texts of the shelf over the worst background for each. It is computed, as a view that is not on
/// the screen shows no glass. Whatever color the glass gives, the tint and then a plate or the backing are drawn over it.
@MainActor
struct Legibility {
    typealias RGB = [Double]

    private let appearance: NSAppearance
    private(set) var worstCases: [(text: String, contrast: Double)] = []
    private static let steps = stride(from: 0.0, through: 1, by: 0.25)
    private static let anything: [RGB] = steps.flatMap { red in steps.flatMap { green in steps.map { [red, green, $0] } } }

    init(_ appearance: NSAppearance) {
        self.appearance = appearance
        let text = ("文字", NSColor.labelColor)
        let secondary = ("補足", NSColor.shelfSecondary)
        let alert = ("失敗", NSColor.shelfAlert)
        add("ボタンの板", [ShelfFace().fills], [text, secondary])
        add("指したボタンの板", marked(ShelfFace(isPointed: true)), [text, secondary])
        add("押したボタンの板", marked(ShelfFace(isPressed: true)), [text, secondary])
        add("通知・操作欄の下地", [[.shelfBacking]], [text, secondary, alert, ("成功", .shelfSuccess)])
        add("押した選択解除・戻る", marked(ShelfFace(style: .quiet, isPressed: true)).map { [.shelfBacking] + $0 }, [text])
        add("主ボタン", [ShelfFace(style: .primary).fills], [("文字", .white)])
        add("押した主ボタン", [ShelfFace(style: .primary, isPressed: true).fills], [("文字", .white)])
        add("カードの × と目", [ShelfFace(style: .card).fills], [("記号", ShelfCardPreview.ink)])
        add("押したカードの × と目", marked(ShelfFace(style: .card, isPressed: true)), [("記号", ShelfCardPreview.ink)])
        add("カード", [[ShelfCardPreview.paper(dark: appearance.isDark)]], [text, secondary, alert])
    }

    /// A control is marked with the accent color, which the user can change.
    private func marked(_ face: ShelfFace) -> [[NSColor]] {
        let fills = face.fills
        let accents: [NSColor] = [.controlAccentColor, .systemBlue, .systemPurple, .systemPink, .systemRed, .systemOrange,
                                  .systemYellow, .systemGreen, .systemGray]
        return accents.map { fills.dropLast() + [$0.withAlphaComponent(fills.last!.alphaComponent)] }
    }

    private mutating func add(_ name: String, _ surfaces: [[NSColor]], _ texts: [(String, NSColor)]) {
        for (text, color) in texts {
            let color = Self.resolved(color, in: appearance)
            let worst = ShelfDropView.tint(for: appearance).flatMap { tint in surfaces.map { [tint] + $0 } }.flatMap { surface in
                let layers = surface.map { Self.resolved($0, in: appearance) }
                return Self.anything.map { background in
                    let under = layers.reduce(background, Self.over)
                    return Self.contrast(Self.over(under, color), under)
                }
            }.min()!
            worstCases.append(("\(name)・\(text)", worst))
        }
    }

    /// Red, green, blue and alpha.
    static func resolved(_ color: NSColor, in appearance: NSAppearance) -> [Double] {
        var result: [Double] = []
        appearance.performAsCurrentDrawingAppearance {
            let color = color.usingColorSpace(.sRGB)!
            result = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent].map(Double.init)
        }
        return result
    }

    static func over(_ under: RGB, _ color: [Double]) -> RGB {
        zip(under, color).map { $0 * (1 - color[3]) + $1 * color[3] }
    }

    /// WCAG 2.2
    static func luminance(_ color: RGB) -> Double {
        let linear = color.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    static func contrast(_ first: RGB, _ second: RGB) -> Double {
        let both = [luminance(first), luminance(second)].sorted()
        return (both[1] + 0.05) / (both[0] + 0.05)
    }
}
