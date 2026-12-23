import AppKit

extension ShelfTool {
    var info: (symbol: String, color: NSColor, summary: String, explanation: String) {
        switch self {
        case .text:
            ("text.alignleft", .systemTeal, "テキストを確認してコピーします。",
             "ペーストしたテキストやドラッグした選択範囲を、改行を保ってコピーできます。Finder から置いた TXT ファイルは対象外です。")
        case .html:
            ("chevron.left.forwardslash.chevron.right", .systemOrange, "テキストを HTML として取り出せます。",
             "選んだテキストをそのまま HTML ファイルにします。タグは追加しません。同じ結果を繰り返しドラッグできます。")
        case .markdown:
            ("arrow.down.doc", .systemIndigo, "引用や出典を選択順にまとめます。",
             "2件以上選ぶと、テキストを引用、Web リンクを出典、HTML ファイルをコードとしてまとめます。コピーの前に除外した項目を確認できます。")
        case .zip:
            ("doc.zipper", .systemPurple, "選んだ項目を1つの ZIP にします。",
             "2件以上、合計 \(ZIPArchive.sizeLimitDescription)までのファイルを選択順にまとめます。同名のファイルには連番を付けます。フォルダやシンボリックリンクが含まれると作成できません。")
        case .copyLink:
            ("link", .systemBlue, "リンク先の URL をコピーします。",
             "Web リンクの URL だけをコピーします。リンク先のページは開きません。文字列として届いた URL はテキストとして扱います。")
        case .copyName:
            ("doc.on.doc", .systemGray, "ファイルの名前だけをコピーします。",
             "Finder などから置いたファイルの名前をコピーします。フォルダの場所は含めません。ファイルの中身は読みません。")
        }
    }

    func setting(in settings: ToolSettings) -> String? {
        switch self {
        case .html: settings.htmlFilename.rawValue
        case .copyName: settings.includesExtension ? "拡張子あり" : "拡張子なし"
        default: nil
        }
    }

    @MainActor
    func badge(size: CGFloat = 34, color: NSColor? = nil) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.fillColor = color ?? info.color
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
