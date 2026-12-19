import AppKit

@MainActor
func event(_ type: NSEvent.EventType, in view: NSView, dx: CGFloat = 0, command: Bool = false) -> NSEvent {
    var point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    point.x += dx
    return NSEvent.mouseEvent(with: type, location: point, modifierFlags: command ? .command : [],
                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber,
                              context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
}

extension Trial {
    func cell(_ i: Int) -> ShelfItemView {
        view.collectionView.item(at: IndexPath(item: i, section: 0)) as! ShelfItemView
    }

    func origin(_ i: Int) -> ShelfDragOriginView { cell(i).view as! ShelfDragOriginView }

    func click(_ i: Int, command: Bool = false, dx: CGFloat = 0) {
        let item = origin(i)
        let before = orderedSelectionIDs
        item.mouseDown(with: event(.leftMouseDown, in: item, command: command))
        precondition(orderedSelectionIDs == before)
        if dx != 0 { item.mouseDragged(with: event(.leftMouseDragged, in: item, dx: dx, command: command)) }
        precondition(orderedSelectionIDs == before && started == nil)
        item.mouseUp(with: event(.leftMouseUp, in: item, dx: dx, command: command))
        precondition(started == nil)
    }

    func verifyDrag(_ expected: [ShelfItem], operation: NSDragOperation = []) {
        let drag = started!
        precondition(drag.source.itemIDs == expected.map(\.id))
        precondition(drag.items.map { $0.item as! URL } == expected.map(\.url))
        precondition(drag.items.allSatisfy { $0.draggingFrame.width > 0 && $0.imageComponents?.first?.contents != nil })
        started = nil
        view.dragOutEnded(drag.source, operation: operation)
    }
}

@MainActor
func replay() async throws {
    for variant in Variant.allCases {
        let trial = Trial(variant)
        let storage = trial.controller.reader.storage
        defer { storage.removeAll() }
        try await trial.populate()
        try await trial.replayEvents()
        if variant == .current { await trial.finishPendingFixture() }
    }
}

extension Trial {
    private func expect(_ ids: [UUID], _ step: String) {
        precondition(orderedSelectionIDs == ids && started == nil, "unexpected selection or drag: \(step)")
        precondition((view.toolsHeight.constant == 0) == ids.isEmpty)
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        precondition(front != Bundle.main.bundleIdentifier && !panel.isVisible)
        let order = selected.map(\.name)
        print(variant, step, "selection=\(order)", "all=\(view.dragAllCount.stringValue)", "front=\(front ?? "?")")
    }

    private func drag(_ origin: ShelfDragOriginView, dx: CGFloat, expected: [ShelfItem], operation: NSDragOperation = []) {
        let before = orderedSelectionIDs
        origin.mouseDown(with: event(.leftMouseDown, in: origin))
        precondition(orderedSelectionIDs == before && started == nil)
        origin.mouseDragged(with: event(.leftMouseDragged, in: origin, dx: dx))
        precondition(orderedSelectionIDs == before && started != nil)
        origin.mouseDragged(with: event(.leftMouseDragged, in: origin, dx: 8))
        let up = event(.leftMouseUp, in: origin)
        verifyDrag(expected, operation: operation)
        let ended = orderedSelectionIDs
        origin.mouseUp(with: up)
        precondition(orderedSelectionIDs == ended && started == nil)
        print(variant, "drag \(dx)pt", expected.map(\.name), "op=\(operation.rawValue)")
    }

    private func button(_ title: String, tag: Int = 0) -> NSButton? {
        view.tools.subviews.compactMap { $0 as? NSButton }.first { $0.title == title && $0.tag == tag }
    }

    func replayEvents() async throws {
        let items = shelf.items
        let ids = items.map(\.id)
        let first = variant == .current ? [] : [ids[0]]
        precondition(items.count == 5 && view.dragAllCount.stringValue == "4")
        precondition(view.promiseStatus.stringValue == "受信待ち 1件・失敗 1件")
        let a = origin(0)
        precondition(a.acceptsFirstMouse(for: nil))
        a.mouseDragged(with: event(.leftMouseDragged, in: a, dx: 20))
        a.mouseUp(with: event(.leftMouseUp, in: a))
        expect([], "stray drag/up")
        click(0, dx: 2.9)
        expect(first, "2.9 pt")
        for distance in [3.0, 3.1] {
            drag(origin(1), dx: distance, expected: [items[1]])
            expect(first, "cancel + up")
        }
        let b = origin(1)
        b.mouseDown(with: event(.leftMouseDown, in: b))
        b.mouseUp(with: event(.leftMouseUp, in: b, dx: 4))
        expect(first, "up outside threshold without drag")
        let menu = b.menu(for: event(.rightMouseDown, in: b))!
        precondition(menu.items.map(\.title) == ["Finder に表示", "シェルフから外す", "", "シェルフを空にする"])
        precondition(view.view.menu?.items.map(\.title) == ["シェルフを空にする"])
        expect(first, "item and background menu")
        drag(view.dragAll, dx: 4, expected: Array(items.prefix(4)))
        expect(first, "cancel all")

        let reused = cell(1)
        b.mouseDown(with: event(.leftMouseDown, in: b))
        reused.prepareForReuse()
        reused.item = items[2]
        b.mouseDragged(with: event(.leftMouseDragged, in: b, dx: 4))
        b.mouseUp(with: event(.leftMouseUp, in: b))
        if variant == .current && started != nil {
            verifyDrag([items[2]])
            print("current: stale press dragged the replacement after reuse")
        }
        expect(first, "reuse")
        reused.item = items[1]
        if variant != .current {
            b.mouseDown(with: event(.leftMouseDown, in: b))
            reused.prepareForReuse()
            b.mouseUp(with: event(.leftMouseUp, in: b))
            expect(first, "reuse then up")
            b.mouseDown(with: event(.leftMouseDown, in: b))
            reused.item = items[2]
            b.mouseUp(with: event(.leftMouseUp, in: b))
            expect(first, "rebind then up")
            reused.item = items[1]
            click(2)
            expect([ids[2]], "replace")
            click(0, command: true)
            click(1, command: true)
            expect([ids[2], ids[0], ids[1]], "append")
            click(0, command: true)
            expect([ids[2], ids[1]], "toggle off")
            click(0, command: true)
            if variant == .reorder {
                button("↑", tag: 2)!.performClick(nil)
            } else {
                precondition(button("↑", tag: 2) == nil)
                click(1, command: true)
                click(1, command: true)
            }
            expect([ids[2], ids[0], ids[1]], "correct order")
            precondition(shelf.items == items && cell(0).textField?.stringValue == "2 引用文.txt")
            for i in [3, 4] { click(i, command: true) }
            let ordered = [ids[2], ids[0], ids[1], ids[3], ids[4]]
            expect(ordered, "mixed")
            precondition(targets.map(\.id) == Array(ordered.prefix(3)) && view.dragAllCount.stringValue == "4")
            drag(origin(0), dx: 3, expected: [items[0]])
            drag(view.dragAll, dx: 3, expected: Array(items.prefix(4)))
            expect(ordered, "direct and all disregard selection order and tool exclusions")
            let text = view.tools.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\n")
            for value in ["選択 5件  処理対象 3件", "<p>code</p>", "引用文", "https://example.org/", "UTF-8 不正", "見つかりません"] {
                precondition(text.contains(value), "missing \(value)")
            }
            let missing = origin(4)
            missing.mouseDown(with: event(.leftMouseDown, in: missing))
            missing.mouseDragged(with: event(.leftMouseDragged, in: missing, dx: 3))
            missing.mouseUp(with: event(.leftMouseUp, in: missing))
            expect(ordered, "missing cannot start drag")
            try await deliver()
            expect(ordered, "late delivery")
            precondition(view.dragAllCount.stringValue == "5" && targets.map(\.id) == Array(ordered.prefix(3)))
            precondition(view.promiseStatus.stringValue == "受信完了・失敗 1件")
            button("全解除")!.performClick(nil)
            expect([], "clear selection")
            precondition(view.tools.isHidden && shelf.items.count == 6)
            click(0)
            click(2, command: true)
        }

        drag(origin(1), dx: 4, expected: [items[1]], operation: .copy)
        expect(variant == .current ? [] : [ids[0], ids[2]], "copy unselected")
        precondition(!shelf.items.contains(items[1]))
        let cross = origin(0)
        cell(0).isHovered = true
        let remove = cross.passThroughView as! NSButton
        let point = remove.convert(NSPoint(x: remove.bounds.midX, y: remove.bounds.midY), to: cross.superview)
        precondition(cross.hitTest(point) === remove)
        remove.performClick(nil)
        expect(variant == .current ? [] : [ids[2]], "remove selected with ×")
        precondition(!shelf.items.contains(items[0]))
        if variant != .current { precondition(cell(0).textField?.stringValue == "1 " + items[2].name) }
        let remaining = shelf.items.filter(\.isAvailable)
        drag(view.dragAll, dx: 3, expected: remaining, operation: .copy)
        expect([], "copy all")
        precondition(shelf.items == [items[4]])
        let background = view.view.menu!
        background.delegate?.menuNeedsUpdate?(background)
        precondition(background.items[0].isEnabled)
        background.performActionForItem(at: 0)
        precondition(shelf.items.isEmpty)
        expect([], "background clear")
        print("PASS", variant)
    }
}
