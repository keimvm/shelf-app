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
        guard !items.isEmpty, !ids.isEmpty else { return [] }
        var removed: [ShelfItem] = []
        if items.count == ids.count, items.elementsEqual(ids, by: { $0.id == $1 }) {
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
        guard !removed.isEmpty else { return [] }
        if items.isEmpty {
            releaseAccess()
        } else {
            for item in removed {
                stopObserving(item.id)
                accessedURLs.removeValue(forKey: item.id)?.stopAccessingSecurityScopedResource()
            }
        }
        onChange?()
        return removed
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
