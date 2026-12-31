import Foundation

/// What another cat can take. A PDF is the finished file at the start of the drag, independent of the selection.
enum CatTransfer {
    case move([ShelfItem])
    case copy([ShelfItem])
    case pdf(FileResult)
}

/// Owns the cats, the order of the row and the box, and the list saved for the next launch (F33–F37).
@MainActor
final class WorkspaceController {
    let hand: Cat
    private(set) var current: Cat
    private(set) var cats: [Cat]
    private(set) var sleeping: [Cat] = []
    var resting: [WorkspaceStore.Entry] { sleeping.compactMap(\.entry) }
    /// What a restart loses even when the workspace list has been saved.
    var hasTemporaryItems: Bool { !hand.shelf.items.isEmpty || cats.contains { $0.reader.pendingFileCount > 0 } }

    let store: WorkspaceStore?
    private let clock: MainClock

    private var savesLater = false
    private(set) var saveProblem: ShelfNotice?
    private var hasToldSaveProblem = false
    var onSaveFailure: (() -> Void)?

    init(storage: TemporaryStorage, store: WorkspaceStore?, clock: MainClock = MainClock()) {
        self.store = store
        self.clock = clock
        hand = Cat(storage: storage, clock: clock)
        current = hand
        cats = [hand]
        loadWorkspaces()
    }

    private func add(_ cat: Cat) {
        cat.onEdit = { [weak self] in self?.saveLater() }
        cats.append(cat)
    }

    @discardableResult
    func use(_ cat: Cat) -> Bool {
        guard cat !== current, cats.contains(where: { $0 === cat }) else { return false }
        current = cat
        saveLater()
        return true
    }

    func canTransfer(from source: Cat, to target: Cat) -> Bool {
        source !== target && cats.contains { $0 === source } && cats.contains { $0 === target }
    }

    @discardableResult
    func transfer(_ transfer: CatTransfer, from source: Cat, to cat: Cat) -> Bool {
        guard canTransfer(from: source, to: cat) else { return false }
        switch transfer {
        case .pdf(let result):
            guard result.type == .pdf else { return false }
            do {
                let file = try cat.storage.write(result.data, named: result.name)
                cat.beginOperation()
                let added = cat.shelf.append([.generated(file, .pdf)])
                save()
                cat.confirm(added, done: "追加")
                return true
            } catch {
                source.failure = ShelfNotice(failedToCopy: WriteFailure(error))
                return false
            }
        case .move(let items): return transferItems(items, from: source, to: cat, moving: true)
        case .copy(let items): return transferItems(items, from: source, to: cat, moving: false)
        }
    }

    private func transferItems(_ offered: [ShelfItem], from source: Cat, to cat: Cat, moving: Bool) -> Bool {
        let ids = offered.map(\.id)
        // A save can give the same card a different file while the drag or menu is in progress.
        let current = source.shelf.refreshedItems(ids).byID
        let items = offered.compactMap { item -> ShelfItem? in
            guard item.isAvailable, let now = current[item.id], now.isAvailable, now.identity == item.identity else { return nil }
            return now
        }
        guard !items.isEmpty else { return false }
        let result: Shelf.AppendResult
        do {
            let copies = try copies(of: items, for: cat)
            result = moving ? take(items, as: copies, from: source, to: cat) : cat.shelf.appendCopies(copies, from: source.shelf)
        } catch {
            source.failure = moving ? ShelfNotice(failedToMove: WriteFailure(error)) : ShelfNotice(failedToCopy: WriteFailure(error))
            return false
        }
        cat.beginOperation()
        // Until the list on the disk has the copies, only the files before them would be found after a crash.
        let saved = save()
        if moving && saved { source.handedOut.discard(items.compactMap(\.generatedFile)) }
        cat.confirm(result, done: moving ? "移動" : "追加")
        return true
    }

    /// The items with copies of the files that Okineko made. Nothing has changed if that does not work, and a receiver can
    /// go on reading what it was handed.
    private func copies(of items: [ShelfItem], for cat: Cat) throws -> [ShelfItem] {
        var copies: [ShelfItem] = []
        do {
            for item in items {
                guard case .generated(let file, let kind) = item else {
                    copies.append(item)
                    continue
                }
                copies.append(.generated(try cat.storage.copy(file, ownFolder: kind == .promise), kind))
            }
        } catch {
            copies.compactMap(\.generatedFile).forEach(cat.storage.discard)
            throw error
        }
        return copies
    }

    private func take(_ items: [ShelfItem], as copies: [ShelfItem], from source: Cat, to cat: Cat) -> Shelf.AppendResult {
        guard let removal = source.shelf.removeForUndo(items.map(\.id)) else { return .init() }
        return cat.shelf.append(copies, takingOver: removal)
    }

    // MARK: Workspaces (F33)

    /// What lies on the open shelf becomes the workspace. Without anything there, or beside another workspace, it is empty.
    var takesOver: Bool { current === hand && !hand.shelf.items.isEmpty }
    var canRegister: Bool { store != nil && current.reader.pendingFileCount == 0 }

    private var names: [String] { cats.compactMap(\.workspace?.name) + sleeping.map(\.name) }

    /// Only registering a workspace can take over the entire hand, including inaccessible originals.
    @discardableResult
    func register() -> Cat? {
        guard let store, canRegister else { return nil }
        let items = takesOver ? hand.shelf.refreshedItems(hand.shelf.items.map(\.id)).filter {
            $0.generatedFile?.isAvailable != false
        } : []
        let taken = cats.compactMap(\.workspace?.coat) + sleeping.map(\.coat)
        let workspace = Workspace(name: Workspace.suggestedName(for: items, besides: names), coat: .next(besides: taken))
        let cat = Cat(workspace, storage: store.storage(for: workspace.id), clock: clock)
        do {
            let copies = try copies(of: items, for: cat)
            if !items.isEmpty {
                hand.finishRemoval()
                _ = take(items, as: copies, from: hand, to: cat)
                hand.handedOut.discard(items.compactMap(\.generatedFile))
            }
        } catch {
            hand.failure = ShelfNotice(failedToRegister: WriteFailure(error))
            return nil
        }
        add(cat)
        current = cat
        save()
        return cat
    }

    /// A workspace leaves its place to the preceding cat. The hand can never leave.
    private func leave(_ cat: Cat) -> Bool {
        guard let index = cats.firstIndex(where: { $0 === cat }), index > 0 else { return false }
        cats.remove(at: index)
        cat.onEdit = nil
        if current === cat { current = cats[index - 1] }
        return true
    }

    @discardableResult
    func delete(_ cat: Cat) -> Bool {
        guard cat.isEmpty, leave(cat) else { return false }
        cat.finishRemoval()
        save()
        return true
    }

    @discardableResult
    func rest(_ cat: Cat) -> Bool {
        guard cat.canRest, leave(cat) else { return false }
        cat.rest()
        sleeping.append(cat)
        save()
        return true
    }

    @discardableResult
    func wake(_ id: UUID) -> Cat? {
        guard let index = sleeping.firstIndex(where: { $0.id == id }) else { return nil }
        let cat = sleeping.remove(at: index)
        cat.wake()
        add(cat)
        current = cat
        save()
        return cat
    }

    // MARK: Saving and recovery

    /// Brings back the workspaces of the last run. It does not wait for the originals.
    private func loadWorkspaces() {
        guard let store else { return }
        let contents = store.load()
        store.cleanUp(keeping: contents)
        for entry in contents.entries {
            let cat = Cat(entry, storage: store.storage(for: entry.workspace.id), clock: clock)
            guard entry.workspace.restingSince == nil else {
                sleeping.append(cat)
                continue
            }
            add(cat)
        }
        current = cats.first { $0.id == contents.current } ?? hand
        if store.hasUnreadList { hand.failure = .unreadWorkspaces }
        if store.needsRecovery { saveLater() }
    }

    private var contents: WorkspaceStore.Contents {
        WorkspaceStore.Contents(current: current.workspace?.id, entries: cats.compactMap(\.entry) + resting)
    }

    /// Several changes in a row are written once.
    private func saveLater() {
        guard store != nil, !savesLater else { return }
        savesLater = true
        clock.after(0.5) { [weak self] in
            if self?.savesLater == true { self?.save() }
        }
    }

    /// Returns whether the disk has everything.
    @discardableResult
    func save(reporting: Bool = true) -> Bool {
        savesLater = false
        guard let store else { return true }
        do {
            try store.save(contents)
            if let saveProblem {
                for cat in cats where cat.failure == saveProblem { cat.failure = nil }
            }
            saveProblem = nil
            hasToldSaveProblem = false
            return true
        } catch {
            saveProblem = ShelfNotice(failedToSaveWorkspaces: WriteFailure(error))
            if reporting { onSaveFailure?() }
            return false
        }
    }

    /// A delayed write can fail after the user has put the shelf away.
    func showSaveProblem() {
        guard let saveProblem, !hasToldSaveProblem else { return }
        hasToldSaveProblem = true
        current.failure = saveProblem
    }

    /// Writes down what is left to write, and deletes the files that no workspace has any more.
    func finish() {
        if save(reporting: false) { store?.cleanUp(keeping: contents) }
    }
}
