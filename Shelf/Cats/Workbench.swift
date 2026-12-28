import AppKit

/// The selection and the work made from it belong to one cat, even when another cat is in use.
@MainActor
final class Workbench {
    private let shelf: Shelf
    var previewFolders: PreviewFolders?
    var makeArchive: @Sendable ([ShelfItem]) throws -> ZIPArchive = ZIPArchive.make
    var makeReader: () -> TextReader = { .system }
    var onChange: ((_ previous: ShelfSelection?) -> Void)?

    /// Refreshing a file may synchronously replace the selection, even with the very same IDs.
    private var revision = 0
    private(set) var selection: ShelfSelection? {
        willSet {
            if case .making = newValue?.body { return }
            task?.cancel()
            task = nil
        }
        didSet {
            revision += 1
            onChange?(oldValue)
        }
    }
    var selectedIDs: [ShelfItem.ID] { selection?.ids ?? [] }
    var availableIDs: [ShelfItem.ID] { shelf.items.compactMap { $0.isAvailable ? $0.id : nil } }

    init(shelf: Shelf) {
        self.shelf = shelf
    }

    isolated deinit { task?.cancel() }

    func select(_ ids: [ShelfItem.ID]) {
        selection = ShelfSelection(ids, in: shelf.items)
    }

    func toggle(_ id: ShelfItem.ID) {
        var ids = selectedIDs
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
        } else if shelf.items.contains(where: { $0.id == id }) {
            ids.append(id)
        } else {
            return
        }
        select(ids)
    }

    func toggleAll() {
        let ids = availableIDs
        guard !ids.isEmpty else { return }
        select(Set(selectedIDs).isSuperset(of: ids) ? [] : ids)
    }

    func toggleContents() {
        guard case .zip(let archive, let expanded) = selection?.body else { return }
        selection?.body = .zip(archive, showsContents: !expanded)
    }

    func cancel() { selection?.body = .idle }

    func clear() { selection = nil }

    /// Unrelated additions and removals leave the current result and anything that is being made alone.
    func refresh() {
        guard let selection else { return }
        var current = ShelfSelection(selection.ids, in: shelf.items)
        guard current?.items != selection.items else { return }
        if current?.ids == selection.ids, case .text = selection.body {
            current?.body = .failed("項目が変わりました。再度確認してください")
        }
        self.selection = current
    }

    /// What is being made now. Only one form is made at a time.
    private(set) var task: Task<Void, Never>?

    func cancelMaking() {
        if task != nil { selection?.body = .idle }
    }

    /// Makes `form` of the selection as it is now, off the main thread. The files are read once, in the order they
    /// were picked.
    func make(_ form: ShelfForm, runsScripts: Bool = false) {
        let ids = selectedIDs
        let previous = selection?.items
        guard var current = ShelfSelection(ids, in: shelf.refreshedItems(ids)),
              current.ids == ids, selectedIDs == ids, task == nil else { return }
        let items = current.items
        // Permission is for one press and the HTML selected at that moment.
        if runsScripts, !items.elementsEqual(previous ?? [], by: { $0.looksLike($1) }) {
            current.body = .failed("項目が変わりました。再度確認してください")
            selection = current
            return
        }
        let work: @Sendable () async throws -> ShelfSelection.Body
        switch form {
        case .pdf:
            let folders = previewFolders?.folders ?? []
            work = { .pdf(try await PDFProduct.make(items, folders: folders, runsScripts: runsScripts)) }
        case .zip: work = { [makeArchive] in .zip(try makeArchive(items)) }
        case .text:
            let reader = makeReader()
            work = {
                try await withTaskCancellationHandler {
                    .text(try TextProduct.make(items, reader: reader))
                } onCancel: { reader.cancel() }
            }
        }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let body: ShelfSelection.Body
            do {
                try Task.checkCancellation()
                body = try await work()
            } catch is CancellationError {
                body = .idle
            } catch let failure as ZIPArchive.Failure {
                body = .failed(failure.reason, item: "\(failure.index + 1). \(items[failure.index].name)")
            } catch let failure as FormFailure {
                body = .failed(failure.reason, item: failure.item, omitted: failure.omitted)
            } catch {
                body = .failed(form.failure)
            }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                self.selection?.body = body
            }
        }
        current.body = .making(form)
        selection = current
    }

    /// Shows the text that was read in the other format. Nothing is read again.
    func show(_ format: TextProduct.Format) {
        guard case .text(let product, _) = selection?.body else { return }
        selection?.body = .text(product, format: format)
    }

    /// Makes an HTML file of the text that is shown (F18).
    func makeHTML(filename: HTMLFilename) {
        guard case .text(let product, .plain) = selection?.body, let note = product.note, stillCurrent() else { return }
        selection?.body = .html(.html(note, filename: filename))
    }

    /// A refresh can call back into the shelf and replace the preview. Never let an old click use a new one.
    private func stillCurrent() -> Bool {
        guard let selection else { return false }
        let before = revision
        let current = shelf.refreshedInOrder(selection.ids)
        guard before == revision else { return false }
        let deadline = DispatchTime.now() + Shelf.patience
        guard case .text(let product, _) = selection.body,
              current.elementsEqual(selection.items, by: { $0.looksLike($1) }),
              current.allSatisfy({ item in
                  guard let bytes = product.recheck[item.id] else { return true }
                  return shelf.reading(item, by: deadline) {
                      var remaining = bytes.count
                      return (try? item.read(limit: bytes.count, from: &remaining, cancelled: { .now() >= deadline })) == bytes
                  } == true
              }) else {
            self.selection?.body = .failed("項目が変わりました。再度確認してください")
            return false
        }
        return true
    }

    func copyName(_ id: ShelfItem.ID, to clipboard: any ShelfClipboard, settings: ToolSettings) -> Bool {
        guard let item = shelf.refreshedItem(id: id), item.original != nil, item.isAvailable,
              item.identity?.isDirectory == false else { return false }
        let name = settings.includesExtension ? item.name : item.url.deletingPathExtension().lastPathComponent
        clipboard.clearContents()
        return clipboard.setString(name, forType: .string)
    }

    /// Copies the text as it is shown.
    func copyText(to clipboard: any ShelfClipboard) -> Bool {
        guard case .text(let product, let format) = selection?.body, stillCurrent() else { return false }
        clipboard.clearContents()
        guard clipboard.setString(product.body(format), forType: .string) else {
            selection?.body = .failed("コピーできませんでした")
            return false
        }
        selection?.body = .idle
        return true
    }
}
