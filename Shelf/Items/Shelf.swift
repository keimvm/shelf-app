import Foundation

/// The items on the shelf, in the order they were put there.
@MainActor final class Shelf {
    private(set) var items: [ShelfItem] = []

    /// Called after `items` changes.
    var onChange: (() -> Void)?
    /// Called with the items whose files were written to, after `onChange` if something else changed as well.
    var onRewrite: (([ShelfItem]) -> Void)?

    /// One for each original on the shelf.
    private var access: [ShelfItem.ID: OriginalAccess] = [:]
    private var openedDocuments: [ShelfItem.ID: OpenedDocument] = [:]

    let volumes: VolumeQueues
    /// If the pointer comes back during a check, look once more when this volume answers.
    private var checkAgain: Set<String> = []
    /// A newer look at the same item supersedes the answer, even when the file moved away and back.
    private var lastCheck: [ShelfItem.ID: Int] = [:]
    private var checkNumber = 0
    var volumeOf: (FileReference) -> String = { reference in
        reference.mountPoint ?? VolumeQueues.mountPoint(of: reference.url)
    }

    /// Items that stay for days outlive many saves of their originals, wherever those are made (F34).
    private let followsSaves: Bool

    init(followsSaves: Bool = false, clock: MainClock = MainClock()) {
        self.followsSaves = followsSaves
        volumes = VolumeQueues(clock: clock)
        volumes.onUnresponsive = { [weak self] in self?.markUnanswered(on: $0) }
    }

    /// How long an answer can hold up the main thread: a look at the whole shelf, and something the user asked for.
    private static let glance = DispatchTimeInterval.milliseconds(250)
    static let patience = DispatchTimeInterval.seconds(1)
    private static let moment = DispatchTimeInterval.milliseconds(100)

    isolated deinit {
        releaseAccess()
    }

    /// Trusts the last look at the file. Another one could wait for its server, and each save gets one of its own.
    /// The app that opened the file can have its answer before the shelf does.
    func observeSaves(of reference: FileReference) {
        guard openedDocuments[reference.id]?.presentedItemURL != reference.url, items.contains(.file(reference)),
              reference.isAvailable || reference.problem == .unanswered, reference.identity?.isDirectory == false else { return }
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

    /// The source keeps its cards and their access. Each generated file has already been copied into this cat's storage.
    func appendCopies(_ items: [ShelfItem], from source: Shelf) -> AppendResult {
        var opened: Set<ShelfItem.ID> = []
        let copies = items.map { item -> ShelfItem in
            switch item {
            case .file(let original):
                let copy = original.forAnotherCat()
                if source.openedDocuments[original.id]?.presentedItemURL == original.url { opened.insert(copy.id) }
                return .file(copy)
            case .generated(let file, let kind):
                return .generated(GeneratedFile(id: UUID(), url: file.url, identity: file.identity, cardPreview: file.cardPreview), kind)
            }
        }
        return add(copies, copying: true, observing: opened)
    }

    /// When moving between cats, take over access and save observation on the card that stays here.
    @discardableResult
    func append(_ newItems: [ShelfItem], takingOver removal: Removal? = nil) -> AppendResult {
        add(newItems, takingOver: removal, observing: removal?.opened ?? [])
    }

    private func add(_ newItems: [ShelfItem], takingOver removal: Removal? = nil, copying: Bool = false,
                     observing openedIDs: Set<ShelfItem.ID>) -> AppendResult {
        var result = AppendResult()
        guard !newItems.isEmpty else { return result }
        for case .file(let original) in newItems where access[original.id] == nil {
            // Only the URLs of an external drop come with access already started by AppKit.
            access[original.id] = removal?.access.removeValue(forKey: original.id) ?? OriginalAccess(dropped: copying ? nil : original.url)
        }
        let checkOriginals = removal != nil || items.count + newItems.count > 1
        lazy var addingOriginals = newItems.contains { $0.original != nil }
        lazy var incomingURLs = Set(newItems.map(\.url))
        var originals: [FileReference.Location: ShelfItem.ID] = [:]
        let affected = items.filter { ($0.original != nil && addingOriginals) || incomingURLs.contains($0.url) }
        let unchecked = newItems.filter { $0.original.map { copying || !$0.isChecked } == true }
        let looked = glanced(at: affected + unchecked).byID
        let current = items.map { looked[$0.id] ?? $0 }
        let itemsChanged = current != items
        let rewritten = Self.rewritten(from: items, to: current)
        items = current
        for case .file(let original) in current { originals[original.location] = original.id }
        var opened = openedIDs
        for item in newItems.map({ looked[$0.id] ?? $0 }) {
            if checkOriginals, let original = item.original {
                let location = original.location
                if let duplicate = originals[location] {
                    if opened.remove(item.id) != nil { opened.insert(duplicate) }
                    // A second internal copy needs no new scope on the card that stays here.
                    if copying { access.removeValue(forKey: item.id)?.end() }
                    else { mergeAccess(of: item.id, into: duplicate) }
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

    /// Two items turned out to be the same original, and only one stays.
    private func mergeAccess(of id: ShelfItem.ID, into retained: ShelfItem.ID) {
        guard id != retained, let retained = access[retained] else { return }
        access.removeValue(forKey: id)?.merge(into: retained)
    }

    @discardableResult
    func remove(_ ids: [ShelfItem.ID]) -> [ShelfItem] {
        removeForUndo(ids)?.items ?? []
    }

    /// Items taken off together, with what putting them back needs. Access lasts until undo expires or the cat sleeps.
    final class Removal {
        private(set) var items: [ShelfItem]
        fileprivate let order: [ShelfItem.ID]
        fileprivate var access: [ShelfItem.ID: OriginalAccess] = [:]
        fileprivate var opened: Set<ShelfItem.ID> = []

        fileprivate init(_ items: [ShelfItem], order: [ShelfItem.ID]) {
            self.items = items
            self.order = order
        }

        deinit { access.values.forEach { $0.end() } }

        /// A sleeping workspace keeps its undo deadline but must reacquire access on undo.
        func releaseAccess() {
            access.values.forEach { $0.end() }
            access.removeAll()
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
            lastCheck[item.id] = nil
            if openedDocuments[item.id] != nil {
                removal.opened.insert(item.id)
                stopObserving(item.id)
            }
            removal.access[item.id] = access.removeValue(forKey: item.id)
        }
        onChange?()
        return removal
    }

    /// Puts items back at their old places, before the ones added since. An original that was added again
    /// stays one item and takes its old place. Returns the index of the first item put back.
    @discardableResult
    func restore(_ removal: Removal) -> Int {
        for case .file(let original) in removal.items {
            access[original.id] = removal.access.removeValue(forKey: original.id) ?? OriginalAccess()
        }
        let earlier = items + removal.items
        let looked = glanced(at: earlier).byID
        items = items.map { looked[$0.id] ?? $0 }
        // Two cards that were already here can have the same recorded path while their disk is silent.
        let previousIDs = Set(removal.order)
        let added = Dictionary(items.compactMap { item -> (FileReference.Location, ShelfItem)? in
            guard !previousIDs.contains(item.id), let original = item.original else { return nil }
            return (original.location, item)
        }, uniquingKeysWith: { first, _ in first })
        let restored = removal.items.map { item -> ShelfItem in
            let item = looked[item.id] ?? item
            guard let original = item.original, let again = added[original.location] else { return item }
            mergeAccess(of: item.id, into: again.id)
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
        for case .file(let original) in saved { access[original.id] = OriginalAccess() }
        _ = refresh(saved.map(\.id)) { refreshed($0, by: .now()) }
    }

    /// The cat has recorded its items and will look up its originals again when it wakes.
    func putAway() {
        releaseAccess()
        guard !items.isEmpty else { return }
        items.removeAll()
        onChange?()
    }

    /// Entering the shelf updates the display, without waiting for any file. Using a file still checks it afresh.
    func refreshFiles() {
        for (volume, group) in Dictionary(grouping: items, by: volume(of:)) {
            if volumes.hasPendingAnswer(volume) {
                checkAgain.insert(volume)
                if volumes.isUnresponsive(volume) { markUnanswered(on: volume) }
            } else {
                checkInBackground(group, on: volume)
            }
        }
    }

    /// The files made or received by Okineko share one local container.
    private func volume(of item: ShelfItem) -> String {
        item.original.map(volumeOf) ?? "/"
    }

    private func checkInBackground(_ group: [ShelfItem], on volume: String) {
        guard let check = check(group, on: volume) else { return }
        volumes.whenReady(check) { [weak self] answers in
            self?.adopt(answers, from: volume)
        }
    }

    func refreshedItem(id: ShelfItem.ID) -> ShelfItem? {
        refreshedItems([id]).first
    }

    /// Refreshes the files of `ids` and returns the items, in the order of the shelf, to read or hand out right away.
    func refreshedItems(_ ids: [ShelfItem.ID]) -> [ShelfItem] {
        // All looks share one wait. A disk of this Mac still gets a moment when a server has used it up.
        let deadline = DispatchTime.now() + Self.patience
        return refresh(ids) { refreshed($0, by: max(deadline, .now() + Self.moment)) }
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

    /// Keep the cards as they were while a server is only slow. Undo can bring one back after the warning.
    private func glanced(at current: [ShelfItem]) -> [ShelfItem] {
        let found = refreshed(current, by: .now() + Self.glance)
        return zip(current, found).map { before, after in
            guard after.problem == .unanswered, before.problem != .unanswered else { return after }
            return volumes.isUnresponsive(volume(of: before)) ? after : before
        }
    }

    private func markUnanswered(on volume: String) {
        let current = items.map { item in
            guard let original = item.original, volumeOf(original) == volume else { return item }
            return .file(original.with(.unanswered))
        }
        guard current != items else { return }
        items = current
        onChange?()
    }

    private struct Answer: Sendable {
        let number: Int
        let asked: ShelfItem
        let found: ShelfItem
    }

    private func check(_ group: [ShelfItem], on volume: String) -> VolumeQueues.Work<[Answer]>? {
        checkNumber += 1
        let asked = group.map { ($0, access[$0.id]) }
        let work = volumes.start(on: volume) { [checkNumber, followsSaves] in
            asked.map { item, access in
                let found: ShelfItem
                switch item {
                case .file(let reference):
                    found = .file(access?.refreshed(reference, followingSaves: followsSaves) ?? reference)
                case .generated(var file, let kind):
                    file.refresh()
                    found = .generated(file, kind)
                }
                return Answer(number: checkNumber, asked: item, found: found)
            }
        }
        if work != nil {
            for item in group { lastCheck[item.id] = checkNumber }
        }
        return work
    }

    private func refreshed(_ current: [ShelfItem], by deadline: DispatchTime) -> [ShelfItem] {
        let originals = current.filter { $0.original != nil }
        let checks = Dictionary(grouping: originals, by: volume(of:)).compactMap { check($1, on: $0) }
        var found: [ShelfItem.ID: ShelfItem] = [:]
        for check in checks {
            let answers = volumes.finish(check, by: deadline) { [weak self, volume = check.volume] answers in
                self?.adopt(answers, from: volume)
            }
            for answer in answers ?? [] {
                lastCheck[answer.asked.id] = nil
                found[answer.asked.id] = answer.found
            }
        }
        return current.map { item in
            switch item {
            case .generated(var file, let kind):
                lastCheck[item.id] = nil
                file.refresh()
                return .generated(file, kind)
            case .file(let reference):
                return found[reference.id] ?? .file(reference.with(.unanswered))
            }
        }
    }

    /// A removal, save, more recent check or a workspace going to sleep can invalidate a pending answer.
    private func adopt(_ answers: [Answer], from volume: String) {
        var byID: [ShelfItem.ID: Answer] = [:]
        for answer in answers where lastCheck[answer.asked.id] == answer.number {
            lastCheck[answer.asked.id] = nil
            byID[answer.asked.id] = answer
        }
        // A later check of another file on the same disk can still be stuck.
        let stillSilent = volumes.isUnresponsive(volume)
        let current = items.map { item in
            guard let answer = byID[item.id], item.version == answer.asked.version,
                  item == answer.asked || (item.problem == .unanswered && item.original == answer.asked.original?.with(.unanswered))
            else { return item }
            if stillSilent, let original = answer.found.original { return .file(original.with(.unanswered)) }
            return answer.found
        }
        _ = update(to: current)
        // A file dropped while a disk was silent may now be on a different mount point.
        guard !volumes.hasPendingAnswer(volume) else { return }
        let again = checkAgain.remove(volume) != nil
        let waiting = items.filter { item in
            guard item.problem == .unanswered || (again && self.volume(of: item) == volume) else { return false }
            return item.original == nil || access[item.id] != nil
        }
        for (disk, group) in Dictionary(grouping: waiting, by: self.volume(of:)) where !volumes.hasPendingAnswer(disk) {
            checkInBackground(group, on: disk)
        }
    }

    /// Reads the file of `item` like `read`, until `deadline` at most.
    ///
    /// iCloud Drive can take long to download one file. The others on its disk stay usable.
    func reading<Output: Sendable>(_ item: ShelfItem, by deadline: DispatchTime,
                                   _ read: @escaping @Sendable () -> Output) -> Output? {
        guard let original = item.original else { return read() }
        guard DispatchTime.now() < deadline, let work = volumes.start(on: original.url.path, read) else { return nil }
        return volumes.finish(work, by: deadline) { _ in }
    }

    func releaseAccess() {
        checkAgain.removeAll()
        lastCheck.removeAll()
        access.values.forEach { $0.end() }
        access.removeAll()
        openedDocuments.values.forEach { NSFileCoordinator.removeFilePresenter($0) }
        openedDocuments.removeAll()
    }
}

private extension Shelf {
    @MainActor final class OpenedDocument: NSObject, NSFilePresenter {
        nonisolated let presentedItemURL: URL?
        nonisolated var presentedItemOperationQueue: OperationQueue { .main }
        private weak var shelf: Shelf?
        private let id: ShelfItem.ID
        /// Where the file is looked at, as its server may not answer.
        private let queue = VolumeQueues.makeQueue()
        /// What was begun last. The next save can come before the file has been looked at.
        private var step: Task<Void, Never>?

        init(_ reference: FileReference, on shelf: Shelf) {
            presentedItemURL = reference.url
            id = reference.id
            self.shelf = shelf
        }

        nonisolated func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
            MainActor.assumeIsolated {
                then { [self] in
                    // The app that saves waits for this, and for the same server.
                    guard let original, await look({ original.isAtKnownLocation }) else {
                        stop()
                        return writer(nil)
                    }
                    writer { MainActor.assumeIsolated { self.then { await self.reacquire(original) } } }
                }
            }
        }

        private func reacquire(_ original: FileReference) async {
            guard let before = self.original, before.identity == original.identity else { return }
            let saved = await look { original.afterCoordinatedWrite() }
            // The item can have been moved, taken off or found again by a refresh meanwhile.
            guard let shelf, let now = self.original, now.identity == original.identity,
                  let index = shelf.items.firstIndex(where: { $0.id == id }) else { return }
            guard let saved else { return stop() }
            var current = shelf.items
            current[index] = .file(saved)
            _ = shelf.update(to: current)
        }

        /// The item as the shelf knows it, while it is where its saves are followed.
        private var original: FileReference? {
            guard let shelf, shelf.openedDocuments[id] === self,
                  let original = shelf.items.first(where: { $0.id == id })?.original, original.url == presentedItemURL else { return nil }
            return original
        }

        private func then(_ next: @escaping @MainActor () async -> Void) {
            step = Task { [step] in
                await step?.value
                await next()
            }
        }

        private func look<Seen: Sendable>(_ work: @escaping @Sendable () -> Seen) async -> Seen {
            await withCheckedContinuation { answer in
                queue.async { answer.resume(returning: work()) }
            }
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
