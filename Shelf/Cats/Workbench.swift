import AppKit

/// The selection and the work made from it belong to one cat, even when another cat is in use.
@MainActor
final class Workbench {
    private let shelf: Shelf
    var makeArchive: @Sendable ([ShelfItem]) throws -> ZIPArchive = ZIPArchive.make
    var onChange: ((_ previous: ShelfSelection?) -> Void)?

    /// Refreshing a file may synchronously replace the selection, even with the very same IDs.
    private var revision = 0
    private(set) var selection: ShelfSelection? {
        willSet {
            if case .creatingZIP = newValue?.body { return }
            zipTask?.cancel()
            zipTask = nil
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

    isolated deinit { zipTask?.cancel() }

    func select(_ ids: [ShelfItem.ID]) {
        selection = ShelfSelection(ids, in: shelf.items, showsOrder: selection?.showsOrder == true)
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

    func moveUp(from index: Int) {
        var ids = selectedIDs
        guard index > 0, ids.indices.contains(index) else { return }
        ids.swapAt(index, index - 1)
        selection = ShelfSelection(ids, in: shelf.items, showsOrder: true)
    }

    func toggleOrder() { selection?.showsOrder.toggle() }

    func toggleContents() {
        guard case .zip(let archive, let expanded) = selection?.body else { return }
        selection?.body = .zip(archive, showsContents: !expanded)
    }

    func cancel() { selection?.body = .idle }

    func clear() { selection = nil }

    /// Unrelated additions and removals leave the current result and any running ZIP alone.
    func refresh() {
        guard let selection else { return }
        var current = ShelfSelection(selection.ids, in: shelf.items, showsOrder: selection.showsOrder)
        guard current?.items != selection.items else { return }
        if current?.ids == selection.ids, case .markdown = selection.body {
            current?.body = .failed("項目が変わりました。再度確認してください")
        }
        self.selection = current
    }

    private(set) var zipTask: Task<Void, Never>?

    func cancelZIPCreation() {
        if zipTask != nil { selection?.body = .idle }
    }

    private func readSelectedText() -> String? {
        let before = revision
        guard selection?.input == .text, let id = selectedIDs.first,
              case .generated(let file, .text) = shelf.refreshedItem(id: id),
              revision == before, file.isAvailable else { return nil }
        guard let text = try? file.readText() else {
            selection?.body = .failed("本文を読み込めません")
            return nil
        }
        return text
    }

    func previewText() {
        guard let text = readSelectedText() else { return }
        selection?.body = .text(text)
    }

    func makeHTML(filename: HTMLFilename) {
        guard let text = readSelectedText() else { return }
        selection?.body = .html(.html(text, filename: filename))
    }

    func makeZIP() {
        let ids = selectedIDs
        guard var current = ShelfSelection(ids, in: shelf.refreshedItems(ids), showsOrder: selection?.showsOrder == true),
              current.ids == ids, selectedIDs == ids, zipTask == nil else { return }
        let items = current.items
        zipTask = Task.detached(priority: .userInitiated) { [weak self, makeArchive] in
            let body: ShelfSelection.Body
            do {
                try Task.checkCancellation()
                body = .zip(try makeArchive(items))
            } catch is CancellationError {
                body = .idle
            } catch let failure as ZIPArchive.Failure {
                body = .failed(failure.reason, item: "\(failure.index + 1). \(items[failure.index].name)")
            } catch {
                body = .failed("ZIP を作成できませんでした")
            }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.zipTask = nil
                self.selection?.body = body
            }
        }
        current.body = .creatingZIP
        selection = current
    }

    func previewMarkdown() {
        let preview = shelf.markdown(for: selectedIDs)
        guard preview.matchesSelection(selectedIDs, in: shelf) else { return }
        selection?.body = .markdown(preview)
    }

    func copySelection(to clipboard: any ShelfClipboard, settings: ToolSettings) -> Bool {
        guard let id = selectedIDs.first,
              let item = shelf.refreshedItem(id: id), selectedIDs == [id] else { return false }
        switch item {
        case .file:
            // The tools already tell what to do about an original that cannot be used.
            guard let input = item.toolInput, settings.visible(for: input).contains(.copyName) else { return false }
            let name = settings.includesExtension ? item.name : item.url.deletingPathExtension().lastPathComponent
            return copy(name, to: clipboard)
        case .generated(_, .webURL):
            guard settings.visible(for: .web).contains(.copyLink), let link = item.webLinkForCopy() else {
                selection?.body = .failed("リンクを読み込めません")
                return false
            }
            return copy(link, to: clipboard)
        case .generated:
            return false
        }
    }

    func copyPreview(to clipboard: any ShelfClipboard) -> Bool {
        guard let body = selection?.body else { return false }
        let text: String
        switch body {
        case .text(let preview):
            guard let current = readSelectedText() else { return false }
            guard current.utf8.elementsEqual(preview.utf8) else {
                selection?.body = .failed("本文が変わりました。再度確認してください")
                return false
            }
            text = preview
        case .markdown(let preview):
            let before = revision
            let refreshed = shelf.markdown(for: selectedIDs)
            guard revision == before else { return false }
            guard preview.matchesSelection(selectedIDs, in: shelf), preview.hasSameResults(as: refreshed) else {
                selection?.body = .failed("項目が変わりました。再度確認してください")
                return false
            }
            text = preview.body
        case .idle, .failed, .html, .zip, .creatingZIP:
            return false
        }
        return copy(text, to: clipboard)
    }

    private func copy(_ text: String, to pasteboard: any ShelfClipboard) -> Bool {
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            selection?.body = .failed("コピーできませんでした")
            return false
        }
        selection?.body = .idle
        return true
    }
}
