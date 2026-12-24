import Foundation

/// One direct drag to another app (F6). Neither a move to a cat nor a promised result is a delivery here.
@MainActor
struct Handover {
    let items: [ShelfItem]
    private let cat: Cat
    private let keepsItems: Bool

    init?(_ ids: [ShelfItem.ID], from cat: Cat) {
        self.cat = cat
        keepsItems = cat.keepsItems
        items = cat.shelf.refreshedInOrder(ids).filter(\.isAvailable)
        guard !items.isEmpty else { return nil }
        // The receiver might read the file before the drag ends.
        if !keepsItems { cat.handedOut.offer(items.compactMap(\.generatedFile)) }
    }

    /// The destination can accept a drag even when an original was replaced or its volume disappeared.
    /// Only matching items can leave. A receiver of any of the others may still be reading it.
    func finish(accepted: Bool) {
        guard accepted else { return }
        let current = cat.shelf.refreshedItems(items.map(\.id)).byID
        var taken: [ShelfItem.ID] = []
        var kept: [GeneratedFile] = []
        var unconfirmed: [String] = []
        for item in items {
            guard let now = current[item.id] else { continue }
            let unchanged = now.isAvailable && now.identity == item.identity
            if !unchanged { unconfirmed.append(item.name) }
            if !keepsItems && unchanged {
                taken.append(item.id)
            } else if let file = item.generatedFile {
                kept.append(file)
            }
        }
        cat.handedOut.keep(kept)
        if !taken.isEmpty { cat.takeOut(taken) }
        if !unconfirmed.isEmpty { cat.failure = ShelfNotice(unconfirmed: unconfirmed) }
    }
}
