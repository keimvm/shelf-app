import Foundation

/// What the last operation on a cat has done, until the next one starts (PRD §5.1). A failure is a `ShelfNotice`.
struct CatResult: Equatable {
    /// Shown where there is room, and read out.
    let text: String
    /// In two lines, for a small shelf. A small cat has them in one.
    let short: String
    /// The card that it is about. New ones need none, as they are in view at the end.
    var card: ShelfItem.ID?
    /// Nothing was new, so the card says it instead of the lower edge of the shelf.
    var isDuplicate = false

    static let copied = CatResult(text: "コピーしました", short: "コピー\n完了")

    static func restored(_ count: Int, from card: ShelfItem.ID?) -> CatResult {
        CatResult(text: "\(count)件を戻しました", short: "\(count)件\n復元", card: card)
    }
}

extension CatResult {
    /// Nil when there was nothing to add.
    init?(_ result: Shelf.AppendResult, done: String) {
        if result.addedCount > 0 {
            self.init(text: "\(result.addedCount)件\(done)しました", short: "\(result.addedCount)件\n\(done)")
        } else if let id = result.firstDuplicateID {
            self.init(text: "追加済み", short: "追加済み", card: id, isDuplicate: true)
        } else {
            return nil
        }
    }
}

extension MainClock {
    /// How long a success stays in view.
    static let confirmation: TimeInterval = 1.6
}
