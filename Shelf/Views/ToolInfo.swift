import AppKit

extension ShelfForm {
    var info: (symbol: String, color: NSColor, summary: String) {
        switch self {
        case .pdf: ("doc.richtext", .systemRed, "画像、文章、HTML、リンク、PDF を選んだ順に 1 つの書類にします。")
        case .zip: ("doc.zipper", .systemOrange, "元のファイルをそのまままとめます。合計 \(ZIPArchive.sizeLimitDescription) までです。")
        case .text: ("text.alignleft", .systemTeal, "画像や PDF の文字、本文、URL を確認してコピーできます。")
        }
    }

    @MainActor
    func badge(size: CGFloat = 34) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.fillColor = info.color
        box.cornerRadius = size * 0.27
        box.contentViewMargins = .zero
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: size * 0.49, weight: .medium)
        icon.contentTintColor = .white
        box.contentView = icon
        box.widthAnchor.constraint(equalToConstant: size).isActive = true
        box.heightAnchor.constraint(equalToConstant: size).isActive = true
        return box
    }
}
