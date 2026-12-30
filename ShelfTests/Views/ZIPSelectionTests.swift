import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Shelf

@MainActor
final class ZIPSelectionTests: ShelfViewFixture {
    override init() {
        super.init()
        do {
            try addFile("湖.png", contents: "photo")
            try addFile("地図.pdf", contents: "map")
            try addText("行程", named: "計画.txt")
        } catch {
            Issue.record(error)
        }
    }

    private func start() throws -> Task<Void, Never> {
        try controller.press("ZIP にまとめる")
        return try #require(controller.cat.workbench.task)
    }

    @Test(arguments: ShelfLayout.CardSize.allCases, ShelfLayout.columnRange)
    func theThreeFormsStaySideBySideAsTheSelectionChanges(cardSize: ShelfLayout.CardSize, columns: Int) throws {
        // Nothing but a ZIP can be made of it.
        try addFile("動画.mp4")
        controller.shelfLayout = ShelfLayout(columns: columns, cardSize: cardSize)
        let titles = ["テキストにする", "PDF にする", "ZIP にまとめる"]
        var positions: [NSRect] = []
        for index in [nil, 0, 1, 2, 3] as [Int?] {
            if let index { controller.pickOnly(shelf.items[index].id) }
            controller.view.layoutSubtreeIfNeeded()
            let frames = try titles.map { title in
                let button = try #require(controller.button(title))
                #expect(button.isEnabled == (index != nil && (index != 3 || title == titles[2])))
                #expect(button.acceptsFirstMouse(for: nil))
                #expect(!button.needsPanelToBecomeKey)
                // The name is all that the button shows.
                #expect(button.texts == [title])
                #expect(button.toolTip?.isEmpty == false && button.toolTip == button.accessibilityHelp())
                let name = try #require(button.descendants(of: NSTextField.self).first)
                let shown = name.convert(name.bounds, to: button)
                #expect(button.bounds.insetBy(dx: 2, dy: 2).contains(shown))
                // Its own limit would hide a line that is cut off.
                name.maximumNumberOfLines = 0
                let needed = name.sizeThatFits(NSSize(width: shown.width, height: .greatestFiniteMagnitude))
                #expect(needed.width <= shown.width + 0.5 && needed.height <= shown.height + 0.5)
                return button.convert(button.bounds, to: controller.view)
            }
            #expect(frames[0].maxX < frames[1].minX && frames[1].maxX < frames[2].minX)
            #expect(Set(frames.map(\.minY)).count == 1 && Set(frames.map(\.height)).count == 1)
            if positions.isEmpty { positions = frames }
            #expect(positions == frames)
        }
    }

    @Test func contentsMatchTheDeliveredZIPAfterResolvingDuplicateNames() async throws {
        let duplicate = try files.storage.makeFolder().appendingPathComponent("地図.pdf")
        try Data("second map".utf8).write(to: duplicate)
        shelf.append([.file(FileReference(url: duplicate))])
        try select(1, 3)
        await (try start()).value
        #expect(try #require(controller.button("中身") as? ShelfButton).isOn == false)
        try controller.press("中身")
        #expect(try #require(controller.button("中身") as? ShelfButton).isOn)
        for layout in [ShelfLayout(columns: 2, cardSize: .small), ShelfLayout(columns: 6, cardSize: .large)] {
            controller.shelfLayout = layout
            controller.view.layoutSubtreeIfNeeded()
            #expect(controller.selectedIDs == [shelf.items[1].id, shelf.items[3].id])
            #expect(controller.textPreview?.string == "1. 地図.pdf\n2. 地図 2.pdf")
        }
        let drag = try controller.dragResult(named: "Okineko.zip")
        drag.end(.copy)
        try controller.press("中身")
        #expect(controller.textPreview == nil)
        #expect(controller.resultOrigin(named: "Okineko.zip") != nil)
        let destination = TestFiles()
        let copy = try destination.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try drag.provider.write(to: copy)
        try destination.storage.checkZIP(at: copy, contents: [
            "地図.pdf": Data("map".utf8), "地図 2.pdf": Data("second map".utf8),
        ])
    }

    @Test func theButtonAndThePapersTellWhatTheyTakeBeforeAndAfterSelectingAll() async throws {
        try select(2, 1)
        let papers = try #require(controller.dragAllOrigin)
        func check(_ title: String, available: Int = 3) {
            #expect(controller.footer.selectAllButton.title == title && controller.footer.selectAllButton.accessibilityLabel() == title)
            #expect(papers.accessibilityLabel() == "ドラッグで渡せる全\(available)件をコピー")
        }
        check("全選択")
        try controller.press("全選択")
        #expect(controller.selectedIDs == shelf.items.map(\.id))
        check("全解除")
        try controller.press("全解除")
        #expect(controller.selectedIDs.isEmpty)
        check("全選択")
        try FileManager.default.removeItem(at: shelf.items[0].url)
        try await shelf.refreshFilesAndWait()
        check("全選択", available: 2)
        try controller.press("全選択")
        check("全解除", available: 2)
    }

    @Test(arguments: [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout()])
    func dragPreviewsMatchTheFilesAndTheZIP(layout: ShelfLayout) async throws {
        try select(2, 0)
        controller.shelfLayout = layout
        controller.view.layoutSubtreeIfNeeded()
        let grid = try #require(controller.view.descendants(of: NSCollectionView.self).first)
        grid.scrollToItems(at: [IndexPath(item: 2, section: 0)], scrollPosition: .right)
        let single = try #require(try controller.cell(1).view as? ShelfDragOriginView)
        let selected = try #require(try controller.cell(2).view as? ShelfDragOriginView)
        let all = try #require(controller.dragAllOrigin)
        #expect(single.accessibilityHelp() == "ドラッグでこの1件をコピー")
        #expect(selected.accessibilityHelp() == "ドラッグで選択分2件をコピー")
        let urls = shelf.items.map(\.url)
        for (origin, expected, announcement) in [
            (single, [urls[1]], "この1件をコピー、地図.pdf"),
            (selected, [urls[2], urls[0]], "選択分2件をコピー、計画.txt"),
            (all, urls, "全3件をコピー、湖.png"),
        ] {
            let drag = try controller.drag(origin)
            #expect(drag.writers as? [URL] == expected)
            #expect(drag.image.accessibilityDescription == announcement)
            drag.end([])
        }
        await (try start()).value
        controller.view.layoutSubtreeIfNeeded()
        let zip = try #require(controller.resultOrigin(named: "Okineko.zip"))
        #expect(zip.accessibilityValue() as? String == "ZIP 1件（2件収録）")
        let drag = try controller.drag(zip)
        #expect(drag.image.accessibilityDescription == "ZIP 1件をコピー、Okineko.zip（2件収録）")
        #expect(drag.writers.count == 1)
        let provider = try #require(drag.writers.first as? NSFilePromiseProvider)
        drag.end(.copy)
        let copy = try files.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try provider.write(to: copy)
        try files.storage.checkZIP(at: copy, contents: ["計画.txt": Data("行程".utf8), "湖.png": Data("photo".utf8)])
    }

    @Test func refreshedSelectionIsFrozenAtPressAndEachDragKeepsItsOwnPromise() async throws {
        try select(1, 0)
        let original = shelf.items[1]
        let photo = shelf.items[0]
        let renamed = files.storage.root.appendingPathComponent("更新.pdf")
        try FileManager.default.moveItem(at: original.url, to: renamed)
        controller.cat.workbench.makeArchive = { items in
            #expect(!Thread.isMainThread)
            #expect(items.map(\.id) == [original.id, photo.id])
            #expect(items.map(\.url) == [renamed, photo.url])
            return try ZIPArchive.make(items)
        }
        let task = try start()
        let late = try files.storage.write(Data(), named: "後着.txt")
        shelf.append([.generated(late, .text)])
        await task.value
        controller.view.layoutSubtreeIfNeeded()
        let result = try #require(controller.resultOrigin(named: "Okineko.zip"))
        let labels = result.texts
        #expect(labels.contains { $0.contains("2件収録") })
        #expect(controller.view.bounds.contains(result.convert(result.bounds, to: controller.view)))
        let all = try controller.drag(#require(controller.dragAllOrigin))
        #expect(all.writers as? [URL] == shelf.items.map(\.url))
        all.end([])
        let cancelled = try controller.dragResult(named: "Okineko.zip")
        cancelled.end([])
        let first = try controller.dragResult(named: "Okineko.zip")
        first.end(.copy)
        let second = try controller.dragResult(named: "Okineko.zip")
        second.end(.copy)
        #expect(transfers.counts == (waiting: 2, writing: 0))
        #expect(controller.selectedIDs == [original.id, photo.id])
        #expect(shelf.items.count == 4)
        try controller.press("戻る")
        #expect(controller.resultOrigin(named: "Okineko.zip") == nil)
        #expect(controller.button("ZIP にまとめる") != nil)
        shelf.remove(controller.selectedIDs)
        try Data("edited".utf8).write(to: renamed)
        let destination = TestFiles()
        let rejected = try destination.storage.directory().appendingPathComponent("Okineko.zip")
        #expect(throws: CocoaError(.userCancelled)) { try cancelled.provider.write(to: rejected) }
        for provider in [second.provider, first.provider] {
            #expect(provider.fileType == UTType.zip.identifier)
            let copy = try destination.storage.makeFolder().appendingPathComponent("Okineko.zip")
            try provider.write(to: copy)
            try destination.storage.checkZIP(at: copy, contents: ["更新.pdf": Data("map".utf8), "湖.png": Data("photo".utf8)])
        }
        #expect(transfers.counts == (waiting: 0, writing: 0))
    }

    @Test func failureIdentifiesTheItemAndShowsTheReasonWithoutOfferingAPartialResult() async throws {
        let name = String(repeating: "資料", count: 35) + ".pdf"
        let missing = try files.makeFile(name)
        shelf.append([.file(FileReference(url: missing))])
        try select(0, 3)
        try FileManager.default.removeItem(at: missing)
        // Too narrow for the reason to fit on one line.
        controller.shelfLayout = ShelfLayout(columns: 2, cardSize: .small)
        let reason = "ファイルを読み込めません。元のファイルが移動または削除されていないか確認してください。"
        controller.cat.workbench.makeArchive = { items in
            #expect(items.map(\.isAvailable) == [true, false])
            throw ZIPArchive.Failure(index: 1, reason: reason)
        }
        await (try start()).value
        controller.view.layoutSubtreeIfNeeded()
        let fields = controller.view.descendants(of: NSTextField.self)
        let item = try #require(fields.first { $0.toolTip?.contains(name) == true && $0.textColor == .shelfAlert })
        let message = try #require(fields.first { $0.stringValue == reason })
        #expect(item.stringValue == "2. \(name)")
        #expect(message.frame.height > item.frame.height)
        for field in [item, message] {
            #expect(controller.view.bounds.contains(field.convert(field.bounds, to: controller.view)))
        }
        #expect(controller.resultOrigin(named: "Okineko.zip") == nil)
        #expect(controller.button("ZIP にまとめる") != nil)
        #expect(controller.selectedIDs == [shelf.items[0].id, shelf.items[3].id])
    }

    @Test func anUnexpectedArchiveFailureLeavesTheSameSelectionReadyToRetry() async throws {
        try select(1, 0)
        let ids = controller.selectedIDs
        let makeArchive = cat.workbench.makeArchive
        cat.workbench.makeArchive = { _ in throw CocoaError(.fileReadUnknown) }
        await (try start()).value
        let reason = "ZIP を作成できませんでした"
        #expect(messages.contains(reason))
        #expect(controller.resultOrigin(named: "Okineko.zip") == nil)
        #expect(controller.selectedIDs == ids)

        cat.workbench.makeArchive = makeArchive
        await (try start()).value
        #expect(!messages.contains(reason))
        let drag = try controller.dragResult(named: "Okineko.zip")
        drag.end(.copy)
        let copy = try files.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try drag.provider.write(to: copy)
        try files.storage.checkZIP(at: copy, contents: ["地図.pdf": Data("map".utf8), "湖.png": Data("photo".utf8)])
    }

    @Test func aZIPThatCouldNotBeWrittenCanBeDraggedAgain() async throws {
        try select(1, 0)
        let ids = controller.selectedIDs
        await (try start()).value
        let taken = try files.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try Data("existing".utf8).write(to: taken)
        let failed = try controller.dragResult(named: "Okineko.zip")
        failed.end(.copy)
        #expect(throws: POSIXError(.EEXIST)) { try failed.provider.write(to: taken) }
        runMainLoopOnce()
        let reason = "渡し先に同じ名前の項目があります。別のフォルダにドラッグしてください"
        #expect(messages.contains(reason))
        // Listing the contents shows the same archive again.
        try controller.press("中身")
        #expect(messages.contains(reason))
        let retry = try controller.dragResult(named: "Okineko.zip")
        retry.end(.copy)
        let copy = try files.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try retry.provider.write(to: copy)
        runMainLoopOnce()
        #expect(!messages.contains(reason))
        #expect(controller.selectedIDs == ids)
        #expect(shelf.items.count == 3)
        #expect(try Data(contentsOf: taken) == Data("existing".utf8))
        try files.storage.checkZIP(at: copy, contents: ["地図.pdf": Data("map".utf8), "湖.png": Data("photo".utf8)])
    }

    @Test func onlyChangesToTheSelectedItemsDiscardAnExistingResult() async throws {
        try select(0, 1)
        await (try start()).value
        let result = try #require(controller.resultOrigin(named: "Okineko.zip"))
        controller.toolSettings.htmlFilename = .preview
        shelf.remove([shelf.items[2].id])
        #expect(controller.resultOrigin(named: "Okineko.zip") === result)
        try select(1)
        #expect(controller.resultOrigin(named: "Okineko.zip") == nil)
        try select(1)
        #expect(controller.resultOrigin(named: "Okineko.zip") == nil)
        #expect(controller.button("ZIP にまとめる")?.isEnabled == true)
        await (try start()).value
        shelf.remove([shelf.items[0].id])
        #expect(controller.resultOrigin(named: "Okineko.zip") == nil)
        #expect(controller.selectedIDs == [shelf.items[0].id])
    }

    enum Change: CaseIterable { case cancel, reselect, reorder, remove, clear, quit }

    @Test(arguments: Change.allCases)
    func cancelledWorkCannotPublishEvenWhenTheSameSelectionReturns(_ change: Change) async throws {
        try select(0, 1)
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let resume = DispatchSemaphore(value: 0)
        controller.cat.workbench.makeArchive = { _ in
            signal.yield(())
            signal.finish()
            try #require(resume.wait(timeout: .now() + 5) == .success)
            #expect(Task.isCancelled)
            return ZIPArchive(data: Data([1]), names: ["cancelled.txt"])
        }
        let task = try start()
        for await _ in started { break }
        switch change {
        case .cancel: try controller.press("キャンセル")
        case .reselect: try select(1, 1)
        case .reorder:
            try select(0, 0)
            #expect(controller.selectedIDs == [shelf.items[1].id, shelf.items[0].id])
        case .remove: shelf.remove([shelf.items[0].id])
        case .clear: try controller.press("選択解除")
        case .quit: controller.cat.workbench.cancelMaking()
        }
        resume.signal()
        await task.value
        #expect(controller.resultOrigin(named: "Okineko.zip") == nil)
        #expect(controller.button("キャンセル") == nil)
        if controller.selectedIDs.count == 2 { #expect(controller.button("ZIP にまとめる") != nil) }
    }

    @Test func takingOutAllFromTinyShelfClearsTheSelectionAndCards() throws {
        controller.shelfLayout = ShelfLayout(columns: 2, cardSize: .tiny)
        controller.view.layoutSubtreeIfNeeded()
        try select(0, 1)
        controller.view.layoutSubtreeIfNeeded()
        let drag = try controller.drag(#require(controller.dragAllOrigin))
        #expect(drag.writers as? [URL] == shelf.items.map(\.url))
        drag.end(.copy)
        #expect(shelf.items.isEmpty)
        #expect(controller.selectedIDs.isEmpty)
        #expect(controller.dragAllOrigin?.isHidden == true && controller.footer.selectAllButton.isHidden)
    }
}
