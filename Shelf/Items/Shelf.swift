import Foundation
import os

/// A volume can finish looking up an original before the main thread accepts the answer. The cat must be able
/// to release that access immediately as well as prevent later work from starting it again (F36).
private final class PendingAccess: Sendable {
    /// Nil once the cat has gone to sleep. Two overlapping checks can start access to the same URL.
    private let urls = OSAllocatedUnfairLock<[UUID: URL]?>(initialState: [:])

    func start(_ url: URL) -> UUID? {
        urls.withLock { pending in
            guard pending != nil, url.startAccessingSecurityScopedResource() else { return nil }
            let token = UUID()
            pending?[token] = url
            return token
        }
    }

    func take(_ token: UUID?) -> URL? {
        guard let token else { return nil }
        return urls.withLock { $0?.removeValue(forKey: token) }
    }

    func cancel() {
        let remaining = urls.withLock { pending in
            defer { pending = nil }
            return pending
        }
        remaining?.values.forEach { $0.stopAccessingSecurityScopedResource() }
    }
}

/// The items on the shelf, in the order they were put there.
@MainActor final class Shelf {
    private(set) var items: [ShelfItem] = []

    /// Called after `items` changes.
    var onChange: (() -> Void)?
    /// Called with the items whose files were written to, after `onChange` if something else changed as well.
    var onRewrite: (([ShelfItem]) -> Void)?

    /// Security-scoped URLs resolved from bookmarks whose access is held while their item is on the shelf.
    private var accessedURLs: [ShelfItem.ID: URL] = [:]
    private var pendingAccess = PendingAccess()
    private var openedDocuments: [ShelfItem.ID: OpenedDocument] = [:]

    let volumes = VolumeQueues()
    var volumeOf: (FileReference) -> String = { reference in
        reference.mountPoint ?? VolumeQueues.mountPoint(of: reference.url)
    }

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

    /// When moving between cats, take over access and save observation on the card that stays here.
    @discardableResult
    func append(_ newItems: [ShelfItem], takingOver removal: Removal? = nil) -> AppendResult {
        var result = AppendResult()
        guard !newItems.isEmpty else { return result }
        let checkOriginals = removal != nil || items.count + newItems.count > 1
        lazy var addingOriginals = newItems.contains { $0.original != nil }
        lazy var incomingURLs = Set(newItems.map(\.url))
        var originals: [FileReference.Location: ShelfItem.ID] = [:]
        let affected = items.filter { ($0.original != nil && addingOriginals) || incomingURLs.contains($0.url) }
        let looked = glanced(at: affected + newItems.filter { $0.original?.isChecked == false }).byID
        let current = items.map { looked[$0.id] ?? $0 }
        let itemsChanged = current != items
        let rewritten = Self.rewritten(from: items, to: current)
        items = current
        for case .file(let original) in current { originals[original.location] = original.id }
        var opened: Set<ShelfItem.ID> = []
        for item in newItems.map({ looked[$0.id] ?? $0 }) {
            if checkOriginals, let original = item.original {
                let location = original.location
                let duplicate = originals[location]
                if let removal {
                    let retained = duplicate ?? item.id
                    if accessedURLs[retained] == nil {
                        accessedURLs[retained] = removal.accessedURLs.removeValue(forKey: item.id)
                    }
                    if removal.opened.contains(item.id) { opened.insert(retained) }
                }
                if let duplicate {
                    result.firstDuplicateID = result.firstDuplicateID ?? duplicate
                    continue
                }
                // Only deduplicate within a fresh drop. Distinct cards of a shelf can share a last known path.
                if removal == nil { originals[location] = original.id }
            }
            items.append(item)
            result.addedCount += 1
        }
        if itemsChanged || result.addedCount > 0 { onChange?() }
        if !rewritten.isEmpty { onRewrite?(rewritten) }
        if !opened.isEmpty {
            for case .file(let reference) in items where opened.contains(reference.id) { observeSaves(of: reference) }
        }
        return result
    }

    @discardableResult
    func remove(_ ids: [ShelfItem.ID]) -> [ShelfItem] {
        removeForUndo(ids)?.items ?? []
    }

    /// Items taken off together, with what putting them back needs. Access lasts until undo expires or the cat sleeps.
    final class Removal {
        private(set) var items: [ShelfItem]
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

        /// A sleeping workspace keeps its undo deadline but must reacquire access on undo.
        func releaseAccess() {
            accessedURLs.values.forEach { $0.stopAccessingSecurityScopedResource() }
            accessedURLs.removeAll()
            items = items.map { item in
                guard case .file(let reference) = item else { return item }
                return .file(FileReference(reference.record))
            }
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
        let earlier = items + removal.items
        let looked = glanced(at: earlier).byID
        items = items.map { looked[$0.id] ?? $0 }
        let added = Dictionary(items.compactMap { item in item.original.map { ($0.location, item) } },
                               uniquingKeysWith: { first, _ in first })
        let restored = removal.items.map { item -> ShelfItem in
            let item = looked[item.id] ?? item
            guard let original = item.original, let again = added[original.location] else { return item }
            accessedURLs.removeValue(forKey: item.id)?.stopAccessingSecurityScopedResource()
            return again
        }
        let rewritten = Self.rewritten(from: earlier, to: items + restored)
        let byID = items.byID.merging(zip(removal.items.map(\.id), restored)) { current, _ in current }
        var placed: Set<ShelfItem.ID> = []
        items = (removal.order.compactMap { byID[$0] } + items).filter { placed.insert($0.id).inserted }
        onChange?()
        if !rewritten.isEmpty { onRewrite?(rewritten) }
        for case .file(let reference) in restored where removal.opened.contains(reference.id) {
            observeSaves(of: reference)
        }
        return items.firstIndex { $0.id == restored.first?.id } ?? 0
    }

    /// Puts back the items of an earlier run (F34). It does not wait for the originals, which are looked for meanwhile.
    func load(_ saved: [ShelfItem]) {
        items = saved
        _ = refresh(saved.map(\.id)) { refreshed($0, by: .now()) }
    }

    /// The cat has recorded its items and will look up its originals again when it wakes.
    func putAway() {
        releaseAccess()
        guard !items.isEmpty else { return }
        items.removeAll()
        onChange?()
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
        refresh(ids) { refreshed($0, by: .now() + Self.patience) }
    }

    /// One arrow press has one budget, including the check just before handing a URL to Quick Look.
    func firstPreview(in candidates: [ShelfItem]) -> ShelfItem? {
        let start = DispatchTime.now()
        let deadline = start + Self.patience
        var remaining = candidates[...]
        var checked: [ShelfItem] = []
        // Stop at the first file we can show, without asking about files further along the strip.
        while let next = remaining.first {
            let limit = remaining.count == 1 ? deadline : start + Self.glance
            let item = refreshed([next], by: limit)[0]
            if item.problem == .unanswered, remaining.count > 1 {
                // A slow volume has had a head start. Check it and the others in parallel,
                // reserving the last part of the wait for the final identity check.
                checked += refreshed(Array(remaining), by: deadline - Self.glance)
                break
            }
            if checked.isEmpty, item.looksLike(next), item.canQuickLook { return item }
            checked.append(item)
            remaining.removeFirst()
            if item.canQuickLook { break }
        }
        guard !checked.isEmpty else { return nil }
        publish(checked)
        // A path may have changed while another disk was slow or while the shelf was redrawn.
        for candidate in checked where candidate.canQuickLook {
            guard DispatchTime.now() < deadline else { break }
            let current = refresh([candidate.id]) { refreshed($0, by: deadline) }
            if let item = current.first, item.canQuickLook { return item }
        }
        return nil
    }

    /// The order of the selection at the start of the operation, even if refreshing it changes the selection.
    func refreshedInOrder(_ ids: [ShelfItem.ID]) -> [ShelfItem] {
        let byID = refreshedItems(ids).byID
        return ids.compactMap { byID[$0] }
    }

    /// An original can move again while `onChange` runs, so `items` catches up once more. The result follows
    /// even an original that keeps moving; `items` then catches up at the next refresh.
    private func refresh(_ ids: [ShelfItem.ID], _ refreshed: ([ShelfItem]) -> [ShelfItem]) -> [ShelfItem] {
        let ids = Set(ids)
        func look() -> [ShelfItem] { refreshed(items.filter { ids.contains($0.id) }) }
        for _ in 0..<2 {
            let found = look()
            guard publish(found) else { return found }
        }
        return look()
    }

    /// Whether a change of the items was sent to the shelf's observer.
    @discardableResult
    private func publish(_ found: [ShelfItem]) -> Bool {
        let byID = found.byID
        return update(to: items.map { byID[$0.id] ?? $0 })
    }

    /// A file that is being written to has another version at every look. That redraws its card and leaves the others alone.
    private func update(to current: [ShelfItem]) -> Bool {
        let itemsChanged = current != items
        let rewritten = Self.rewritten(from: items, to: current)
        items = current
        let onChange = itemsChanged ? onChange : nil
        onChange?()
        if !rewritten.isEmpty { onRewrite?(rewritten) }
        return onChange != nil
    }

    private static func rewritten(from earlier: [ShelfItem], to current: [ShelfItem]) -> [ShelfItem] {
        zip(earlier, current).filter { $0.version != $1.version }.map(\.1)
    }

    /// A server that is only slow would change its cards for a moment each time the pointer comes over the shelf.
    /// They stay as they were until it takes longer.
    private func glanced(at current: [ShelfItem]) -> [ShelfItem] {
        let found = refreshed(current, by: .now() + Self.glance)
        if zip(current, found).contains(where: { $0 != $1 && $1.problem == .unanswered }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in self?.markUnanswered() }
        }
        return zip(current, found).map { $1.problem == .unanswered ? $0 : $1 }
    }

    private func markUnanswered() {
        let current = items.map { item in
            guard let original = item.original, volumes.isLate(volumeOf(original)) else { return item }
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
        let access: UUID?
    }

    private func refreshed(_ current: [ShelfItem], by deadline: DispatchTime) -> [ShelfItem] {
        let checks = Dictionary(grouping: current.compactMap(\.original), by: volumeOf).compactMap { volume, asked in
            volumes.start(on: volume) { [accessedURLs, followsSaves, pendingAccess] in
                asked.map { reference in
                    if let found = reference.atKnownLocation { return Answer(asked: reference, found: found, access: nil) }
                    var access: UUID?
                    let found = reference.refreshed(followingSaves: followsSaves) { url in
                        if accessedURLs[reference.id] != url { access = pendingAccess.start(url) }
                    }
                    return Answer(asked: reference, found: found, access: access)
                }
            }
        }
        var found: [ShelfItem.ID: FileReference] = [:]
        for check in checks {
            let answers = volumes.finish(check, by: deadline) { [weak self, pendingAccess] answers in
                guard let self else { return }
                // After a quick sleep and wake, only retry items waiting for the volume.
                adopt(self.pendingAccess === pendingAccess ? answers : [])
            }
            for answer in answers ?? [] {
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

    private func keepAccess(of answer: Answer) {
        guard let access = pendingAccess.take(answer.access) else { return }
        guard answer.found.isAvailable, answer.found.url == access else {
            access.stopAccessingSecurityScopedResource()
            return
        }
        accessedURLs.updateValue(access, forKey: answer.asked.id)?.stopAccessingSecurityScopedResource()
    }

    /// Takes answers that came after the wait was over.
    private func adopt(_ answers: [Answer]) {
        var current = items
        for answer in answers {
            // The item can have been removed or looked at again, or a save can have given it a newer reference.
            guard let index = current.firstIndex(where: { $0.id == answer.asked.id }),
                  current[index].version == answer.asked.version,
                  [answer.asked, answer.asked.with(.unanswered)].contains(current[index].original) else {
                pendingAccess.take(answer.access)?.stopAccessingSecurityScopedResource()
                continue
            }
            keepAccess(of: answer)
            current[index] = .file(answer.found)
        }
        _ = update(to: current)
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
        pendingAccess.cancel()
        pendingAccess = PendingAccess()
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
            var current = shelf.items
            current[index] = .file(saved)
            _ = shelf.update(to: current)
        }

        nonisolated func presentedItemDidMove(to newURL: URL) {
            MainActor.assumeIsolated { stop() }
        }

        nonisolated func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable (Error?) -> Void) {
            MainActor.assumeIsolated { stop() }
            completionHandler(nil)
        }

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

extension ShelfItem {
    var original: FileReference? {
        if case .file(let reference) = self { reference } else { nil }
    }
}
