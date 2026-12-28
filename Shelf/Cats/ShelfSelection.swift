/// The selected items in the order they were picked, and what was made from them.
///
/// A result belongs to one selection. Changing the items or their order starts over with an idle `body`.
struct ShelfSelection {
    enum Body {
        case idle
        /// A form is being made. It can be given up.
        case making(ShelfForm)
        case pdf(PDFProduct)
        case zip(ZIPArchive, showsContents: Bool = false)
        case text(TextProduct, format: TextProduct.Format = .plain)
        /// Made from the text that `text` showed (F18).
        case html(FileResult)
        case failed(String, item: String? = nil, omitted: [OmittedItem] = [])

        /// The file that can be dragged out now.
        var result: FileResult? {
            switch self {
            case .pdf(let product): product.file
            case .zip(let archive, _): .zip(archive)
            case .html(let html): html
            case .idle, .making, .text, .failed: nil
            }
        }

        /// Whether Esc and the buttons that give up have something to go back from.
        var canGoBack: Bool {
            switch self {
            case .idle, .failed: false
            case .making, .pdf, .zip, .text, .html: true
            }
        }
    }

    let ids: [ShelfItem.ID]
    let items: [ShelfItem]
    var availableCount: Int { items.count(where: \.isAvailable) }
    var body: Body = .idle

    /// Leaves out IDs that are no longer in `source`; nil if none is left.
    init?(_ ids: [ShelfItem.ID], in source: [ShelfItem]) {
        let byID = source.byID
        items = ids.compactMap { byID[$0] }
        guard !items.isEmpty else { return nil }
        self.ids = items.map(\.id)
    }
}
