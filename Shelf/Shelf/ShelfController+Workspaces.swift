import AppKit

/// Where a cat is on the screen, and how large.
struct CatSpot {
    var x: CGFloat
    var scale: CGFloat
}

/// The cats beside the one in use: a workspace each, the outline for the next one, and the box (F33–F36).
extension ShelfController {
    /// How far the pointer can go from the cats that sit side by side before they go behind the one in use.
    private static let nearness: CGFloat = 80

    // MARK: The row

    private var others: [UUID] { cats.filter { $0 !== current }.map(\.id) }

    private var extras: [CatRow.Member] {
        store == nil ? [] : cats.count > 1 || !sleeping.isEmpty ? [.newcomer, .box] : [.newcomer]
    }

    /// Beside `point`, on the side where all cats have room.
    static func frame(besides others: Int, spread: Bool, at point: CGPoint, in bounds: CGRect) -> (frame: CGRect, toRight: Bool) {
        let frame = frame(for: PocketView.size, beside: point, gap: gap, in: bounds)
        guard others > 0 else { return (frame, true) }
        let width = PocketView.size.width / 2 + (spread ? CatRow.reach(of: others) : CatRow.stackReach(of: others))
        let room = (left: point.x - gap - bounds.minX, right: bounds.maxX - point.x - gap)
        let toRight = room.right >= width || room.right >= room.left
        let x = toRight ? point.x + gap : point.x - gap - PocketView.size.width
        return (CGRect(origin: CGPoint(x: x, y: frame.minY), size: frame.size).fitted(in: bounds), toRight)
    }

    /// Whether cats that reach this far from the middle of the one in use go to its right. They change sides only for room.
    private func isRoomier(onRight toRight: Bool, for reach: CGFloat) -> Bool {
        guard let area, let middle = pocketPanel?.frame.midX else { return toRight }
        let (left, right) = (middle - area.minX, area.maxX - middle)
        let (here, there) = toRight ? (right, left) : (left, right)
        return here >= reach || here >= there ? toRight : !toRight
    }

    func openRow(onLeft: Bool, width: CGFloat) -> CatRow {
        .open(cats.map(\.id), using: current.id, extras: extras, onLeft: onLeft, width: width)
    }

    /// The row under the open shelf. Near the edge of the screen the outline and the box are at the other end, and only
    /// after that the cats move.
    func openRow(around cat: inout CGRect, in area: CGRect) -> CatRow {
        var row = openRow(onLeft: false, width: area.width)
        if cat.midX + row.right > area.maxX {
            let other = openRow(onLeft: true, width: area.width)
            if cat.midX + other.left >= area.minX { row = other }
        }
        guard !row.places.isEmpty else { return row }
        let x = max(min(cat.midX, area.maxX - row.right), area.minX - row.left)
        cat.origin.x = (x - cat.width / 2).rounded()
        return row
    }

    /// Where every cat is now.
    var spots: [CatRow.Member: CatSpot] {
        guard isVisible, let pocketPanel else { return [:] }
        let x = pocketPanel.frame.midX
        var spots = company == .none ? [:] : row.places.mapValues { CatSpot(x: x + $0, scale: PocketView.smallScale) }
        spots[.cat(current.id)] = CatSpot(x: x, scale: 1)
        return spots
    }

    /// Puts the other cats where they belong beside the one in use.
    func placeCompany(_ openRow: CatRow? = nil) {
        guard let pocketPanel else { return }
        let middle = pocketPanel.frame.midX
        switch company {
        case .none: return
        case .stacked(let toRight):
            guard !others.isEmpty else { return dismissCompany() }
            row = .stacked(others, toRight: toRight)
        case .spread(let toRight):
            guard !others.isEmpty, let area else { return dismissCompany() }
            row = .spread(others, toRight: toRight, room: toRight ? area.maxX - middle : middle - area.minX)
        case .open: if let openRow { row = openRow }
        }
        guard !row.places.isEmpty else { return }
        let rowPanel = rowPanel ?? makeRowPanel(beside: pocketPanel)
        updateCompany()
        rowPanel.row.arrange(row, cats.map { cat in
            // In the stack there is only room for the name of the one in use.
            let isNamed = cats.count > 1 && (cat === current || !row.isStacked)
            return CatRowView.Resident(id: cat.id, small: cat === current ? nil : small(of: cat), tag: isNamed ? tag(of: cat) : nil)
        })
        motion.place(rowPanel, at: CGRect(origin: CGPoint(x: middle + row.left.rounded() - CatRowView.margin, y: pocketPanel.frame.minY - CatRowView.below),
                                          size: CatRowView.size(for: row)))
    }

    /// Brings the other cats out from behind the one in use, or lets them move from where they were.
    func showCompany(from before: [CatRow.Member: CatSpot] = [:]) {
        guard company != .none, !row.places.isEmpty, let rowPanel, let pocketPanel else { return }
        if case .spread = company { watchPointer() } else { watch = nil }
        let after = spots
        func glide(_ view: NSView, _ member: CatRow.Member, around anchor: NSPoint) {
            guard let now = after[member] else { return }
            let old = before[member] ?? CatSpot(x: now.x, scale: now.scale * 0.3)
            view.glide(from: old.x - now.x, size: view is NameTag ? 1 : old.scale / now.scale, around: anchor)
        }
        if !before.isEmpty, let pocket = viewController?.pocket {
            pocketPanel.displayIfNeeded()
            glide(pocket, .cat(current.id), around: NSPoint(x: pocket.frame.width / 2, y: pocket.floor))
        }
        guard rowPanel.isVisible, !motion.isClosing(rowPanel) else { return motion.open(rowPanel) }
        guard !before.isEmpty else { return }
        rowPanel.displayIfNeeded()
        for member in after.keys {
            for picture in rowPanel.row.pictures(of: member) { glide(picture.view, member, around: picture.anchor) }
        }
    }

    /// Puts the other cats behind the folded one in use, where they are out of the way.
    func stackCompany(from before: [CatRow.Member: CatSpot]? = nil) {
        let before = before ?? spots
        var side = true
        if case .spread(let toRight) = company { side = toRight }
        company = .stacked(toRight: isRoomier(onRight: side, for: CatRow.stackReach(of: others.count)))
        placeCompany()
        showCompany(from: before)
    }

    /// Something is being dragged, so the cats behind the one in use come out to take it (F35, F37).
    func spreadCompany() {
        guard isVisible, case .stacked(let toRight) = company else { return }
        let before = spots
        company = .spread(toRight: isRoomier(onRight: toRight, for: CatRow.reach(of: others.count)))
        placeCompany()
        showCompany(from: before)
    }

    func dismissCompany() {
        watch = nil
        guard company != .none else { return }
        finishNaming()
        company = .none
        if let rowPanel, rowPanel.isVisible, !motion.isClosing(rowPanel) { motion.close(rowPanel) }
    }

    /// What the outline and the box say follows what the cats have.
    func updateCompany() {
        guard let view = rowPanel?.row else { return }
        view.newcomer.title = takesOver ? "作業場にする" : "新しい作業場"
        view.newcomer.isEnabled = canRegister
        view.newcomer.toolTip = canRegister
            ? takesOver ? "いま広げている項目を作業場に移す" : "空の作業場を作る" : "受信が終わると、作業場にできます"
        view.box.sleepers = sleeping.map(\.coat)
    }

    func resetCompanyDrag() { cats.forEach { $0.resetDrag() } }

    func isCompany(at point: CGPoint) -> Bool {
        guard company != .none, let rowPanel, rowPanel.isVisible else { return false }
        return rowPanel.row.view(at: point) != nil
    }

    /// The picture of a cat that takes a drop at `point`.
    func target(at point: CGPoint) -> DropTargetView? {
        if company != .none, let id = rowPanel?.row.cat(at: point), let cat = cats.first(where: { $0.id == id }), cat !== current {
            return cat.small
        }
        return viewController?.pocket
    }

    private func makeRowPanel(beside pocketPanel: PocketPanel) -> CatRowPanel {
        let panel = CatRowPanel(pocket: pocketPanel)
        panel.row.newcomer.onPress = { [weak self] in self?.register() }
        panel.row.box.onPress = { [weak self] in self?.toggleBox() }
        panel.row.box.accepts = { [weak self] id in self?.cats.first { $0.id == id }.map { $0.isWorkspace && $0.reader.pendingFileCount == 0 } ?? false }
        panel.row.box.onCat = { [weak self] id in
            if let cat = self?.cats.first(where: { $0.id == id }) { self?.rest(cat) }
        }
        panel.onResign = { [weak self] in self?.finishNaming() }
        rowPanel = panel
        return panel
    }

    /// The picture of a cat that is not in use.
    private func small(of cat: Cat) -> PocketView {
        let small = cat.small
        guard small.onPress == nil else { return small }
        small.onPress = { [weak self, weak cat] in if let cat { self?.use(cat) } }
        small.onDrop = { [weak self, weak cat] board in
            guard let self, let cat else { return false }
            return content(of: cat).receive(board)
        }
        small.acceptsItems = { [weak self, weak cat] ids in cat.map { self?.canMove(ids, to: $0) == true } ?? false }
        small.onItems = { [weak self, weak cat] items in cat.map { self?.move(items, to: $0) == true } ?? false }
        small.onTargeted = { [weak self] in self?.spreadLater() }
        small.papers.onDragOut = { [weak self, weak cat, weak small] event in
            guard let self, let cat, let small else { return }
            content(of: cat).dragEverything(from: small, event: event)
        }
        // Only the big one moves all of them.
        small.face.onDrag = { [weak self, weak cat] event in if let cat, cat.isWorkspace { self?.carry(cat, event: event) } }
        if cat.isWorkspace {
            let menu = NSMenu()
            menuItems(for: cat).forEach(menu.addItem)
            small.menu = menu
        }
        cat.updateSmall()
        return small
    }

    private func tag(of cat: Cat) -> NameTag {
        let tag = cat.tag
        tag.hint = cat === current && cat.isWorkspace ? "クリックで名前を変える" : ""
        if tag.onPress == nil {
            tag.onPress = { [weak self, weak cat] in
                guard let self, let cat else { return }
                cat === current ? rename(cat) : use(cat)
            }
        }
        return tag
    }

    // MARK: Leaving

    /// The cats go back behind the one in use when the pointer has turned away. Looking at the place of the pointer now and
    /// then needs no permission, and it ends with the row.
    private func watchPointer() {
        lastNear = ProcessInfo.processInfo.systemUptime
        guard watch == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookForPointer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    func lookForPointer(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard case .spread = company, let pocketPanel else { return watch = nil }
        let cat = pocketPanel.frame
        let zone = CGRect(x: cat.midX + row.left, y: cat.minY, width: row.right - row.left, height: cat.height)
            .insetBy(dx: -Self.nearness, dy: -Self.nearness)
        let isBusy = isForDrag || delivery != nil || carrying != nil || naming != nil || NSEvent.pressedMouseButtons != 0
            // The menu of a cat is open.
            || RunLoop.main.currentMode == .eventTracking
        if isBusy || zone.contains(pointer()) {
            lastNear = time
        } else if time - lastNear >= waits.row {
            stackCompany()
        }
    }

    // MARK: Sorting (F35)

    /// For a drag that has come over one of the cats. They change places only when AppKit is done with telling so.
    private func spreadLater() {
        DispatchQueue.main.async { [weak self] in self?.spreadCompany() }
    }

    /// A shaken row goes after showing the result, whichever cat took the drop.
    func didReceive(on cat: Cat) {
        isForDrag = false
        guard case .spread = company else { return }
        delivery = Task { [weak self, weak cat, waits] in
            while let cat, cat.reader.pendingFileCount > 0 {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
            }
            try? await Task.sleep(for: .seconds(waits.delivered))
            guard !Task.isCancelled, let self else { return }
            delivery = nil
            if case .spread = company, cameForDrag, hasNothingToShow { hide() }
        }
    }

    // MARK: From one cat to another (F37)

    private func owner(of ids: [ShelfItem.ID]) -> Cat? {
        cats.first { cat in cat.shelf.items.contains { ids.contains($0.id) } }
    }

    func canMove(_ ids: [ShelfItem.ID], to cat: Cat) -> Bool { owner(of: ids).map { $0 !== cat } ?? false }

    /// Lets another cat have the items, after the ones that it has. Returns whether it got any.
    @discardableResult
    func move(_ offered: [ShelfItem], to cat: Cat) -> Bool {
        let ids = offered.map(\.id)
        guard let source = owner(of: ids), source !== cat, cats.contains(where: { $0 === cat }) else { return false }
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
            result = take(items, as: copies, from: source, to: cat)
        } catch {
            content(of: source).failure = ShelfNotice(failedToMove: WriteFailure(error))
            return false
        }
        content(of: cat).confirmMove(result)
        // Until the list on the disk has the copies, only the files before them would be found after a crash.
        if save() { source.handedOut.discard(items.compactMap(\.generatedFile)) }
        hideLaterIfEmpty(source, forUndo: false)
        didReceive(on: cat)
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
    private var takesOver: Bool { current === hand && !hand.shelf.items.isEmpty }
    private var canRegister: Bool { store != nil && current.reader.pendingFileCount == 0 }

    private var names: [String] { cats.compactMap(\.workspace?.name) + sleeping.map(\.name) }

    /// Makes a workspace and lets the user give it another name.
    @discardableResult
    func register() -> Cat? {
        guard let store, canRegister else { return nil }
        // Registering the whole shelf also keeps the cards of originals that cannot be reached (F33).
        let items = takesOver ? hand.shelf.refreshedItems(hand.shelf.items.map(\.id)).filter {
            $0.generatedFile?.isAvailable != false
        } : []
        let taken = cats.compactMap(\.workspace?.coat) + sleeping.map(\.coat)
        let workspace = Workspace(name: Workspace.suggestedName(for: items, besides: names), coat: .next(besides: taken))
        let cat = Cat(workspace, storage: store.storage(for: workspace.id), grace: waits.handedOut)
        connect(cat)
        do {
            let copies = try copies(of: items, for: cat)
            if !items.isEmpty {
                finishRemoval(of: hand)
                _ = take(items, as: copies, from: hand, to: cat)
                hand.handedOut.discard(items.compactMap(\.generatedFile))
            }
        } catch {
            content(of: hand).failure = ShelfNotice(failedToRegister: WriteFailure(error))
            return nil
        }
        var before = spots
        before[.cat(cat.id)] = before[.newcomer]
        cats.append(cat)
        use(cat, from: before)
        save()
        rename(cat)
        return cat
    }

    /// Lets the user type the name under the cat. The app in front stays there (P2).
    func rename(_ cat: Cat) {
        guard cat.isWorkspace, isVisible else { return }
        // A cat behind the one in use shows its name only under the open shelf.
        if company == .none || cat.tag.superview == nil { open() }
        guard let rowPanel, rowPanel.isVisible, cat.tag.window === rowPanel else { return }
        let hadKeys = panel?.isKeyWindow == true
        rowPanel.canTakeKeyboard = true
        // As for the shelf, makeKey() alone can leave the keys in the other app.
        rowPanel.makeKeyAndOrderFront(nil)
        cat.tag.edit { [weak self, weak cat, weak rowPanel] name in
            if let name, let cat {
                cat.rename(name)
                self?.saveLater()
            }
            guard let rowPanel, rowPanel.isKeyWindow else { return }
            if hadKeys, let content = self?.viewController {
                content.takeKeyboard()
                rowPanel.canTakeKeyboard = false
            } else {
                rowPanel.releaseKeyboard()
            }
        }
    }

    private var naming: NameTag? {
        guard let rowPanel, rowPanel.canTakeKeyboard else { return nil }
        return cats.lazy.map(\.tag).first { $0.isEditing }
    }

    func finishNaming() { naming?.finishEditing() }

    /// The next cat after the last one is the first again.
    func switchCat(by step: Int) {
        guard cats.count > 1, let index = cats.firstIndex(where: { $0 === current }) else { return }
        use(cats[(index + step + cats.count) % cats.count])
    }

    func menuItems(for cat: Cat) -> [NSMenuItem] {
        guard cat.isWorkspace else { return [] }
        let delete = ActionMenuItem(title: "作業場をなくす", isAvailable: { [weak cat] in cat?.isEmpty == true }) { [weak self, weak cat] in
            if let cat { self?.delete(cat) }
        }
        delete.toolTip = "シェルフを空にすると選べます"
        return [
            ActionMenuItem(title: "名前を変える") { [weak self, weak cat] in if let cat { self?.rename(cat) } },
            ActionMenuItem(title: "箱で休ませる", isAvailable: { [weak cat] in cat?.reader.pendingFileCount == 0 }) { [weak self, weak cat] in
                if let cat { self?.rest(cat) }
            },
            delete,
        ]
    }

    /// Does away with an empty workspace. Its folder goes when the app quits, as what was handed over can still be read.
    func delete(_ cat: Cat) {
        guard cat.isWorkspace, cat.isEmpty else { return }
        finishRemoval(of: cat)
        leave(cat)
        save()
    }

    /// Takes a cat out of the row. The one before it follows on the shelf.
    private func leave(_ cat: Cat) {
        guard let index = cats.firstIndex(where: { $0 === cat }), index > 0 else { return }
        finishNaming()
        let before = spots
        cats.remove(at: index)
        if cat === current { return use(cats[index - 1], opening: false, from: before) }
        if isOpen, let area { placeShelf(in: area) } else { placeCompany() }
        showCompany(from: before)
    }

    // MARK: The box (F36)

    /// Lets the cat of finished work sleep. It remembers what it has, but holds on to no original.
    func rest(_ cat: Cat) {
        guard cat.isWorkspace, cat.reader.pendingFileCount == 0, cats.contains(where: { $0 === cat }) else { return }
        cat.content?.cancelZIPCreation()
        sleeping.append(cat)
        leave(cat)
        cat.rest()
        updateCompany()
        if let content = viewController, content.cover != nil { showBox(in: content) }
        save()
    }

    /// Wakes a cat, which comes last in the row.
    func wake(_ id: UUID) {
        guard let index = sleeping.firstIndex(where: { $0.id == id }) else { return }
        var before = spots
        before[.cat(id)] = before[.box]
        let cat = sleeping.remove(at: index)
        cat.wake()
        connect(cat)
        cats.append(cat)
        use(cat, from: before)
        save()
    }

    func toggleBox() {
        guard let content = viewController, isOpen else { return }
        finishNaming()
        guard content.cover == nil else { return content.cover = nil }
        showBox(in: content)
    }

    private func showBox(in content: ShelfViewController) {
        let view = SleepingCatsView(resting.map { entry in
            SleepingCatsView.Sleeper(id: entry.workspace.id, name: entry.workspace.name, coat: entry.workspace.coat,
                                     count: entry.items.count, since: entry.workspace.restingSince ?? .now)
        }) { [weak content] in content?.cover = nil }
        view.onWake = { [weak self] id in self?.wake(id) }
        content.cover = view
    }

    /// Starts the drag that takes a small cat to the box.
    private func carry(_ cat: Cat, event: NSEvent) {
        let small = cat.small
        let writer = NSPasteboardItem()
        writer.setString(cat.id.uuidString, forType: CatDragSource.type)
        let item = NSDraggingItem(pasteboardWriter: writer)
        let image = CatHead(coat: cat.coat).image(scale: PocketView.smallScale)
        let point = small.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - image.size.width / 2, y: point.y - image.size.height / 2,
                                     width: image.size.width, height: image.size.height), contents: image)
        let source = CatDragSource(id: cat.id) { [weak self, weak small] in
            small?.alphaValue = 1
            self?.carrying = nil
        }
        carrying = source
        small.alphaValue = 0.3
        small.beginDraggingSession(with: [item], event: event, source: source)
    }

    // MARK: Until the next start (F34)

    /// What the shelf reports about the cat besides its items.
    func connect(_ content: ShelfViewController, of cat: Cat) {
        if cat.isWorkspace { content.pocket.title = cat.title }
        content.workspaceMenuItems = { [weak self, weak cat] in cat.flatMap { self?.menuItems(for: $0) } ?? [] }
        if store != nil { content.onSwitch = { [weak self] step in self?.switchCat(by: step) } }
        content.onConfirm = { [weak self, weak cat] text in
            if let cat, cat !== self?.current { cat.small.confirm(text) }
        }
        content.onStatus = { [weak cat] in cat?.updateSmall() }
        content.acceptsItems = { [weak self, weak cat] ids in cat.map { self?.canMove(ids, to: $0) == true } ?? false }
        content.onItems = { [weak self, weak cat] items in cat.map { self?.move(items, to: $0) == true } ?? false }
        content.otherCats = { [weak self, weak cat] in
            guard let self, let cat else { return [] }
            // The open row keeps the hand first, then the workspaces in this order.
            let numberWorkspaces = Set(cats.map(\.name)).count != cats.count
            return cats.enumerated().compactMap { index, other in
                guard other !== cat else { return nil }
                let name = numberWorkspaces && other.isWorkspace ? "作業場\(index)「\(other.name)」" : other.name
                return (name, { [weak self, weak other] items in if let other { self?.move(items, to: other) } })
            }
        }
        content.pocket.onTargeted = { [weak self] in self?.spreadLater() }
        content.onCover = { [weak self] in self?.rowPanel?.row.box.isOpen = self?.viewController?.cover != nil }
        if cat === hand, store?.hasUnreadList == true { content.failure = .unreadWorkspaces }
    }

    /// Brings back the workspaces of the last run. It does not wait for the originals.
    func loadWorkspaces() {
        guard let store else { return }
        let contents = store.load()
        store.cleanUp(keeping: contents)
        for entry in contents.entries {
            let cat = Cat(entry, storage: store.storage(for: entry.workspace.id), grace: waits.handedOut)
            guard entry.workspace.restingSince == nil else {
                sleeping.append(cat)
                continue
            }
            connect(cat)
            cats.append(cat)
        }
        current = cats.first { $0.id == contents.current } ?? hand
        if store.needsRecovery { saveLater() }
    }

    private var contents: WorkspaceStore.Contents {
        WorkspaceStore.Contents(current: current.workspace?.id, entries: cats.compactMap(\.entry) + resting)
    }

    /// Several changes in a row are written once.
    func saveLater() {
        guard store != nil, !savesLater else { return }
        savesLater = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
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
                for cat in cats where cat.content?.failure == saveProblem { cat.content?.failure = nil }
            }
            saveProblem = nil
            hasToldSaveProblem = false
            return true
        } catch {
            saveProblem = ShelfNotice(failedToSaveWorkspaces: WriteFailure(error))
            if reporting { showSaveProblem() }
            return false
        }
    }

    /// A delayed write can fail after the user has put the shelf away.
    func showSaveProblem() {
        guard let saveProblem, !hasToldSaveProblem, isVisible, let viewController else { return }
        hasToldSaveProblem = true
        viewController.failure = saveProblem
    }

    /// Writes down what is left to write, and deletes the files that no workspace has any more.
    func finishWorkspaces() {
        if save(reporting: false) { store?.cleanUp(keeping: contents) }
    }
}
