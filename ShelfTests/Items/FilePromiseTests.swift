import AppKit
import Testing
@testable import Shelf

@MainActor
final class FilePromiseTests: ShelfControllerFixture {
    private var reader: InboundReader { controller.current.reader }
    private let notReceived = "届きませんでした。元のアプリからもう一度ドラッグしてください"

    init() {
        super.init()
        // Nothing keeps the emptied shelf open.
        setPointer(CGPoint(x: -1e6, y: 0))
        controller.unfold(near: point)
    }

    private func takeAll() {
        controller.current.clear()
        controller.current.finishRemoval()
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
        let labels = try notices().descendants(of: NSTextField.self)
        let hint = drop.descendants(of: NSTextField.self).filter { $0.stringValue == "ここにドロップ" }
        return (labels + hint).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    @Test func aBurstUpdatesTheShelfAndStatusOnceWhileAnotherFileIsStillComing() async throws {
        let quick = (1...20).map { DeferredPromiseReceiver(names: ["\($0).txt"]) }
        let slow = DeferredPromiseReceiver(names: ["bad.txt", "late.txt"])
        var pending: [Int] = []
        let previous = reader.onPendingFilesChanged
        defer { reader.onPendingFilesChanged = previous }
        reader.onPendingFilesChanged = { [reader] in
            pending.append(reader.pendingFileCount)
            previous?()
        }
        var pendingAtAppend: [Int] = []
        let accepted = reader.receivePromises(quick + [slow]) { [shelf, reader] items in
            pendingAtAppend.append(reader.pendingFileCount)
            shelf.append(items)
        }
        try #require(accepted)
        #expect(pending == [22])
        let partial = try slow.writeNextFile()
        slow.deliverNext(error: CocoaError(.fileWriteUnknown))
        let urls = try quick.reversed().map { receiver in
            let url = try receiver.writeNextFile()
            receiver.deliverNext()
            return url
        }
        await drainMainQueue()
        #expect(pendingAtAppend == [22])
        #expect(pending == [22, 1])
        #expect(shelf.items.map(\.url) == urls)
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])

        let late = try slow.writeNextFile()
        await slow.deliver(to: reader)
        #expect(pendingAtAppend == [22, 1])
        #expect(pending == [22, 1, 0])
        #expect(shelf.items.map(\.url) == urls + [late])
        #expect(try messages() == ["受信完了・失敗 1件", "bad.txt", notReceived])
        for item in shelf.items {
            #expect(try String(contentsOf: item.url, encoding: .utf8) == "promised contents")
        }
        takeAll()
        #expect(try String(contentsOf: partial, encoding: .utf8) == "promised contents")
    }

    @Test func concurrentDeliveriesAddEachFileOnceInOneUpdate() async throws {
        let names = (1...48).map { "\($0).txt" }
        let receiver = try reader.receive(names, into: shelf)
        let folder = try #require(receiver.folder)
        let urls = try names.map { name in
            let url = folder.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return url
        }
        var changes = 0
        let reload = shelf.onChange
        shelf.onChange = { changes += 1; reload?() }
        receiver.deliverConcurrently(urls)
        await drainMainQueue()
        #expect(changes == 1 && reader.pendingFileCount == 0)
        #expect(shelf.items.count == names.count && Set(shelf.items.map(\.url)) == Set(urls))
        for item in shelf.items {
            #expect(try Data(contentsOf: item.url) == Data(item.name.utf8))
        }
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func interleavedDropsKeepTheirDestinationsAndTheOrderOfArrival() async throws {
        let first = DeferredPromiseReceiver(names: ["a.txt", "c.txt", "d.txt"])
        let second = DeferredPromiseReceiver(names: ["b.txt"])
        var delivered: [[URL]] = [[], []]
        for (index, receiver) in [first, second].enumerated() {
            // The last file of the first drop arrives during the append of the second drop.
            let next = receiver === second ? first : nil
            let accepted = reader.receivePromises([receiver]) { [shelf] items in
                delivered[index] += items.map(\.url)
                shelf.append(items)
                next?.deliverNext()
            }
            try #require(accepted)
        }
        let urls = try [first, second, first].map { receiver in
            let url = try receiver.writeNextFile()
            receiver.deliverNext()
            return url
        }
        let last = try first.writeNextFile()
        await drainMainQueue()
        await drainMainQueue()
        #expect(delivered == [[urls[0], urls[2], last], [urls[1]]])
        #expect(shelf.items.map(\.url) == urls + [last])
        #expect(reader.pendingFileCount == 0)
        takeAll()
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.storage.root.path).isEmpty)
    }

    @Test(arguments: [false, true])
    func anExtraFileCannotKeepTheFolderOrUseUpAnotherReceiversCount(stillReceiving: Bool) async throws {
        let first = DeferredPromiseReceiver(names: ["first.txt"])
        let last = DeferredPromiseReceiver(names: ["last.txt"])
        let accepted = reader.receivePromises(stillReceiving ? [first, last] : [first]) { [shelf] in shelf.append($0) }
        try #require(accepted)
        let nextDrop = try reader.receive([], into: shelf)
        let file = try first.writeNextFile()
        let folder = file.deletingLastPathComponent()
        let extra = folder.appendingPathComponent("extra.txt")
        try Data("extra".utf8).write(to: extra)
        first.deliverNext()
        first.deliverNext(extra)
        await drainMainQueue()
        #expect(shelf.items.map(\.url) == [file, extra])
        #expect(try String(contentsOf: extra, encoding: .utf8) == "extra")
        #expect(reader.pendingFileCount == (stillReceiving ? 2 : 1))
        takeAll()
        #expect(FileManager.default.fileExists(atPath: folder.path) == stillReceiving)
        if stillReceiving {
            await last.deliver(to: reader, error: CocoaError(.userCancelled))
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
        await nextDrop.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(reader.pendingFileCount == 0)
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
        let screen = controller.useRoomyScreen()
        controller.unfold(near: CGPoint(x: screen.minX, y: screen.minY))
        let cards = try #require(view.view.descendants(of: NSCollectionView.self).first)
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
        let omissions = view.view.descendants(of: NSTextField.self).filter { $0.stringValue == "除外・不正なテキスト" }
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
        controller.unfold(near: CGPoint(x: screen.minX, y: screen.maxY))
        #expect(try messages() == ["受信完了・失敗 1件", "failed.html", notReceived])
        #expect(view.selectedIDs == ids)
        #expect(view.button("1件のみコピー") === copy)
        #expect(last.visibleRect.contains(last.bounds))
        #expect(grid.frame.size == size)
        #expect(screen.contains(panel.frame))
        let dragAll = try #require(view.dragAllOrigin)
        #expect(dragAll.accessibilityLabel() == "ドラッグで渡せる全7件をコピー")
        #expect(textView.string.contains("chosen"))
    }

    @Test func failureReplacesTheEmptyHintUntilTheNextSuccessfulDrop() async throws {
        let drop = try dropView()
        let grid = try #require(drop.subviews.compactMap { $0 as? NSScrollView }.first)
        let idleFrame = grid.frame
        #expect(idleFrame.height == ShelfLayout.defaultSize.height - ShelfFooter.height - 12)
        #expect(try messages() == ["ここにドロップ"])

        let failed = try reader.receive(["a.txt", "b.txt"], into: shelf)
        #expect(try messages() == ["受信待ち 2件"])
        await failed.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        let status = try #require(try notices().descendants(of: NSTextField.self).first { !$0.isHidden })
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
        controller.unfold(near: .zero)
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
        #expect(controllerView.footer.selectAllButton.isHidden)
        #expect(dragAll.accessibilityLabel() == "渡せる項目なし")

        _ = try second.writeNextFile()
        await second.deliver(to: reader)
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        #expect(!controllerView.footer.selectAllButton.isHidden)
        #expect(dragAll.accessibilityLabel() == "ドラッグで渡せる全1件をコピー")

        controller.layout = ShelfLayout(columns: 2, cardSize: .tiny)
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        #expect(view.bounds.width == 252)
        controller.layout = ShelfLayout()
        controller.hide()
        _ = try first.writeNextFile()
        await first.deliver(to: reader)
        #expect(!controller.isVisible)
        controller.unfold(near: .zero)
        #expect(try messages() == ["受信完了・失敗 1件", "a.txt", notReceived])
        #expect(dragAll.accessibilityLabel() == "ドラッグで渡せる全2件をコピー")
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

        controller.current.clear()
        #expect(FileManager.default.fileExists(atPath: file.path))
        controller.current.finishRemoval()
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
        controller.current.clear()
        let second = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        controller.current.undoRemoval()
        #expect(shelf.items.map(\.name) == ["first.txt", "second.txt"])
        #expect(shelf.items.map(\.isAvailable) == [true, true])
        await receiver.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(controller.isVisible)
        takeAll()
        #expect(!FileManager.default.fileExists(atPath: second.deletingLastPathComponent().path))
    }

    @Test func aNewDropOntoAnEmptiedShelfKeepsItsFailureVisible() async throws {
        let note = try files.storage.write(Data("note".utf8), named: "note.txt")
        shelf.append([.generated(note, .text)])
        controller.current.clear()
        let receiver = try reader.receive(["late.txt"], into: shelf)
        await receiver.deliver(to: reader, error: CocoaError(.userCancelled))
        time.advance(by: 100)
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
        controller.unfold(near: .zero)
        #expect(try messages() == ["受信完了・失敗 2件", "first.txt、second.txt", notReceived])
    }

    @Test(arguments: [true, false])
    func deferredHideUsesTheCurrentSettingWhenTheLastDeliveryFails(enabled: Bool) async throws {
        controller.hidesWhenEmpty = !enabled
        shelf.append([.file(FileReference(url: try files.makeFile("item.txt")))])
        let receiver = try reader.receive(["pending.txt"], into: shelf)
        controller.current.clear()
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
        controller.unfold(near: .zero)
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
        let labels = notices.descendants(of: NSTextField.self)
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
