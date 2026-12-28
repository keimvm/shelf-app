import AppKit

/// Looking into the file of a card: the original in its app (F28), or a preview beside the shelf (F29).
extension ShelfViewController {
    /// The second click of a double click. The first one has picked the card or left it out, which was not meant.
    func openAfterDoubleClick(_ id: ShelfItem.ID) {
        if let lastPick, lastPick.id == id, lastPick.to == selectedIDs {
            cat.workbench.select(lastPick.from)
        }
        lastPick = nil
        openOriginal(id)
    }

    /// Opens the original of a card with its app. Files that Okineko made or received are left alone.
    func openOriginal(_ id: ShelfItem.ID) {
        guard let original = shelf.items.first(where: { $0.id == id })?.original else { return }
        // Another request would open it twice.
        guard !opening.contains(original) else { return opening.showWait(for: original, on: cat) }
        let ids = selectedIDs
        guard case .file(let reference) = shelf.refreshedItem(id: id), reference.isAvailable, reference.identity != nil,
              selectedIDs == ids else { return }
        beginOperation()
        opening.open(reference, with: openFile, clock: cat.clock) { [weak self] in
            guard let self else { return }
            // The preview would float above the window that the app opens.
            if let quickLookPanel, quickLookPanel.item.id == id { quickLookPanel.close() }
            // An app that is in front already does not take the keys back by itself (verification.md §60).
            (view.window as? ShelfPanel)?.releaseKeyboard()
        }
    }

    func toggleQuickLook(_ id: ShelfItem.ID) {
        guard let window = view.window, window.isVisible, !window.ignoresMouseEvents else { return }
        beginOperation()
        if let quickLookPanel, quickLookPanel.item.id == id {
            quickLookPanel.close()
            return
        }
        guard let item = shelf.refreshedItem(id: id), item.canQuickLook else { return }
        if let quickLookPanel {
            quickLookPanel.show(item)
        } else {
            guard let panel = makeQuickLook(item, window) else {
                cat.failure = ShelfNotice(failedToPreview: item.name)
                return
            }
            panel.delegate = self
            panel.onOpen = { [weak self] in self?.openOriginal($0) }
            panel.onOpenLink = { [weak self] url, web in
                self?.openLink(url) { [weak self, weak web] success in
                    guard let self, let web, let panel = quickLookPanel, panel.contentView === web else { return }
                    guard success else { return web.linkFailed() }
                    panel.close()
                    (view.window as? ShelfPanel)?.releaseKeyboard()
                }
            }
            quickLookPanel = panel
        }
        takeKeyboard()
    }
}

extension ShelfViewController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === quickLookPanel { quickLookPanel = nil }
    }
}
