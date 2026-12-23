/// The selected items in the order they were picked, and what was made from them.
///
/// A result belongs to one selection. Changing the items or their order starts over with an idle `body`.
struct ShelfSelection {
    enum Body {
        case idle, text(String), markdown(MarkdownPreview)
        case creatingZIP(Task<Void, Never>), zip(ZIPArchive, showsContents: Bool = false)
        case html(FileResult)
        case failed(String, item: String? = nil)

        /// The file that can be dragged out now.
        var result: FileResult? {
            switch self {
            case .html(let html): html
            case .zip(let archive, _): .zip(archive)
            case .idle, .text, .markdown, .creatingZIP, .failed: nil
            }
        }
    }

    let ids: [ShelfItem.ID]
    let items: [ShelfItem]
    let availableCount: Int
    let input: ToolInput?
    var body: Body = .idle
    var showsOrder = false

    /// Leaves out IDs that are no longer in `source`; nil if none is left.
    init?(_ ids: [ShelfItem.ID], in source: [ShelfItem], showsOrder: Bool) {
        let byID = source.byID
        items = ids.compactMap { byID[$0] }
        guard let first = items.first else { return nil }
        self.ids = items.map(\.id)
        availableCount = items.count(where: \.isAvailable)
        if items.count > 1 {
            input = .multiple
            self.showsOrder = showsOrder
        } else {
            input = first.toolInput
            if case .generated(_, .text) = first, !first.isAvailable { body = .failed("本文を読み込めません") }
        }
    }
}
