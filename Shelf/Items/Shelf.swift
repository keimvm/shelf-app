import Foundation

/// The items on the shelf, in the order they were put there.
final class Shelf {
    private(set) var items: [ShelfItem] = []

    /// Called after `items` changes.
    var onChange: (() -> Void)?

    /// Security-scoped URLs resolved from bookmarks whose access is held while their item is on the shelf.
    private var accessedURLs: [ShelfItem.ID: URL] = [:]
    private var openedDocuments: [ShelfItem.ID: OpenedDocument] = [:]

    deinit {
        releaseAccess()
    }

    @MainActor func observeSaves(of reference: FileReference) {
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
        var itemsChanged = false
        for index in items.indices {
            let item = items[index]
            guard (item.original != nil && addingOriginals) || incomingURLs.contains(item.url) else { continue }
            let current = refreshed(item)
            if current != item {
                items[index] = current
                itemsChanged = true
            }
            if let original = current.original { originals[original.location] = original.id }
        }
        for item in newItems {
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
    @MainActor @discardableResult
    func restore(_ removal: Removal) -> Int {
        accessedURLs.merge(removal.accessedURLs) { current, _ in current }
        removal.accessedURLs.removeAll()
        items = items.map(refreshed(_:))
        let added = Dictionary(items.compactMap { item in item.original.map { ($0.location, item) } },
                               uniquingKeysWith: { first, _ in first })
        let restored = removal.items.map { item -> ShelfItem in
            let item = refreshed(item)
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

    /// Follows moved or renamed originals and marks deleted ones missing (F10), for display only.
    func refreshFiles() {
        _ = refreshedItems()
    }

    func refreshedItem(id: ShelfItem.ID) -> ShelfItem? {
        refreshedItems().first { $0.id == id }
    }

    /// Refreshes the files and returns the items to read or hand out right away.
    ///
    /// An original can move again while `onChange` runs, so `items` catches up once more. The result follows
    /// even an original that keeps moving; `items` then catches up at the next refresh.
    func refreshedItems() -> [ShelfItem] {
        for _ in 0..<2 {
            let current = items.map(refreshed(_:))
            guard current != items else { return items }
            items = current
            guard let onChange else { return items }
            onChange()
        }
        return items.map(refreshed(_:))
    }

    private func refreshed(_ item: ShelfItem) -> ShelfItem {
        switch item {
        case .generated(var file, let kind):
            file.refresh()
            return .generated(file, kind)
        case .file(let reference):
            guard !reference.isAtKnownLocation else { return item }
            return .file(reference.refreshed { url in
                if accessedURLs[reference.id] != url, url.startAccessingSecurityScopedResource() {
                    accessedURLs.updateValue(url, forKey: reference.id)?.stopAccessingSecurityScopedResource()
                }
            })
        }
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
