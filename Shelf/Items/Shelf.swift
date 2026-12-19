import Foundation

/// The items on the shelf, in the order they were put there.
final class Shelf {
    private(set) var items: [ShelfItem] = []

    /// Called after `items` changes.
    var onChange: (() -> Void)?

    /// Security-scoped URLs resolved from bookmarks whose access is held while their item is on the shelf.
    private var accessedURLs: [ShelfItem.ID: URL] = [:]

    func append(_ newItems: [ShelfItem]) {
        let previousCount = items.count
        let checkDuplicates = previousCount + newItems.count > 1
        lazy var originals = Set(items.compactMap(\.standardizedOriginalURL))
        for item in newItems {
            if checkDuplicates, let url = item.standardizedOriginalURL, !originals.insert(url).inserted { continue }
            items.append(item)
        }
        guard items.count != previousCount else { return }
        if previousCount > 0 {
            let addedURLs = Set(items[previousCount...].map(\.url))
            for index in 0..<previousCount where addedURLs.contains(items[index].url) {
                items[index] = refreshed(items[index])
            }
        }
        onChange?()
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
                accessedURLs.removeValue(forKey: item.id)?.stopAccessingSecurityScopedResource()
            }
        }
        onChange?()
        return removed
    }

    func refreshedItem(id: ShelfItem.ID) -> ShelfItem? {
        refreshFiles()
        return items.first { $0.id == id }
    }

    /// Follows moved or renamed originals and marks deleted ones missing (F10).
    func refreshFiles() {
        let refreshed = items.map(refreshed(_:))
        guard refreshed != items else { return }
        items = refreshed
        onChange?()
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

    /// Gives up all security-scoped access taken by `refreshFiles()`.
    func releaseAccess() {
        accessedURLs.values.forEach { $0.stopAccessingSecurityScopedResource() }
        accessedURLs.removeAll()
    }
}

private extension ShelfItem {
    var standardizedOriginalURL: URL? {
        guard case .file(let reference) = self else { return nil }
        return reference.url.standardizedFileURL
    }
}
