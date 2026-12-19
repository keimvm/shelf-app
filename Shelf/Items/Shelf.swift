import Foundation

/// The items on the shelf, in the order they were put there.
final class Shelf {
    private(set) var items: [ShelfItem] = []

    /// Called after `items` changes.
    var onChange: (() -> Void)?

    /// Security-scoped URLs resolved from bookmarks whose access is held while their item is on the shelf.
    private var accessedURLs: Set<URL> = []

    /// Adds items in order. A file that is already on the shelf is not added twice.
    func append(_ newItems: [ShelfItem]) {
        let previousCount = items.count
        let checkDuplicates = previousCount + newItems.count > 1
        lazy var originals = Set(items.compactMap(\.standardizedOriginalURL))
        for item in newItems {
            if checkDuplicates, let url = item.standardizedOriginalURL, !originals.insert(url).inserted { continue }
            items.append(item)
        }
        if items.count != previousCount { onChange?() }
    }

    /// Takes the items at `urls` off the shelf (F6, F14) and returns them.
    @discardableResult
    func remove(_ urls: [URL]) -> [ShelfItem] {
        guard !items.isEmpty, !urls.isEmpty else { return [] }
        var removed: [ShelfItem] = []
        if items.count == urls.count, items.elementsEqual(urls, by: { $0.url == $1 }) {
            removed = items
            items.removeAll()
        } else {
            let removing = Set(urls.map(\.standardizedFileURL))
            items.removeAll { item in
                guard removing.contains(item.url.standardizedFileURL) else { return false }
                removed.append(item)
                return true
            }
        }
        guard !removed.isEmpty else { return [] }
        if items.isEmpty {
            releaseAccess()
        } else {
            for item in removed where accessedURLs.remove(item.url) != nil {
                item.url.stopAccessingSecurityScopedResource()
            }
        }
        onChange?()
        return removed
    }

    /// Follows moved or renamed originals and marks deleted ones missing (F10).
    func refreshFiles() {
        let refreshed = items.map { item -> ShelfItem in
            guard case .file(let reference) = item, !reference.isAtKnownLocation else { return item }
            return .file(reference.refreshed { url in
                if !accessedURLs.contains(url), url.startAccessingSecurityScopedResource() {
                    accessedURLs.insert(url)
                }
            })
        }
        guard refreshed != items else { return }
        items = refreshed
        onChange?()
    }

    /// Gives up all security-scoped access taken by `refreshFiles()`.
    func releaseAccess() {
        accessedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        accessedURLs.removeAll()
    }
}

private extension ShelfItem {
    var standardizedOriginalURL: URL? {
        guard case .file(let reference) = self else { return nil }
        return reference.url.standardizedFileURL
    }
}
