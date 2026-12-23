import AppKit
import Testing
@testable import Shelf

@MainActor
final class FilePromiseTests {
    private let files = TestFiles()
    private let controller: ShelfController
    private var reader: InboundReader { controller.reader }
    private var shelf: Shelf { controller.shelf }
    private let notReceived = "届きませんでした。元のアプリからもう一度ドラッグしてください"

    init() {
        controller = ShelfController(storage: files.storage)
        let frame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        controller.show(near: CGPoint(x: frame.minX, y: frame.midY))
    }

    isolated deinit {
        controller.hide()
    }

    private func takeAll() {
        controller.clear()
        controller.finishRemoval()
    }

    private func dropView() throws -> ShelfDropView {
        let view = try #require(controller.viewController?.view)
        view.layoutSubtreeIfNeeded()
        return try #require(view.subviews.compactMap { $0 as? ShelfDropView }.first)
    }

    private func notices() throws -> ShelfNotices {
        try #require(try dropView().subviews.compactMap { $0 as? ShelfNotices }.first)
    }

    private func messages() throws -> [String] {
        let drop = try dropView()
        let labels = try notices().descendants.compactMap { $0 as? NSTextField }
        let hint = drop.descendants.compactMap { $0 as? NSTextField }.filter { $0.stringValue == "ここにドロップ" }
        return (labels + hint).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    @Test func aLateFileKeepsTheSelectionPreviewAndStatusVisible() async throws {
        let text = try files.storage.write(Data("text".utf8), named: "Note.txt")
        shelf.append([.generated(text, .text)])
        let receiver = try reader.receive(["bad.txt", "late.txt"], into: shelf)
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        let view = try #require(controller.viewController)
        let cell = try view.cell(0)
        let grid = try #require(cell.view.enclosingScrollView)
        let gridSize = grid.frame.size
        cell.onSelect?(text.id, false)
        try view.press("本文を確認")
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        #expect(grid.frame.size == gridSize)
        let status = try notices()
        #expect(!status.frame.intersects(grid.frame))
        #expect(status.frame.height >= status.fittingSize.height)
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(try messages() == ["受信完了・失敗 1件", "bad.txt", notReceived])
        #expect(shelf.items.count == 2)
        #expect(view.selectedIDs == [text.id])
        #expect(try view.cell(0).showsSelection)
        #expect(try !view.cell(1).showsSelection)
        #expect(view.button("コピー") != nil)
        #expect(grid.frame.size == gridSize)
    }

    @Test func markdownAndItsOmissionsStayOnScreenAcrossLateDeliveriesAndHiding() async throws {
        let text = try files.storage.write(Data("chosen".utf8), named: "Note.txt")
        shelf.append([.generated(text, .text)])
        for index in 1...5 {
            let name = String(repeating: "長い名前", count: 8) + "\(index).txt"
            shelf.append([.generated(try files.storage.write(Data([0xff]), named: name), .text)])
        }
        let ids = shelf.items.map(\.id)
        let receiver = try reader.receive(["failed.html", "late.html"], into: shelf)
        let view = try #require(controller.viewController)
        let panel = try #require(view.view.window)
        let screen = try #require(panel.screen?.visibleFrame)
        controller.show(near: CGPoint(x: screen.minX, y: screen.minY))
        let cards = try #require(view.view.descendants.compactMap { $0 as? NSCollectionView }.first)
        let grid = try #require(cards.enclosingScrollView)
        view.view.layoutSubtreeIfNeeded()
        let size = grid.frame.size
        for (index, id) in ids.enumerated() {
            cards.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .centeredHorizontally)
            try view.cell(index).onSelect?(id, true)
        }
        try view.press("Markdown にまとめる")
        let copy = try #require(view.button("1件のみコピー"))
        let textView = try #require(view.textPreview)
        #expect(!textView.needsPanelToBecomeKey)
        #expect(textView.registeredDraggedTypes.isEmpty)
        #expect(!panel.isKeyWindow)
        #expect(screen.contains(panel.frame))
        #expect(grid.frame.size == size)
        for title in ["キャンセル", "1件のみコピー", "選択解除"] {
            let button = try #require(view.button(title))
            #expect(view.view.bounds.contains(button.convert(button.bounds, to: view.view)))
            #expect(button.frame.width >= button.intrinsicContentSize.width)
            #expect(!button.needsPanelToBecomeKey)
        }
        let omissions = view.view.descendants.compactMap { $0 as? NSTextField }.filter { $0.stringValue == "除外・不正なテキスト" }
        let last = try #require(omissions.last)
        #expect(omissions.count == 5)
        #expect(!last.visibleRect.intersects(last.bounds))
        last.scrollToVisible(last.bounds)
        #expect(last.visibleRect.contains(last.bounds))
        #expect(last.frame.width >= last.intrinsicContentSize.width)
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        controller.hide()
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        controller.show(near: CGPoint(x: screen.minX, y: screen.maxY))
        #expect(try messages() == ["受信完了・失敗 1件", "failed.html", notReceived])
        #expect(view.selectedIDs == ids)
        #expect(view.button("1件のみコピー") === copy)
        #expect(last.visibleRect.contains(last.bounds))
        #expect(grid.frame.size == size)
        #expect(screen.contains(panel.frame))
        let dragAll = try #require(view.dragAllOrigin)
        #expect(dragAll.accessibilityLabel() == "クリックで全選択。ドラッグで渡せる全7件をコピー")
        #expect(textView.string.contains("chosen"))
    }

    @Test func failureReplacesTheEmptyHintUntilTheNextSuccessfulDrop() async throws {
        let drop = try dropView()
        let grid = try #require(drop.subviews.compactMap { $0 as? NSScrollView }.first)
        let idleFrame = grid.frame
        #expect(idleFrame.height == ShelfLayout.defaultSize.height - ShelfViewController.handleHeight)
        #expect(try messages() == ["ここにドロップ"])

        let failed = try reader.receive(["a.txt", "b.txt"], into: shelf)
        #expect(try messages() == ["受信待ち 2件"])
        await failed.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        let status = try #require(try notices().descendants.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
        #expect(drop.bounds.size == ShelfLayout.defaultSize)
        #expect(status.isAccessibilityElement())
        #expect(status.accessibilityValue() == "受信待ち 1件・失敗 1件")
        #expect(status.frame.width >= status.intrinsicContentSize.width)
        #expect(status.frame.height >= status.intrinsicContentSize.height)
        #expect(idleFrame.contains(try notices().frame))
        #expect(!grid.frame.intersects(try notices().frame))

        await failed.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(try messages() == ["受信完了・失敗 2件", "a.txt、b.txt", notReceived])
        #expect(controller.isVisible)
        #expect(shelf.items.isEmpty)

        let next = try reader.receive(["next.txt"], into: shelf)
        #expect(try messages() == ["受信待ち 1件"])
        _ = try next.writeNextFile()
        await next.deliver(to: reader)
        #expect(try messages().isEmpty)
        #expect(grid.frame == idleFrame)
        takeAll()
        controller.show(near: .zero)
        #expect(try messages() == ["ここにドロップ"])
    }

    @Test func overlappingDropsKeepFailuresSeparateFromTheDragCount() async throws {
        let controllerView = try #require(controller.viewController)
        let view = controllerView.view
        let dragAll = try #require(controllerView.dragAllOrigin)
        shelf.append([.file(FileReference(url: files.storage.root.appendingPathComponent("missing.txt")))])
        let first = try reader.receive(["a.txt", "b.txt"], into: shelf)
        await first.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        let second = try reader.receive(["c.txt"], into: shelf)
        #expect(try messages() == ["受信待ち 2件・失敗 1件"])
        #expect(dragAll.isHidden)

        _ = try second.writeNextFile()
        await second.deliver(to: reader)
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        #expect(!dragAll.isHidden)
        let count = try #require(dragAll.descendants.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("渡せる") })
        #expect(count.stringValue == "渡せる全1件をドラッグ")
        #expect(dragAll.accessibilityLabel() == "クリックで全選択。ドラッグで渡せる全1件をコピー")
        let center = NSPoint(x: dragAll.frame.midX, y: dragAll.frame.midY)
        #expect(view.hitTest(view.convert(center, to: view.superview)) === dragAll)

        controller.layout = ShelfLayout(columns: 2, cardSize: .tiny)
        #expect(count.stringValue == "渡せる全1件")
        #expect(!count.isHiddenOrHasHiddenAncestor)
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        #expect(view.bounds.width == 252)
        controller.layout = ShelfLayout()
        controller.hide()
        _ = try first.writeNextFile()
        await first.deliver(to: reader)
        #expect(!controller.isVisible)
        controller.show(near: .zero)
        #expect(try messages() == ["受信完了・失敗 1件", "a.txt", notReceived])
        #expect(count.stringValue == "渡せる全2件をドラッグ")
        #expect(dragAll.accessibilityLabel() == "クリックで全選択。ドラッグで渡せる全2件をコピー")
    }

    @Test func lastItemDoesNotHideShelfWhileAFileIsStillArriving() async throws {
        let existing = GeneratedFile(url: files.storage.root.appendingPathComponent("existing.txt"))
        shelf.append([.generated(existing, .text)])
        let receiver = try reader.receive(["promised.txt"], into: shelf)
        #expect(reader.pendingFileCount == 1)
        takeAll()
        #expect(shelf.items.isEmpty)
        #expect(controller.isVisible)

        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.map(\.name) == ["promised.txt"])
        #expect(controller.isVisible)

        takeAll()
        #expect(!controller.isVisible)
    }

    @Test func waitsForEveryFileAcrossOverlappingDrops() async throws {
        let first = try reader.receive(["first.txt", "second.txt"], into: shelf)
        let second = try reader.receive(["third.txt"], into: shelf)
        #expect(reader.pendingFileCount == 3)

        let firstFile = try first.writeNextFile()
        let firstFolder = firstFile.deletingLastPathComponent()
        await first.deliver(to: reader)
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: firstFile.path))
        #expect(FileManager.default.fileExists(atPath: firstFolder.path))
        #expect(reader.pendingFileCount == 2)
        #expect(controller.isVisible)

        let otherFile = try second.writeNextFile()
        await second.deliver(to: reader)
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: otherFile.deletingLastPathComponent().path))
        #expect(reader.pendingFileCount == 1)
        #expect(controller.isVisible)

        let lastFile = try first.writeNextFile()
        await first.deliver(to: reader)
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.map(\.name) == ["second.txt"])
        #expect(FileManager.default.fileExists(atPath: lastFile.path))
        #expect(controller.isVisible)
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: firstFolder.path))
        #expect(!controller.isVisible)
    }

    @Test func aDeliveryCannotClaimTheOtherDropsFileWithTheSameName() async throws {
        let first = try reader.receive(["note.txt"], into: shelf)
        let second = try reader.receive(["note.txt"], into: shelf)
        let file = try second.writeNextFile()

        await first.deliver(file, to: reader)
        #expect(shelf.items.isEmpty)
        #expect(try messages() == ["受信待ち 1件・失敗 1件", "note.txt", notReceived])

        await second.deliver(to: reader)
        #expect(shelf.items.map(\.url) == [file])
        #expect(try String(contentsOf: file, encoding: .utf8) == "promised contents")
        #expect(try messages() == ["受信完了・失敗 1件", "note.txt", notReceived])
    }

    @Test func clearingDuringDeliveryKeepsTheFolderUntilTheLastFailure() async throws {
        let first = DeferredPromiseReceiver(names: ["first.txt"])
        let second = DeferredPromiseReceiver(names: ["second.txt"])
        let accepted = reader.receivePromises([first, second]) { [shelf] in shelf.append($0) }
        try #require(accepted)
        let file = try first.writeNextFile()
        let folder = file.deletingLastPathComponent()
        await first.deliver(to: reader)

        controller.clear()
        #expect(FileManager.default.fileExists(atPath: file.path))
        controller.finishRemoval()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(controller.isVisible)

        await second.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(!controller.isVisible)
    }

    @Test func undoWhileReceivingKeepsTheOrderOfArrival() async throws {
        let receiver = try reader.receive(["first.txt", "second.txt", "bad.txt"], into: shelf)
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        controller.clear()
        let second = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        controller.undoRemoval()
        #expect(shelf.items.map(\.name) == ["first.txt", "second.txt"])
        #expect(shelf.items.map(\.isAvailable) == [true, true])
        await receiver.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(controller.isVisible)
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: second.deletingLastPathComponent().path))
    }

    @Test func aNewDropOntoAnEmptiedShelfKeepsItsFailureVisible() async throws {
        let controller = ShelfController(storage: files.storage, waits: .init(emptied: 0.05))
        defer { controller.hide() }
        controller.pointer = { CGPoint(x: -1e6, y: 0) }
        controller.show(near: .zero)
        let note = try files.storage.write(Data("note".utf8), named: "note.txt")
        controller.shelf.append([.generated(note, .text)])
        controller.clear()
        let receiver = try controller.reader.receive(["late.txt"], into: controller.shelf)
        await receiver.deliver(to: controller.reader, error: CocoaError(.userCancelled))
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.isVisible)
    }

    @Test func deferredHideFinishesWhenEveryPendingFileFails() async throws {
        let existing = GeneratedFile(url: files.storage.root.appendingPathComponent("existing.txt"))
        shelf.append([.generated(existing, .text)])
        let receiver = try reader.receive(["first.txt", "second.txt"], into: shelf)
        takeAll()
        let error = CocoaError(.userCancelled)

        await receiver.deliver(to: reader, error: error)
        #expect(reader.pendingFileCount == 1)
        #expect(controller.isVisible)
        await receiver.deliver(to: reader, error: error)
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.isEmpty)
        #expect(!controller.isVisible)
        controller.show(near: .zero)
        #expect(try messages() == ["受信完了・失敗 2件", "first.txt、second.txt", notReceived])
    }

    @Test(arguments: [true, false])
    func deferredHideUsesTheCurrentSettingWhenTheLastDeliveryFails(enabled: Bool) async throws {
        controller.hidesWhenEmpty = !enabled
        shelf.append([.file(FileReference(url: try files.makeFile("item.txt")))])
        let receiver = try reader.receive(["pending.txt"], into: shelf)
        controller.clear()
        #expect(controller.isVisible)
        controller.hidesWhenEmpty = enabled
        await receiver.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(shelf.items.isEmpty)
        #expect(controller.isVisible == !enabled)
    }

    @Test func unverifiedDeliveryCountsAsAFailure() async throws {
        let receiver = try reader.receive(["missing.png"], into: shelf)
        await receiver.deliver(to: reader)
        #expect(try messages() == ["受信完了・失敗 1件", "missing.png", notReceived])
        #expect(shelf.items.isEmpty)
    }

    @Test func aFailedFileIsNamedOnlyOnceNoOtherCanBeMeant() async throws {
        let receiver = try reader.receive(["a.txt", "b.txt", "c.txt"], into: shelf)
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(try messages() == ["受信完了・失敗 1件", "b.txt", notReceived])
        #expect(shelf.items.map(\.name) == ["a.txt", "c.txt"])
        // The URL that came with the error names the folder.
        let folder = try #require(receiver.folder)
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aFailedFileStaysUnnamedWhenAnotherCameUnderAnUnannouncedName() async throws {
        let receiver = try reader.receive(["a.txt", "b.txt"], into: shelf)
        let renamed = try #require(receiver.folder).appendingPathComponent("a 2.txt")
        try Data("renamed".utf8).write(to: renamed)
        await receiver.deliver(renamed, to: reader)
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(shelf.items.map(\.name) == ["a 2.txt"])
        #expect(try messages() == ["受信完了・失敗 1件", "名前を確認できないファイル 1件", notReceived])
    }

    @Test func failuresWithDifferentCausesAreToldApart() async throws {
        let full = "Mac の空き容量が足りず、保存できませんでした。空きを作り、もう一度ドラッグしてください"
        let first = try reader.receive(["a.txt", "b.txt"], into: shelf)
        await first.deliver(to: reader, error: CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]))
        await first.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(try messages() == ["受信完了・失敗 2件", "名前を確認できないファイル 1件", full, "名前を確認できないファイル 1件", notReceived])

        let second = try reader.receive(["c.txt"], into: shelf)
        #expect(try messages() == ["受信待ち 1件"])
        await second.deliver(to: reader, error: CocoaError(.fileWriteOutOfSpace))
        #expect(try messages() == ["受信完了・失敗 1件", "c.txt", full])
        #expect(shelf.items.isEmpty)
    }

    @Test func aFileThatCannotBeRecordedIsNamedAndRemoved() async throws {
        let receiver = try reader.receive(["kept.txt", "lost.txt"], into: shelf)
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        let lost = try receiver.writeNextFile()
        let root = files.storage.root.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root) }
        await receiver.deliver(to: reader)
        #expect(!FileManager.default.fileExists(atPath: lost.path))
        #expect(shelf.items.map(\.name) == ["kept.txt"])
        #expect(try messages() == ["受信完了・失敗 1件", "lost.txt", "保存できませんでした。もう一度ドラッグしてください"])
    }

    /// The longest messages at the narrowest width push the cards down instead of covering them.
    @Test(arguments: [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout()], [NSScroller.Style.overlay, .legacy])
    func noticesFitAboveTheCards(layout: ShelfLayout, scroller: NSScroller.Style) async throws {
        controller.layout = layout
        controller.show(near: .zero)
        let drop = try dropView()
        let grid = try #require(drop.subviews.compactMap { $0 as? NSScrollView }.first)
        grid.scrollerStyle = scroller
        let name = String(repeating: "長い名前", count: 12) + ".png"
        let receiver = try reader.receive([name], into: shelf)
        let view = try #require(controller.viewController)
        view.view.layoutSubtreeIfNeeded()
        #expect(grid.contentSize.height >= layout.cardSize.size.height)
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteOutOfSpace))
        view.view.layoutSubtreeIfNeeded()
        let notices = try notices()
        #expect(view.view.frame.size == view.panelSize)
        #expect(view.view.bounds.width == layout.size.width)
        #expect(!notices.frame.intersects(grid.frame))
        #expect(grid.contentSize.height >= layout.cardSize.size.height)
        #expect(notices.frame.height >= notices.fittingSize.height)
        let labels = notices.descendants.compactMap { $0 as? NSTextField }
        #expect(labels.count == 3)
        for label in labels {
            let row = try #require(label.superview)
            #expect(notices.bounds.contains(row.convert(label.alignmentRect(forFrame: label.frame), to: notices)))
        }
        let message = try #require(labels.last)
        let needed = message.sizeThatFits(NSSize(width: message.frame.width, height: .greatestFiniteMagnitude))
        #expect(message.frame.height >= needed.height)
        #expect(labels[1].toolTip == name)
        let next = try reader.receive(["next.txt"], into: shelf)
        _ = try next.writeNextFile()
        await next.deliver(to: reader)
        #expect(view.panelSize == layout.size)
    }

    @Test(arguments: [["failed.txt"], []])
    func failedReceptionDoesNotHideAnUnusedEmptyShelf(names: [String]) async throws {
        let receiver = try reader.receive(names, into: shelf)
        #expect(reader.pendingFileCount == 1)

        await receiver.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(reader.pendingFileCount == 0)
        #expect(controller.isVisible)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.storage.root.path).isEmpty)
    }

    @Test func failedReceptionCannotEstablishOwnershipOfAPartialFile() async throws {
        let receiver = try reader.receive(["partial.txt"], into: shelf)
        let partial = try receiver.writeNextFile()

        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))

        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.isEmpty)
        files.storage.removeAll()
        #expect(try String(contentsOf: partial, encoding: .utf8) == "promised contents")
        #expect(FileManager.default.fileExists(atPath: partial.deletingLastPathComponent().path))
    }

    @Test(arguments: [0, 1])
    func failedReceptionPreservesOtherFilesInTheDrop(failedIndex: Int) async throws {
        let receiver = try reader.receive(["first.txt", "second.txt"], into: shelf)
        var files: [URL] = []
        for index in 0..<2 {
            let url = try receiver.writeNextFile()
            files.append(url)
            let error = index == failedIndex ? CocoaError(.fileWriteUnknown) : nil
            await receiver.deliver(to: reader, error: error)
            if index == 0 {
                // The next provider still needs this folder, even if the first delivery failed.
                #expect(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
            }
        }

        let kept = files[1 - failedIndex]
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.map(\.url) == [kept])
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(FileManager.default.fileExists(atPath: files[failedIndex].path))
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: kept.path))
        #expect(try String(contentsOf: files[failedIndex], encoding: .utf8) == "promised contents")
    }
}
