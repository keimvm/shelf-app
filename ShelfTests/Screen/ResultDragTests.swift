import AppKit
import Testing
@testable import Shelf

/// The result of a tool, from the shelf to the app that receives it (F17).
@MainActor
final class ResultDragTests: ShelfControllerFixture {
    @Test func htmlFilenameStaysWithTheResultAndItsPendingProvider() throws {
        let item = try putText("<p>page</p>")
        let view = content
        try view.cell(0).onSelect?(item.id, false)
        controller.toolSettings.htmlFilename = .page
        try view.press("HTML ファイルにする")
        controller.toolSettings.htmlFilename = .preview
        controller.toolSettings.setVisible(false, tool: .html, for: .text)
        let old = try view.dragResult(named: "page.html")
        old.end(.copy)
        try view.press("戻る")
        #expect(view.button("HTML ファイルにする") == nil)
        controller.toolSettings.reset(.text)
        try view.press("HTML ファイルにする")
        let new = try view.dragResult(named: "preview.html")
        new.end(.copy)
        let recipients = TestFiles()
        for (provider, name) in [(new.provider, "preview.html"), (old.provider, "page.html")] {
            let delegate = try #require(provider.delegate)
            let offered = delegate.filePromiseProvider(provider, fileNameForType: provider.fileType)
            #expect(offered == name)
            let destination = try recipients.storage.directory().appendingPathComponent(offered)
            try provider.write(to: destination)
            #expect(try Data(contentsOf: destination) == Data("<p>page</p>".utf8))
        }
    }

    @Test func anHTMLResultCanBeGrabbedAnywhereAndLeftInTwoWays() throws {
        let input = try putText("page")
        let view = content
        let grid = try #require(try view.cell(0).view.enclosingScrollView)
        let gridSize = grid.frame.size
        try view.cell(0).onSelect?(input.id, false)
        try view.press("HTML ファイルにする")
        let origin = try #require(view.htmlOrigin)
        let icon = try #require(origin.descendants(of: NSImageView.self).first)
        let name = try #require(origin.descendants(of: NSTextField.self).first { $0.stringValue == "index.html" })
        #expect(icon.image != nil)
        #expect(icon.registeredDraggedTypes.isEmpty)
        for part in [icon, name] {
            #expect(!part.visibleRect.isEmpty)
            let center = part.convert(NSPoint(x: part.bounds.midX, y: part.bounds.midY), to: origin.superview)
            #expect(origin.hitTest(center) === origin)
        }
        #expect(grid.frame.size == gridSize)
        #expect(transfers.counts == (waiting: 0, writing: 0))
        try view.press("戻る")
        #expect(view.htmlOrigin == nil)
        #expect(view.selectedIDs == [input.id])
        try view.press("HTML ファイルにする")
        try view.press("選択解除")
        #expect(view.htmlOrigin == nil)
        #expect(view.selectedIDs.isEmpty)
    }

    @Test func htmlDragsReuseTheBytesFromTheButtonPress() throws {
        let body = String(repeating: "x", count: 1_000_000)
        let input = try putText("before selection\n" + body)
        let view = content
        try view.cell(0).onSelect?(input.id, false)
        let bytes = Data(("\u{FEFF}<p>棚 🗂️</p>\r\n" + body + "\n末尾\r").utf8)
        try bytes.write(to: input.url)
        try view.press("HTML ファイルにする")
        let recipients = TestFiles()
        try Data("after generation".utf8).write(to: input.url)
        view.reload()
        for _ in 1...10 {
            let (provider, end) = try view.dragResult()
            end(.copy)
            #expect(transfers.counts == (waiting: 1, writing: 0))
            let copy = try recipients.storage.makeFolder().appendingPathComponent("index.html")
            try provider.write(to: copy)
            #expect(try Data(contentsOf: copy) == bytes)
            #expect(transfers.counts == (waiting: 0, writing: 0))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.storage.root.path) == [input.name])
        #expect(shelf.items == [input])
        #expect(view.selectedIDs == [input.id])
        #expect(view.htmlOrigin != nil)
        let all = try #require(view.dragAllOrigin)
        #expect(all.accessibilityLabel() == "ドラッグで渡せる全1件をコピー")
        let direct = try view.drag(all)
        #expect(direct.writers as? [URL] == [input.url])
        direct.end([])
    }

    @Test func onlyAnAcceptedDirectDragTakesTheMaterialOut() throws {
        let input = try putText("<p>日本語</p>\n")
        let view = content
        var deliveries = 0
        let update = controller.current.onChange
        controller.current.onChange = { change in
            if case .handedOut = change { deliveries += 1 }
            update?(change)
        }
        try view.cell(0).onSelect?(input.id, false)
        try view.press("HTML ファイルにする")
        let target = try files.storage.makeFolder().appendingPathComponent("index.html")
        let cancelled = try view.dragResult()
        cancelled.end([])
        #expect(transfers.counts == (waiting: 0, writing: 0))
        #expect(throws: CocoaError(.userCancelled)) { try cancelled.provider.write(to: target) }
        let failed = try view.dragResult()
        try Data("keep".utf8).write(to: target)
        #expect(throws: POSIXError(.EEXIST)) { try failed.provider.write(to: target) }
        failed.end(.copy)
        #expect(try Data(contentsOf: target) == Data("keep".utf8))
        #expect(transfers.counts == (waiting: 0, writing: 0))
        let retry = try view.dragResult()
        let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
        try retry.provider.write(to: copy)
        retry.end(.copy)
        #expect(try Data(contentsOf: copy) == Data("<p>日本語</p>\n".utf8))
        let cell = try #require(try view.cell(0).view as? ShelfDragOriginView)
        let cancelledDirect = try view.drag(cell)
        #expect(cancelledDirect.writers as? [URL] == [input.url])
        cancelledDirect.end([])
        #expect(deliveries == 0)
        #expect(shelf.items == [input])
        #expect(view.selectedIDs == [input.id])
        #expect(view.htmlOrigin != nil)
        let direct = try view.drag(cell)
        #expect(direct.writers as? [URL] == [input.url])
        direct.end(.copy)
        #expect(deliveries == 1)
        #expect(shelf.items.isEmpty)
        #expect(view.selectedIDs.isEmpty)
        #expect(view.htmlOrigin == nil)
    }

    @Test func delayedDragCompletionAndWritesKeepTheirOwnHTMLAfterASelectionChange() throws {
        let first = try putText("first")
        let second = try putText("second")
        let view = content
        try view.cell(0).onSelect?(first.id, false)
        try view.press("HTML ファイルにする")
        let old = try view.dragResult()
        view.pickOnly(second.id)
        #expect(view.htmlOrigin == nil)
        try view.press("HTML ファイルにする")
        old.end(.copy)
        #expect(shelf.items == [first, second])
        #expect(view.selectedIDs == [second.id])
        let next = try view.dragResult()
        next.end(.copy)
        controller.current.clear()
        #expect(view.htmlOrigin == nil)
        #expect(transfers.counts == (waiting: 2, writing: 0))
        for (provider, text) in [(next.provider, "second"), (old.provider, "first")] {
            let copy = try files.storage.makeFolder().appendingPathComponent("index.html")
            try provider.write(to: copy)
            #expect(try Data(contentsOf: copy) == Data(text.utf8))
        }
        #expect(transfers.counts == (waiting: 0, writing: 0))
    }
}
