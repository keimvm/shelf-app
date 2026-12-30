import AppKit

/// One cat with what it holds: the black one for what is at hand (F31), or a workspace (F33).
@MainActor
final class Cat {
    let id: UUID
    let shelf: Shelf
    let reader: InboundReader
    let workbench: Workbench
    let handedOut: HandedOutFiles
    var storage: TemporaryStorage { reader.storage }
    /// How long the last removal can be undone. Its generated files stay until then (F14).
    static let undoInterval: TimeInterval = 30
    /// How long the shelf and the cat show the button for it. After that only the menu bar can undo, which is about what
    /// is at hand, so in a workspace the removal is final by then.
    static let undoOffer: TimeInterval = 5
    let clock: MainClock
    private let log = DiagnosticLog("shelf")

    /// Nil for what is at hand. A sleeping workspace keeps its record, undo deadline and file protection.
    private(set) var workspace: Workspace?
    private var sleepingItems: [SavedItem]?
    var coat: Coat { workspace?.coat ?? .kuro }
    var name: String { workspace?.name ?? "手元" }
    var isWorkspace: Bool { workspace != nil }
    var isEmpty: Bool { shelf.items.isEmpty && reader.pendingFileCount == 0 }
    var canRest: Bool { isWorkspace && reader.pendingFileCount == 0 && sleepingItems == nil }

    /// Durable changes are saved even if nobody is looking at this cat.
    var onEdit: (() -> Void)?
    enum Change {
        case items, name, reception, keeping
        /// The files of these items were written to.
        case rewritten([ShelfItem])
        case notices(announcing: ShelfNotice?, isLate: Bool = false)
        /// Whoever draws the cat anew finds what still counts in `status`. Only a new result is announced.
        case result(announcing: CatResult?)
        case removed, withdrawn, expired, restored, handedOut
    }
    var onChange: ((Change) -> Void)?

    init(_ workspace: Workspace? = nil, storage: TemporaryStorage, clock: MainClock = MainClock()) {
        self.workspace = workspace
        self.clock = clock
        id = workspace?.id ?? UUID()
        shelf = Shelf(followsSaves: workspace != nil, clock: clock)
        reader = InboundReader(storage: storage)
        workbench = Workbench(shelf: shelf)
        handedOut = HandedOutFiles(storage: storage, clock: clock)
        shelf.onChange = { [weak self] in
            guard let self else { return }
            workbench.refresh()
            onEdit?()
            onChange?(.items)
        }
        shelf.onRewrite = { [weak self] in self?.onChange?(.rewritten($0)) }
        reader.onPendingFilesChanged = { [weak self] in self?.onChange?(.reception) }
    }

    func rename(_ name: String) {
        guard isWorkspace, name != self.name else { return }
        workspace?.name = name
        onEdit?()
        onChange?(.name)
    }

    // MARK: What the cat has to tell

    private var keepsAtHand = false
    var keepsItems: Bool {
        get { isWorkspace || keepsAtHand }
        set {
            guard !isWorkspace, newValue != keepsAtHand else { return }
            keepsAtHand = newValue
            onChange?(.keeping)
        }
    }
    var failure: ShelfNotice? {
        didSet { if failure != oldValue { onChange?(.notices(announcing: failure, isLate: isLate)) } }
    }
    private var isLate = false

    /// Tells about something that was begun earlier. By now the user can be with another cat, which stays in use.
    func failLate(_ notice: ShelfNotice?) {
        isLate = true
        defer { isLate = false }
        failure = notice
    }

    private var result: CatResult?
    private var resultEnd: DispatchWorkItem? { willSet { resultEnd?.cancel() } }
    private var transferFailures: [ResultTransfers.Failure] = [] {
        didSet { if !oldValue.isEmpty || !transferFailures.isEmpty { onChange?(.notices(announcing: nil)) } }
    }

    var status: CatStatus {
        let reception = reader.promiseStatus
        let shown = workbench.selection?.body.result?.id
        var notices = reception.failures.map(ShelfNotice.init)
        if let failure { notices.append(failure) }
        for problem in transferFailures {
            let notice = ShelfNotice(problem, canRetry: problem.resultID == shown)
            if !notices.contains(notice) { notices.append(notice) }
        }
        return CatStatus(name: name, isWorkspace: isWorkspace, items: shelf.items, keepsItems: keepsItems,
                         pending: reception.pending, failed: reception.failed, notices: notices,
                         undoCount: offersUndo ? undoCount : 0, result: result)
    }

    /// What is told about the last operation ends where the next one starts. Arriving files are not one.
    func beginOperation() {
        failure = nil
        endResult()
    }

    /// Tells a success for a moment, whether or not the cat has a window.
    func confirm(_ result: CatResult) {
        self.result = result
        resultEnd = clock.after(MainClock.confirmation) { [weak self] in self?.endResult() }
        onChange?(.result(announcing: result))
    }

    func confirm(_ appended: Shelf.AppendResult, done: String) {
        if let result = CatResult(appended, done: done) { confirm(result) }
    }

    func endResult() {
        resultEnd = nil
        guard result != nil else { return }
        result = nil
        onChange?(.result(announcing: nil))
    }

    /// The next step on the selection answers all failures. Folding keeps those of the displayed result.
    func dismissTransferFailures(keepingResult: Bool = false) {
        let shown = keepingResult ? workbench.selection?.body.result?.id : nil
        transferFailures.removeAll { $0.resultID != shown }
    }

    /// The transfer and its snapshot outlive the selection, the cat and any views (F17).
    func offer(_ result: FileResult, via transfers: ResultTransfers) -> ResultTransfers.Offer {
        let earlier = Set(transferFailures.filter { $0.resultID == result.id }.map(\.id))
        return transfers.offer(result) { [weak self] failure in
            guard let self else { return }
            transferFailures = transferFailures.filter { !earlier.contains($0.id) } + [failure].compactMap { $0 }
        }
    }

    /// Promised files arrive later, sometimes after the user has gone on to another operation.
    @discardableResult
    func receive(_ board: NSPasteboard) -> Bool {
        beginOperation()
        return reader.read(board, onSaveFailure: { failure = ShelfNotice(refusedDrop: $0) }) { [weak self, shelf, log] items in
            log.info("Received", items.map(\.logName))
            let promised = items.first.map { if case .generated(_, .promise) = $0 { true } else { false } } ?? false
            let appended = shelf.append(items)
            self?.confirm(appended, done: promised ? "受信" : "追加")
        }
    }

    func paste(from clipboard: any ShelfClipboard) {
        beginOperation()
        switch reader.readPaste(clipboard) {
        case .success(let item): confirm(shelf.append([item]), done: "追加")
        case .failure(let error): failure = ShelfNotice(error)
        }
    }

    // MARK: Taking out and removing (F6, F9, F14)

    private var removal: Shelf.Removal?
    private var offersUndo = false
    var undoCount: Int { removal?.items.count ?? 0 }
    /// Everything that is here or can still come back.
    var heldItems: [ShelfItem] { shelf.items + (removal?.items ?? []) }
    var canRestoreFiles: Bool { removal?.items.contains { $0.generatedFile != nil } == true }

    func takeOut(_ ids: [ShelfItem.ID]) {
        let taken = shelf.remove(ids)
        guard !taken.isEmpty else { return }
        handedOut.release(taken.compactMap(\.generatedFile))
        onChange?(.handedOut)
    }

    func remove(_ ids: [ShelfItem.ID]) {
        guard let next = shelf.removeForUndo(ids) else { return }
        discardRemoval()
        removal = next
        offersUndo = true
        beginOperation()
        onChange?(.removed)
        clock.after(Self.undoOffer) { [weak self, weak next] in
            if let next, self?.removal === next { self?.withdrawUndo() }
        }
        clock.after(Self.undoInterval) { [weak self, weak next] in
            if let next, self?.removal === next { self?.finishRemoval() }
        }
    }

    func clear() { remove(shelf.items.map(\.id)) }

    func undoRemoval() {
        guard let removal, sleepingItems == nil else { return }
        self.removal = nil
        let index = shelf.restore(removal)
        beginOperation()
        onChange?(.restored)
        confirm(.restored(removal.items.count, from: shelf.items.dropFirst(index).first?.id))
    }

    private func withdrawUndo() {
        if isWorkspace { return finishRemoval() }
        offersUndo = false
        onChange?(.withdrawn)
    }

    private func discardRemoval() {
        handedOut.discard(removal?.items.compactMap(\.generatedFile) ?? [])
        removal = nil
    }

    func finishRemoval() {
        guard removal != nil else { return }
        discardRemoval()
        onChange?(.expired)
    }

    // MARK: Until the next start of the app (F34)

    /// Brings back a workspace from an earlier run. Its originals are looked for meanwhile.
    convenience init(_ entry: WorkspaceStore.Entry, storage: TemporaryStorage, clock: MainClock = MainClock()) {
        self.init(entry.workspace, storage: storage, clock: clock)
        sleepingItems = entry.items
        if entry.workspace.restingSince == nil { wake() }
    }

    func rest() {
        workbench.clear()
        sleepingItems = entry?.items
        workspace?.restingSince = .now
        shelf.putAway()
        removal?.releaseAccess()
        beginOperation()
        transferFailures = []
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
