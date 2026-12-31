import Foundation
import UniformTypeIdentifiers

/// One of the three forms that the selection can be handed out in (F39). They are always there, in this order.
enum ShelfForm: String, CaseIterable, Sendable {
    case text, pdf, zip

    var title: String {
        switch self {
        case .pdf: "PDF にする"
        case .zip: "ZIP にまとめる"
        case .text: "テキストにする"
        }
    }

    var failure: String {
        switch self {
        case .pdf: "PDF を作成できませんでした"
        case .zip: "ZIP を作成できませんでした"
        case .text: "文字を読み取れませんでした"
        }
    }
}

/// What an item is to a form, told from its kind and its name alone. Its contents are read once a form is chosen (P3).
enum FormMaterial: Equatable, Sendable {
    /// Text that the app saved, or a file of plain text.
    case text
    /// The PDF shows the rendered document. Text and Markdown keep the source.
    case html
    /// A Web link that the app saved.
    case link
    case image(isPhoto: Bool)
    case pdf
    /// Nothing that a page or text can be made of. A ZIP still takes the file as it is.
    case other

    /// What a picture is called.
    var noun: String {
        if case .image(isPhoto: false) = self { "画像" } else { "写真" }
    }
}

extension ShelfItem {
    var material: FormMaterial {
        switch self {
        case .generated(_, .text): return .text
        case .generated(_, .webURL): return .link
        case .generated(_, .pdf): return .pdf
        case .file, .generated(_, .promise), .generated(_, .image):
            guard !url.hasDirectoryPath, identity?.isDirectory == false,
                  let type = UTType(filenameExtension: url.pathExtension) else { return .other }
            if type.conforms(to: .pdf) { return .pdf }
            if WebPreviewFile.htmlMIMEType(for: type) != nil { return .html }
            // The drawing of an SVG is not its source, and nothing here draws it.
            if type.conforms(to: .svg) { return .other }
            if type.conforms(to: .image) {
                let photos: [UTType] = [.jpeg, .heic, .heif, .rawImage]
                return .image(isPhoto: photos.contains(where: type.conforms))
            }
            // Formatted text would come out as its markup.
            if type.conforms(to: .text), !type.conforms(to: .rtf), !type.conforms(to: .rtfd) { return .text }
            return .other
        }
    }

    /// Whether a page or text can be made of it.
    var canBeRead: Bool { isAvailable && material != .other }
}

/// What a form says about the selection before it is pressed, and whether it can be.
struct FormOffer: Equatable {
    let detail: String
    let isUsable: Bool
}

extension ShelfForm {
    /// Nothing is read for this, so it only tells what the kinds and names of the items promise.
    func offer(for items: [ShelfItem]) -> FormOffer {
        guard let first = items.first else {
            let detail = switch self {
            case .pdf: "1つの書類に"
            case .zip: "元のファイルのまま"
            case .text: "中の文字だけを"
            }
            return FormOffer(detail: detail, isUsable: false)
        }
        let count = items.count
        if self == .zip {
            // The ZIP takes all or nothing, and names what keeps it from being made.
            let problems = items.count { !$0.isAvailable || $0.identity?.isDirectory != false }
            if problems > 0 { return FormOffer(detail: "\(problems)件の問題を確認", isUsable: true) }
            return FormOffer(detail: count == 1 ? "元のファイルのまま" : "\(count)件を元のまま1つに", isUsable: true)
        }
        let usable = items.count(where: \.canBeRead)
        guard usable > 0 else {
            let detail = if count > 1 { "対象の項目がありません" } else { first.problem?.title ?? "対象外の種類です" }
            return FormOffer(detail: detail, isUsable: false)
        }
        guard usable == count else {
            return FormOffer(detail: "\(usable)件が対象・\(count - usable)件を除外", isUsable: true)
        }
        guard count == 1 else {
            return FormOffer(detail: self == .pdf ? "\(count)件を1つの書類に" : "\(count)件の文字を1つに", isUsable: true)
        }
        let material = first.material
        let detail = switch (self, material) {
        case (.pdf, .text): "読みやすい書類に"
        case (.pdf, .html): "ページの見た目を保存"
        case (.pdf, .link): "リンク付きの書類に"
        case (.pdf, .image): "\(material.noun)を1ページに"
        case (.pdf, _): "ページをそのまま"
        case (_, .text): "本文をコピー"
        case (_, .html): "HTML コードをコピー"
        case (_, .link): "URL をコピー"
        case (_, .image): "\(material.noun)の文字を読み取る"
        case (_, _): "ページの本文を取り出す"
        }
        return FormOffer(detail: detail, isUsable: true)
    }
}

enum FormOmission: Error, Equatable, Sendable {
    case unsupported, tooLarge, invalidText, invalidLink
    /// Nothing can be read in the picture or on the scanned pages.
    case noText
    /// A PDF that asks for a password or does not allow copying.
    case locked
    /// A picture or a PDF that cannot be opened as one.
    case damaged
    case problem(ItemProblem)

    var message: String {
        switch self {
        case .unsupported: "対象外の種類"
        case .tooLarge: "サイズ上限超過"
        case .invalidText: "不正なテキスト"
        case .invalidLink: "不正なURL"
        case .noText: "文字が見つかりません"
        case .locked: "保護された PDF"
        case .damaged: "開けないファイル"
        case .problem(let problem): problem.title
        }
    }
}
