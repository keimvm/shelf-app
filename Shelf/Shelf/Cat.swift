import AppKit

/// One cat with what it holds: the black one for what is at hand (F31), or one for a workspace (F33).
@MainActor
final class Cat {
    let shelf: Shelf
    let reader: InboundReader
    let storage: TemporaryStorage
    let handedOut: HandedOutFiles
    /// Nil for what is at hand.
    private(set) var workspace: Workspace?
    let id: UUID
    /// While asleep only the record, undo and protection of handed-out files are needed.
    private var sleepingItems: [SavedItem]?

    /// The open shelf and the big picture of the cat. It is made only for a cat that is used or gets something.
    var content: ShelfViewController?
    /// How the cat looks beside the one in use.
    private(set) lazy var small = makeSmall()
    private(set) lazy var tag = NameTag(name)
    private var hasSmall = false

    /// The items that were taken off last, until the user cannot get them back any more (F14).
    var removal: Shelf.Removal? { didSet { content?.undoCount = undoCount } }
    var undoCount: Int { removal?.items.count ?? 0 }
    /// The shelf was emptied while promised files were still arriving; hide it if they leave it empty.
    var emptiedWhileReceiving = false

    init(_ workspace: Workspace? = nil, storage: TemporaryStorage, grace: TimeInterval) {
        self.workspace = workspace
        self.storage = storage
        id = workspace?.id ?? UUID()
        shelf = Shelf(followsSaves: workspace != nil)
        reader = InboundReader(storage: storage)
        handedOut = HandedOutFiles(storage: storage, grace: grace)
    }

    var coat: Coat { workspace?.coat ?? .kuro }
    var name: String { workspace?.name ?? "手元" }
    var isWorkspace: Bool { workspace != nil }
    /// Nothing is lost when the cat goes: neither items nor files that are still on their way.
    var isEmpty: Bool { shelf.items.isEmpty && reader.pendingFileCount == 0 }

    func rename(_ name: String) {
        workspace?.name = name
        tag.text = self.name
        if hasSmall { small.title = title }
        content?.pocket.title = title
    }

    /// For VoiceOver and the tooltips.
    var title: String { isWorkspace ? "作業場「\(name)」" : "手元" }

    private func makeSmall() -> PocketView {
        let small = PocketView(coat: coat, isSmall: true)
        small.dragHint = isWorkspace ? "箱へドラッグすると休む" : ""
        small.keepsItems = isWorkspace
        small.showsPin = false
        small.title = title
        hasSmall = true
        return small
    }

    func resetDrag() {
        if hasSmall { small.resetDrag() }
    }

    /// Shows the items on the small picture, too.
    func updateSmall() {
        guard hasSmall else { return }
        let pending = reader.pendingFileCount
        small.show(shelf.items, available: shelf.items.count { $0.isAvailable }, reception: pending > 0 ? "\(pending)件" : "",
                   hasProblem: content?.hasProblem ?? !reader.promiseStatus.failures.isEmpty)
    }

    // MARK: Until the next start of the app (F34)

    /// Brings back a workspace from an earlier run. Its originals are looked for meanwhile.
    convenience init(_ entry: WorkspaceStore.Entry, storage: TemporaryStorage, grace: TimeInterval) {
        self.init(entry.workspace, storage: storage, grace: grace)
        sleepingItems = entry.items
        if entry.workspace.restingSince == nil { wake() }
    }

    func rest() {
        sleepingItems = entry?.items
        workspace?.restingSince = .now
        shelf.putAway()
        removal?.releaseAccess()
        content = nil
        updateSmall()
    }

    func wake() {
        guard let sleepingItems else { return }
        self.sleepingItems = nil
        workspace?.restingSince = nil
        shelf.load(sleepingItems.map { item in
            switch item {
            case .original(let record): return .file(FileReference(record))
            case .generated(let record):
                let (url, owned) = storage.recordedFile(at: record.path)
                let identity = owned?.record == record.identity ? owned : nil
                return .generated(GeneratedFile(id: record.id, url: url, identity: identity, cardPreview: record.cardPreview), record.kind)
            }
        })
        updateSmall()
    }

    var entry: WorkspaceStore.Entry? {
        guard let workspace else { return nil }
        return WorkspaceStore.Entry(workspace: workspace, items: sleepingItems ?? shelf.items.map { item in
            switch item {
            case .file(let reference): .original(reference.record)
            case .generated(let file, let kind):
                .generated(GeneratedFile.Record(id: file.id, path: storage.path(of: file.url), identity: file.identity?.record,
                                                kind: kind, cardPreview: file.cardPreview))
            }
        })
    }
}
