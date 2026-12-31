import AppKit

/// The menus of the shelf, of the cat below it and of a card (F14).
extension ShelfViewController {
    /// The menu of the shelf outside its items.
    func makeShelfMenu() -> ActionMenu {
        let menu = ActionMenu()
        if !cat.isWorkspace { menu.addItem(makeKeepItem()) }
        for item in workspaceMenuItems() { menu.addItem(item) }
        if cat.isWorkspace { menu.addItem(.separator()) }
        menu.addItem(makeClearItem())
        return menu
    }

    /// The menu of the cat, with what the folded shelf has no buttons for.
    func makePocketMenu() -> ActionMenu {
        let menu = makeShelfMenu()
        menu.insertItem(ActionMenuItem(title: "ペースト") { [weak self] in self?.paste() }, at: 0)
        menu.insertItem(ActionMenuItem(title: "隠す") { [weak self] in self?.onHide?() }, at: 1)
        menu.insertItem(.separator(), at: 2)
        return menu
    }

    /// The menu of one item, made anew each time. A missing original cannot be shown in Finder.
    func menu(for id: ShelfItem.ID) -> NSMenu? {
        let cats = otherCats()
        let items = shelf.refreshedInOrder(cats.isEmpty ? [id] : dragTarget(from: id).ids)
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        let menu = NSMenu()
        let reveal = ActionMenuItem(title: "Finder に表示") { [shelf] in
            guard let current = shelf.refreshedItem(id: id), current.isAvailable else { return }
            NSWorkspace.shared.activateFileViewerSelecting([current.url])
        }
        reveal.isEnabled = item.isAvailable
        menu.autoenablesItems = false
        if item.original != nil {
            let open = ActionMenuItem(title: "開く") { [weak self] in self?.openOriginal(id) }
            open.isEnabled = item.isAvailable && item.identity != nil
            menu.addItem(open)
        }
        if item.supportsQuickLook {
            let preview = ActionMenuItem(title: "クイックルック") { [weak self] in self?.toggleQuickLook(id) }
            preview.isEnabled = item.canQuickLook
            menu.addItem(preview)
        }
        menu.addItem(reveal)
        if item.original != nil, item.identity?.isDirectory == false {
            let copy = ActionMenuItem(title: "ファイル名をコピー") { [weak self] in self?.copyName(id) }
            copy.isEnabled = item.isAvailable
            menu.addItem(copy)
        }
        if !cats.isEmpty {
            let offered = items.filter(\.isAvailable)
            let prefix = offered.count > 1 ? "選択分\(offered.count)件を" : ""
            menu.addItem(destinations(prefix + "別の作業場に移す", for: .move(offered), cats: cats, enabled: !offered.isEmpty))
            menu.addItem(destinations(prefix + "別の作業場にも置く", for: .copy(offered), cats: cats, enabled: !offered.isEmpty))
        }
        menu.addItem(ActionMenuItem(title: "シェルフから外す") { [weak cat] in cat?.remove([id]) })
        menu.addItem(.separator())
        if !cat.isWorkspace { menu.addItem(makeKeepItem()) }
        menu.addItem(makeClearItem())
        return menu
    }

    func pdfMenu(for file: FileResult) -> NSMenu? {
        let cats = otherCats()
        guard !cats.isEmpty else { return nil }
        let menu = NSMenu()
        menu.addItem(destinations("別の作業場に置く", for: .pdf(file), cats: cats))
        return menu
    }

    private func destinations(_ title: String, for transfer: CatTransfer, cats: [OtherCat], enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for cat in cats {
            menu.addItem(ActionMenuItem(title: cat.name) { [weak self] in
                self?.dismissNotices()
                cat.take(transfer)
            })
        }
        item.submenu = menu
        item.isEnabled = enabled
        return item
    }

    private func makeKeepItem() -> NSMenuItem {
        ActionMenuItem(title: ShelfFooter.keepTitle, isOn: { [weak cat] in cat?.keepsItems == true }) { [weak cat] in cat?.keepsItems.toggle() }
    }

    private func makeClearItem() -> NSMenuItem {
        ActionMenuItem(title: "シェルフを空にする", isAvailable: { [weak cat] in cat?.shelf.items.isEmpty == false }) { [weak cat] in cat?.clear() }
    }
}
