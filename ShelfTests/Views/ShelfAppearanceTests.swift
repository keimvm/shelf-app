import AppKit
import Testing
@testable import Shelf

/// What the shelf shows in every state, layout and display option.
@MainActor
final class ShelfAppearanceTests: ShelfAppearanceFixture {
    // MARK: Layout

    @Test(arguments: ShelfState.allCases)
    func everythingFitsInEachLayout(state: ShelfState) async throws {
        var window: NSWindow?
        let sample = try await ShelfSample(state, in: files.storage.root, clock: time.clock) { view in
            window = view.makeTestWindow()
            view.onSizeChange = { [weak view] in if let view { window?.setContentSize(view.panelSize) } }
            window?.setContentSize(view.panelSize)
        }
        for cardSize in ShelfLayout.CardSize.allCases {
            for columns in ShelfLayout.columnRange {
                sample.view.shelfLayout = ShelfLayout(columns: columns, cardSize: cardSize)
                window?.setContentSize(sample.view.panelSize)
                sample.view.view.layoutSubtreeIfNeeded()
                try check(sample, "\(state) \(columns) \(cardSize)")
            }
        }
        await sample.close()
        window?.close()
    }

    private func check(_ sample: ShelfSample, _ place: String) throws {
        let view = sample.view.view
        #expect(view.bounds.size == sample.view.panelSize, "\(place)")
        let cards = try #require(view.descendants(of: NSCollectionView.self).first)
        let strip = try #require(cards.enclosingScrollView)
        func isControl(_ part: NSView) -> Bool { part is NSButton || (part as? ShelfDragOriginView)?.drawsPlate == true }
        let parts = view.descendants(of: NSView.self).filter { part in
            guard !part.isHiddenOrHasHiddenAncestor, !part.visibleRect.isEmpty, !part.isDescendant(of: cards) else { return false }
            var parent = part.superview
            while let current = parent, current !== view {
                if isControl(current) { return false }
                parent = current.superview
            }
            return isControl(part) || part is NSTextField || part is NSImageView || part is NSTextView
                // The hint of an empty shelf is where the cards would be.
                || part === strip && !sample.shelf.items.isEmpty
        }
        func name(_ part: NSView) -> String { "\(place): \((part as? NSControl)?.stringValue ?? "") \(part.accessibilityLabel() ?? "") \(type(of: part))" }

        // Views no longer clip, so the visible rectangle can be larger than the bounds.
        let frames = try parts.map { part in
            let shown = part.convert(part.bounds.intersection(part.visibleRect), to: view)
            return try #require(part.superview).convert(part.alignmentRect(forFrame: part.frame), to: view)
                .intersection(shown).insetBy(dx: 0.5, dy: 0.5)
        }
        for (index, part) in parts.enumerated() {
            #expect(view.bounds.contains(frames[index]), "\(name(part))")
            for other in parts.indices.dropFirst(index + 1) {
                #expect(!frames[index].intersects(frames[other]), "\(name(part)) / \(name(parts[other]))")
            }
        }
        for (part, frame) in zip(parts, frames) where isControl(part) {
            let point = NSPoint(x: frame.midX, y: frame.midY)
            #expect(view.hitTest(view.convert(point, to: view.superview)) === part, "\(name(part))")
            #expect(part.accessibilityLabel()?.isEmpty == false, "\(name(part))")
            guard let button = part as? ShelfButton else { continue }
            #expect(button.frame.width >= button.intrinsicContentSize.width, "\(name(part))")
            if button.imagePosition == .imageOnly { #expect(button.toolTip?.isEmpty == false, "\(name(part))") }
        }

        let fields = view.descendants(of: NSTextField.self).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.isDescendant(of: cards) }
        for field in fields where !field.stringValue.isEmpty {
            let needed = field.sizeThatFits(NSSize(width: field.frame.width, height: .greatestFiniteMagnitude))
            if field.cell?.wraps == true || field.stringValue.contains("\n") {
                #expect(field.frame.height + 0.5 >= needed.height, "\(name(field))")
            }
            if field.cell?.wraps != true, field.frame.width + 0.5 < field.intrinsicContentSize.width {
                #expect(field.toolTip?.isEmpty == false, "\(name(field))")
            }
            // A short text for a small shelf keeps the full one at hand.
            if field.stringValue.contains("\n"), field.cell?.wraps != true {
                #expect(field.toolTip?.isEmpty == false && field.accessibilityLabel() == field.toolTip, "\(name(field))")
            }
            let parents = sequence(first: field as NSView, next: \.superview)
            #expect(parents.contains { isControl($0) || $0 is BackedStack } || sample.shelf.items.isEmpty, "\(name(field))")
        }

        for case let cell as ShelfItemView in cards.visibleItems() {
            let item = try #require(cell.item)
            #expect(cell.view.toolTip?.contains(item.name) == true && cell.view.accessibilityLabel()?.contains(item.name) == true)
            cell.isHovered = true
            #expect(cell.view.descendants(of: NSButton.self).allSatisfy { $0.accessibilityLabel()?.isEmpty == false })
            let status = cell.view.subviews.compactMap { $0 as? NSTextField }.filter { $0.stringValue == item.problem?.title }
            let controls = cell.view.subviews.filter { $0 is NSButton && !$0.isHidden } + status
            #expect(!controls.isEmpty)
            for (index, control) in controls.enumerated() {
                #expect(cell.view.bounds.contains(control.frame), "\(name(control))")
                for other in controls.dropFirst(index + 1) {
                    #expect(!control.frame.intersects(other.frame), "\(name(control)) / \(name(other))")
                }
            }
            cell.isHovered = false
            // Only the number of a selected card stays.
            #expect(cell.view.subviews.allSatisfy { $0.isHidden || !($0 is NSButton) || $0.accessibilityLabel()?.hasSuffix("を選択から外す") == true })
        }
    }

    // MARK: Results

    enum Operation: CaseIterable {
        case select, selectAll, tool, clearSelection, open, takeOut, dragResult, drop, remove, undo, hide
    }

    @Test(arguments: Operation.allCases, [false, true])
    func aResultEndsWhereTheNextOperationStarts(operation: Operation, failed: Bool) async throws {
        try fill()
        let file = shelf.items[1].id
        switch operation {
        case .open: try controller.cell(1).onSelect?(file, false)
        case .dragResult: try await controller.showHTMLResult()
        case .undo: cat.remove([file])
        default: break
        }
        if failed { try refusePaste() } else { succeed() }
        #expect(feedback == [failed ? Self.refused : Self.restored])
        switch operation {
        case .select: try controller.cell(1).onSelect?(file, true)
        case .selectAll: try controller.press("全選択")
        case .tool: try await controller.showText()
        case .clearSelection: try controller.press("選択解除")
        case .open: try controller.cell(1).onOpen?(file)
        case .takeOut: _ = try controller.drag(#require(try controller.cell(1).view as? ShelfDragOriginView))
        case .dragResult: _ = try controller.dragResult()
        case .drop:
            try drop([shelf.items[1].url])
        // The menu bar can do this as well.
        case .remove: cat.remove([file])
        case .undo: cat.undoRemoval()
        case .hide: controller.prepareToFold()
        }
        #expect(feedback.isEmpty)
    }

    @Test func aSuccessAndAFailureAreNeverShownTogether() throws {
        try fill()
        succeed()
        try refusePaste()
        #expect(feedback == [Self.refused])
        succeed()
        #expect(feedback == [Self.restored])
        try refusePaste()
        clipboard.board.setString("追加", forType: .string)
        try controller.press("ペースト")
        #expect(feedback == ["1件追加しました"])
    }

    @Test func onlyASuccessGoesAwayByItself() throws {
        try fill()
        succeed()
        time.advance(by: 1.5)
        #expect(feedback == [Self.restored])
        time.advance(by: 0.1)
        #expect(feedback.isEmpty)
        try refusePaste()
        time.advance(by: 3600)
        #expect(feedback == [Self.refused])
    }

    /// Each burst has its own count, even if another operation comes in between.
    @Test func promisedFilesAreNotReportedAsAdded() async throws {
        let receiver = DeferredPromiseReceiver(names: ["a.txt", "b.txt", "bad.txt", "late.txt"])
        try withPromisedFiles([receiver], on: clipboard.board) { try #require(try drop()) }
        for _ in 0..<2 {
            _ = try receiver.writeNextFile()
            receiver.deliverNext()
        }
        receiver.deliverNext(error: CocoaError(.fileWriteUnknown))
        await drainMainQueue()
        #expect(feedback == ["2件受信しました"])
        try paste("メモ")
        #expect(feedback == ["1件追加しました"])
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(shelf.items.map(\.name) == ["a.txt", "b.txt", "メモ.txt", "late.txt"])
        #expect(feedback == ["1件受信しました"])
    }

    @Test func interleavedDropsReportOnlyTheLastGroupOfFiles() async throws {
        let first = DeferredPromiseReceiver(names: ["a.txt", "c.txt", "d.txt"])
        let second = DeferredPromiseReceiver(names: ["b.txt"])
        for receiver in [first, second] {
            try withPromisedFiles([receiver], on: clipboard.board) { try #require(try drop()) }
        }
        for receiver in [first, second, first, first] {
            _ = try receiver.writeNextFile()
            receiver.deliverNext()
        }
        await drainMainQueue()
        #expect(shelf.items.map(\.name) == ["a.txt", "b.txt", "c.txt", "d.txt"])
        #expect(feedback == ["2件受信しました"])
    }

    /// Its arrival is not an operation of the user. Only the next one ends the reason for a failure.
    @Test func aPromisedFileLeavesTheFailureOfALaterPaste() async throws {
        let receiver = DeferredPromiseReceiver(names: ["late.txt"])
        try withPromisedFiles([receiver], on: clipboard.board) { try #require(try drop()) }
        try refusePaste()
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(shelf.items.map(\.name) == ["late.txt"])
        #expect(feedback == [Self.refused, "1件受信しました"])
        time.advance(by: MainClock.confirmation)
        #expect(feedback == [Self.refused])
    }

    // MARK: Drawing

    @Test func theBellAndBoxRedrawWhenTheCountOrCoverChanges() throws {
        // Capturing a bitmap draws even a view that never asked AppKit to update it.
        func check(_ view: NSView, at location: SourceLocation = #_sourceLocation, change: () -> Void) throws {
            let before = try pixels(view)
            let layer = try #require(view.layer, sourceLocation: location)
            layer.displayIfNeeded()
            try #require(!layer.needsDisplay(), sourceLocation: location)
            change()
            #expect(layer.needsDisplay(), sourceLocation: location)
            #expect(try pixels(view) != before, sourceLocation: location)
        }
        let pocket = PocketView()
        controller.view.addSubview(pocket)
        pocket.face.count = 1
        try check(pocket.face) { pocket.face.count = 2 }
        let box = CatBoxView()
        controller.view.addSubview(box)
        box.sleepers = [.kuro]
        try check(box) { box.isOpen = true }
        try check(box) { box.isOpen = false }
    }

    /// Measure from the straight edge to the flat center, independent of the backing scale.
    private func outline(of button: ShelfButton) throws -> (width: Int, contrast: Double) {
        let image = try bitmap(button)
        let y = image.pixelsHigh / 2
        let edge = try #require(image.colorAt(x: 0, y: y))
        let fill = try #require(image.colorAt(x: image.pixelsWide / 2, y: y))
        let width = (0..<(image.pixelsWide / 2)).prefix { image.colorAt(x: $0, y: y) != fill }.count
        // The outside edge can be translucent. Compare it on the same background in both settings.
        let background = Legibility.resolved(fill, in: button.effectiveAppearance)
        let line = Legibility.over(background, Legibility.resolved(edge, in: button.effectiveAppearance))
        return (width, Legibility.contrast(line, background))
    }

    @Test(arguments: ShelfLayout.CardSize.allCases, [NSAppearance.Name.aqua, .darkAqua])
    func theMarkTheSelectionAndBothLookDifferent(size: ShelfLayout.CardSize, look: NSAppearance.Name) throws {
        let card = ShelfCardPreview(frame: NSRect(origin: .zero, size: size.size))
        card.appearance = NSAppearance(named: look)
        defer { DisplayOption.simulate(nil) }
        for options in [Set<DisplayOption>(), [.contrast]] {
            DisplayOption.simulate(options)
            var looks: Set<Data> = []
            for (isMarked, isSelected) in [(false, false), (true, false), (false, true), (true, true)] {
                card.isMarked = isMarked
                card.isSelected = isSelected
                looks.insert(try pixels(card))
            }
            #expect(looks.count == 4)
        }
    }

    @Test(arguments: [ShelfFace.Style.plate, .primary, .quiet, .card, .chosen], [NSAppearance.Name.aqua, .darkAqua])
    func buttonStatesLookDifferentAndADisabledButtonDoesNotReact(style: ShelfFace.Style, look: NSAppearance.Name) throws {
        let button = ShelfButton("", style: style, target: self, action: #selector(NSObject.description))
        button.appearance = NSAppearance(named: look)
        button.frame.size = NSSize(width: 40, height: 30)
        if style == .card {
            defer { DisplayOption.simulate(nil) }
            DisplayOption.simulate([])
            let ordinary = try outline(of: button)
            DisplayOption.simulate([.contrast])
            #expect(try outline(of: button).contrast > ordinary.contrast)
        }
        let normal = try pixels(button)
        button.isPointed = true
        let pointed = try pixels(button)
        button.isHighlighted = true
        let pressed = try pixels(button)
        button.isHighlighted = false
        button.isPointed = false
        let closedWidth = style == .plate ? try outline(of: button).width : nil
        button.isOn = true
        let on = try pixels(button)
        if let closedWidth { #expect(try outline(of: button).width > closedWidth) }
        #expect(Set([normal, pointed, pressed]).count == 3)
        // The number of a card opens nothing.
        #expect(style == .chosen || ![normal, pointed, pressed].contains(on))
        button.isFocused = true
        #expect(try pixels(button) != on)
        button.isOn = false
        #expect(![normal, pointed, pressed, on].contains(try pixels(button)))
        button.isFocused = false

        // Without a plate and an outline it does not take color to see that it is disabled.
        button.isEnabled = false
        for (isOn, isPointed, isPressed) in [(false, false, false), (false, true, false), (false, true, true), (true, false, false)] {
            button.isOn = isOn
            button.isPointed = isPointed
            button.isHighlighted = isPressed
            #expect(try pixels(button).allSatisfy { $0 == 0 })
        }
    }

    @Test func aPressedButtonLooksTheSameAfterwards() throws {
        try fill()
        let paste = try #require(controller.button("ペースト"))
        let before = try pixels(paste)
        for _ in 1...3 {
            try refusePaste()
            #expect(try pixels(paste) == before)
        }
    }

    @Test func aPlateHiddenDuringAPressDoesNotStayPressed() async throws {
        try fill()
        try await controller.showHTMLResult()
        let all = try #require(controller.htmlOrigin)
        let before = try pixels(all)
        all.mouseDown(with: try event(.leftMouseDown, in: all))
        #expect(try pixels(all) != before)
        all.isHidden = true
        all.isHidden = false
        #expect(try pixels(all) == before)
    }

    // MARK: Display options

    @Test func progressStandsStillWithReducedMotion() throws {
        defer { DisplayOption.simulate(nil) }
        DisplayOption.simulate([])
        let mark = ProgressMark()
        let hourglass = try #require(mark.subviews.compactMap { $0 as? NSImageView }.first)
        #expect(hourglass.isHidden)
        DisplayOption.simulate([.motion])
        #expect(!hourglass.isHidden)
        #expect(ProgressMark().subviews.contains { $0 is NSImageView && !$0.isHidden })
        DisplayOption.simulate([])
        #expect(hourglass.isHidden)
    }

    /// The outline and the box stay behind the cats until they are pointed at or opened (F33, F36).
    @Test func theOutlineAndTheBoxAreQuietUnlessTheContrastIsIncreased() throws {
        final class Spy: NSView {
            var isRedrawn = false
            override var needsDisplay: Bool { didSet { isRedrawn = true } }
        }
        func strength(_ view: NSView) throws -> CGFloat {
            let image = try bitmap(view)
            return (0..<image.pixelsHigh).lazy.compactMap { image.colorAt(x: image.pixelsWide / 2, y: $0)?.alphaComponent }.max() ?? 0
        }
        defer { DisplayOption.simulate(nil) }
        DisplayOption.simulate([])
        let row = CatRowView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = row
        let spy = Spy()
        row.newcomer.addSubview(spy)
        for view in [row.newcomer, row.box] {
            row.addSubview(view)
            // The pictures occupy only the middle of the column.
            #expect(view.hitTest(NSPoint(x: view.bounds.midX, y: view.bounds.midY)) === view)
            #expect(view.hitTest(NSPoint(x: 11, y: view.bounds.midY)) == nil)
        }
        #expect(try abs(strength(row.newcomer) - NewcomerView.quiet) < 0.02)
        #expect(try abs(strength(row.box) - NewcomerView.quiet) < 0.02)
        row.newcomer.mouseEntered(with: try event(.mouseMoved, in: row.newcomer, x: row.newcomer.bounds.midX, y: 30))
        #expect(try strength(row.newcomer) == 1)
        row.newcomer.mouseMoved(with: try event(.mouseMoved, in: row.newcomer, x: 11, y: 30))
        #expect(try strength(row.newcomer) < 1)
        row.box.isOpen = true
        #expect(try strength(row.box) == 1)
        row.box.isOpen = false

        spy.isRedrawn = false
        DisplayOption.simulate([.contrast])
        #expect(spy.isRedrawn)
        #expect(try strength(row.newcomer) == 1)
        #expect(try strength(row.box) == 1)
    }

    // MARK: Legibility

    /// Whatever the glass lets through, every text keeps a contrast of 4.5:1 (WCAG 2.2 AA).
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [[], [DisplayOption.transparency], [.contrast]])
    func textIsLegibleOverAnything(look: NSAppearance.Name, options: Set<DisplayOption>) throws {
        DisplayOption.simulate(options)
        defer { DisplayOption.simulate(nil) }
        for (text, contrast) in Legibility(try #require(NSAppearance(named: look))).worstCases {
            #expect(contrast >= 4.5, "\(text) \(contrast)")
        }
    }
}
