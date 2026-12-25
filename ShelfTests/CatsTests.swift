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
    private var hand: Cat { controller.hand }
    private var row: CatRowView { controller.rowPanel!.row }
    private var content: ShelfViewController { controller.viewController! }
    private var announcements: [String] = []

    private func recordAnnouncements() {
        controller.announce = { [weak self] in self?.announcements.append($0) }
    }

    init() {
        controller = Self.start(files.storage, in: folder)
        let area = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        point = CGPoint(x: area.minX + area.width * 0.2, y: area.midY)
        setPointer(point)
    }

    isolated deinit {
        controller.hide()
        controller.cats.forEach { $0.shelf.releaseAccess() }
        try? FileManager.default.removeItem(at: folder)
    }

    // The row's timer can fire while the suite is waiting for its main-actor deinit.
    private func setPointer(_ position: CGPoint) {
        controller.pointer = { position }
    }

    private static func start(_ storage: TemporaryStorage, in folder: URL) -> ShelfController {
        let controller = ShelfController(testing: storage, waits: .init(handedOut: 0, delivered: 0.05), store: WorkspaceStore(folder: folder))
        controller.motion.reducesMotion = { true }
        return controller
    }

    /// Quits the app and opens it again.
    private func restart() {
        controller.hide()
        controller.workspaces.finish()
        controller.cats.forEach { $0.shelf.releaseAccess() }
        files.storage.removeAll()
        let pointer = controller.pointer
        controller = Self.start(files.storage, in: folder)
        controller.pointer = pointer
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
        let point = controller.useRoomyScreen().center
        setPointer(point)
        controller.show(near: point)
        #expect(seats == ["手元"] && controller.rowPanel == nil && controller.watch == nil)
        controller.open()
        #expect(seats == ["手元", "+"])
        #expect(row.newcomer.label.text == "新しい作業場" && controller.tag(of: hand).superview == nil)
        #expect(content.view.window?.frame.midX == content.pocket.window?.frame.midX)
        controller.fold()
        #expect(seats == ["手元"] && controller.rowPanel?.isVisible == false)

        let item = try original("a.txt")
        controller.current.shelf.append([item])
        let drag = try content.drag(content.pocket.papers)
        drag.end(.copy)
        #expect(hand.shelf.items.isEmpty && !controller.isVisible)
        #expect(controller.workspaces.save() && !FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: Registering

    @Test func registeringKeepsDistinctOriginalsLastSeenAtTheSamePath() throws {
        controller.unfold(near: point)
        let old = try original("report.txt")
        hand.shelf.append([old])
        try FileManager.default.removeItem(at: old.url)
        let replacement = try original("report.txt")
        hand.shelf.append([replacement])
        try #require(hand.shelf.items.count == 2 && old.identity != replacement.identity)
        try FileManager.default.removeItem(at: replacement.url)
        hand.shelf.refreshFiles()
        try #require(hand.shelf.items.map(\.problem) == [.missing, .missing])
        let new = try #require(controller.register())
        #expect(hand.shelf.items.isEmpty)
        #expect(new.shelf.items.map(\.id) == [old.id, replacement.id])
        restart()
        #expect(controller.cats[1].shelf.items.map(\.id) == [old.id, replacement.id])
    }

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
        #expect(controller.isOpen && content.cat.isWorkspace && content.cat.keepsItems)
        #expect(seats == ["手元", cat.name, "+", "箱"])
        // The text now belongs to the workspace, and nothing of it is left at hand.
        let copy = try #require(cat.shelf.items.last?.generatedFile)
        #expect(try copy.readText() == "本文")
        #expect(copy.url.path.hasPrefix(cat.storage.root.path))
        runMainLoopOnce()
        #expect(!FileManager.default.fileExists(atPath: text.url.path))
        #expect(controller.tag(of: cat).isEditing && NSWorkspace.shared.frontmostApplication == front)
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
        #expect(!controller.tag(of: cat).isEditing && cat.name == expected ?? suggested && controller.tag(of: cat).text == cat.name)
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
        #expect(cat.name == "秋の案内" && !controller.tag(of: cat).isEditing)
        controller.open()
        controller.rename(cat)
        let again = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        again.insertText("  ", replacementRange: again.selectedRange())
        controller.finishNaming()
        #expect(cat.name == "秋の案内")
        controller.rename(cat)
        let last = try #require(controller.rowPanel?.firstResponder as? NSTextView)
        last.insertText("冬の案内", replacementRange: last.selectedRange())
        #expect(controller.small(of: hand).face.accessibilityPerformPress())
        #expect(cat.name == "冬の案内" && !controller.tag(of: cat).isEditing && controller.current === hand && controller.rowPanel?.isKeyWindow == false)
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

    @Test(arguments: [false, true])
    func filesOnTheirWayComeFirst(alreadyHasItems: Bool) async throws {
        controller.unfold(near: point)
        if alreadyHasItems { hand.shelf.append([try original("a.txt")]) }
        let pending = try hand.reader.receive(["late.txt"], into: hand.shelf)
        #expect(!row.newcomer.isEnabled && controller.register() == nil)
        _ = try pending.writeNextFile()
        await pending.deliver(to: hand.reader)
        #expect(row.newcomer.isEnabled)
        #expect(controller.register()?.shelf.items.count == (alreadyHasItems ? 2 : 1))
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
        // They are behind it, each with an edge to press, and only the name of the big one is there.
        #expect(controller.row.isStacked && controller.watch == nil)
        #expect(row.subviews.compactMap { $0 as? PocketView } == [cats[2], cats[0], hand].map({ controller.small(of: $0) }))
        #expect(row.subviews.compactMap { $0 as? NameTag } == [controller.tag(of: cats[1])])
        #expect(controller.small(of: cats[0]).papers.isHidden && !controller.small(of: cats[0]).face.showsBell && !content.pocket.papers.isHidden)
        #expect(controller.small(of: cats[0]).face.toolTip?.contains(cats[0].name) == true, "名札のない猫は、ポインタを置くと名前が分かる")
        for cat in [hand, cats[0], cats[2]] {
            let x = try #require(controller.spots[.cat(cat.id)]).x + 34
            let y = try middle(of: controller.small(of: cat).face).y
            #expect(row.cat(at: CGPoint(x: x, y: y)) == cat.id)
        }
        #expect(controller.contains(try middle(of: controller.small(of: cats[2]))))
        // The space beside the head belongs to what is behind.
        let corner = controller.small(of: cats[2]).convert(NSPoint(x: controller.small(of: cats[2]).bounds.maxX - 2, y: 2), to: nil)
        #expect(!controller.contains(try #require(controller.rowPanel).convertPoint(toScreen: corner)))

        #expect(controller.small(of: cats[2]).face.accessibilityPerformPress())
        #expect(controller.current === cats[2] && controller.isOpen)
        #expect(content.pocket.window?.isVisible == true && content.view.window?.isKeyWindow == false)
        #expect(seats == ["手元", "会社案内", "見積", "撮影", "+", "箱"])
        #expect(!controller.small(of: hand).isBehind && controller.tag(of: hand).superview === row)
        controller.fold()
        #expect(seats == ["撮影", "手元", "会社案内", "見積"] && controller.row.isStacked && controller.isVisible)
        controller.toggle(near: point)
        #expect(!controller.isVisible && controller.rowPanel?.isVisible == false)
    }

    /// A click that is meant for a cat behind the one in use must not hide them all.
    @Test func theButtonThatHidesThemStaysOffTheCatsBehind() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        let bounds = controller.useRoomyScreen()
        for toRight in [true, false, true] {
            controller.show(near: CGPoint(x: toRight ? bounds.minX + 100 : bounds.maxX - 50, y: bounds.midY))
            try #require(controller.company == .stacked(toRight: toRight))
            let button = content.pocket.hideButton
            #expect((button.frame.midX < content.pocket.bounds.midX) == toRight)
            #expect(row.cat(at: try middle(of: button)) == nil)
            // It stays on that side for whichever cat is in front, and while the others are side by side.
            controller.use(hand, opening: false)
            #expect(content.pocket.hidesOnRight == !toRight)
            controller.spreadCompany()
            #expect(content.pocket.hidesOnRight == !toRight)
            controller.use(cats[1], opening: false)
            controller.hide()
        }
        controller.show(near: CGPoint(x: bounds.maxX - 50, y: bounds.midY))
        #expect(content.pocket.hidesOnRight)
        cats.forEach(controller.rest)
        #expect(controller.current === hand && controller.isVisible && !content.pocket.hidesOnRight)
    }

    @Test func theOpenShelfStaysWhereItIsWhileTheCatsChange() throws {
        let cats = try ["会社案内", "見積", "撮影"].map(makeCat)
        controller.unfold(near: CGPoint(x: point.x * 2, y: point.y))
        let frame = try #require(controller.panel).frame
        for cat in [cats[0], hand, cats[2], cats[1]] {
            controller.use(cat)
            #expect(seats == ["手元", "会社案内", "見積", "撮影", "+", "箱"])
            #expect(abs(try #require(controller.panel).frame.midX - frame.midX) <= 1)
            #expect(controller.panel?.contentViewController === controller.views[cat.id]?.content)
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

    @Test func theOthersGoBackBehindItWhenThePointerHasLeft() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        controller.spreadCompany()
        #expect(controller.watch != nil && !controller.row.isStacked)
        #expect(!controller.small(of: hand).isBehind && controller.tag(of: hand).superview === row)
        let start = ProcessInfo.processInfo.systemUptime
        controller.lookForPointer(at: start + 10)
        #expect(!controller.row.isStacked)
        setPointer(CGPoint(x: point.x, y: point.y + 600))
        controller.lookForPointer(at: start + 10.5)
        #expect(!controller.row.isStacked)
        controller.lookForPointer(at: start + 11)
        #expect(seats == ["会社案内", "手元"] && controller.row.isStacked && controller.isVisible && controller.watch == nil)
        // A name can be changed there, too, but only where it can be seen.
        controller.rename(cat)
        #expect(controller.tag(of: cat).isEditing && !controller.isOpen)
        controller.finishNaming()
        // The row under the open shelf stays.
        controller.open()
        controller.lookForPointer(at: start + 100)
        #expect(seats == ["手元", "会社案内", "+", "箱"])
    }

    @Test func everythingInTheRowTakesAClickWithoutTakingTheKeyboard() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        try click(controller.small(of: hand).face, at: controller.small(of: hand).face.center)
        #expect(controller.current === hand && controller.isOpen)
        try click(controller.tag(of: cat))
        #expect(controller.current === cat && !controller.tag(of: cat).isEditing)
        try click(row.box)
        #expect(content.cover != nil)
        try click(row.box.label)
        #expect(content.cover == nil && NSApp.keyWindow == nil)
        try click(controller.tag(of: cat))
        #expect(controller.tag(of: cat).isEditing && controller.rowPanel?.isKeyWindow == true)
        try click(row.newcomer)
        #expect(!controller.tag(of: cat).isEditing && controller.cats.count == 3 && controller.current === controller.cats[2])
        #expect(controller.tag(of: controller.current).isEditing)
        controller.finishNaming()
        #expect(NSApp.keyWindow == nil)
    }

    /// The cats behind the one in use come out for whatever is picked up, wherever that is.
    @Test func aFilePickedUpBringsTheOthersOut() async throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        let drag = try content.drag(content.pocket.papers)
        #expect(!controller.row.isStacked && seats == ["会社案内", "手元"] && controller.watch != nil)
        drag.end([])
        controller.stackCompany()

        // A drag from another app, while the monitor for shakes is off.
        clipboard.board.clearContents()
        clipboard.board.setString("追加", forType: .string)
        #expect(content.pocket.draggingEntered(TestDrag(clipboard.board, at: content.pocket.face.center, sequence: 1)) == .copy)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!controller.row.isStacked)
        controller.stackCompany()

        // The open shelf has them side by side already, and a hidden one stays hidden.
        controller.open()
        _ = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        #expect(controller.isOpen && seats == ["手元", "会社案内", "+", "箱"])
        controller.hide()
        controller.spreadCompany()
        #expect(!controller.isVisible && controller.watch == nil && controller.current === cat)
    }

    // MARK: Handing over

    @Test func theSmallHandReportsTheSameKeepSettingAsTheBigOne() throws {
        let cat = try makeCat("作業")
        hand.shelf.append([try original("note.txt")])
        controller.use(hand)
        controller.unfold(near: point)
        for keeps in [true, false] {
            content.keepButton.performClick(nil)
            try #require(content.pocket.keepsItems == keeps)
            controller.use(cat)
            #expect(controller.small(of: hand).keepsItems == keeps)
            #expect(controller.small(of: hand).papers.toolTip?.contains("渡した項目は残ります") == keeps)
            controller.use(hand)
        }
    }

    @Test func theFirstWindowShowsAnExistingSelectionResultAndUndo() throws {
        let a = try clipboard.dropText("表示する本文", into: hand.shelf, using: hand.reader)
        let b = try clipboard.dropText("取り消し", into: hand.shelf, using: hand.reader)
        hand.remove([b.id])
        hand.workbench.select([a.id])
        hand.workbench.makeHTML(filename: .index)
        try #require(controller.viewController == nil)
        controller.unfold(near: point)
        #expect(content.selectedIDs == [a.id] && content.htmlOrigin != nil)
        #expect(content.undoButton.toolTip == "外した1件を元に戻す")
        controller.fold()
        #expect(!content.pocket.undoButton.isHidden)
        content.pocket.undoButton.performClick(nil)
        #expect(hand.shelf.items.map(\.id) == [a.id, b.id])
        #expect(content.htmlOrigin != nil && hand.undoCount == 0)
    }

    @Test func switchingKeepsTheResultAndRestingReleasesItWithoutCancellingDelivery() throws {
        let cat = try makeCat("本文")
        controller.unfold(near: point)
        let id = try #require(cat.shelf.items.first?.id)
        content.select(id, command: true)
        try content.press("HTML ファイルにする")
        let drag = try content.dragResult()
        drag.end(.copy)
        controller.use(hand)
        controller.use(cat)
        #expect(content.selectedIDs == [id] && content.htmlOrigin != nil)
        controller.rest(cat)
        controller.wake(cat.id)
        #expect(content.selectedIDs.isEmpty && content.htmlOrigin == nil)
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        try drag.provider.write(to: copy)
        #expect(try Data(contentsOf: copy) == Data("本文".utf8))
    }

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
        let drag = try content.drag(controller.small(of: cat).papers)
        #expect(drag.writers.count == 2)
        drag.end(.copy)
        #expect(cat.shelf.items.count == 2 && controller.current === hand)
    }

    @Test func aReceiverCanReadAfterTheCatHasSleptAndTheCardIsGone() throws {
        let cat = try makeCat("first")
        controller.show(near: point)
        let drag = try content.drag(content.pocket.papers)
        let url = try #require((drag.writers.first as? NSURL) as URL?)
        drag.end(.copy)
        controller.rest(cat)
        controller.wake(cat.id)
        try #require(controller.current.id == cat.id)
        try #require(controller.current.shelf.items.first?.url == url)
        try #require(FileManager.default.fileExists(atPath: url.path))
        controller.current.clear()
        controller.current.finishRemoval()
        #expect(try String(contentsOf: url, encoding: .utf8) == "first")
        controller.workspaces.finish()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Sorting

    @Test func anotherCatCanReceiveWithoutEverOpeningItsShelf() throws {
        let cat = try makeCat("作業")
        controller.use(hand)
        restart()
        controller.showForDrag(near: point)
        let other = try #require(controller.cats.first { $0.id == cat.id })
        try #require(controller.views[other.id]?.content == nil)
        recordAnnouncements()
        try drop("追加", on: other)
        #expect(controller.views[other.id]?.content == nil)
        #expect(try other.shelf.items.last?.generatedFile?.readText() == "追加")
        let small = controller.small(of: other)
        #expect(texts(in: small).contains("1件追加"))
        let drag = try content.drag(small.papers)
        #expect(drag.source.ids == other.shelf.items.map(\.id))
        drag.end(.copy)
        hand.shelf.append([try original("later.txt")])
        #expect(controller.move(hand.shelf.items, to: other))
        #expect(hand.shelf.items.isEmpty && other.shelf.items.count == 3)
        #expect(controller.views[other.id]?.content == nil)
        #expect(controller.current === hand && !controller.isOpen)
        #expect(announcements == ["1件追加しました", "1件移動しました"])
    }

    @Test(arguments: [false, true])
    func aFailedDropOpensTheShelfAndExplainsTheProblemOnce(openedBefore: Bool) throws {
        let cat = try #require(controller.register())
        if openedBefore { controller.unfold(near: point) }
        controller.use(hand)
        controller.hide()
        controller.showForDrag(near: point)
        let target = controller.small(of: cat)
        try #require((controller.views[cat.id]?.content != nil) == openedBefore)
        recordAnnouncements()
        // No temporary folder can be made at the path occupied by this file.
        try FileManager.default.createDirectory(at: cat.storage.root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: cat.storage.root.path, isDirectory: false))
        clipboard.board.clearContents()
        clipboard.board.setString("追加", forType: .string)
        let drag = TestDrag(clipboard.board, at: target.face.center, sequence: 1)
        try #require(target.draggingEntered(drag) == .copy)
        #expect(!target.performDragOperation(drag))
        target.draggingEnded(drag)
        #expect(cat.shelf.items.isEmpty && cat.status.hasProblem)
        try #require(controller.current === cat && controller.isOpen)
        #expect(texts(in: content.view).contains { $0.contains("追加できませんでした") })
        let failure = try #require(cat.failure)
        #expect(announcements == [failure.message])
    }

    private func drop(_ text: String, on cat: Cat) throws {
        clipboard.board.clearContents()
        clipboard.board.setString(text, forType: .string)
        let target = try #require(controller.target(at: middle(of: controller.small(of: cat))))
        #expect(target === controller.small(of: cat))
        let drag = TestDrag(clipboard.board, at: controller.small(of: cat).convert(.zero, to: nil), sequence: 1)
        #expect(target.draggingEntered(drag) == .copy)
        #expect(target.performDragOperation(drag))
        target.draggingEnded(drag)
        controller.dragEnded(at: try middle(of: controller.small(of: cat)))
    }

    @Test func aDropGoesToTheCatUnderIt() async throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        controller.use(cats[1])
        controller.hide()
        controller.showForDrag(near: point)
        #expect(seats == ["見積", "手元", "会社案内"])
        // While the drag goes on, nobody leaves.
        setPointer(CGPoint(x: point.x, y: point.y + 600))
        controller.lookForPointer(at: ProcessInfo.processInfo.systemUptime + 100)
        #expect(seats.count == 3)
        recordAnnouncements()
        try drop("追加", on: cats[0])
        #expect(announcements == ["1件追加しました"])
        #expect(cats[0].shelf.items.count == 2 && cats[1].shelf.items.count == 1 && hand.shelf.items.isEmpty)
        #expect(texts(in: controller.small(of: cats[0])).contains("1件追加"))
        #expect(controller.current === cats[1] && controller.isVisible && !controller.isOpen)
        // They go when it has been seen where the text went.
        await controller.delivery?.value
        #expect(!controller.isVisible)
    }

    @Test func aDropOnTheBigWorkspaceAlsoEndsTheShake() async throws {
        let cat = try makeCat("first")
        controller.showForDrag(near: point)
        let target = content.pocket
        clipboard.board.clearContents()
        clipboard.board.setString("note", forType: .string)
        let drag = TestDrag(clipboard.board, at: target.face.center, sequence: 1)
        try #require(target.draggingEntered(drag) == .copy)
        try #require(target.performDragOperation(drag))
        target.draggingEnded(drag)
        controller.dragEnded(at: try middle(of: target))
        try #require(cat.shelf.items.count == 2)
        #expect(controller.isVisible)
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

    // MARK: From one cat to another

    /// Drops what `source` carries on `target`, as AppKit does it. Returns whether it was taken.
    private func drop(_ source: ShelfDragSource, on target: DropTargetView) -> Bool {
        clipboard.board.clearContents()
        let drag = TestDrag(clipboard.board, at: .zero, sequence: 7)
        drag.draggingSource = source
        guard target.draggingEntered(drag) == .private, target.isTargeted, target.draggingUpdated(drag) == .private else {
            #expect(!target.isTargeted)
            source.end([])
            return false
        }
        let taken = target.performDragOperation(drag)
        target.draggingEnded(drag)
        #expect(!target.isTargeted)
        source.end(taken ? .private : [])
        return taken
    }

    @Test func aCardMovesToTheCatThatItIsDroppedOn() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        let page = try original("a.txt")
        cats[0].shelf.append([page])
        controller.use(cats[0])
        controller.unfold(near: point)
        let text = try #require(cats[0].shelf.items.first?.generatedFile)
        let card = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        #expect(card.source.ids == [text.id])
        #expect(drop(card.source, on: controller.small(of: cats[1])))
        #expect(cats[0].shelf.items == [page] && cats[1].shelf.items.count == 2 && cats[1].shelf.items.last?.id == text.id)
        #expect(texts(in: controller.small(of: cats[1])).contains("1件移動") && content.cat.failure == nil)
        #expect(controller.current === cats[0] && controller.isOpen)
        // The text went along into the folder of the other workspace.
        let copy = try #require(cats[1].shelf.items.last?.generatedFile)
        #expect(try copy.readText() == "会社案内" && copy.url.path.hasPrefix(cats[1].storage.root.path))
        #expect(!FileManager.default.fileExists(atPath: text.url.path))

        let last = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        #expect(drop(last.source, on: controller.small(of: cats[1])))
        // The workspace stays when it is empty, and the original is where it was.
        #expect(cats[0].shelf.items.isEmpty && controller.isOpen && FileManager.default.fileExists(atPath: page.url.path))
        restart()
        #expect(controller.cats.map(\.shelf.items.count) == [0, 0, 3])
        let moved = controller.cats[2].shelf
        #expect(moved.items.map(\.id).suffix(2) == [text.id, page.id])
        #expect(moved.refreshedItems(moved.items.map(\.id)).allSatisfy { $0.isAvailable })
        #expect(try moved.items[1].generatedFile?.readText() == "会社案内")
    }

    /// Everything moves from the folded cat to one that has just come out from behind it, and the other way round.
    @Test func thePapersMoveBetweenFoldedCats() throws {
        let cat = try makeCat("会社案内")
        cat.shelf.append([try original("a.txt")])
        controller.show(near: point)
        let papers = try content.drag(content.pocket.papers)
        #expect(!drop(papers.source, on: content.pocket) && cat.shelf.items.count == 2)
        #expect(drop(papers.source, on: controller.small(of: hand)))
        #expect(hand.shelf.items.count == 2 && cat.shelf.items.isEmpty && controller.isVisible)
        let back = try content.drag(controller.small(of: hand).papers)
        #expect(!drop(back.source, on: controller.small(of: hand)))
        #expect(drop(back.source, on: content.pocket))
        #expect(hand.shelf.items.isEmpty && cat.shelf.items.count == 2)
        #expect(try cat.shelf.items.first?.generatedFile?.readText() == "会社案内")
    }

    @Test func aShelfEmptiedByAMoveStaysToShowIt() throws {
        let cat = try makeCat("会社案内")
        controller.use(hand)
        controller.unfold(near: point)
        hand.shelf.append([try original("a.txt")])
        content.cat.keepsItems = true
        #expect(controller.move(hand.shelf.items, to: cat))
        #expect(hand.shelf.items.isEmpty && cat.shelf.items.count == 2 && controller.isOpen)
    }

    private func moves(_ id: ShelfItem.ID) throws -> NSMenuItem {
        try #require(content.menu(for: id)?.items.first { $0.title.hasSuffix("別の作業場に移す") })
    }

    @Test func theMenuMovesTheSelectionInItsOrder() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        controller.use(cats[0])
        controller.unfold(near: point)
        cats[0].shelf.append([try original("a.txt"), try original("b.txt")])
        let ids = cats[0].shelf.items.map(\.id)
        #expect(try moves(ids[0]).title == "別の作業場に移す" && moves(ids[0]).isEnabled)
        content.select(ids[2], command: true)
        content.select(ids[0], command: true)
        #expect(try moves(ids[1]).title == "別の作業場に移す")
        let menu = try #require(try moves(ids[0]).submenu)
        #expect(try moves(ids[0]).title == "選択分2件を別の作業場に移す" && menu.items.map(\.title) == ["手元", "見積"])
        menu.performActionForItem(at: 1)
        #expect(cats[0].shelf.items.map(\.id) == [ids[1]] && content.selectedIDs.isEmpty)
        #expect(cats[1].shelf.items.map(\.id).suffix(2) == [ids[2], ids[0]])
        // Without another cat there is nowhere to go.
        controller.rest(cats[1])
        controller.rest(cats[0])
        hand.shelf.append([try original("c.txt")])
        #expect(try content.menu(for: #require(hand.shelf.items.first).id)?.items.contains { $0.submenu != nil } == false)
    }

    @Test func theMenuAndDragSkipTheSameMissingOriginal() throws {
        let cat = try makeCat("test")
        let first = try original("valid.txt")
        let second = try original("missing.txt")
        hand.shelf.append([first, second])
        controller.use(hand)
        controller.unfold(near: point)
        content.select(first.id, command: true)
        content.select(second.id, command: true)
        try FileManager.default.removeItem(at: second.url)
        let card = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        try #require(card.source.ids == [first.id])
        card.end([])
        let move = try moves(first.id)
        #expect(move.isEnabled && move.title == "別の作業場に移す")
        let menu = try #require(move.submenu)
        menu.performActionForItem(at: 0)
        #expect(cat.shelf.items.dropFirst().map(\.id) == card.source.ids)
        #expect(hand.shelf.items.map(\.id) == [second.id])
        #expect(content.selectedIDs == [second.id])
        #expect(try !moves(second.id).isEnabled)
    }

    @Test func theMenuDistinguishesTheHandAndWorkspacesWithTheSameName() throws {
        let cats = try ["手元", "見積", "見積", "会社案内"].map(makeCat)
        controller.unfold(near: point)
        let id = try #require(cats[3].shelf.items.first?.id)
        let menu = try #require(try moves(id).submenu)
        #expect(menu.items.map(\.title) == ["手元", "作業場1「手元」", "作業場2「見積」", "作業場3「見積」"])
        menu.performActionForItem(at: 1)
        #expect(hand.shelf.items.isEmpty && cats[0].shelf.items.last?.id == id)
    }

    @Test func aReplacementDuringTheDragStaysOnTheSourceShelf() throws {
        let cat = try makeCat("test")
        controller.use(hand)
        let note = try original("during.txt")
        hand.shelf.append([note])
        controller.unfold(near: point)
        content.select(note.id, command: true)
        let card = try content.drag(#require(try content.cell(0).view as? ShelfDragOriginView))
        try FileManager.default.removeItem(at: note.url)
        try Data("new".utf8).write(to: note.url)
        let took = drop(card.source, on: controller.small(of: cat))
        #expect(!took)
        #expect(hand.shelf.items.map(\.id) == [note.id])
        #expect(content.selectedIDs == [note.id])
        #expect(cat.shelf.items.count == 1)
    }

    @Test func aSaveWhileTheMenuIsOpenKeepsTheNewVersionAtTheSource() throws {
        let source = try makeCat("会社案内")
        let page = try original("page.txt")
        source.shelf.append([page])
        controller.unfold(near: point)
        let menu = try #require(try moves(page.id).submenu)
        let draft = try files.makeFile("draft.txt", contents: "saved")
        _ = try FileManager.default.replaceItemAt(page.url, withItemAt: draft)
        menu.performActionForItem(at: 0)
        #expect(hand.shelf.items.isEmpty)
        let saved = try #require(source.shelf.refreshedItem(id: page.id))
        #expect(saved.isAvailable && saved.identity != page.identity)
    }

    @Test func anEarlierUndoExpiringDoesNotHideTheConfirmationOfAMove() throws {
        let cat = try makeCat("later")
        controller.use(hand)
        controller.unfold(near: point)
        let first = try original("valid.txt")
        let second = try original("other.txt")
        hand.shelf.append([first, second])
        let pointer = try middle(of: controller.small(of: cat).face)
        setPointer(pointer)
        controller.current.remove([second.id])
        try #require(controller.move([first], to: cat))
        try #require(controller.isVisible)
        try #require(controller.contains(pointer))
        try #require(controller.current.undoCount == 1)
        hand.finishRemoval()
        try #require(controller.current.undoCount == 0)
        #expect(controller.isVisible)
    }

    @Test func anOriginalThatIsThereAlreadyStaysOneItem() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        let url = try files.makeFile("a.txt")
        for cat in cats { cat.shelf.append([.file(FileReference(url: url))]) }
        controller.use(cats[0])
        controller.unfold(near: point)
        let there = cats[1].shelf.items.map(\.id)
        recordAnnouncements()
        #expect(controller.move([cats[0].shelf.items[1]], to: cats[1]))
        #expect(cats[0].shelf.items.count == 1 && cats[1].shelf.items.map(\.id) == there)
        #expect(texts(in: controller.small(of: cats[1])).contains("追加済み"))
        #expect(announcements == ["追加済み"])
    }

    @Test func aMoveThatFailsLeavesEverything() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        cats[0].shelf.append([try original("a.txt")])
        controller.use(cats[0])
        controller.unfold(near: point)
        let items = cats[0].shelf.items, there = cats[1].shelf.items
        let root = cats[1].storage.root
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        #expect(!controller.move(items, to: cats[1]))
        #expect(cats[0].shelf.items == items && cats[1].shelf.items == there)
        #expect(try items[0].generatedFile?.readText() == "会社案内")
        #expect(texts(in: content.view).contains { $0.contains("移せず") })
    }

    /// The undo is about what was taken off before, wherever the others have gone since.
    @Test func aMoveKeepsTheUndoAndWhatAReceiverIsReading() throws {
        let cats = try ["会社案内", "見積"].map(makeCat)
        let page = try original("a.txt")
        cats[0].shelf.append([page])
        controller.use(cats[0])
        controller.show(near: point)
        let drag = try content.drag(content.pocket.papers)
        let url = try #require((drag.writers.first as? NSURL) as URL?)
        drag.end(.copy)
        controller.current.remove([page.id])
        #expect(controller.move(cats[0].shelf.items, to: cats[1]))
        #expect(try String(contentsOf: url, encoding: .utf8) == "会社案内")
        #expect(controller.current.undoCount == 1)
        controller.current.undoRemoval()
        #expect(cats[0].shelf.items.map(\.id) == [page.id] && cats[1].shelf.items.count == 2)
        controller.workspaces.finish()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try cats[1].shelf.items.last?.generatedFile?.readText() == "会社案内")
    }

    // MARK: The box

    @Test func restingClearsTheCardsBeforeTheOldShelfLaysOutAgain() throws {
        let cat = try makeCat("書類")
        cat.shelf.append(try (0..<12).map { try original("item\($0).txt") })
        controller.unfold(near: point)
        let old = content
        let ids = cat.shelf.items.map(\.id)
        try #require(old.strip.count == ids.count)
        old.strip.reveal(at: 0)
        old.collectionView.collectionViewLayout?.invalidateLayout()
        controller.rest(cat)
        try #require(old.strip.count == 0)
        old.view.layoutSubtreeIfNeeded()
        #expect(old.collectionView.numberOfItems(inSection: 0) == 0)
        controller.wake(cat.id)
        #expect(content.cat.shelf.items.map(\.id) == ids)
    }

    @Test func droppingOnASleepingCatDoesNotMoveItemsToTheShelfBehindIt() throws {
        let resting = try makeCat("sleeping")
        let source = try makeCat("source")
        controller.rest(resting)
        controller.use(hand)
        controller.unfold(near: point)
        controller.toggleBox()
        let box = try #require(content.cover)
        content.view.layoutSubtreeIfNeeded()
        let sleeper = try #require(box.descendants.first { $0.accessibilityLabel()?.hasPrefix("sleeping、") == true })
        let p = sleeper.convert(NSPoint(x: sleeper.bounds.midX, y: sleeper.bounds.midY), to: nil)
        let anchor = try #require(content.view.superview)
        let hit = try #require(content.view.hitTest(anchor.convert(p, from: nil)))
        try #require(hit === sleeper)
        var target: NSView? = hit
        while let view = target, view.registeredDraggedTypes.isEmpty { target = view.superview }
        try #require(target === box)
        try #require(!controller.small(of: source).papers.isHiddenOrHasHiddenAncestor)
        let papers = try content.drag(controller.small(of: source).papers)
        #expect(!drop(papers.source, on: box))
        #expect(source.shelf.items.count == 1)
        #expect(hand.shelf.items.isEmpty)
        #expect(content.cover != nil)
        // A drop from another app still closes the box and adds to the current shelf.
        clipboard.board.setString("external", forType: .string)
        let external = TestDrag(clipboard.board, at: p, sequence: 8)
        try #require(box.draggingEntered(external) == .copy)
        #expect(box.performDragOperation(external))
        box.draggingEnded(external)
        #expect(content.cover == nil)
        #expect(try hand.shelf.items.first?.generatedFile?.readText() == "external")
        restart()
        #expect(controller.cats[1].shelf.items.count == 1)
    }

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
        #expect(seats == ["手元", "見積", "+", "箱"] && controller.workspaces.resting.map(\.workspace.name) == ["会社案内"])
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
        #expect(seats == ["手元", "会社案内", "+", "箱"] && controller.workspaces.resting.map(\.workspace.name) == ["見積"])
        #expect(try controller.current.shelf.items.first?.generatedFile?.readText() == "会社案内")
    }

    @Test func theOpenBoxShowsAnotherCatAsSoonAsItArrives() async throws {
        let first = try makeCat("first")
        try makeCat("second")
        controller.unfold(near: point)
        controller.toggleBox()
        try #require(content.cover != nil)
        let drag = TestDrag(clipboard.board, at: .zero, sequence: 1)
        drag.draggingSource = CatDragSource(id: first.id) {}
        try #require(row.box.draggingEntered(drag) == .move && row.box.performDragOperation(drag))
        try await Task.sleep(for: .milliseconds(50))
        try #require(controller.workspaces.resting.first?.workspace.id == first.id)
        let cover = try #require(content.cover)
        #expect(cover.descendants.contains { $0.accessibilityLabel()?.hasPrefix("first、") == true })
        #expect(!texts(in: cover).contains("箱は空です"))
    }

    @Test func aCatWaitsForItsFilesBeforeItSleeps() async throws {
        let cat = try makeCat("会社案内")
        let pending = try cat.reader.receive(["late.txt"], into: cat.shelf)
        controller.unfold(near: point)
        #expect(!row.box.accepts(cat.id) && !row.box.accepts(hand.id))
        #expect(!row.newcomer.isEnabled && controller.register() == nil)
        controller.rest(cat)
        controller.delete(cat)
        #expect(controller.cats.count == 2)
        _ = try pending.writeNextFile()
        await pending.deliver(to: cat.reader)
        #expect(row.box.accepts(cat.id) && row.newcomer.isEnabled && cat.shelf.items.count == 2)
    }

    @Test func puttingTheCatInTheBoxKeepsTheUndo() throws {
        let cat = try makeCat("restoreLater")
        controller.unfold(near: point)
        let url = try #require(cat.shelf.items.first?.url)
        controller.current.clear()
        try #require(controller.current.undoCount == 1)
        controller.rest(cat)
        controller.wake(cat.id)
        #expect(controller.current.undoCount == 1)
        controller.current.undoRemoval()
        #expect(controller.current.shelf.items.first?.url == url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        controller.current.clear()
        controller.rest(cat)
        cat.finishRemoval()
        controller.wake(cat.id)
        #expect(controller.current.undoCount == 0 && !FileManager.default.fileExists(atPath: url.path))
    }

    @Test func onlyAnEmptyWorkspaceCanBeDoneAwayWith() throws {
        let cat = try makeCat("会社案内")
        controller.unfold(near: point)
        let item = try #require(controller.menuItems(for: cat).last as? ActionMenuItem)
        #expect(item.title == "作業場をなくす" && !item.validateMenuItem(item))
        controller.delete(cat)
        #expect(controller.cats.count == 2)
        controller.current.clear()
        #expect(controller.isVisible && item.validateMenuItem(item) && cat.undoCount == 1)
        controller.delete(cat)
        #expect(controller.cats.count == 1 && controller.current === hand && seats == ["手元", "+"])
        restart()
        #expect(controller.cats.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Workspaces.noindex").path).isEmpty)
    }

    // MARK: Until the next start

    @Test func aFailedSaveAfterMovingItemsShowsTheNoticeAboveTheCards() throws {
        let target = try makeCat("行き先")
        hand.shelf.append([try original("a.txt")])
        controller.unfold(near: point)
        controller.toggleBox()
        try #require(content.cover != nil && controller.current === target)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try #require(controller.move(hand.shelf.items, to: target))
        let failure = try #require(controller.workspaces.saveProblem)
        #expect(content.cover == nil && !row.box.isOpen)
        #expect(target.failure == failure && texts(in: content.view).contains(failure.message))
    }

    @Test func aMoveKeepsBothCopiesUntilTheNewListIsSafe() throws {
        let source = try makeCat("移動する本文")
        let target = try makeCat("行き先")
        try #require(controller.workspaces.save())
        let item = try #require(source.shelf.items.first)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try #require(controller.move([item], to: target))
        try #require(controller.workspaces.saveProblem != nil && controller.workspaces.store?.needsRecovery == true)
        let copy = try #require(target.shelf.items.last?.generatedFile)
        #expect(copy.url != item.url && source.shelf.items.isEmpty)
        controller.workspaces.finish()
        #expect(try item.generatedFile?.readText() == "移動する本文")
        #expect(try copy.readText() == "移動する本文")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let recovered = Self.start(files.storage, in: folder)
        #expect(recovered.cats[1].shelf.items.isEmpty)
        #expect(try recovered.cats[2].shelf.items.last?.generatedFile?.readText() == "移動する本文")
        recovered.workspaces.finish()
        #expect(!manager.fileExists(atPath: item.url.path))
        #expect(try copy.readText() == "移動する本文")
    }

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
        #expect(controller.current.shelf.items.map(\.id) == cats[0].shelf.items.map(\.id))
        #expect(content.cat.keepsItems && content.pocket.face.count == 2)
        #expect(controller.current.shelf.refreshedItems(controller.current.shelf.items.map(\.id)).allSatisfy { $0.isAvailable })
    }

    @Test func aRemovedItemIsGoneAfterTheRestartEvenIfItCouldBeUndone() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        let url = try #require(cat.shelf.items.first?.url)
        controller.current.clear()
        #expect(controller.current.undoCount == 1 && FileManager.default.fileExists(atPath: url.path))
        controller.current.undoRemoval()
        #expect(cat.shelf.items.count == 1)
        controller.current.clear()
        restart()
        #expect(controller.cats.last?.shelf.items.isEmpty == true && !FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aNewTextWithTheSameNameBelongsOnlyToItsOwnCard() throws {
        controller.unfold(near: point)
        let cat = try #require(controller.register())
        controller.finishNaming()
        let original = try clipboard.dropText("header\nBEFORE", into: cat.shelf, using: cat.reader)
        try #require(controller.workspaces.save())
        try FileManager.default.removeItem(at: original.url)
        let later = try clipboard.dropText("header\nDIFFERENT", into: cat.shelf, using: cat.reader)
        try #require(original.url == later.url)
        try #require(cat.shelf.items[0].isAvailable == false)
        restart()
        try #require(controller.current.id == cat.id)
        let restored = controller.current.shelf.items
        try #require(restored.count == 2 && restored[0].id == original.id && restored[1].id == later.id)
        #expect(!restored[0].isAvailable)
        #expect(throws: (any Error).self) { try restored[0].generatedFile?.readText() }
        controller.current.remove([original.id])
        controller.current.finishRemoval()
        let remaining = try #require(controller.current.shelf.refreshedItem(id: later.id))
        #expect(remaining.isAvailable)
        #expect(try remaining.generatedFile?.readText() == "header\nDIFFERENT")
    }

    @Test func aFullDiskIsToldOnce() throws {
        let cat = try makeCat("会社案内")
        controller.show(near: point)
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        cat.rename("見積")
        #expect(!controller.workspaces.save() && content.cat.failure != nil)
        content.cat.failure = nil
        #expect(!controller.workspaces.save() && content.cat.failure == nil)
        try FileManager.default.removeItem(at: folder)
        #expect(controller.workspaces.save())
    }

    @Test func aHiddenSaveFailureIsReportedAndRecovered() async throws {
        let cat = try makeCat("persisted")
        try #require(controller.workspaces.save())
        controller.unfold(near: point)
        let note = try clipboard.dropText("not saved", into: cat.shelf, using: cat.reader)
        let url = note.url
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        controller.hide()
        try await Task.sleep(for: .milliseconds(800))
        try #require(controller.workspaces.saveProblem != nil)
        controller.unfold(near: point)
        #expect(content.cat.failure == controller.workspaces.saveProblem)
        controller.hide()
        let termination = AppTermination()
        let updater = AppUpdater(termination: termination)
        for updating in [false, true] {
            if updating { try #require(updater.updaterShouldRelaunchApplication(updater.controller.updater)) }
            let reply = termination.requestQuit(with: controller) { alert in
                #expect(alert.messageText.contains("保存できません"))
                #expect(alert.buttons.first?.title == "キャンセル" && alert.buttons.first?.keyEquivalent == "\r")
                #expect(alert.buttons.last?.title == (updating ? "再起動してアップデート" : "このまま終了"))
                return .alertFirstButtonReturn
            }
            #expect(reply == .terminateCancel)
        }
        // A forced termination can still happen. Only the directory with the files was writable.
        controller.workspaces.finish()
        try #require(manager.fileExists(atPath: url.path))
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let loaded = Self.start(files.storage, in: folder)
        #expect(loaded.current.shelf.items.contains(where: { $0.id == note.id }))
        #expect(try String(contentsOf: url, encoding: .utf8) == "not saved")
        #expect(loaded.workspaces.save())
        #expect(loaded.workspaces.store?.needsRecovery == false)
        #expect(Self.start(files.storage, in: folder).current.shelf.items.map(\.id) == cat.shelf.items.map(\.id))
    }

    @Test func aListPutAsideDoesNotPreventCleaningUpLaterWorkspaces() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: folder.appendingPathComponent("Workspaces.json"))
        restart()
        try #require(controller.workspaces.store?.hasUnreadList == true)
        recordAnnouncements()
        controller.unfold(near: point)
        #expect(announcements == [ShelfNotice.unreadWorkspaces.message])
        let cat = try makeCat("afterUnread")
        controller.show(near: point)
        let url = try #require(cat.shelf.items.first?.url)
        let drag = try content.drag(content.pocket.papers)
        drag.end(.copy)
        controller.current.clear()
        controller.delete(cat)
        try #require(controller.cats.count == 1)
        try #require(FileManager.default.fileExists(atPath: url.path))
        restart()
        #expect(!FileManager.default.fileExists(atPath: url.path), "known disposable file should be cleaned at quit")
        restart()
        #expect(!FileManager.default.fileExists(atPath: url.path), "still present two launches after deletion")
    }

    /// The menu bar shows and empties what is at hand, whichever cat is in use.
    @Test func whatIsAtHandCanBeEmptiedBesideAWorkspace() throws {
        let cat = try makeCat("会社案内")
        hand.shelf.append([try original("a.txt")])
        controller.unfold(near: point)
        hand.clear()
        #expect(hand.shelf.items.isEmpty && hand.undoCount == 1 && cat.shelf.items.count == 1)
        #expect(controller.isOpen && controller.current === cat && controller.current.undoCount == 0)
        hand.undoRemoval()
        #expect(hand.shelf.items.count == 1)
    }
}
