import AppKit
import Testing
@testable import Shelf

@MainActor
final class FilePromiseTests {
    private let files = TestFiles()
    private let controller: ShelfController
    private var reader: InboundReader { controller.reader }
    private var shelf: Shelf { controller.shelf }

    init() {
        controller = ShelfController(storage: files.storage)
        let frame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        controller.show(near: CGPoint(x: frame.midX, y: frame.midY))
    }

    isolated deinit {
        controller.hide()
    }

    private func takeAll() {
        controller.remove(shelf.items.map(\.id), keepingFilesFor: 0)
    }

    private func receive(_ receiver: DeferredPromiseReceiver) {
        let shelf = shelf
        reader.receivePromises([receiver]) { shelf.append($0) }
    }

    private func dropView() throws -> ShelfDropView {
        let view = try #require(controller.viewController?.view)
        view.layoutSubtreeIfNeeded()
        return try #require(view.subviews.compactMap { $0 as? ShelfDropView }.first)
    }

    private func messages() throws -> [String] {
        try dropView().subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
    }

    @Test func aLateFileKeepsTheSelectionPreviewAndStatusVisible() async throws {
        let text = try files.storage.write(Data("text".utf8), named: "Note.txt")
        shelf.append([.generated(text, .text)])
        let receiver = DeferredPromiseReceiver(names: ["bad.txt", "late.txt"])
        receive(receiver)
        await receiver.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        let view = try #require(controller.viewController)
        let cell = try view.cell(0)
        let grid = try #require(cell.view.enclosingScrollView)
        let gridSize = grid.frame.size
        cell.onSelect?(text.id, false)
        try view.press("本文を確認")
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        #expect(grid.frame.size == gridSize)
        let status = try #require(try dropView().subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
        #expect(!status.frame.intersects(grid.frame))
        #expect(status.frame.height >= status.intrinsicContentSize.height)
        _ = try receiver.writeNextFile()
        await receiver.deliver(to: reader)
        #expect(try messages() == ["受信完了・失敗 1件"])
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
        let receiver = DeferredPromiseReceiver(names: ["failed.html", "late.html"])
        receive(receiver)
        let view = try #require(controller.viewController)
        let panel = try #require(view.view.window)
        let screen = try #require(panel.screen?.visibleFrame)
        controller.show(near: CGPoint(x: screen.midX, y: screen.minY))
        let grid = try #require(try view.cell(0).view.enclosingScrollView)
        let size = grid.frame.size
        for (index, id) in ids.enumerated() { try view.cell(index).onSelect?(id, true) }
        try view.press("Markdown にまとめる")
        let copy = try #require(view.button("1件のみコピー"))
        let textView = try #require(view.view.descendants.compactMap { $0 as? NSTextView }.first)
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
        #expect(try messages() == ["受信完了・失敗 1件"])
        #expect(view.selectedIDs == ids)
        #expect(view.button("1件のみコピー") === copy)
        #expect(last.visibleRect.contains(last.bounds))
        #expect(grid.frame.size == size)
        #expect(screen.contains(panel.frame))
        let dragAll = try #require(view.view.subviews.compactMap { $0 as? ShelfDragOriginView }.first)
        #expect(dragAll.accessibilityLabel() == "すべての項目をドラッグ（7件）")
        #expect(textView.string.contains("chosen"))
    }

    @Test func failureReplacesTheEmptyHintUntilTheNextSuccessfulDrop() async throws {
        let drop = try dropView()
        let grid = try #require(drop.subviews.compactMap { $0 as? NSScrollView }.first)
        let idleFrame = grid.frame
        #expect(idleFrame.height == ShelfController.size.height - ShelfViewController.handleHeight)
        #expect(try messages() == ["ここにドロップ"])

        let failed = DeferredPromiseReceiver(names: ["a.txt", "b.txt"])
        receive(failed)
        #expect(try messages() == ["受信待ち 2件"])
        await failed.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        let status = try #require(drop.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
        #expect(drop.bounds.size == ShelfController.size)
        #expect(status.isAccessibilityElement())
        #expect(status.accessibilityValue() == "受信待ち 1件・失敗 1件")
        #expect(status.frame.width >= status.intrinsicContentSize.width)
        #expect(status.frame.height >= status.intrinsicContentSize.height)
        #expect(idleFrame.contains(status.frame))
        #expect(!grid.frame.intersects(status.frame))

        await failed.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        #expect(try messages() == ["受信完了・失敗 2件"])
        #expect(controller.isVisible)
        #expect(shelf.items.isEmpty)

        let next = DeferredPromiseReceiver(names: ["next.txt"])
        receive(next)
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
        let view = try #require(controller.viewController?.view)
        let dragAll = try #require(view.subviews.compactMap { $0 as? ShelfDragOriginView }.first)
        let count = try #require(dragAll.subviews.compactMap { $0 as? NSTextField }.first)
        shelf.append([.file(FileReference(url: files.storage.root.appendingPathComponent("missing.txt")))])
        let first = DeferredPromiseReceiver(names: ["a.txt", "b.txt"])
        let second = DeferredPromiseReceiver(names: ["c.txt"])
        receive(first)
        await first.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
        receive(second)
        #expect(try messages() == ["受信待ち 2件・失敗 1件"])
        #expect(dragAll.isHidden)

        _ = try second.writeNextFile()
        await second.deliver(to: reader)
        #expect(try messages() == ["受信待ち 1件・失敗 1件"])
        #expect(!dragAll.isHidden)
        #expect(count.stringValue == "1")
        #expect(dragAll.accessibilityLabel() == "すべての項目をドラッグ（1件）")
        let center = NSPoint(x: dragAll.frame.midX, y: dragAll.frame.midY)
        #expect(view.hitTest(view.convert(center, to: view.superview)) === dragAll)

        controller.hide()
        _ = try first.writeNextFile()
        await first.deliver(to: reader)
        #expect(!controller.isVisible)
        controller.show(near: .zero)
        #expect(try messages() == ["受信完了・失敗 1件"])
        #expect(count.stringValue == "2")
        #expect(dragAll.accessibilityLabel() == "すべての項目をドラッグ（2件）")
    }

    @Test func lastItemDoesNotHideShelfWhileAFileIsStillArriving() async throws {
        let existing = GeneratedFile(url: files.storage.root.appendingPathComponent("existing.txt"))
        shelf.append([.generated(existing, .text)])
        let receiver = DeferredPromiseReceiver(names: ["promised.txt"])

        let shelf = shelf
        let accepted = reader.receivePromises([receiver]) { shelf.append($0) }
        #expect(accepted)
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
        let first = DeferredPromiseReceiver(names: ["first.txt", "second.txt"])
        let second = DeferredPromiseReceiver(names: ["third.txt"])
        receive(first)
        receive(second)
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

    @Test func clearingDuringDeliveryKeepsTheFolderUntilTheLastFailure() async throws {
        let first = DeferredPromiseReceiver(names: ["first.txt"])
        let second = DeferredPromiseReceiver(names: ["second.txt"])
        let shelf = shelf
        reader.receivePromises([first, second]) { shelf.append($0) }
        let file = try first.writeNextFile()
        let folder = file.deletingLastPathComponent()
        await first.deliver(to: reader)

        controller.clear()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(controller.isVisible)

        await second.deliver(to: reader, error: CocoaError(.userCancelled))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(!controller.isVisible)
    }

    @Test func deferredHideFinishesWhenEveryPendingFileFails() async throws {
        let existing = GeneratedFile(url: files.storage.root.appendingPathComponent("existing.txt"))
        shelf.append([.generated(existing, .text)])
        let receiver = DeferredPromiseReceiver(names: ["first.txt", "second.txt"])
        receive(receiver)
        takeAll()
        let error = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)

        await receiver.deliver(to: reader, error: error)
        #expect(reader.pendingFileCount == 1)
        #expect(controller.isVisible)
        await receiver.deliver(to: reader, error: error)
        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.isEmpty)
        #expect(!controller.isVisible)
        controller.show(near: .zero)
        #expect(try messages() == ["受信完了・失敗 2件"])
    }

    @Test func unverifiedDeliveryCountsAsAFailure() async throws {
        let receiver = DeferredPromiseReceiver(names: ["missing.png"])
        receive(receiver)
        await receiver.deliver(to: reader)
        #expect(try messages() == ["受信完了・失敗 1件"])
        #expect(shelf.items.isEmpty)
    }

    @Test(arguments: [["failed.txt"], []])
    func failedReceptionDoesNotHideAnUnusedEmptyShelf(names: [String]) async {
        let receiver = DeferredPromiseReceiver(names: names)
        receive(receiver)
        #expect(reader.pendingFileCount == 1)

        await receiver.deliver(to: reader, error: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        #expect(reader.pendingFileCount == 0)
        #expect(controller.isVisible)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: files.storage.root.path)) == [])
    }

    @Test func failedReceptionCannotEstablishOwnershipOfAPartialFile() async throws {
        let receiver = DeferredPromiseReceiver(names: ["partial.txt"])
        receive(receiver)
        let partial = try receiver.writeNextFile()

        await receiver.deliver(to: reader, error: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError))

        #expect(reader.pendingFileCount == 0)
        #expect(shelf.items.isEmpty)
        files.storage.removeAll()
        #expect(try String(contentsOf: partial, encoding: .utf8) == "promised contents")
        #expect(FileManager.default.fileExists(atPath: partial.deletingLastPathComponent().path))
    }

    @Test(arguments: [0, 1])
    func failedReceptionPreservesOtherFilesInTheDrop(failedIndex: Int) async throws {
        let receiver = DeferredPromiseReceiver(names: ["first.txt", "second.txt"])
        receive(receiver)
        var files: [URL] = []
        for index in 0..<2 {
            let url = try receiver.writeNextFile()
            files.append(url)
            let error = index == failedIndex ? NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError) : nil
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
