import Foundation

/// The items on the shelf, in the order they were put there.
@MainActor final class Shelf {
    private(set) var items: [ShelfItem] = []

    /// Called after `items` changes.
    var onChange: (() -> Void)?

    /// Security-scoped URLs resolved from bookmarks whose access is held while their item is on the shelf.
    private var accessedURLs: [ShelfItem.ID: URL] = [:]
    private var openedDocuments: [ShelfItem.ID: OpenedDocument] = [:]

    private let volumes = VolumeQueues()
    /// Items that stay for days outlive many saves of their originals, wherever those are made (F34).
    private let followsSaves: Bool

    init(followsSaves: Bool = false) {
        self.followsSaves = followsSaves
    }

    /// How long an answer can hold up the main thread: a look at the whole shelf, and something the user asked for.
    private static let glance = DispatchTimeInterval.milliseconds(250)
    static let patience = DispatchTimeInterval.seconds(1)

    isolated deinit {
        releaseAccess()
    }

    func observeSaves(of reference: FileReference) {
        guard openedDocuments[reference.id]?.presentedItemURL != reference.url,
              items.contains(.file(reference)), reference.verifiedCreationDate != nil else { return }
        stopObserving(reference.id)
        let document = OpenedDocument(reference, on: self)
        openedDocuments[reference.id] = document
        NSFileCoordinator.addFilePresenter(document)
    }

    private func stopObserving(_ id: ShelfItem.ID) {
        if let document = openedDocuments.removeValue(forKey: id) {
            NSFileCoordinator.removeFilePresenter(document)
        }
    }

    struct AppendResult {
        var addedCount = 0
        var firstDuplicateID: ShelfItem.ID?
    }

    @discardableResult
    func append(_ newItems: [ShelfItem]) -> AppendResult {
        var result = AppendResult()
        guard !newItems.isEmpty else { return result }
        let checkDuplicates = items.count + newItems.count > 1
        lazy var addingOriginals = newItems.contains { $0.original != nil }
        lazy var incomingURLs = Set(newItems.map(\.url))
        var originals: [FileReference.Location: ShelfItem.ID] = [:]
        let affected = items.filter { ($0.original != nil && addingOriginals) || incomingURLs.contains($0.url) }
        let looked = glanced(at: affected + newItems.filter { $0.original?.isChecked == false }).byID
        let current = items.map { looked[$0.id] ?? $0 }
        let itemsChanged = current != items
        items = current
        for case .file(let original) in current { originals[original.location] = original.id }
        for item in newItems.map({ looked[$0.id] ?? $0 }) {
            if checkDuplicates, let original = item.original {
                let location = original.location
                if let id = originals[location] {
                    result.firstDuplicateID = result.firstDuplicateID ?? id
                    continue
                }
                originals[location] = original.id
            }
            items.append(item)
            result.addedCount += 1
        }
        if itemsChanged || result.addedCount > 0 { onChange?() }
        return result
    }

    @discardableResult
    func remove(_ ids: [ShelfItem.ID]) -> [ShelfItem] {
        removeForUndo(ids)?.items ?? []
    }

    /// Items taken off together, with what putting them back needs. Their originals stay accessible while it lives.
    final class Removal {
        let items: [ShelfItem]
        fileprivate let order: [ShelfItem.ID]
        fileprivate var accessedURLs: [ShelfItem.ID: URL] = [:]
        fileprivate var opened: Set<ShelfItem.ID> = []

        fileprivate init(_ items: [ShelfItem], order: [ShelfItem.ID]) {
            self.items = items
            self.order = order
        }

        deinit {
            accessedURLs.values.forEach { $0.stopAccessingSecurityScopedResource() }
        }
    }

    func removeForUndo(_ ids: [ShelfItem.ID]) -> Removal? {
        guard !items.isEmpty, !ids.isEmpty else { return nil }
        let order = items.map(\.id)
        var removed: [ShelfItem] = []
        if order == ids {
            removed = items
            items.removeAll()
        } else {
            let removing = Set(ids)
            items.removeAll { item in
                guard removing.contains(item.id) else { return false }
                removed.append(item)
                return true
            }
        }
        guard !removed.isEmpty else { return nil }
        let removal = Removal(removed, order: order)
        for item in removed {
            if openedDocuments[item.id] != nil {
                removal.opened.insert(item.id)
                stopObserving(item.id)
            }
            removal.accessedURLs[item.id] = accessedURLs.removeValue(forKey: item.id)
        }
        onChange?()
        return removal
    }

    /// Puts items back at their old places, before the ones added since. An original that was added again
    /// stays one item and takes its old place. Returns the index of the first item put back.
    @discardableResult
    func restore(_ removal: Removal) -> Int {
        accessedURLs.merge(removal.accessedURLs) { current, _ in current }
        removal.accessedURLs.removeAll()
        let looked = glanced(at: items + removal.items).byID
        items = items.map { looked[$0.id] ?? $0 }
        let added = Dictionary(items.compactMap { item in item.original.map { ($0.location, item) } },
                               uniquingKeysWith: { first, _ in first })
        let restored = removal.items.map { item -> ShelfItem in
            let item = looked[item.id] ?? item
            guard let original = item.original, let again = added[original.location] else { return item }
            accessedURLs.removeValue(forKey: item.id)?.stopAccessingSecurityScopedResource()
            return again
        }
        let byID = items.byID.merging(zip(removal.items.map(\.id), restored)) { current, _ in current }
        var placed: Set<ShelfItem.ID> = []
        items = (removal.order.compactMap { byID[$0] } + items).filter { placed.insert($0.id).inserted }
        onChange?()
        for case .file(let reference) in restored where removal.opened.contains(reference.id) {
            observeSaves(of: reference)
        }
        return items.firstIndex { $0.id == restored.first?.id } ?? 0
    }

    /// Takes over what another shelf gave up, with the access to the originals. `copies` replace files of this app.
    func adopt(_ removal: Removal, replacing copies: [ShelfItem.ID: GeneratedFile]) {
        accessedURLs.merge(removal.accessedURLs) { current, _ in current }
        removal.accessedURLs.removeAll()
        items += removal.items.map { item in
            guard case .generated(let file, let kind) = item, let copy = copies[file.id] else { return item }
            return .generated(copy, kind)
        }
        onChange?()
        for case .file(let reference) in items where removal.opened.contains(reference.id) { observeSaves(of: reference) }
    }

    /// Puts back the items of an earlier run (F34). It does not wait for the originals, which are looked for meanwhile.
    func load(_ saved: [ShelfItem]) {
        items = saved
        _ = refresh(saved.map(\.id)) { refreshed($0, within: .nanoseconds(0)) }
    }

    /// Follows moved or renamed originals and marks those that cannot be used (F10), for display only.
    func refreshFiles() {
        _ = refresh(items.map(\.id), glanced(at:))
    }

    func refreshedItem(id: ShelfItem.ID) -> ShelfItem? {
        refreshedItems([id]).first
    }

    /// Refreshes the files of `ids` and returns the items, in the order of the shelf, to read or hand out right away.
    func refreshedItems(_ ids: [ShelfItem.ID]) -> [ShelfItem] {
        refresh(ids) { refreshed($0, within: Self.patience) }
    }

    /// An original can move again while `onChange` runs, so `items` catches up once more. The result follows
    /// even an original that keeps moving; `items` then catches up at the next refresh.
    private func refresh(_ ids: [ShelfItem.ID], _ refreshed: ([ShelfItem]) -> [ShelfItem]) -> [ShelfItem] {
        let ids = Set(ids)
        func look() -> [ShelfItem] { refreshed(items.filter { ids.contains($0.id) }) }
        for _ in 0..<2 {
            let found = look()
            let byID = found.byID
            let current = items.map { byID[$0.id] ?? $0 }
            guard current != items else { return found }
            items = current
            guard let onChange else { return found }
            onChange()
        }
        return look()
    }

    /// A server that is only slow would change its cards for a moment each time the pointer comes over the shelf.
    /// They stay as they were until it takes longer.
    private func glanced(at current: [ShelfItem]) -> [ShelfItem] {
        let found = refreshed(current, within: Self.glance)
        if zip(current, found).contains(where: { $0 != $1 && $1.problem == .unanswered }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in self?.markUnanswered() }
        }
        return zip(current, found).map { $1.problem == .unanswered ? $0 : $1 }
    }

    private func markUnanswered() {
        let current = items.map { item in
            guard let original = item.original, volumes.isLate(volume(of: original)) else { return item }
            return .file(original.with(.unanswered))
        }
        guard current != items else { return }
        items = current
        onChange?()
    }

    private struct Answer: Sendable {
        let asked: FileReference
        let found: FileReference
        /// Access that was started for `found` and is not yet kept in `accessedURLs`.
        let access: URL?
    }

    private func refreshed(_ current: [ShelfItem], within patience: DispatchTimeInterval) -> [ShelfItem] {
        let deadline = DispatchTime.now() + patience
        let checks = Dictionary(grouping: current.compactMap(\.original), by: volume(of:)).compactMap { volume, asked in
            volumes.start(on: volume) { [accessedURLs, followsSaves] in
                asked.map { reference in
                    guard !reference.isAtKnownLocation else { return Answer(asked: reference, found: reference, access: nil) }
                    var access: URL?
                    let found = reference.refreshed(followingSaves: followsSaves) { url in
                        if accessedURLs[reference.id] != url, url.startAccessingSecurityScopedResource() { access = url }
                    }
                    return Answer(asked: reference, found: found, access: access)
                }
            }
        }
        var found: [ShelfItem.ID: FileReference] = [:]
        for check in checks {
            for answer in volumes.finish(check, by: deadline, otherwise: { [weak self] in self?.adopt($0) }) ?? [] {
                keepAccess(of: answer)
                found[answer.asked.id] = answer.found
            }
        }
        return current.map { item in
            switch item {
            case .generated(var file, let kind):
                file.refresh()
                return .generated(file, kind)
            case .file(let reference):
                return .file(found[reference.id] ?? reference.with(.unanswered))
            }
        }
    }

    private func volume(of reference: FileReference) -> String {
        reference.mountPoint ?? VolumeQueues.mountPoint(of: reference.url)
    }

    private func keepAccess(of answer: Answer) {
        guard let access = answer.access else { return }
        accessedURLs.updateValue(access, forKey: answer.asked.id)?.stopAccessingSecurityScopedResource()
    }

    /// Takes answers that came after the wait was over.
    private func adopt(_ answers: [Answer]) {
        var current = items
        for answer in answers {
            // The item can have been removed or looked at again, or a save can have given it a newer reference.
            guard let index = current.firstIndex(where: { $0.id == answer.asked.id }),
                  [answer.asked, answer.asked.with(.unanswered)].contains(current[index].original) else {
                answer.access?.stopAccessingSecurityScopedResource()
                continue
            }
            keepAccess(of: answer)
            current[index] = .file(answer.found)
        }
        if current != items {
            items = current
            onChange?()
        }
        // The volume was not asked about these while it did not answer.
        let waiting = items.filter { $0.problem == .unanswered }.map(\.id)
        if !waiting.isEmpty { _ = refresh(waiting, glanced(at:)) }
    }

    /// Reads the file of `item` like `read`, until `deadline` at most.
    ///
    /// iCloud Drive can take long to download one file. The others on its disk stay usable.
    func reading<Output: Sendable>(_ item: ShelfItem, by deadline: DispatchTime,
                                   _ read: @escaping @Sendable () -> Output) -> Output? {
        guard let original = item.original else { return read() }
        guard DispatchTime.now() < deadline, let work = volumes.start(on: original.url.path, read) else { return nil }
        return volumes.finish(work, by: deadline) { [weak self] _ in self?.adopt([]) }
    }

    func releaseAccess() {
        openedDocuments.values.forEach { NSFileCoordinator.removeFilePresenter($0) }
        openedDocuments.removeAll()
        accessedURLs.values.forEach { $0.stopAccessingSecurityScopedResource() }
        accessedURLs.removeAll()
    }
}

private extension Shelf {
    @MainActor final class OpenedDocument: NSObject, NSFilePresenter {
        nonisolated let presentedItemURL: URL?
        nonisolated var presentedItemOperationQueue: OperationQueue { .main }
        private weak var shelf: Shelf?
        private let id: ShelfItem.ID

        init(_ reference: FileReference, on shelf: Shelf) {
            presentedItemURL = reference.url
            id = reference.id
            self.shelf = shelf
        }

        nonisolated func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
            MainActor.assumeIsolated {
                guard let original = shelf?.items.first(where: { $0.id == id })?.original,
                      original.url == presentedItemURL, let date = original.verifiedCreationDate else {
                    stop()
                    return writer(nil)
                }
                writer { [weak self] in
                    MainActor.assumeIsolated { self?.reacquire(original, createdAt: date) }
                }
            }
        }

        private func reacquire(_ original: FileReference, createdAt date: Date) {
            guard let shelf, shelf.openedDocuments[id] === self,
                  let index = shelf.items.firstIndex(where: { $0.id == id }),
                  shelf.items[index].identity == original.identity else { return }
            guard let saved = original.afterCoordinatedWrite(createdAt: date) else {
                stop()
                return
            }
            shelf.items[index] = .file(saved)
            shelf.onChange?()
        }

        nonisolated func presentedItemDidMove(to newURL: URL) {
            MainActor.assumeIsolated { stop() }
        }

        nonisolated func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable (Error?) -> Void) {
            MainActor.assumeIsolated { stop() }
            completionHandler(nil)
        }

        @available(macOS 14.4, *)
        nonisolated func accommodatePresentedItemEviction(completionHandler: @escaping @Sendable (Error?) -> Void) {
            MainActor.assumeIsolated { stop() }
            completionHandler(nil)
        }

        private func stop() {
            guard let shelf, shelf.openedDocuments[id] === self else { return }
            shelf.stopObserving(id)
        }
    }
}

private extension ShelfItem {
    var original: FileReference? {
        if case .file(let reference) = self { reference } else { nil }
    }
}
