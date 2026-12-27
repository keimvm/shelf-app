import Foundation

/// A receiver can open the same URL for a preview and again much later to send it (F9).
/// Neither a read nor a copy tells us that it is done.
@MainActor
final class HandedOutFiles {
    /// One day of awake time from the end of the drag, unless the app quits first.
    static let retention: TimeInterval = 24 * 60 * 60

    private let storage: TemporaryStorage
    private let clock: MainClock
    /// Files handed out with their cards left on the shelf stay until quit, even after another drag or removal.
    private var kept: Set<ShelfItem.ID> = []

    init(storage: TemporaryStorage, clock: MainClock) {
        self.storage = storage
        self.clock = clock
    }

    func keep(_ files: [GeneratedFile]) {
        kept.formUnion(files.map(\.id))
    }

    /// The destination accepted the drag and the cards have left the shelf.
    func release(_ files: [GeneratedFile]) {
        let expiring = files.filter { kept.remove($0.id) == nil }
        guard !expiring.isEmpty else { return }
        clock.after(Self.retention) { [weak storage] in
            for file in expiring { storage?.discard(file) }
        }
    }

    /// Manual removal or a move to another cat is final. Only files never handed out can go immediately.
    func discard(_ files: [GeneratedFile]) {
        for file in files where kept.remove(file.id) == nil { storage.discard(file) }
    }
}
