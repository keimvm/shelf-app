import Foundation

/// The originals that macOS is opening (F28). Its answer waits for their server, and for their app to start.
///
/// The cats share one, as a card can go to another cat meanwhile.
@MainActor
final class OpeningOriginals {
    typealias Open = (URL, @escaping @MainActor (Bool) -> Void) -> Void

    /// The cats that can have the originals by the time of the answer.
    private let cats: () -> [Cat]
    private var originals: [FileReference] = []
    /// An app that takes long to start shows that in the Dock. A server does not.
    var canKeepWaiting: (FileReference) -> Bool = \.isOnNetwork

    init(cats: @escaping () -> [Cat]) {
        self.cats = cats
    }

    /// Another card can stand for the same file.
    func contains(_ original: FileReference) -> Bool { originals.contains { $0.isSame(as: original) } }

    /// Has `open` open the original, and calls `finish` once it is open.
    func open(_ original: FileReference, with open: Open, clock: MainClock, finish: @escaping @MainActor () -> Void) {
        originals.append(original)
        let wait = clock.after(1) { [self] in
            // This is about what still goes on, so it can come after the next operation. It does not replace a failure.
            if let cat = holder(of: original)?.cat, cat.failure == nil { showWait(for: original, on: cat) }
        }
        open(original.url) { [self] isOpen in
            wait.cancel()
            originals.removeAll { $0.id == original.id }
            hideWait(for: original)
            let holder = holder(of: original)
            guard isOpen else {
                holder?.cat.failLate(ShelfNotice(failedToOpen: original.url.lastPathComponent))
                return
            }
            // Only what was opened from the shelf is followed.
            if let holder { holder.cat.shelf.observeSaves(of: holder.original) }
            finish()
        }
    }

    func showWait(for original: FileReference, on cat: Cat) {
        if canKeepWaiting(original) { cat.failLate(ShelfNotice(waitingToOpen: original.url.lastPathComponent)) }
    }

    private func hideWait(for original: FileReference) {
        let name = original.url.lastPathComponent
        // The notice only has the name, and may be about another one.
        guard !originals.contains(where: { $0.url.lastPathComponent == name }) else { return }
        for cat in cats() where cat.failure == ShelfNotice(waitingToOpen: name) { cat.failLate(nil) }
    }

    private func holder(of original: FileReference) -> (cat: Cat, original: FileReference)? {
        let held = cats().flatMap { cat in cat.shelf.items.compactMap(\.original).map { (cat: cat, original: $0) } }
        return held.first { $0.original.id == original.id } ?? held.first { $0.original.isSame(as: original) }
    }
}

private extension FileReference {
    func isSame(as other: FileReference) -> Bool { id == other.id || identity != nil && identity == other.identity }
}
