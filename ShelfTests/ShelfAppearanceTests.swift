import AppKit
import Testing
@testable import Shelf

/// What the shelf shows in every state, layout and display option.
@MainActor
final class ShelfAppearanceTests {
    private let files = TestFiles()
    private let shelf = Shelf()
    private let clipboard = TestClipboard()
    private let reader: InboundReader
    private let controller: ShelfViewController
    private let window: NSWindow
    private static let restored = "2件を戻しました"
    private static let refused = "ペーストする内容がありません。コピーしてからもう一度試してください"

    init() {
        reader = InboundReader(storage: files.storage)
        controller = ShelfViewController(shelf: shelf, reader: reader, clipboard: clipboard)
        window = controller.makeTestWindow()
        shelf.onChange = { [weak controller] in controller?.reload() }
        controller.onSizeChange = { [weak controller, weak window] in
            if let controller { window?.setContentSize(controller.panelSize) }
        }
    }

    isolated deinit {
        window.close()
        shelf.releaseAccess()
    }

    // MARK: Layout

    @Test(arguments: ShelfState.allCases)
    func everythingFitsInEachLayout(state: ShelfState) async throws {
        var window: NSWindow?
        let sample = try await ShelfSample(state, in: files.storage.root) { view in
            window = view.makeTestWindow()
            view.onSizeChange = { [weak view] in if let view { window?.setContentSize(view.panelSize) } }
            window?.setContentSize(view.panelSize)
        }
        // Nothing here waits, so a success stays shown until the last layout.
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
        let cards = try #require(sample.descendants(NSCollectionView.self).first)
        let strip = try #require(cards.enclosingScrollView)
        func isControl(_ part: NSView) -> Bool { part is NSButton || (part as? ShelfDragOriginView)?.drawsPlate == true }
        let parts = sample.descendants(NSView.self).filter { part in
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

        let fields = sample.descendants(NSTextField.self).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.isDescendant(of: cards) }
        for field in fields where !field.stringValue.isEmpty {
            let needed = field.sizeThatFits(NSSize(width: field.frame.width, height: .greatestFiniteMagnitude))
            if field.cell?.wraps == true || field.stringValue.contains("\n") {
                #expect(field.frame.height + 0.5 >= needed.height, "\(name(field))")
            }
            if field.cell?.wraps != true, field.frame.width + 0.5 < field.intrinsicContentSize.width {
                #expect(field.toolTip?.isEmpty == false, "\(name(field))")
            }
            let parents = sequence(first: field as NSView, next: \.superview)
            #expect(parents.contains { isControl($0) || $0 is BackedStack } || sample.shelf.items.isEmpty, "\(name(field))")
        }

        for case let cell as ShelfItemView in cards.visibleItems() {
            let item = try #require(cell.item)
            #expect(cell.view.toolTip?.contains(item.name) == true && cell.view.accessibilityLabel()?.contains(item.name) == true)
            cell.isHovered = true
            let status = cell.view.subviews.compactMap { $0 as? NSTextField }.filter { $0.stringValue == item.problem?.title }
            let controls = cell.view.subviews.filter { $0 is NSButton && !$0.isHidden } + status
            #expect(controls.count >= 2)
            for (index, control) in controls.enumerated() {
                #expect(cell.view.bounds.contains(control.frame), "\(name(control))")
                for other in controls.dropFirst(index + 1) {
                    #expect(!control.frame.intersects(other.frame), "\(name(control)) / \(name(other))")
                }
            }
            cell.isHovered = false
        }
    }

    // MARK: Results

    private var messages: [String] {
        controller.view.descendants.compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private var feedback: Set<String> { Set(messages).intersection([Self.restored, Self.refused, "1件追加しました", "1件受信しました"]) }

    private func refusePaste() throws {
        clipboard.board.clearContents()
        try controller.press("ペースト")
    }

    private func fill() throws {
        shelf.append([.generated(try files.storage.write(Data("本文".utf8), named: "a.txt"), .text),
                      .file(FileReference(url: try files.makeFile("b.pdf")))])
        try controller.cell(0).onSelect?(shelf.items[0].id, true)
    }

    enum Operation: CaseIterable {
        case select, selectAll, tool, order, clearSelection, open, takeOut, dragResult, drop, remove, hide
    }

    @Test(arguments: Operation.allCases, [false, true])
    func aResultEndsWhereTheNextOperationStarts(operation: Operation, failed: Bool) throws {
        try fill()
        let file = shelf.items[1].id
        switch operation {
        case .open: try controller.cell(1).onSelect?(file, false)
        case .order: try controller.cell(1).onSelect?(file, true)
        case .dragResult: try controller.press("HTML ファイルにする")
        default: break
        }
        if failed { try refusePaste() } else { controller.confirmUndo(count: 2, at: 0) }
        #expect(feedback == [failed ? Self.refused : Self.restored])
        switch operation {
        case .select: try controller.cell(1).onSelect?(file, true)
        case .selectAll: #expect(try #require(controller.dragAllOrigin).accessibilityPerformPress())
        case .tool: try controller.press("本文を確認")
        case .order: try controller.press("選択順")
        case .clearSelection: try controller.press("選択解除")
        case .open:
            controller.openFile = { _ in true }
            try controller.cell(1).onOpen?(file)
        case .takeOut: _ = try controller.drag(#require(try controller.cell(1).view as? ShelfDragOriginView))
        case .dragResult: _ = try controller.dragResult()
        case .drop:
            clipboard.board.clearContents()
            try #require(clipboard.board.writeObjects([shelf.items[1].url as NSURL]))
            #expect(controller.view.subviews.compactMap { $0 as? ShelfDropView }.first?.onDrop?(clipboard.board) == true)
        // The menu bar can do this as well.
        case .remove: controller.undoCount = 1
        case .hide: controller.viewWillDisappear()
        }
        #expect(feedback.isEmpty)
    }

    @Test func aSuccessAndAFailureAreNeverShownTogether() throws {
        try fill()
        controller.confirmUndo(count: 2, at: 0)
        try refusePaste()
        #expect(feedback == [Self.refused])
        controller.confirmUndo(count: 2, at: 0)
        #expect(feedback == [Self.restored])
        try refusePaste()
        clipboard.board.setString("追加", forType: .string)
        try controller.press("ペースト")
        #expect(feedback == ["1件追加しました"])
    }

    @Test func onlyASuccessGoesAwayByItself() async throws {
        try fill()
        controller.confirmUndo(count: 2, at: 0)
        let failing = ShelfViewController(shelf: shelf, reader: reader, clipboard: clipboard)
        let other = failing.makeTestWindow()
        defer { other.close() }
        clipboard.board.clearContents()
        try failing.press("ペースト")
        #expect(feedback == [Self.restored])
        // Not a deadline, which other suites on the main thread could let pass before the success can go.
        for _ in 1...500 where !feedback.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(feedback.isEmpty)
        #expect(failing.view.descendants.contains { ($0 as? NSTextField)?.stringValue == Self.refused && !$0.isHiddenOrHasHiddenAncestor })
    }

    /// AppKit lets a promise be received only during a real drag, and does not create pasteboards of a subclass.
    private final class PromiseBoard: NSPasteboard {
        nonisolated(unsafe) static var receiver: NSFilePromiseReceiver?
        override func readObjects(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]? = nil) -> [Any]? {
            classes.contains { $0 == NSFilePromiseReceiver.self } ? [Self.receiver].compactMap { $0 } : []
        }
    }

    /// It can arrive after the next operation, whose result it must not be taken for.
    @Test func aPromisedFileIsNotReportedAsAdded() async throws {
        let receiver = DeferredPromiseReceiver(names: ["late.txt"])
        object_setClass(clipboard.board, PromiseBoard.self)
        PromiseBoard.receiver = receiver
        #expect(controller.view.subviews.compactMap { $0 as? ShelfDropView }.first?.onDrop?(clipboard.board) == true)
        PromiseBoard.receiver = nil
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(shelf.items.map(\.name) == ["late.txt"])
        #expect(feedback == ["1件受信しました"])
    }

    @Test func aPreviewThatCannotBeShownSaysWhatToDo() throws {
        try fill()
        show()
        controller.makeQuickLook = { _, _ in nil }
        try controller.cell(1).onQuickLook?(shelf.items[1].id)
        let reason = "プレビューを表示できませんでした。もう一度試すか、Finder に表示して確かめてください"
        #expect(messages.contains(reason))
        try controller.cell(1).onSelect?(shelf.items[1].id, true)
        #expect(!messages.contains(reason))
    }

    // MARK: Buttons

    private func bitmap(_ view: NSView) throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private func pixels(_ view: NSView) throws -> Data {
        let bitmap = try bitmap(view)
        return Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerPlane)
    }

    @Test(arguments: [ShelfFace.Style.plate, .primary, .quiet, .card, .chosen], [NSAppearance.Name.aqua, .darkAqua])
    func buttonStatesLookDifferentAndADisabledButtonDoesNotReact(style: ShelfFace.Style, look: NSAppearance.Name) throws {
        let button = ShelfButton("", style: style, target: self, action: #selector(NSObject.description))
        button.appearance = NSAppearance(named: look)
        button.frame.size = NSSize(width: 40, height: 30)
        let normal = try pixels(button)
        button.isPointed = true
        let pointed = try pixels(button)
        button.isHighlighted = true
        let pressed = try pixels(button)
        button.isHighlighted = false
        button.isPointed = false
        button.isOn = true
        let on = try pixels(button)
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
        try controller.cell(1).onSelect?(shelf.items[1].id, true)
        #expect(try #require(controller.button("選択順") as? ShelfButton).isOn == false)
        try controller.press("選択順")
        #expect(try #require(controller.button("選択順") as? ShelfButton).isOn)
        try controller.press("選択順")
        #expect(try #require(controller.button("選択順") as? ShelfButton).isOn == false)
    }

    /// In a window that the user does not see. The pointer is given by `controller.pointer`.
    private func show() {
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        controller.view.layoutSubtreeIfNeeded()
    }

    private var pointed: [NSView] {
        controller.view.descendants.filter { ($0 as? any PointedView)?.isPointed == true }
    }

    @Test func onlyTheControlUnderThePointerLooksPointedAt() throws {
        try fill()
        try controller.cell(1).onSelect?(shelf.items[1].id, true)
        show()
        var target = NSPoint.zero
        controller.pointer = { [unowned window] in window.convertPoint(toScreen: target) }
        func point(at view: NSView) { target = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }

        let zip = try #require(controller.button("ZIP にまとめる") as? ShelfButton)
        point(at: zip)
        controller.viewDidAppear()
        #expect(pointed == [zip])

        // The tools are replaced under a pointer that does not move.
        try controller.press("選択順")
        point(at: try #require(controller.button("ZIP にまとめる")))
        runMainLoopOnce()
        #expect(!zip.isPointed)
        #expect(pointed == [try #require(controller.button("ZIP にまとめる"))])
        try controller.press("選択解除")
        runMainLoopOnce()
        #expect(pointed.allSatisfy { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel() != "ZIP にまとめる" })

        point(at: try #require(controller.dragAllOrigin))
        controller.viewDidAppear()
        #expect(pointed == [try #require(controller.dragAllOrigin)])
        shelf.remove(shelf.items.map(\.id))
        controller.viewWillDisappear()
        #expect(pointed.isEmpty)
    }

    @Test func aPlateHiddenDuringAPressDoesNotStayPressed() throws {
        try fill()
        let all = try #require(controller.dragAllOrigin)
        let before = try pixels(all)
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1))
        all.mouseDown(with: event)
        #expect(try pixels(all) != before)
        all.isHidden = true
        all.isHidden = false
        #expect(try pixels(all) == before)
    }

    // MARK: Display options

    private final class RedrawSpy: NSView {
        var count = 0
        override var needsDisplay: Bool { didSet { count += 1 } }
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func displayOptionsTakeEffectWhileTheShelfIsShown(look: NSAppearance.Name) throws {
        defer { DisplayOption.simulate(nil) }
        DisplayOption.simulate([])
        try fill()
        window.appearance = NSAppearance(named: look)
        show()
        let drop = try #require(controller.view.subviews.compactMap { $0 as? ShelfDropView }.first)
        let paste = try #require(controller.button("ペースト"))
        func opacity() throws -> CGFloat {
            let bitmap = try bitmap(drop)
            return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)).alphaComponent
        }
        #expect(try opacity() < 0.9)
        let plate = try pixels(paste)
        let spy = RedrawSpy()
        drop.addSubview(spy)
        spy.count = 0

        DisplayOption.simulate([.transparency])
        #expect(spy.count > 0)
        #expect(try opacity() == 1)
        DisplayOption.simulate([.contrast])
        #expect(try opacity() == 1)
        #expect(try pixels(paste) != plate)
        DisplayOption.simulate([])
        #expect(try opacity() < 0.9)
        #expect(try pixels(paste) == plate)
    }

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
