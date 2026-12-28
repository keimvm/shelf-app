import Foundation

/// The text of the selected items as it was read at one moment (F41).
///
/// Copying takes what is shown. If the original has no version, the bytes are checked again before copying.
struct TextProduct: Sendable {
    enum Format: Sendable { case plain, markdown }

    /// Where a piece of text comes from, which decides how Markdown presents it.
    enum Origin: Equatable, Sendable {
        /// Text that was put on the shelf as text.
        case note
        case link
        /// A text file. `language` is what its fence names.
        case file(language: String)
        /// Letters found in a picture.
        case image(isPhoto: Bool)
        case pdf
    }

    struct Piece: Sendable {
        let name: String
        let origin: Origin
        let text: String
    }

    /// How many items were selected, with those that were left out.
    let count: Int
    let pieces: [Piece]
    let omitted: [OmittedItem]
    let recheck: [ShelfItem.ID: Data]

    /// Says what was read, in the words of the form that was pressed.
    var title: String {
        guard count == 1, let piece = pieces.first else {
            return omitted.isEmpty ? "\(count)件を1つのテキストにしました" : "\(count)件中\(pieces.count)件をテキストにしました"
        }
        switch piece.origin {
        case .note, .file: return "本文を取り出しました"
        case .link: return "URL を取り出しました"
        case .image(let isPhoto):
            let lines = piece.text.split(whereSeparator: \.isNewline).count
            return "\(FormMaterial.image(isPhoto: isPhoto).noun)から\(lines)行を読み取りました"
        case .pdf: return "PDF の本文を取り出しました"
        }
    }

    /// A single piece is given as it is, to the byte.
    func body(_ format: Format) -> String {
        switch format {
        case .plain:
            guard pieces.count > 1 else { return pieces.first?.text ?? "" }
            return pieces.map { $0.text.trimmingCharacters(in: .newlines) }.joined(separator: "\n\n")
        case .markdown:
            return pieces.map(\.markdown).joined(separator: "\n\n")
        }
    }

    /// Text that was pasted or dropped as text, when it is all that is selected. It can become an HTML file (F18).
    var note: String? {
        guard count == 1, let piece = pieces.first, piece.origin == .note else { return nil }
        return piece.text
    }
}

extension TextProduct.Piece {
    /// Says where the text is from, and fences what a reader could mistake for Markdown.
    var markdown: String {
        switch origin {
        case .link: return "出典：<\(text)>"
        case .note: return "引用\n\n\(Self.fence(text, language: "text"))"
        case .file(let language): return "\(label)\n\n\(Self.fence(text, language: language))"
        case .image, .pdf: return "\(label)\n\n\(Self.fence(text, language: "text"))"
        }
    }

    private var label: String {
        let line = name.singleLineFilename
        let ticks = Self.delimiter(for: line, minimum: 1)
        return "ファイル名：\(ticks) \(line) \(ticks)"
    }

    static func fence(_ text: String, language: String) -> String {
        let ticks = delimiter(for: text, minimum: 3)
        let separator = switch text.last {
        case nil, "\n", "\r", "\r\n": ""
        default: "\n"
        }
        return "\(ticks)\(language)\n\(text)\(separator)\(ticks)"
    }

    /// Longer than any run of backticks in `text`, so that the text cannot end it.
    private static func delimiter(for text: String, minimum: Int) -> String {
        var length = minimum
        var run = 0
        for byte in text.utf8 {
            if byte == 0x60 {
                run += 1
                length = max(length, run + 1)
            } else {
                run = 0
            }
        }
        return String(repeating: "`", count: length)
    }
}

/// Finds the letters in pictures and PDFs. Tests put their own in its place.
struct TextReader: Sendable {
    /// The lines of text in a picture, from the top. Throws a `FormOmission` for a picture that cannot be used.
    var linesInImage: @Sendable (Data) throws -> [String]
    /// The text of all pages of a PDF. Throws a `FormOmission` for a PDF that cannot be used.
    var textInPDF: @Sendable (Data) throws -> String
    var cancel: @Sendable () -> Void = {}
}

extension TextProduct {
    /// Reads the items in the order they were picked. Those without text are left out and named.
    ///
    /// Looking for letters takes seconds, so it runs off the main thread.
    static func make(_ items: [ShelfItem], reader: TextReader = .system) throws -> TextProduct {
        let product = try read(items, reader: reader)
        guard !product.pieces.isEmpty else { throw FormFailure(.text, nothingOf: product.omitted) }
        return product
    }

    static func read(_ items: [ShelfItem], reader: TextReader = .system) throws -> TextProduct {
        var budget = FormBudget(recheck: [:])
        if items.count == 1, case .generated(_, .text) = items.first { budget.singleNote = true }
        var pieces: [Piece] = []
        var omitted: [OmittedItem] = []
        for item in items {
            try Task.checkCancellation()
            do {
                pieces.append(try item.piece(within: &budget, reader: reader))
            } catch {
                omitted.append(OmittedItem(id: item.id, name: item.name.singleLineFilename, reason: error))
            }
        }
        try Task.checkCancellation()
        return TextProduct(count: items.count, pieces: pieces, omitted: omitted, recheck: budget.recheck ?? [:])
    }
}

private extension ShelfItem {
    func piece(within budget: inout FormBudget, reader: TextReader) throws(FormOmission) -> TextProduct.Piece {
        let origin: TextProduct.Origin
        let text: String
        switch try source(within: &budget).get() {
        case .text(let read):
            if case .generated(_, .text) = self { origin = .note } else { origin = .file(language: language) }
            text = read
        case .link(let link):
            (origin, text) = (.link, link)
        case .image(let data):
            guard case .image(let isPhoto) = material else { throw .unsupported }
            origin = .image(isPhoto: isPhoto)
            text = try Self.found(within: &budget) { try reader.linesInImage(data).joined(separator: "\n") }
        case .pdf(let data):
            origin = .pdf
            text = try Self.found(within: &budget) { try reader.textInPDF(data) }
        }
        guard text.contains(where: { !$0.isWhitespace }) else { throw .noText }
        return TextProduct.Piece(name: name, origin: origin, text: text)
    }

    /// What was found in a picture or a PDF counts as text too, so that what is shown stays small enough to check.
    static func found(within budget: inout FormBudget, _ read: () throws -> String) throws(FormOmission) -> String {
        let text: String
        do {
            text = printable(try read())
        } catch let reason as FormOmission {
            throw reason
        } catch {
            throw .damaged
        }
        guard text.utf8.count <= min(FormBudget.textLimit, budget.text) else { throw .tooLarge }
        budget.text -= text.utf8.count
        return text
    }

    /// A PDF can give page breaks and other control characters, which no fence can show.
    static func printable(_ text: String) -> String {
        let control = CharacterSet(charactersIn: "\u{0}"..."\u{1F}").subtracting(CharacterSet(charactersIn: "\t\n\r"))
        guard text.rangeOfCharacter(from: control) != nil else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.lazy.map { control.contains($0) ? "\n" : $0 }))
    }

    /// What a fence around the file's text names, so that the reader can colour it.
    var language: String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "htm": return "html"
        case "md": return "markdown"
        case "", "txt", "text": return "text"
        default: return ext.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) } ? ext : "text"
        }
    }
}
