import AppKit

/// Where a cat is on the screen, and how large.
struct CatSpot {
    var x: CGFloat
    var elevation: CGFloat = 0
    var scale: CGFloat
}

/// The cats beside the one in use: a workspace each, the outline for the next one, and the box (F33–F36).
extension ShelfController {
    /// How far the pointer can go from the cats that sit side by side before they go behind the one in use.
    private static let nearness: CGFloat = 80
    /// How long they stay after that.
    private static let patience: TimeInterval = 0.8

    // MARK: The row

    private var others: [UUID] { cats.filter { $0 !== current }.map(\.id) }

    private var extras: [CatRow.Member] {
        workspaces.store == nil ? [] : cats.count > 1 || !workspaces.sleeping.isEmpty ? [.newcomer, .box] : [.newcomer]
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
        if row.width > area.width || cat.midX + row.right > area.maxX {
            let other = openRow(onLeft: true, width: area.width)
            // At minimum spacing the last cheek can extend past its place. Keep the column
            // on the side where the whole row fits, even if the cat in use has to move.
            if row.width > area.width, other.width < row.width {
                row = other
            } else if other.width <= area.width, cat.midX + other.left >= area.minX {
                row = other
            }
        }
        guard !row.places.isEmpty else { return row }
        let x = max(min(cat.midX, area.maxX - row.right), area.minX - row.left)
        cat.origin.x = (x - cat.width / 2).rounded()
        return row
    }

    var spots: [CatRow.Member: CatSpot] {
        guard isVisible, let pocketPanel else { return [:] }
        let x = pocketPanel.frame.midX
        var spots = [CatRow.Member.cat(current.id): CatSpot(x: x, scale: 1)]
        if company != .none {
            for (member, offset) in row.places {
                let scale = member == .newcomer ? NewcomerView.scale : PocketView.smallScale
                spots[member] = CatSpot(x: x + offset, elevation: member.elevation, scale: scale)
            }
        }
        return spots
    }

    /// Whether the other cats are on the left of the folded one in use.
    private var isCompanyOnLeft: Bool {
        switch company {
        case .stacked(let toRight), .spread(let toRight): !toRight && !others.isEmpty
        case .none, .open: false
        }
    }

    /// Puts the other cats where they belong beside the one in use.
    func placeCompany(_ openRow: CatRow? = nil) {
        guard let pocketPanel else { return }
        resetMagnification()
        pocketPanel.pocket.hidesOnRight = isCompanyOnLeft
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
            let old = before[member] ?? CatSpot(x: now.x, elevation: now.elevation, scale: now.scale * 0.3)
            view.glide(from: old.x - now.x, dy: old.elevation - now.elevation, size: view is NameTag ? 1 : old.scale / now.scale, around: anchor)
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
        viewController?.updatePDFHelp()
        guard let view = rowPanel?.row else { return }
        let takesOver = workspaces.takesOver
        let canRegister = workspaces.canRegister
        view.newcomer.setAccessibilityLabel(takesOver ? "作業場にする" : "新しい作業場")
        view.newcomer.isEnabled = canRegister
        view.newcomer.toolTip = canRegister
            ? takesOver ? "いま広げている項目を作業場に移す" : "空の作業場を作る" : "受信が終わると、作業場にできます"
        view.box.sleepers = workspaces.sleeping.map(\.coat)
    }

    func resetCompanyDrag() { views.values.forEach { $0.small?.resetDrag() } }

    func isCompany(at point: CGPoint) -> Bool {
        guard company != .none, let rowPanel, rowPanel.isVisible else { return false }
        return rowPanel.row.view(at: point) != nil
    }

    /// The picture of a cat that takes a drop at `point`.
    func target(at point: CGPoint) -> PocketView? {
        if company != .none, let row = rowPanel?.row {
            let small = row.dropTarget(at: point)
            // The pointer can be on the shadow just below the chin, outside the clickable picture.
            if small?.isTrackingDrag == true { return small }
            if let hit = row.view(at: point) {
                if hit is NameTag { return nil }
                if viewController?.pocket.isTrackingDrag != true { return small }
            }
        }
        return contains(point) ? viewController?.pocket : nil
    }

    private func makeRowPanel(beside pocketPanel: PocketPanel) -> CatRowPanel {
        let panel = CatRowPanel(pocket: pocketPanel)
        panel.row.design = catDesign
        panel.row.newcomer.onPress = { [weak self] in self?.register() }
        panel.row.box.onPress = { [weak self] in self?.toggleBox() }
        panel.row.box.accepts = { [weak self] id in self?.cats.first { $0.id == id }?.canRest == true }
        panel.row.box.onCat = { [weak self] id in
            if let cat = self?.cats.first(where: { $0.id == id }) { self?.rest(cat) }
        }
        panel.onResign = { [weak self] in self?.finishNaming() }
        rowPanel = panel
        return panel
    }

    /// The picture of a cat that is not in use.
    func small(of cat: Cat) -> PocketView {
        if let small = views[cat.id]?.small { return small }
        let small = PocketView(coat: cat.coat, isSmall: true)
        small.design = catDesign
        small.dragHint = cat.isWorkspace ? "箱へドラッグすると休む" : ""
        small.show(cat.status)
        small.onPress = { [weak self, weak cat] in if let cat { self?.use(cat) } }
        accept(on: small, for: cat)
        small.onTargeted = { [weak self] in self?.spreadLater() }
        small.papers.onDragOut = { [weak self, weak cat, weak small] event in
            guard let self, let cat, let small else { return }
            dragSession.takeOut(cat.shelf.items.map(\.id), of: cat, scope: .all, from: small, event: event) { small.sheet(for: $0.id)?.paper }
        }
        // Only the big one moves all of them.
        small.face.onDrag = { [weak self, weak cat] event in if let cat, cat.isWorkspace { self?.carry(cat, event: event) } }
        if cat.isWorkspace {
            let menu = NSMenu()
            menuItems(for: cat).forEach(menu.addItem)
            small.menu = menu
        }
        views[cat.id, default: CatViews()].small = small
        return small
    }

    func tag(of cat: Cat) -> NameTag {
        let tag = views[cat.id]?.tag ?? NameTag(cat.name)
        tag.hint = cat === current && cat.isWorkspace ? "クリックで名前を変える" : ""
        if tag.onPress == nil {
            views[cat.id, default: CatViews()].tag = tag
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
        lastNear = clock.now()
        if watch == nil { watchFurther() }
    }

    private func watchFurther() {
        watch = clock.after(0.2) { [weak self] in self?.lookForPointer() }
    }

    private func lookForPointer() {
        watch = nil
        guard case .spread = company, let pocketPanel else { return }
        let cat = pocketPanel.frame
        let zone = CGRect(x: cat.midX + row.left, y: cat.minY, width: row.width, height: cat.height)
            .insetBy(dx: -Self.nearness, dy: -Self.nearness)
        let isBusy = isForDrag || delivery != nil || carrying != nil || naming != nil || pressedMouseButtons() != 0
            // The menu of a cat is open.
            || RunLoop.main.currentMode == .eventTracking
        if isBusy || zone.contains(pointer()) {
            lastNear = clock.now()
        } else if clock.now() - lastNear >= Self.patience {
            return stackCompany()
        }
        watchFurther()
    }

    // MARK: Sorting (F35)

    /// Follow the pointer across the gaps, where AppKit has no drop target to notify.
    func followDrag(at point: CGPoint?, fromSource: Bool = false) {
        followsDrag = point != nil
        if point == nil {
            externalDrag = nil
            rowPanel?.row.hintPaper(at: nil)
        }
        // Our own source reports the end of the session. The monitor sees only mouse-up.
        guard point == nil, !fromSource, let view = rowPanel?.row, view.isMagnifying else {
            return magnifyCats(at: point)
        }
        // An outlined cat gets a drop or cancellation, however late. Only an entry that has
        // not arrived yet needs a timeout, as there may be no callback at all (§50.5).
        guard pocketPanel?.pocket.isTargeted != true, !view.hasDropTarget else { return }
        endMagnification = clock.after(0.2) { [weak self] in self?.magnifyCats(at: nil) }
    }

    func resetMagnification() {
        endMagnification = nil
        guard let pocketPanel else { return }
        rowPanel?.row.magnify(nil, beside: pocketPanel.pocket, animated: false)
    }

    private func magnifyCats(at point: CGPoint?) {
        endMagnification = nil
        guard company != .none, !row.isStacked, let pocketPanel, let rowPanel, isVisible else { return }
        if motion.reducesMotion() { return resetMagnification() }
        let frame = pocketPanel.frame
        var weights: [UUID: CGFloat]?
        if let point {
            // Ease back to the ordinary sizes when crossing the top or bottom of the row.
            let edge = min(point.y - frame.minY, frame.maxY - point.y)
            let x = point.x - frame.midX
            if edge > 0, x > row.left - Self.nearness, x < row.right + Self.nearness {
                let nearby = row.emphasis(at: x)
                weights = edge < 18 ? nearby.mapValues { $0 * edge / 18 } : nearby
            }
        }
        rowPanel.row.magnify(weights, beside: pocketPanel.pocket, animated: point == nil)
        if let externalDrag, externalDrag.hover == nil {
            rowPanel.row.hintPaper(at: point, excluding: externalDrag.exitedPaper)
        }
    }

    /// With shaking off, AppKit reports no position in the transparent space between cats.
    /// A slow crossing can take much longer than the interval between two updates.
    private func waitForNextCat() {
        guard rowPanel?.row.isMagnifying == true else { return }
        endMagnification = clock.after(1.0 / 15) { [weak self] in
            guard let self else { return }
            guard pressedMouseButtons() & 1 != 0 else {
                // As with a monitored mouse-up, leave room for a late entry on the paper.
                if rowPanel?.row.hasPaperHint == true { return followDrag(at: nil) }
                return magnifyCats(at: nil)
            }
            guard let frame = pocketPanel?.frame else { return magnifyCats(at: nil) }
            let point = pointer()
            guard point.y > frame.minY, point.y < frame.maxY else { return magnifyCats(at: nil) }
            magnifyCats(at: point)
            guard row.isBetweenCats(at: point.x - frame.midX) || rowPanel?.row.hasPaperHint == true else {
                return magnifyCats(at: nil)
            }
            waitForNextCat()
        }
    }

    /// The last target can still be told about an older drag after a new one has entered.
    private func trackExternalDrag(_ sequence: Int, _ phase: DropTargetView.ExternalDragPhase) {
        switch phase {
        case .entered:
            externalDrag = ExternalDrag(sequence: sequence, hover: DragHover(clock: clock, pressed: pressedMouseButtons))
            rowPanel?.row.hintPaper(at: nil)
        case .exited(let target, let previous):
            guard externalDrag?.sequence == sequence else { return }
            let point = pointer()
            let stationary = previous.map { abs($0.x - point.x) < 1 && abs($0.y - point.y) < 1 } ?? false
            if stationary { return trackExternalDrag(sequence, .ended) }
            // Esc and a moving drag can both exit over the paper that just grew (§91).
            // Don't outline it again, but keep looking for the next paper until AppKit reports an entry.
            let paper = rowPanel?.row.paperTarget(at: point)
            externalDrag?.exitedPaper = paper === target ? paper : nil
            externalDrag?.hover = nil
            if followsDrag { rowPanel?.row.hintPaper(at: point, excluding: externalDrag?.exitedPaper) }
        case .ended:
            guard externalDrag?.sequence == sequence else { return }
            externalDrag = nil
            rowPanel?.row.hintPaper(at: nil)
        }
    }

    /// For a drag that has come over one of the cats. They change places only when AppKit is done with telling so.
    private func spreadLater() {
        DispatchQueue.main.async { [weak self] in self?.spreadCompany() }
    }

    /// What can be dropped on a cat: things from other apps, and items of the other cats (F37). Both sizes and the open
    /// shelf take them alike. A small cat needs no shelf for that.
    private func accept(on target: DropTargetView, for cat: Cat) {
        target.onExternalDrag = { [weak self] sequence, phase in self?.trackExternalDrag(sequence, phase) }
        if let pocket = target as? PocketView {
            pocket.reducesMotion = { [weak self] in self?.motion.reducesMotion() ?? true }
            target.onDragLocation = { [weak self, weak pocket] point in
                pocket?.watchDrag(at: point)
                guard let self, !followsDrag else { return }
                if point == nil, pressedMouseButtons() & 1 != 0 { return waitForNextCat() }
                magnifyCats(at: point)
            }
        }
        target.onDrop = { [weak self, weak cat] board in cat.map { self?.receive(board, on: $0) == true } ?? false }
        target.acceptsFromCat = { [weak self, weak cat] source in
            guard let self, let cat else { return false }
            return workspaces.canTransfer(from: source, to: cat)
        }
        target.onCatDrop = { [weak self, weak cat] transfer, source in
            guard let self, let cat else { return false }
            return self.transfer(transfer, from: source, to: cat)
        }
    }

    private func receive(_ board: NSPasteboard, on cat: Cat) -> Bool {
        views[cat.id]?.content?.cover = nil
        // A late drop can find the row already hidden. Bring it back only if there is something to show.
        guard cat.receive(board) else {
            isForDrag = false
            if cat.failure == nil {
                if cameForDrag { canHideAfterEmptyDrop ? hide() : appear() }
            } else if !isVisible {
                // The notice opens the shelf itself only when the cats are visible.
                appear()
                use(cat)
            }
            return false
        }
        appear()
        didReceive(on: cat)
        return true
    }

    /// A shaken row goes after showing the result, whichever cat took the drop.
    private func didReceive(on cat: Cat) {
        isForDrag = false
        guard case .spread = company else { return }
        showDelivery(on: cat)
    }

    private func showDelivery(on cat: Cat?) {
        if let cat, cat.reader.pendingFileCount > 0 {
            delivery = clock.after(0.2) { [weak self, weak cat] in self?.showDelivery(on: cat) }
            return
        }
        delivery = clock.after(MainClock.confirmation) { [weak self] in
            guard let self else { return }
            delivery = nil
            if case .spread = company, cameForDrag, hasNothingToShow { hide() }
        }
    }

    // MARK: From one cat to another (F37)

    @discardableResult
    func transfer(_ transfer: CatTransfer, from source: Cat, to cat: Cat) -> Bool {
        guard workspaces.transfer(transfer, from: source, to: cat) else { return false }
        views[cat.id]?.content?.cover = nil
        if case .move = transfer {
            forgetCovers()
            hideLaterIfEmpty(source, forUndo: false)
        }
        didReceive(on: cat)
        return true
    }

    // MARK: Workspaces (F33)

    /// Makes a workspace and lets the user give it another name.
    @discardableResult
    func register() -> Cat? {
        finishNaming()
        let earlier = current
        var before = spots
        guard let cat = workspaces.register() else { return nil }
        connect(cat)
        forgetCovers()
        before[.cat(cat.id)] = before[.newcomer]
        showCurrent(insteadOf: earlier, opening: true, from: before)
        rename(cat)
        return cat
    }

    /// Lets the user type the name under the cat. The app in front stays there (P2).
    func rename(_ cat: Cat) {
        guard cat.isWorkspace, isVisible else { return }
        let tag = tag(of: cat)
        // A cat behind the one in use shows its name only under the open shelf.
        if company == .none || tag.superview == nil { open() }
        guard let rowPanel, rowPanel.isVisible, tag.window === rowPanel else { return }
        let hadKeys = panel?.isKeyWindow == true
        rowPanel.canTakeKeyboard = true
        // As for the shelf, makeKey() alone can leave the keys in the other app.
        rowPanel.makeKeyAndOrderFront(nil)
        tag.edit { [weak self, weak cat, weak rowPanel] name in
            if let name { cat?.rename(name) }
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
        return views.values.lazy.compactMap(\.tag).first { $0.isEditing }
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
            ActionMenuItem(title: "箱で休ませる", isAvailable: { [weak cat] in cat?.canRest == true }) { [weak self, weak cat] in
                if let cat { self?.rest(cat) }
            },
            delete,
        ]
    }

    // MARK: The box (F36)

    func delete(_ cat: Cat) { leave(cat, using: workspaces.delete) }
    func rest(_ cat: Cat) { leave(cat, using: workspaces.rest) }

    private func leave(_ cat: Cat, using operation: (Cat) -> Bool) {
        finishNaming()
        let earlier = current
        let before = spots
        guard operation(cat) else { return }
        cat.onChange = nil
        if cat === earlier {
            showCurrent(insteadOf: earlier, opening: false, from: before)
        } else {
            if isOpen, let area { placeShelf(in: area) } else { placeCompany() }
            showCompany(from: before)
        }
        views[cat.id] = nil
        forgetCovers()
        updateCompany()
        if let content = viewController, content.cover != nil { showBox(in: content) }
    }

    /// Wakes a cat, which comes last in the row.
    func wake(_ id: UUID) {
        finishNaming()
        let earlier = current
        var before = spots
        guard let cat = workspaces.wake(id) else { return }
        before[.cat(id)] = before[.box]
        connect(cat)
        showCurrent(insteadOf: earlier, opening: true, from: before)
    }

    func toggleBox() {
        guard let content = viewController, isOpen else { return }
        finishNaming()
        guard content.cover == nil else { return content.cover = nil }
        showBox(in: content)
    }

    private func showBox(in content: ShelfViewController) {
        let view = SleepingCatsView(workspaces.resting.map { entry in
            SleepingCatsView.Sleeper(id: entry.workspace.id, name: entry.workspace.name, coat: entry.workspace.coat,
                                     count: entry.items.count, since: entry.workspace.restingSince ?? .now)
        }) { [weak content] in content?.cover = nil }
        view.setDesign(catDesign)
        view.onWake = { [weak self] id in self?.wake(id) }
        content.cover = view
    }

    /// Starts the drag that takes a small cat to the box.
    private func carry(_ cat: Cat, event: NSEvent) {
        let small = small(of: cat)
        let writer = NSPasteboardItem()
        writer.setString(cat.id.uuidString, forType: CatDragSource.type)
        let item = NSDraggingItem(pasteboardWriter: writer)
        let image = CatHead(coat: cat.coat, design: catDesign).image(scale: PocketView.smallScale)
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

    // MARK: The open shelf

    /// What the shelf reports about the cat besides its items.
    func connect(_ content: ShelfViewController, of cat: Cat) {
        content.workspaceMenuItems = { [weak self, weak cat] in cat.flatMap { self?.menuItems(for: $0) } ?? [] }
        if workspaces.store != nil { content.onSwitch = { [weak self] step in self?.switchCat(by: step) } }
        for target in content.dropTargets { accept(on: target, for: cat) }
        content.otherCats = { [weak self, weak cat] in
            guard let self, let cat else { return [] }
            // The open row keeps the hand first, then the workspaces in this order.
            let numberWorkspaces = Set(cats.map(\.name)).count != cats.count
            return cats.enumerated().compactMap { index, other in
                guard other !== cat else { return nil }
                let name = numberWorkspaces && other.isWorkspace ? "作業場\(index)「\(other.name)」" : other.name
                return (name, { [weak self, weak cat, weak other] transfer in
                    if let cat, let other { self?.transfer(transfer, from: cat, to: other) }
                })
            }
        }
        content.pocket.onTargeted = { [weak self] in self?.spreadLater() }
        content.onCover = { [weak self] in self?.rowPanel?.row.box.isOpen = self?.viewController?.cover != nil }
    }
}
