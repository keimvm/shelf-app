import Foundation

/// The items on the shelf, in the order they were put there.
final class Shelf {
    private(set) var items: [ShelfItem] = []

    /// Called after `items` changes.
    var onChange: (() -> Void)?

    /// Security-scoped URLs resolved from bookmarks whose access is held while their item is on the shelf.
    private var accessedURLs: [ShelfItem.ID: URL] = [:]

    func append(_ newItems: [ShelfItem]) {
        guard !newItems.isEmpty else { return }
        let checkDuplicates = items.count + newItems.count > 1
        lazy var addingOriginals = newItems.contains { $0.original != nil }
        lazy var incomingURLs = Set(newItems.map(\.url))
        var originals = Set<FileReference.Location>()
        var changed = false
        for index in items.indices {
            let item = items[index]
            guard (item.original != nil && addingOriginals) || incomingURLs.contains(item.url) else { continue }
            let current = refreshed(item)
            if current != item {
                items[index] = current
                changed = true
            }
            if let original = current.original { originals.insert(original.location) }
        }
        for item in newItems {
            if checkDuplicates, let original = item.original, !originals.insert(original.location).inserted { continue }
            items.append(item)
            changed = true
        }
        if changed { onChange?() }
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
        refreshFiles().first { $0.id == id }
    }

    /// Follows moved or renamed originals and marks deleted ones missing (F10).
    @discardableResult
    func refreshFiles() -> [ShelfItem] {
        let forDisplay = items.map(refreshed(_:))
        guard forDisplay != items else { return items }
        items = forDisplay
        guard let onChange else { return items }
        onChange()
        let afterReload = items.map(refreshed(_:))
        return afterReload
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
    var original: FileReference? {
        if case .file(let reference) = self { reference } else { nil }
    }
}
