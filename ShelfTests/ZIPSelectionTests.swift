import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Shelf

@MainActor
final class ZIPSelectionTests {
    private let files = TestFiles()
    private let shelf = Shelf()
    private let transfers = ResultTransfers()
    private let view: ShelfViewController
    private let window: NSWindow

    init() throws {
        let photo = try files.makeFile("湖.png", contents: "photo")
        let pdf = try files.makeFile("地図.pdf", contents: "map")
        let note = try files.storage.write(Data("行程".utf8), named: "計画.txt")
        shelf.append([.file(FileReference(url: photo)), .file(FileReference(url: pdf)), .generated(note, .text)])
        view = ShelfViewController(shelf: shelf, reader: InboundReader(storage: files.storage), transfers: transfers)
        window = view.makeTestWindow(height: 500)
        shelf.onChange = { [weak view] in view?.reload() }
    }

    isolated deinit {
        window.close()
        shelf.releaseAccess()
    }

    private func select(_ indices: [Int]) throws {
        for index in indices {
            try view.cell(index).onSelect?(shelf.items[index].id, true)
        }
        view.view.layoutSubtreeIfNeeded()
    }

    private func start() throws -> Task<Void, Never> {
        try view.press("ZIP にまとめる")
        return try #require(view.zipTask)
    }

    @Test func matchingToolsFitInThePanelAndFollowSettingsInBothOrders() throws {
        try select([0, 1])
        #expect(view.button("Markdown にまとめる") == nil)
        #expect(view.button("ZIP にまとめる") != nil)
        try select([2])
        for zipFirst in [false, true] {
            if zipFirst { view.toolSettings.move(.zip, to: 0, for: .multiple) }
            view.view.layoutSubtreeIfNeeded()
            let zip = try #require(view.button("ZIP にまとめる"))
            let markdown = try #require(view.button("Markdown にまとめる"))
            let clear = try #require(view.button("選択解除"))
            for button in [zip, markdown, clear] {
                #expect(button.frame.width >= button.fittingSize.width)
                #expect(view.view.bounds.contains(button.convert(button.bounds, to: view.view)))
                #expect(button.acceptsFirstMouse(for: nil))
                #expect(!button.needsPanelToBecomeKey)
            }
            let left = zipFirst ? zip : markdown
            let right = zipFirst ? markdown : zip
            #expect(left.convert(left.bounds, to: view.view).maxX < right.convert(right.bounds, to: view.view).minX)
        }
        view.toolSettings.setVisible(false, tool: .zip, for: .multiple)
        #expect(view.button("Markdown にまとめる") != nil)
        #expect(view.button("ZIP にまとめる") == nil)
        view.toolSettings.reset(.multiple)
        try select([0, 1])
        #expect(view.button("Markdown にまとめる") == nil)
        #expect(view.button("ZIP にまとめる") == nil)
        #expect(view.button("本文を確認") != nil)
    }

    @Test func contentsMatchTheDeliveredZIPAfterResolvingDuplicateNames() async throws {
        let duplicate = try files.storage.makeFolder().appendingPathComponent("地図.pdf")
        try Data("second map".utf8).write(to: duplicate)
        shelf.append([.file(FileReference(url: duplicate))])
        try select([1, 3])
        await (try start()).value
        try view.press("中身")
        for layout in [ShelfLayout(columns: 2, cardSize: .small), ShelfLayout(columns: 6, cardSize: .large)] {
            view.shelfLayout = layout
            window.setContentSize(view.panelSize)
            view.view.layoutSubtreeIfNeeded()
            #expect(view.selectedIDs == [shelf.items[1].id, shelf.items[3].id])
            #expect(view.textPreview?.string == "1. 地図.pdf\n2. 地図 2.pdf")
        }
        let drag = try view.dragResult(named: "Okineko.zip")
        drag.end(.copy)
        try view.press("中身")
        #expect(view.textPreview == nil)
        #expect(view.resultOrigin(named: "Okineko.zip") != nil)
        let destination = TestFiles()
        let copy = try destination.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try drag.provider.write(to: copy)
        try destination.storage.checkZIP(at: copy, contents: [
            "地図.pdf": Data("map".utf8), "地図 2.pdf": Data("second map".utf8),
        ])
    }

    @Test(arguments: 2...6, ShelfLayout.CardSize.allCases)
    func toolsAndZIPResultFitEachLayout(columns: Int, cardSize: ShelfLayout.CardSize) async throws {
        try select([0, 2])
        view.shelfLayout = ShelfLayout(columns: columns, cardSize: cardSize)
        func resize() {
            window.setContentSize(view.panelSize)
            view.view.layoutSubtreeIfNeeded()
            #expect(view.view.bounds.size == view.panelSize)
        }
        resize()
        for title in ["選択順", "選択解除", "ZIP にまとめる", "Markdown にまとめる"] {
            let button = try #require(view.button(title))
            #expect(view.view.bounds.contains(button.convert(button.bounds, to: view.view)))
            #expect(button.frame.width >= button.fittingSize.width)
        }
        await (try start()).value
        try view.press("中身")
        resize()
        for control in [try #require(view.resultOrigin(named: "Okineko.zip")) as NSView,
                        try #require(view.button("中身")), try #require(view.button("戻る"))] {
            #expect(view.view.bounds.contains(control.convert(control.bounds, to: view.view)))
            #expect(control.frame.width >= control.fittingSize.width)
        }
    }

    @Test func narrowShelfFitsTheToolbarAndPartialMarkdownCopy() throws {
        try select([0, 2])
        view.shelfLayout = ShelfLayout(columns: 2, cardSize: .tiny)
        window.setContentSize(view.panelSize)
        view.view.layoutSubtreeIfNeeded()
        let paste = try #require(view.button("ペースト"))
        let dragAll = try #require(view.dragAllOrigin)
        #expect(paste.accessibilityLabel() == "ペースト")
        #expect(paste.frame.maxX < 126 - 18)
        #expect(dragAll.frame.minX > 126 + 18)
        try view.press("Markdown にまとめる")
        window.setContentSize(view.panelSize)
        view.view.layoutSubtreeIfNeeded()
        #expect(view.view.bounds.width == 252)
        let summary = try #require(view.view.descendants.compactMap { $0 as? NSTextField }.first {
            $0.stringValue.contains("1件除外")
        })
        #expect(summary.frame.width >= summary.fittingSize.width)
        for title in ["キャンセル", "1件のみコピー", "選択解除"] {
            let button = try #require(view.button(title))
            #expect(view.view.bounds.contains(button.convert(button.bounds, to: view.view)))
            #expect(button.frame.width >= button.fittingSize.width)
        }
    }

    @Test(arguments: [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout(columns: 2, cardSize: .small), ShelfLayout()])
    func toolbarExplainsBothGesturesBeforeAndAfterSelectingAll(layout: ShelfLayout) throws {
        try select([2, 1])
        view.shelfLayout = layout
        window.setContentSize(view.panelSize)
        view.view.layoutSubtreeIfNeeded()
        let all = try #require(view.dragAllOrigin)
        let labels = all.descendants.compactMap { $0 as? NSTextField }
        func check(_ click: String, available: Int = 3) {
            view.view.layoutSubtreeIfNeeded()
            let title = available == 3 ? "全3件をドラッグ" : "渡せる全2件"
            #expect(labels.contains { $0.stringValue.hasPrefix(title) })
            #expect(labels.map(\.stringValue).contains(click))
            #expect(all.accessibilityLabel() == "\(click)。ドラッグで渡せる全\(available)件をコピー")
            for label in labels {
                #expect(!label.isHiddenOrHasHiddenAncestor)
                #expect(label.frame.width >= label.intrinsicContentSize.width)
                #expect(all.bounds.contains(label.convert(label.bounds, to: all)))
            }
            #expect(all.frame.minX > layout.size.width / 2 + 18)
        }
        check("クリックで全選択")
        #expect(all.accessibilityPerformPress())
        #expect(view.selectedIDs == shelf.items.map(\.id))
        check("クリックで全解除")
        #expect(all.accessibilityPerformPress())
        #expect(view.selectedIDs.isEmpty)
        check("クリックで全選択")
        try FileManager.default.removeItem(at: shelf.items[0].url)
        shelf.refreshFiles()
        check("クリックで全選択", available: 2)
        #expect(all.accessibilityPerformPress())
        check("クリックで全解除", available: 2)
    }

    @Test(arguments: [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout()])
    func dragPreviewsMatchTheFilesAndTheZIP(layout: ShelfLayout) async throws {
        try select([2, 0])
        view.shelfLayout = layout
        window.setContentSize(view.panelSize)
        view.view.layoutSubtreeIfNeeded()
        let grid = try #require(view.view.descendants.compactMap { $0 as? NSCollectionView }.first)
        grid.scrollToItems(at: [IndexPath(item: 2, section: 0)], scrollPosition: .right)
        let single = try #require(try view.cell(1).view as? ShelfDragOriginView)
        let selected = try #require(try view.cell(2).view as? ShelfDragOriginView)
        let all = try #require(view.dragAllOrigin)
        #expect(single.accessibilityHelp() == "ドラッグでこの1件をコピー")
        #expect(selected.accessibilityHelp() == "ドラッグで選択分2件をコピー")
        let urls = shelf.items.map(\.url)
        for (origin, expected, announcement) in [
            (single, [urls[1]], "この1件をコピー、地図.pdf"),
            (selected, [urls[2], urls[0]], "選択分2件をコピー、計画.txt"),
            (all, urls, "全3件をコピー、湖.png"),
        ] {
            let drag = try view.drag(origin)
            #expect(drag.writers as? [URL] == expected)
            #expect(drag.image.accessibilityDescription == announcement)
            drag.end([])
        }
        await (try start()).value
        window.setContentSize(view.panelSize)
        view.view.layoutSubtreeIfNeeded()
        let zip = try #require(view.resultOrigin(named: "Okineko.zip"))
        #expect(zip.accessibilityValue() as? String == "ZIP 1件（2件収録）")
        let drag = try view.drag(zip)
        #expect(drag.image.accessibilityDescription == "ZIP 1件をコピー、Okineko.zip（2件収録）")
        #expect(drag.writers.count == 1)
        let provider = try #require(drag.writers.first as? NSFilePromiseProvider)
        drag.end(.copy)
        let copy = try files.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try provider.write(to: copy)
        try files.storage.checkZIP(at: copy, contents: ["計画.txt": Data("行程".utf8), "湖.png": Data("photo".utf8)])
    }

    @Test func refreshedSelectionIsFrozenAtPressAndEachDragKeepsItsOwnPromise() async throws {
        try select([1, 0])
        let original = shelf.items[1]
        let photo = shelf.items[0]
        let renamed = files.storage.root.appendingPathComponent("更新.pdf")
        try FileManager.default.moveItem(at: original.url, to: renamed)
        view.makeArchive = { items in
            #expect(!Thread.isMainThread)
            #expect(items.map(\.id) == [original.id, photo.id])
            #expect(items.map(\.url) == [renamed, photo.url])
            return try ZIPArchive.make(items)
        }
        let task = try start()
        let late = try files.storage.write(Data(), named: "後着.txt")
        shelf.append([.generated(late, .text)])
        await task.value
        view.view.layoutSubtreeIfNeeded()
        let result = try #require(view.resultOrigin(named: "Okineko.zip"))
        let labels = result.descendants.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains { $0.contains("2件収録") })
        #expect(view.view.bounds.contains(result.convert(result.bounds, to: view.view)))
        let all = try view.drag(#require(view.dragAllOrigin))
        #expect(all.writers as? [URL] == shelf.items.map(\.url))
        all.end([])
        let cancelled = try view.dragResult(named: "Okineko.zip")
        cancelled.end([])
        let first = try view.dragResult(named: "Okineko.zip")
        first.end(.copy)
        let second = try view.dragResult(named: "Okineko.zip")
        second.end(.copy)
        #expect(transfers.counts == (waiting: 2, writing: 0))
        #expect(view.selectedIDs == [original.id, photo.id])
        #expect(shelf.items.count == 4)
        try view.press("戻る")
        #expect(view.resultOrigin(named: "Okineko.zip") == nil)
        #expect(view.button("ZIP にまとめる") != nil)
        shelf.remove(view.selectedIDs)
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
        try select([0, 3])
        try FileManager.default.removeItem(at: missing)
        let reason = "ファイルを読み込めません。元のファイルが移動または削除されていないか確認してください。"
        view.makeArchive = { items in
            #expect(items.map(\.isAvailable) == [true, false])
            throw ZIPArchive.Failure(index: 1, reason: reason)
        }
        await (try start()).value
        view.view.layoutSubtreeIfNeeded()
        let fields = view.view.descendants.compactMap { $0 as? NSTextField }
        let item = try #require(fields.first { $0.toolTip?.contains(name) == true && $0.textColor == .shelfAlert })
        let message = try #require(fields.first { $0.stringValue == reason })
        #expect(item.stringValue == "2. \(name)")
        #expect(message.frame.height > item.frame.height)
        for field in [item, message] {
            #expect(view.view.bounds.contains(field.convert(field.bounds, to: view.view)))
        }
        #expect(view.resultOrigin(named: "Okineko.zip") == nil)
        #expect(view.button("ZIP にまとめる") != nil)
        #expect(view.selectedIDs == [shelf.items[0].id, shelf.items[3].id])
    }

    @Test func aZIPThatCouldNotBeWrittenCanBeDraggedAgain() async throws {
        try select([1, 0])
        let ids = view.selectedIDs
        await (try start()).value
        let taken = try files.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try Data("existing".utf8).write(to: taken)
        let failed = try view.dragResult(named: "Okineko.zip")
        failed.end(.copy)
        #expect(throws: POSIXError(.EEXIST)) { try failed.provider.write(to: taken) }
        runMainLoopOnce()
        func labels() -> [String] { view.view.descendants.compactMap { ($0 as? NSTextField)?.stringValue } }
        let reason = "渡し先に同じ名前の項目があります。別のフォルダにドラッグしてください"
        #expect(labels().contains(reason))
        // Listing the contents shows the same archive again.
        try view.press("中身")
        #expect(labels().contains(reason))
        let retry = try view.dragResult(named: "Okineko.zip")
        retry.end(.copy)
        let copy = try files.storage.makeFolder().appendingPathComponent("Okineko.zip")
        try retry.provider.write(to: copy)
        runMainLoopOnce()
        #expect(!labels().contains(reason))
        #expect(view.selectedIDs == ids)
        #expect(shelf.items.count == 3)
        #expect(try Data(contentsOf: taken) == Data("existing".utf8))
        try files.storage.checkZIP(at: copy, contents: ["地図.pdf": Data("map".utf8), "湖.png": Data("photo".utf8)])
    }

    @Test func onlyChangesToTheSelectedItemsDiscardAnExistingResult() async throws {
        try select([0, 1])
        await (try start()).value
        let result = try #require(view.resultOrigin(named: "Okineko.zip"))
        view.toolSettings.setVisible(false, tool: .zip, for: .multiple)
        shelf.remove([shelf.items[2].id])
        #expect(view.resultOrigin(named: "Okineko.zip") === result)
        try select([1])
        #expect(view.resultOrigin(named: "Okineko.zip") == nil)
        try select([1])
        #expect(view.resultOrigin(named: "Okineko.zip") == nil)
        #expect(view.button("ZIP にまとめる") == nil)
        view.toolSettings.reset(.multiple)
        await (try start()).value
        shelf.remove([shelf.items[0].id])
        #expect(view.resultOrigin(named: "Okineko.zip") == nil)
        #expect(view.selectedIDs == [shelf.items[0].id])
    }

    enum Change: CaseIterable { case cancel, reselect, reorder, remove, clear, quit }

    @Test(arguments: Change.allCases)
    func cancelledWorkCannotPublishEvenWhenTheSameSelectionReturns(_ change: Change) async throws {
        try select([0, 1])
        if change == .reorder { try view.press("選択順") }
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let resume = DispatchSemaphore(value: 0)
        view.makeArchive = { _ in
            signal.yield(())
            signal.finish()
            try #require(resume.wait(timeout: .now() + 5) == .success)
            #expect(Task.isCancelled)
            return ZIPArchive(data: Data([1]), names: ["cancelled.txt"])
        }
        let task = try start()
        for await _ in started { break }
        switch change {
        case .cancel: try view.press("キャンセル")
        case .reselect: try select([1, 1])
        case .reorder:
            let up = try #require(view.view.descendants.compactMap { $0 as? NSButton }.first { $0.title == "↑" && $0.tag == 1 })
            up.performClick(nil)
            #expect(view.selectedIDs == [shelf.items[1].id, shelf.items[0].id])
        case .remove: shelf.remove([shelf.items[0].id])
        case .clear: try view.press("選択解除")
        case .quit: view.cancelZIPCreation()
        }
        resume.signal()
        await task.value
        #expect(view.resultOrigin(named: "Okineko.zip") == nil)
        #expect(view.button("キャンセル") == nil)
        if view.selectedIDs.count == 2 { #expect(view.button("ZIP にまとめる") != nil) }
    }

    @Test func takingOutAllFromTinyShelfClearsTheSelectionAndCards() throws {
        view.shelfLayout = ShelfLayout(columns: 2, cardSize: .tiny)
        window.setContentSize(view.panelSize)
        view.view.layoutSubtreeIfNeeded()
        try select([0, 1])
        window.setContentSize(view.panelSize)
        view.view.layoutSubtreeIfNeeded()
        view.onTakeOut = { [shelf] in shelf.remove($0) }
        let drag = try view.drag(#require(view.dragAllOrigin))
        #expect(drag.writers as? [URL] == shelf.items.map(\.url))
        drag.end(.copy)
        #expect(shelf.items.isEmpty)
        #expect(view.selectedIDs.isEmpty)
        #expect(view.dragAllOrigin?.isHidden == true)
    }
}
