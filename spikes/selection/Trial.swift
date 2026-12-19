import AppKit

enum Variant: String, CaseIterable {
    case current, order, reorder
}

@MainActor
final class Trial {
    let variant: Variant
    let manual: Bool
    let controller: ShelfController
    let panel: ShelfPanel
    let view: ShelfViewController
    var shelf: Shelf { controller.shelf }
    var drop: ShelfDropView { view.view.subviews.compactMap { $0 as? ShelfDropView }.first! }

    private(set) var orderedSelectionIDs: [UUID] = []
    private var preview: [UUID: String] = [:]
    private var invalidText: UUID?
    private let receiver = DeferredPromiseReceiver(names: ["失敗.txt", "後着.txt"])
    var started: (time: UInt64, items: [NSDraggingItem], source: ShelfDragSource)?

    init(_ variant: Variant, manual: Bool = false, size: CGSize = CGSize(width: 360, height: 244)) {
        self.variant = variant
        self.manual = manual
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        controller = ShelfController(storage: TemporaryStorage(root: root))
        panel = controller.makePanel()
        if variant != .current { panel.becomesKeyOnlyIfNeeded = true }
        view = controller.viewController!
        view.trial = self
        panel.setContentSize(size)
        panel.center()
        controller.onChange = { [weak self] in
            guard let self else { return }
            orderedSelectionIDs.removeAll { id in !shelf.items.contains { $0.id == id } }
            render()
            record("change")
        }
        view.view.layoutSubtreeIfNeeded()
    }

    func populate() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let url = "https://example.org/"
        for value in ["引用文", url, "<p>code</p>"] {
            board.clearContents()
            precondition(board.setString(value, forType: value == url ? .URL : .string))
            precondition(drop.onDrop!(board))
            let item = shelf.items.last!
            let data = try Data(contentsOf: item.url)
            if value == url {
                let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
                precondition(plist?["URL"] == url)
            } else {
                precondition(String(data: data, encoding: .utf8) == value)
            }
            preview[item.id] = value
        }
        let storage = controller.reader.storage
        let invalid = try storage.write(Data([0xff]), named: "文字化け.txt")
        invalidText = invalid.id
        let data = try Data(contentsOf: invalid.url)
        precondition(String(data: data, encoding: .utf8) == nil)
        let missing = GeneratedFile(url: storage.root.appendingPathComponent("不在.txt"))
        shelf.append([.generated(invalid, .text), .generated(missing, .text)])
        let reader = controller.reader
        precondition(reader.receivePromises([receiver]) { [shelf] items in shelf.append(items) })
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        view.view.layoutSubtreeIfNeeded()
    }

    func deliver() async throws {
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: controller.reader)
        render()
        record("received")
    }

    func finishPendingFixture() async {
        await receiver.deliver(to: controller.reader, error: CocoaError(.userCancelled))
    }

    func bind(_ cell: ShelfItemView) {
        guard variant != .current else { return }
        let origin = cell.view as! ShelfDragOriginView
        origin.onClick = { [weak self, weak cell] event in
            guard let self, let id = cell?.item?.id, !event.modifierFlags.contains(.control) else { return }
            if event.modifierFlags.contains(.command) {
                if let i = orderedSelectionIDs.firstIndex(of: id) { orderedSelectionIDs.remove(at: i) }
                else { orderedSelectionIDs.append(id) }
            } else {
                orderedSelectionIDs = [id]
            }
            render()
            record("click")
        }
        mark(cell)
    }

    private func mark(_ cell: ShelfItemView) {
        guard let item = cell.item else { return }
        let number = orderedSelectionIDs.firstIndex(of: item.id)
        cell.textField?.stringValue = (number.map { "\($0 + 1) " } ?? "") + item.name
        cell.textField?.textColor = number == nil ? (item.isAvailable ? .labelColor : .secondaryLabelColor) : .controlAccentColor
    }

    var selected: [ShelfItem] { orderedSelectionIDs.compactMap { id in shelf.items.first { $0.id == id } } }
    var targets: [ShelfItem] { selected.filter { $0.isAvailable && preview[$0.id] != nil } }

    private func description(_ item: ShelfItem) -> String {
        if !item.isAvailable { return "除外・見つかりません" }
        if let text = preview[item.id] { return text }
        return item.id == invalidText ? "除外・UTF-8 不正" : "除外・試料外"
    }

    private func render() {
        guard variant != .current else { return }
        for case let cell as ShelfItemView in view.collectionView.visibleItems() { mark(cell) }
        let tools = view.tools
        tools.subviews.forEach { $0.removeFromSuperview() }
        let height: CGFloat = orderedSelectionIDs.isEmpty ? 0 : 40 + CGFloat(orderedSelectionIDs.count) * 26
        let delta = height - view.toolsHeight.constant
        tools.isHidden = orderedSelectionIDs.isEmpty
        view.toolsHeight.constant = height
        if delta != 0 {
            var frame = panel.frame
            frame.origin.y -= delta
            frame.size.height += delta
            panel.setFrame(frame, display: manual)
        }
        guard !orderedSelectionIDs.isEmpty else { return }
        func label(_ title: String, y: CGFloat, width: CGFloat) {
            let text = NSTextField(labelWithString: title)
            text.font = .systemFont(ofSize: 12)
            text.frame = CGRect(x: 10, y: y, width: width, height: 20)
            text.lineBreakMode = .byTruncatingMiddle
            text.toolTip = title
            tools.addSubview(text)
        }
        func button(_ title: String, x: CGFloat, y: CGFloat, width: CGFloat, action: Selector, tag: Int = 0) {
            let button = FirstMouseButton(title: title, target: self, action: action)
            button.tag = tag
            button.frame = CGRect(x: x, y: y, width: width, height: 26)
            tools.addSubview(button)
        }
        let width = panel.frame.width
        label("選択 \(orderedSelectionIDs.count)件  処理対象 \(targets.count)件", y: height - 29, width: width - 174)
        button("全解除", x: width - 80, y: height - 30, width: 74, action: #selector(clear))
        if controller.reader.pendingFileCount > 0 {
            button("後着を受信", x: width - 176, y: height - 30, width: 96, action: #selector(receive(_:)))
        }
        for (i, item) in selected.enumerated() {
            let y = height - 56 - CGFloat(i * 26)
            label("\(i + 1)  \(item.name)  \(description(item))", y: y, width: width - 61)
            if variant == .reorder && i > 0 {
                button("↑", x: width - 50, y: y - 3, width: 43, action: #selector(moveUp(_:)), tag: i)
            }
        }
        view.view.layoutSubtreeIfNeeded()
    }

    @objc private func moveUp(_ sender: NSButton) {
        orderedSelectionIDs.swapAt(sender.tag, sender.tag - 1)
        render()
        record("move")
    }

    @objc private func clear() {
        orderedSelectionIDs.removeAll()
        render()
        record("clear")
    }

    @objc private func receive(_ sender: NSButton) {
        sender.isEnabled = false
        Task {
            do { try await deliver() }
            catch { fatalError("Delivery failed: \(error)") }
        }
    }

    func prepared(_ items: [NSDraggingItem], source: ShelfDragSource) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        if manual {
            record("drag=\(indices(source.itemIDs))")
            return false
        }
        precondition(started == nil, "duplicate drag")
        started = (now, items, source)
        return true
    }

    private func indices(_ ids: [UUID]) -> [Int] {
        ids.map { id in 1 + shelf.items.firstIndex { $0.id == id }! }
    }

    func record(_ message: String) {
        guard manual else { return }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        let line = "\(variant) \(message) front=\(front) key=\(panel.isKeyWindow) count=\(view.dragAllCount.stringValue) selected=\(indices(orderedSelectionIDs)) targets=\(indices(targets.map(\.id))) tools=\(!view.tools.isHidden && view.toolsHeight.constant > 0) \(view.promiseStatus.stringValue)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }

    func show() {
        panel.orderFrontRegardless()
        let top = NSScreen.screens[0].frame.maxY
        func center(_ target: NSView) -> String {
            let p = panel.convertPoint(toScreen: target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil))
            return "\(Int(p.x)),\(Int(top - p.y))"
        }
        let positions = shelf.items.indices.map { center(origin($0)) }
        record("panel \(panel.frame) CG items=\(positions) all=\(center(view.dragAll)) storage=\(controller.reader.storage.root.path)")
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [self] event in
            MainActor.assumeIsolated {
                let hit = view.view.hitTest(event.locationInWindow)
                record("\(event.type) \(event.locationInWindow) \(String(describing: hit.map { type(of: $0) }))")
                DispatchQueue.main.async { self.record("after \(event.type)") }
            }
            return event
        }
    }
}
