import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

/// A cat for every workspace (F33–F36).
@Suite(.serialized)
@MainActor
final class CatsTests {
    private let files = TestFiles()
    private let clipboard = TestClipboard()
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("ShelfTests-\(UUID().uuidString).noindex", isDirectory: true)
    private var controller: ShelfController
    private let point: CGPoint
    private var pointer = CGPoint.zero
    private var hand: Cat { controller.hand }
    private var row: CatRowView { controller.rowPanel!.row }
    private var content: ShelfViewController { controller.viewController! }

    init() {
        controller = Self.start(files.storage, in: folder)
        let area = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        point = CGPoint(x: area.minX + area.width * 0.2, y: area.midY)
        controller.pointer = { [unowned self] in pointer }
        pointer = point
    }

    isolated deinit {
        controller.hide()
        controller.cats.forEach { $0.shelf.releaseAccess() }
        try? FileManager.default.removeItem(at: folder)
    }

    private static func start(_ storage: TemporaryStorage, in folder: URL) -> ShelfController {
        let controller = ShelfController(storage: storage, waits: .init(handedOut: 0, delivered: 0.05), store: WorkspaceStore(folder: folder))
        controller.motion.reducesMotion = { true }
        return controller
    }

    /// Quits the app and opens it again.
    private func restart() {
        controller.hide()
        controller.finishWorkspaces()
        controller.cats.forEach { $0.shelf.releaseAccess() }
        files.storage.removeAll()
        controller = Self.start(files.storage, in: folder)
        controller.pointer = { [unowned self] in pointer }
    }

    private func original(_ name: String) throws -> ShelfItem { .file(FileReference(url: try files.makeFile(name))) }

    /// Makes a workspace with one text in it, and folds its shelf.
    @discardableResult
    private func makeCat(_ name: String) throws -> Cat {
        if !controller.isVisible { controller.show(near: point) }
        controller.use(hand)
        let cat = try #require(controller.register())
        controller.finishNaming()
        cat.rename(name)
        cat.shelf.append([.generated(try cat.storage.write(Data(name.utf8), named: "\(name).txt"), .text)])
        controller.hide()
        return cat
    }

    private func names(_ cats: [Cat]) -> [String] { cats.map(\.name) }

    /// The names of the cats from left to right, with the outline and the box.
    private var seats: [String] {
        controller.spots.sorted { $0.value.x < $1.value.x }.map { member, _ in
            switch member {
            case .cat(let id): controller.cats.first { $0.id == id }?.name ?? "?"
            case .newcomer: "+"
            case .box: "箱"
            }
        }
    }

    private func middle(of view: NSView) throws -> CGPoint {
        let window = try #require(view.window)
        return window.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
    }

    /// A click as it comes from the screen, while another app is in front.
    private func click(_ view: NSView, at point: NSPoint? = nil) throws {
        let point = point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        #expect(view.acceptsFirstMouse(for: nil))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            view.window?.sendEvent(try event(type, in: view, x: point.x, y: point.y))
        }
    }

    private func texts(in view: NSView) -> [String] {
        view.descendants.compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    // MARK: Without a workspace

    @Test func aloneTheBlackCatIsAsItWas() throws {
        controller.show(near: point)
        #expect(seats == ["手元"] && controller.rowPanel == nil && controller.watch == nil)
        controller.open()
        #expect(seats == ["手元", "+"])
        #expect(row.newcomer.label.text == "新しい作業場" && hand.tag.superview == nil)
        #expect(content.view.window?.frame.midX == content.pocket.window?.frame.midX)
        controller.fold()
        #expect(seats == ["手元"] && controller.rowPanel?.isVisible == false)

        let item = try original("a.txt")
        controller.shelf.append([item])
        let drag = try content.drag(content.pocket.papers)
        drag.end(.copy)
        #expect(hand.shelf.items.isEmpty && !controller.isVisible)
        #expect(controller.save() && !FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: Registering

    @Test func whatIsOnTheShelfBecomesTheWorkspace() throws {
        let front = NSWorkspace.shared.frontmostApplication
        controller.unfold(near: point)
        let items = [try original("a.txt"), try original("b.txt")]
        hand.shelf.append(items)
        let text = try clipboard.dropText("本文", into: hand.shelf, using: hand.reader)
        #expect(row.newcomer.label.text == "作業場にする")
        #expect(row.newcomer.accessibilityPerformPress())

        let cat = controller.current
        #expect(cat.isWorkspace && controller.cats.count == 2 && hand.shelf.items.isEmpty)
        #expect(cat.shelf.items.map(\.id) == items.map(\.id) + [text.id])
        #expect(cat.name == files.storage.root.lastPathComponent)
        #expect(controller.isOpen && content.isWorkspace && content.keepsItems)
        #expect(seats == ["手元", cat.name, "+", "箱"])
        // The text now belongs to the workspace, and nothing of it is left at hand.
        let copy = try #require(cat.shelf.items.last?.generatedFile)
        #expect(try copy.readText() == "本文")
        #expect(copy.url.path.hasPrefix(cat.storage.root.path))
        runMainLoopOnce()
        #expect(!FileManager.default.fileExists(atPath: text.url.path))
        #expect(cat.tag.isEditing && NSWorkspace.shared.frontmostApplication == front)
    }

    @Test(arguments: [(kVK_Return, "秋の案内"), (kVK_Escape, nil)] as [(Int, String?)])
    func returnGivesTheNameAndEscapeKeepsIt(key: Int, expected: String?) throws {
        controller.unfold(near: point)
        let cat = try #require(controller.register())
        let suggested = cat.name
        #expect(suggested == "作業場 1")
        try #require(controller.rowPanel?.isKeyWindow == true)
        let editor = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        #expect(editor.selectedRange() == NSRange(location: 0, length: (suggested as NSString).length))
        editor.insertText("秋の案内", replacementRange: editor.selectedRange())
        try press(key)
        #expect(!cat.tag.isEditing && cat.name == expected ?? suggested && cat.tag.text == cat.name)
        #expect(content.pocket.title.contains(cat.name))
        #expect(controller.rowPanel?.isKeyWindow == false && controller.isOpen)
    }

    /// Someone who does not care about the name goes on working elsewhere.
    @Test func leavingTheNameTakesWhatIsThere() throws {
        controller.unfold(near: point)
        let cat = try #require(controller.register())
        let editor = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        editor.insertText("秋の案内", replacementRange: editor.selectedRange())
        controller.fold()
        #expect(cat.name == "秋の案内" && !cat.tag.isEditing)
        controller.open()
        controller.rename(cat)
        let again = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        again.insertText("  ", replacementRange: again.selectedRange())
        controller.finishNaming()
        #expect(cat.name == "秋の案内")
        controller.rename(cat)
        let last = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        last.insertText("冬の案内", replacementRange: last.selectedRange())
        #expect(hand.small.face.accessibilityPerformPress())
        #expect(cat.name == "冬の案内" && !cat.tag.isEditing && controller.current === hand && controller.rowPanel?.isKeyWindow == false)
    }

    @Test func aWorkspaceThatCannotTakeTheFilesLeavesThemAtHand() throws {
        controller.unfold(near: point)
        let item = try original("a.txt")
        hand.shelf.append([item])
        let text = try clipboard.dropText("本文", into: hand.shelf, using: hand.reader)
        try Data().write(to: folder)
        #expect(controller.register() == nil)
        #expect(controller.cats.count == 1 && hand.shelf.items == [item, text])
        #expect(try text.generatedFile?.readText() == "本文")
        #expect(texts(in: content.view).contains { $0.contains("作業場") })
    }

    @Test func filesOnTheirWayComeFirst() async throws {
        controller.unfold(near: point)
        hand.shelf.append([try original("a.txt")])
        let pending = try hand.reader.receive(["late.txt"], into: hand.shelf)
        #expect(!row.newcomer.isEnabled && controller.register() == nil)
        _ = try pending.writeNextFile()
        await pending.deliver(to: hand.reader)
        #expect(row.newcomer.isEnabled)
        #expect(controller.register()?.shelf.items.count == 2)
    }

    // MARK: Calling and switching

    @Test func theLastOneUsedComesLargeAndTheOthersBehindIt() throws {
        let cats = try ["会社案内", "見積", "撮影"].map(makeCat)
        controller.use(cats[1])
        controller.hide()
        controller.toggle(near: point)
        #expect(seats == ["見積", "手元", "会社案内", "撮影"] && !controller.isOpen)
        #expect(controller.spots[.cat(cats[1].id)]?.scale == 1)
        #expect(controller.spots[.cat(cats[0].id)]?.scale == PocketView.smallScale)
        #expect(controller.contains(try middle(of: cats[2].small)))
        // The space beside the head belongs to what is behind.
        let corner = cats[2].small.convert(NSPoint(x: 2, y: 2), to: nil)
        #expect(!controller.contains(try #require(controller.rowPanel).convertPoint(toScreen: corner)))

        #expect(cats[2].small.face.accessibilityPerformPress())
        #expect(controller.current === cats[2] && controller.isOpen)
        #expect(content.pocket.window?.isVisible == true && content.view.window?.isKeyWindow == false)
        #expect(seats == ["手元", "会社案内", "見積", "撮影", "+", "箱"])
        controller.fold()
        #expect(seats == ["撮影"] && controller.isVisible)
        controller.toggle(near: point)
        #expect(!controller.isVisible && controller.rowPanel?.isVisible == false)
    }

    @Test func theOpenShelfStaysWhereItIsWhileTheCatsChange() throws {
        let cats = try ["会社案内", "見積", "撮影"].map(makeCat)
        controller.unfold(near: CGPoint(x: point.x * 2, y: point.y))
        let frame = try #require(controller.panel).frame
        for cat in [cats[0], hand, cats[2], cats[1]] {
            controller.use(cat)
            #expect(seats == ["手元", "会社案内", "見積", "撮影", "+", "箱"])
            #expect(abs(try #require(controller.panel).frame.midX - frame.midX) <= 1)
            #expect(controller.panel?.contentViewController === cat.content)
        }
        controller.switchCat(by: 1)
        #expect(controller.current === cats[2])
        controller.switchCat(by: 1)
        #expect(controller.current === hand)
        controller.switchCat(by: -1)
        #expect(controller.current === cats[2])
    }

    @Test func theKeysStayOnTheShelfWhileTheCatsChange() throws {
        let cat = try makeCat("会社案内")
        controller.use(hand)
        controller.hide()
        controller.toggleKeyboard(near: point)
        try #require(controller.panel?.isKeyWindow == true)
        try press(kVK_Tab, .control)
        #expect(controller.current === cat && controller.panel?.isKeyWindow == true)
        #expect(content.focus.isShown && controller.panel?.contentViewController === content)
        try press(kVK_Tab, [.control, .shift])
        #expect(controller.current === hand && controller.panel?.isKeyWindow == true)
    }

    @Test func theOthersGoBackWhenThePointerHasLeft() throws {
        try makeCat("会社案内")
        controller.show(near: point)
        #expect(controller.watch != nil)
        let start = ProcessInfo.processInfo.systemUptime
        controller.lookForPointer(at: start + 10)
        #expect(seats.count == 2)
        pointer = CGPoint(x: point.x, y: point.y + 600)
        controller.lookForPointer(at: start + 10.5)
        #expect(seats.count == 2)
        controller.lookForPointer(at: start + 11)
        #expect(seats == ["会社案内"] && controller.isVisible && controller.watch == nil)
        // The row under the open shelf stays.
        controller.open()
        controller.lookForPointer(at: start + 100)
        #expect(seats == ["手元", "会社案内", "+", "箱"])
    }

    @Test func everythingInTheRowTakesAClickWithoutTakingTheKeyboard() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        try click(hand.small.face, at: hand.small.face.center)
        #expect(controller.current === hand && controller.isOpen)
        try click(cat.tag)
        #expect(controller.current === cat && !cat.tag.isEditing)
        try click(row.box)
        #expect(content.cover != nil)
        try click(row.box.label)
        #expect(content.cover == nil && NSApp.keyWindow == nil)
        try click(cat.tag)
        #expect(cat.tag.isEditing && controller.rowPanel?.isKeyWindow == true)
        try click(row.newcomer)
        #expect(!cat.tag.isEditing && controller.cats.count == 3 && controller.current === controller.cats[2])
        #expect(controller.current.tag.isEditing)
        controller.finishNaming()
        #expect(NSApp.keyWindow == nil)
    }

    // MARK: Handing over

    @Test func aWorkspaceKeepsWhatItHandsOver() throws {
        let cat = try makeCat("会社案内")
        cat.shelf.append([try original("a.txt")])
        controller.show(near: point)
        for _ in 1...2 {
            let drag = try content.drag(content.pocket.papers)
            #expect(drag.writers.count == 2)
            drag.end(.copy)
            #expect(cat.shelf.items.count == 2 && cat.shelf.items.allSatisfy { $0.isAvailable } && controller.isVisible)
        }
        // A small cat gives what it has, too, and does not have to be opened for that.
        controller.use(hand, opening: false)
        controller.hide()
        controller.show(near: point)
        let drag = try controller.content(of: cat).drag(cat.small.papers)
        #expect(drag.writers.count == 2)
        drag.end(.copy)
        #expect(cat.shelf.items.count == 2 && controller.current === hand)
    }

    // MARK: Sorting

    private func drop(_ text: String, on cat: Cat) throws {
        clipboard.board.clearContents()
        clipboard.board.setString(text, forType: .string)
        let target = try #require(controller.target(at: middle(of: cat.small)))
        #expect(target === cat.small)
        let drag = TestDrag(clipboard.board, at: cat.small.convert(.zero, to: nil), sequence: 1)
        #expect(target.draggingEntered(drag) == .copy)
        #expect(target.performDragOperation(drag))
        target.draggingEnded(drag)
        controller.dragEnded(at: try middle(of: cat.small))
    }

    @Test func aDropGoesToTheCatUnderIt() async throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        controller.use(cats[1])
        controller.hide()
        controller.showForDrag(near: point)
        #expect(seats == ["見積", "手元", "会社案内"])
        // While the drag goes on, nobody leaves.
        pointer = CGPoint(x: point.x, y: point.y + 600)
        controller.lookForPointer(at: ProcessInfo.processInfo.systemUptime + 100)
        #expect(seats.count == 3)
        try drop("追加", on: cats[0])
        #expect(cats[0].shelf.items.count == 2 && cats[1].shelf.items.count == 1 && hand.shelf.items.isEmpty)
        #expect(texts(in: cats[0].small).contains("1件追加"))
        #expect(controller.current === cats[1] && controller.isVisible && !controller.isOpen)
        // They go when it has been seen where the text went.
        await controller.delivery?.value
        #expect(!controller.isVisible)
    }

    @Test func theCatsStayWhenTheyWereCalledByHand() async throws {
        let cat = try makeCat("会社案内")
        controller.use(hand, opening: false)
        controller.show(near: point)
        try drop("追加", on: cat)
        await controller.delivery?.value
        #expect(controller.isVisible && cat.shelf.items.count == 2)
    }

    @Test func aShakeThatBringsNothingLeavesNothing() throws {
        try makeCat("会社案内")
        controller.showForDrag(near: point)
        #expect(controller.isVisible)
        controller.dragEnded(at: CGPoint(x: point.x, y: point.y + 600))
        #expect(!controller.isVisible)
        // What is at hand stays in view, as before.
        controller.use(hand)
        hand.shelf.append([try original("a.txt")])
        controller.showForDrag(near: point)
        controller.dragEnded(at: CGPoint(x: point.x, y: point.y + 600))
        #expect(controller.isVisible)
    }

    // MARK: The box

    @Test func aCatSleepsInTheBoxUntilItIsPressed() async throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        controller.unfold(near: point)
        #expect(controller.current === cats[1])
        let source = CatDragSource(id: cats[0].id) {}
        clipboard.board.clearContents()
        let drag = TestDrag(clipboard.board, at: .zero, sequence: 1)
        #expect(row.box.draggingEntered(drag) == [])
        drag.draggingSource = source
        #expect(row.box.draggingEntered(drag) == .move && row.box.performDragOperation(drag))
        try await Task.sleep(for: .milliseconds(50))
        #expect(seats == ["手元", "見積", "+", "箱"] && controller.resting.map(\.workspace.name) == ["会社案内"])
        #expect(row.box.label.text == "箱 1" && controller.isOpen)

        // The one in use can go, too. The cat before it follows.
        controller.rest(cats[1])
        #expect(controller.current === hand && controller.isOpen && row.box.sleepers.count == 2)
        #expect(row.box.accessibilityPerformPress())
        #expect(content.cover != nil && row.box.isOpen)
        #expect(texts(in: try #require(content.cover)).filter { $0 == "今日まで" }.count == 2)
        restart()
        controller.unfold(near: point)
        controller.toggleBox()
        let sleeper = try #require(content.cover?.descendants.first { $0.accessibilityLabel()?.hasPrefix("会社案内") == true })
        #expect(sleeper.accessibilityPerformPress())
        #expect(controller.current.id == cats[0].id && controller.isOpen && content.cover == nil)
        #expect(seats == ["手元", "会社案内", "+", "箱"] && controller.resting.map(\.workspace.name) == ["見積"])
        #expect(try controller.shelf.items.first?.generatedFile?.readText() == "会社案内")
    }

    @Test func aCatWaitsForItsFilesBeforeItSleeps() async throws {
        let cat = try makeCat("会社案内")
        let pending = try cat.reader.receive(["late.txt"], into: cat.shelf)
        controller.unfold(near: point)
        #expect(!row.box.accepts(cat.id) && !row.box.accepts(hand.id))
        controller.rest(cat)
        controller.delete(cat)
        #expect(controller.cats.count == 2)
        _ = try pending.writeNextFile()
        await pending.deliver(to: cat.reader)
        #expect(row.box.accepts(cat.id) && cat.shelf.items.count == 2)
    }

    @Test func onlyAnEmptyWorkspaceCanBeDoneAwayWith() throws {
        let cat = try makeCat("会社案内")
        controller.unfold(near: point)
        let item = try #require(controller.menuItems(for: cat).last as? ActionMenuItem)
        #expect(item.title == "作業場をなくす" && !item.validateMenuItem(item))
        controller.delete(cat)
        #expect(controller.cats.count == 2)
        controller.clear()
        #expect(controller.isVisible && item.validateMenuItem(item) && cat.undoCount == 1)
        controller.delete(cat)
        #expect(controller.cats.count == 1 && controller.current === hand && seats == ["手元", "+"])
        restart()
        #expect(controller.cats.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Workspaces.noindex").path).isEmpty)
    }

    // MARK: Until the next start

    @Test func onlyTheWorkspacesAreThereAgain() throws {
        let page = try original("本文.md")
        let cats = try ["会社案内", "見積"].map(makeCat)
        cats[0].shelf.append([page])
        hand.shelf.append([.generated(try hand.storage.write(Data("手元".utf8), named: "手元.txt"), .text)])
        controller.use(cats[0])
        restart()
        #expect(names(controller.cats) == ["手元", "会社案内", "見積"])
        #expect(controller.current.name == "会社案内" && hand.shelf.items.isEmpty)
        #expect(controller.cats.map(\.coat) == [.kuro] + cats.map(\.coat))
        controller.unfold(near: point)
        #expect(controller.shelf.items.map(\.id) == cats[0].shelf.items.map(\.id))
        #expect(content.keepsItems && content.pocket.face.count == 2)
        #expect(controller.shelf.refreshedItems(controller.shelf.items.map(\.id)).allSatisfy { $0.isAvailable })
    }

    @Test func aRemovedItemIsGoneAfterTheRestartEvenIfItCouldBeUndone() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        let url = try #require(cat.shelf.items.first?.url)
        controller.clear()
        #expect(controller.undoCount == 1 && FileManager.default.fileExists(atPath: url.path))
        controller.undoRemoval()
        #expect(cat.shelf.items.count == 1)
        controller.clear()
        restart()
        #expect(controller.cats.last?.shelf.items.isEmpty == true && !FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFullDiskIsToldOnce() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        cat.rename("見積")
        #expect(!controller.save() && content.failure != nil)
        content.failure = nil
        #expect(!controller.save() && content.failure == nil)
        try FileManager.default.removeItem(at: folder)
        #expect(controller.save())
    }

    /// The menu bar shows and empties what is at hand, whichever cat is in use.
    @Test func whatIsAtHandCanBeEmptiedBesideAWorkspace() throws {
        let cat = try makeCat("会社案内")
        hand.shelf.append([try original("a.txt")])
        controller.unfold(near: point)
        controller.clear(hand)
        #expect(hand.shelf.items.isEmpty && hand.undoCount == 1 && cat.shelf.items.count == 1)
        #expect(controller.isOpen && controller.current === cat && controller.undoCount == 0)
        controller.undoRemoval(on: hand)
        #expect(hand.shelf.items.count == 1)
    }
}
