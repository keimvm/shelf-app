import AppKit
import Testing
@testable import Shelf

/// What a card says about its item, and where it can be seen.
@MainActor
final class CardTests: ShelfViewFixture {
    /// The pointer gets its buttons immediately. Neither originals nor temporary files change until the queue answers.
    @Test func enteringTheShelfShowsTheButtonsBeforeCheckingItsFiles() async throws {
        shelf.volumeOf = { _ in "/" }
        let original = try addFile("before.txt")
        let note = try addText()
        let card = try controller.cell(0)
        let center = card.view.convert(NSPoint(x: card.view.bounds.midX, y: card.view.bounds.midY), to: nil)
        controller.pointer = { [window] in window.convertPoint(toScreen: center) }
        let renamed = original.url.deletingLastPathComponent().appendingPathComponent("after.txt")
        try FileManager.default.moveItem(at: original.url, to: renamed)
        try FileManager.default.removeItem(at: note.url)
        var changes = 0
        let reload = shelf.onChange
        shelf.onChange = { changes += 1; reload?() }

        controller.mouseEntered(with: try event(.mouseMoved, in: controller.view))
        #expect(card.isHovered)
        #expect(changes == 0)
        #expect(shelf.items[0].url == original.url && shelf.items[1].isAvailable)
        try await waitUntil { !shelf.volumes.hasPendingAnswer("/") }
        #expect(changes == 1)
        #expect(shelf.items[0].url == renamed && shelf.items[1].problem == .temporaryMissing)
        #expect(try controller.cell(0).textField?.stringValue == "after.txt")
    }

    @Test func aQuickLookButtonReturningUnderAStationaryPointerIsHighlighted() async throws {
        let original = try addFile("note.data")
        let card = try controller.cell(0)
        func eye() -> ShelfButton? {
            card.view.descendants(of: ShelfButton.self).first { $0.toolTip == "クイックルック" }
        }
        let button = try #require(eye())
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        controller.pointer = { [window] in window.convertPoint(toScreen: center) }
        controller.mouseMoved(with: try event(.mouseMoved, in: card.view))
        try #require(button.isPointed)
        let trash = files.storage.root.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let moved = trash.appendingPathComponent(original.url.lastPathComponent)
        try FileManager.default.moveItem(at: original.url, to: moved)
        try await shelf.refreshFilesAndWait()
        try #require(eye() == nil)
        try FileManager.default.moveItem(at: moved, to: original.url)
        try await shelf.refreshFilesAndWait()
        #expect(eye()?.isPointed == true)
    }

    @Test func draggingBeforeTheDisplayCatchesUpCannotHandOutAReplacement() throws {
        let original = try addFile("report.txt", contents: "ORIGINAL")
        let renamed = original.url.deletingLastPathComponent().appendingPathComponent("moved.txt")
        try FileManager.default.moveItem(at: original.url, to: renamed)
        try Data("OTHER".utf8).write(to: original.url)
        let origin = try controller.card(named: "report.txt")
        controller.mouseEntered(with: try event(.mouseMoved, in: controller.view))
        try #require(shelf.items[0].url == original.url)
        let drag = try controller.drag(origin)
        defer { drag.end([]) }
        let url = try #require(drag.writers.first as? URL)
        #expect(url == renamed)
        #expect(try String(contentsOf: url, encoding: .utf8) == "ORIGINAL")
    }

    private func duplicateBadge() throws -> NSTextField {
        let badges = controller.view.descendants(of: NSTextField.self).filter {
            $0.stringValue == "追加済み" && !$0.isHiddenOrHasHiddenAncestor
        }
        try #require(badges.count == 1)
        return badges[0]
    }

    @Test func duplicateDropRevealsTheOriginalAndKeepsThePreviewAndOrder() async throws {
        let urls = try (1...6).map { try files.makeFile("\($0).html", contents: "Page \($0)") }
        try drop(urls)
        let before = shelf.items
        try controller.cell(5).onSelect?(before[5].id, true)
        try controller.cell(4).onSelect?(before[4].id, true)
        try await controller.showText(.markdown)
        let body = try #require(controller.textPreview?.string)

        try drop([urls[0], urls[5]])
        #expect(shelf.items == before)
        let first = try controller.cell(0).view
        #expect(first.visibleRect.contains(first.bounds))
        let badge = try duplicateBadge()
        #expect(first.bounds.contains(badge.convert(badge.bounds, to: first)))
        #expect(!messages.contains("6件追加しました"))
        #expect(controller.selectedIDs == [before[5].id, before[4].id])
        #expect(controller.textPreview?.string == body)

        let sameName = try files.storage.makeFolder().appendingPathComponent("1.html")
        try Data("Other page".utf8).write(to: sameName)
        try drop([urls[0], sameName, urls[2]])
        #expect(shelf.items.map(\.url) == urls + [sameName])
        #expect(messages.contains("1件追加しました"))
        #expect(!messages.contains("追加済み"))
        let last = try controller.cell(6).view
        #expect(last.visibleRect.contains(last.bounds))
        #expect(controller.selectedIDs == [before[5].id, before[4].id])
        #expect(controller.textPreview?.string == body)
    }

    @Test func duplicateBadgeFollowsTheCardWithoutInterceptingClicks() throws {
        let urls = try (1...4).map { try files.makeFile("\($0).txt") }
        controller.shelfLayout = ShelfLayout(columns: 2, cardSize: .tiny)
        try drop(urls)
        try drop([urls[1]])
        try drop([urls[2]])
        let strip = try #require(controller.view.descendants(of: CardStrip.self).first)
        let cell = try controller.cell(2)
        cell.isHovered = true
        let badge = try duplicateBadge()
        let rect = badge.convert(badge.bounds, to: cell.view)
        let center = cell.view.convert(NSPoint(x: rect.midX, y: rect.midY), to: strip.superview)
        #expect(cell.view.bounds.contains(rect))
        #expect(strip.hitTest(center) === cell.view)
        for button in cell.view.subviews.compactMap({ $0 as? NSButton }) {
            #expect(!button.frame.intersects(rect))
        }
    }

    @Test(arguments: ShelfLayout.CardSize.allCases)
    func adjacentCardsMatchTheArrowsAtBothEndsAndInTheMiddle(size: ShelfLayout.CardSize) throws {
        let urls = try (1...4).map { try files.makeFile("\($0).txt") }
        controller.shelfLayout = ShelfLayout(columns: 2, cardSize: size)
        try drop(urls)
        let strip = try #require(controller.view.descendants(of: CardStrip.self).first)
        let arrows = strip.pager.arrangedSubviews.compactMap { $0 as? NSButton }
        let previous = try #require(arrows.first)
        let next = try #require(arrows.last)
        func check(_ first: Int) throws {
            controller.view.layoutSubtreeIfNeeded()
            #expect(messages.contains("\(first + 1)〜\(first + 2) / 4"))
            #expect(previous.isEnabled == (first > 0))
            #expect(next.isEnabled == (first < 2))
            for index in first...(first + 1) {
                let card = try controller.cell(index).view
                #expect(card.visibleRect.contains(card.bounds))
            }
            for index in [first - 1, first + 2] where shelf.items.indices.contains(index) {
                let card = try controller.cell(index).view
                let visible = card.visibleRect.intersection(card.bounds)
                #expect(visible.width > 5)
                #expect(visible.width < card.bounds.width)
                let point = card.convert(NSPoint(x: visible.midX, y: visible.midY), to: strip.superview)
                #expect(strip.hitTest(point) === strip)
            }
        }
        try check(2)
        previous.performClick(nil)
        try check(1)
        strip.contentView.scroll(to: .zero)
        try check(0)
        next.performClick(nil)
        try check(1)
        controller.shelfLayout = ShelfLayout(columns: 4, cardSize: size)
        #expect(strip.pager.isHidden)
        for index in shelf.items.indices {
            let card = try controller.cell(index).view
            #expect(card.visibleRect.contains(card.bounds))
        }
    }

    @Test func sameNamesShowOnlyTheFoldersNeededToTellOriginalsApart() async throws {
        func original(_ folder: String) throws -> ShelfItem {
            let directory = files.storage.root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("校正.txt")
            try Data(folder.utf8).write(to: file)
            return .file(FileReference(url: file))
        }
        let osaka = try original("大阪/朝刊")
        let tokyo = try original("東京/朝刊")
        let evening = try original("東京/夕刊")
        shelf.append([osaka])
        #expect(try controller.cell(0).view.toolTip == "校正.txt\n原本")
        shelf.append([tokyo, evening])
        #expect(messages.contains("原本 · 大阪/朝刊"))
        #expect(messages.contains("原本 · 東京/朝刊"))
        #expect(messages.contains("原本 · 夕刊"))
        #expect(try controller.cell(0).view.toolTip == "校正.txt\n原本 · 大阪/朝刊")
        #expect(try controller.cell(0).textField?.stringValue == "校正.txt")
        let origin = try #require(try controller.cell(0).view as? ShelfDragOriginView)
        #expect(origin.accessibilityLabel() == "校正.txt\n原本 · 大阪/朝刊")
        #expect(origin.accessibilityHelp() == "ドラッグでこの1件をコピー")
        let drag = try controller.drag(origin)
        #expect(drag.writers as? [URL] == [osaka.url])
        drag.end([])
        let renamed = tokyo.url.deletingLastPathComponent().appendingPathComponent("別名.txt")
        try FileManager.default.moveItem(at: tokyo.url, to: renamed)
        try await shelf.refreshFilesAndWait()
        #expect(try controller.cell(0).view.toolTip == "校正.txt\n原本 · 朝刊")
        #expect(try controller.cell(1).view.toolTip == "別名.txt\n原本")
        shelf.remove([evening.id])
        #expect(try controller.cell(0).view.toolTip == "校正.txt\n原本")
    }

    @Test func temporaryItemsShowTheirSourcesAndNeverTheirStorageFolders() throws {
        let first = TestFiles(), second = TestFiles()
        let received = try [first, second].map {
            ShelfItem.generated(GeneratedFile(url: try $0.makeFile("同名.txt")), .promise)
        }
        shelf.append([.file(FileReference(url: try files.makeFile("同名.txt")))] + received)
        #expect(try controller.cell(0).view.toolTip == "同名.txt\n原本")
        #expect(try controller.cell(1).view.toolTip == "同名.txt\n受信 1・一時")
        #expect(try controller.cell(2).view.toolTip == "同名.txt\n受信 2・一時")
        shelf.remove([received[0].id])
        #expect(try controller.cell(1).view.toolTip == "同名.txt\n受信・一時")
        try paste("メモ")
        try paste("https://example.invalid/one", as: .URL)
        #expect(messages.contains("一時テキスト"))
        #expect(messages.contains("一時リンク"))
        clipboard.board.clearContents()
        try #require(clipboard.board.setData(try imageData(.png), forType: .png))
        try controller.press("ペースト")
        #expect(messages.contains("一時画像"))
        #expect(opened.isEmpty)
    }

    @Test func pastedHTMLHeadingsOnlyChangeThePreview() throws {
        let html = [
            "<!DOCTYPE html>\n<html><head><TITLE lang='ja'>朝刊\n 特集</title></head>",
            "<!DOCTYPE html>\n<html><body><h1 id='news'>夕刊の<strong>記事</strong></h1>",
            "<!DOCTYPE html>\n" + String(repeating: "x", count: 256) + "<title>範囲外</title>",
        ]
        for text in html { try paste(text) }
        #expect(shelf.items.map(\.name) == ["<!DOCTYPE html>.txt", "<!DOCTYPE html> 2.txt", "<!DOCTYPE html> 3.txt"])
        for (index, title) in ["朝刊 特集", "夕刊の記事", "<!DOCTYPE html>"].enumerated() {
            let cell = try controller.cell(index)
            let preview = try #require(cell.view.subviews.first { $0 is ShelfCardPreview })
            #expect(preview.accessibilityLabel() == title)
            let item = shelf.items[index]
            #expect(try Data(contentsOf: item.url) == Data(html[index].utf8))
        }
    }

    @Test func longCaptionsKeepTheSerialWithTheExtensionAndClearTheControls() throws {
        let names = [
            ("調べもの6.webloc", "6.webloc"),
            ("長い日本語のファイル名と連番の折り返し_0029.txt", "0029.txt"),
            ("123456789.webloc", "9.webloc"),
        ]
        shelf.append(try names.map { .file(FileReference(url: try files.makeFile($0.0))) })
        for size in ShelfLayout.CardSize.allCases {
            controller.shelfLayout = ShelfLayout(columns: 3, cardSize: size)
            window.setContentSize(controller.panelSize)
            for (index, (name, suffix)) in names.enumerated() {
                let cell = try controller.cell(index)
                cell.selectionNumber = 123
                cell.isHovered = true
                cell.view.layoutSubtreeIfNeeded()
                let label = try #require(cell.textField)
                #expect(label.stringValue.replacingOccurrences(of: "\n", with: "") == name)
                #expect(label.stringValue.hasSuffix(suffix))
                let fields = cell.view.subviews.compactMap { $0 as? NSTextField }
                let source = try #require(fields.first { $0.stringValue == "原本" })
                #expect(!label.frame.intersects(source.frame))
                let card = cell.view.bounds.insetBy(dx: 5, dy: 0)
                let buttons = cell.view.subviews.compactMap { $0 as? NSButton }
                for field in [source, label] {
                    #expect(card.contains(field.frame))
                    #expect(buttons.allSatisfy { !$0.frame.intersects(field.frame) })
                }
            }
        }
    }

    @Test(arguments: [ItemProblem.trashed, .disconnected, .unanswered, .unverified, .missing, .unreadable, .temporaryMissing])
    func aProblemFitsTheSmallestCardAndIsReadOutWithItsAdvice(problem: ItemProblem) throws {
        controller.shelfLayout = ShelfLayout(columns: 2, cardSize: .tiny)
        let reference = try addFile("資料.txt")
        let cell = try controller.cell(0)
        cell.show(.file(reference.with(problem)))
        cell.selectionNumber = nil
        let status = try #require(cell.view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == problem.title })
        #expect(!status.isHidden)
        #expect(status.intrinsicContentSize.width <= status.frame.width)
        #expect(cell.view.accessibilityLabel() == "資料.txt\n原本（\(problem.title)）")
        #expect(cell.view.toolTip?.hasSuffix(problem.advice) == true)
        for button in cell.view.subviews.compactMap({ $0 as? NSButton }) where button.accessibilityLabel()?.contains("選択") == true {
            #expect(button.isHidden)
        }

        for layout in [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout()] {
            let item = ShelfItem.file(reference.with(problem))
            let pane = ToolPane()
            pane.show(ShelfSelection([item.id], in: [item]), hasCards: true, layout: layout)
            pane.widthAnchor.constraint(equalToConstant: layout.size.width).isActive = true
            pane.setFrameSize(NSSize(width: layout.size.width, height: pane.fittingSize.height))
            pane.layoutSubtreeIfNeeded()
            let advice = try #require(pane.descendants(of: NSTextField.self).first { $0.stringValue == problem.advice })
            #expect(pane.bounds.contains(advice.convert(advice.bounds, to: pane)))
            let needed = advice.attributedStringValue.boundingRect(
                with: NSSize(width: advice.frame.width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin)
            #expect(advice.frame.height >= floor(needed.height))
        }
    }

    @Test(arguments: [false, true])
    func dropCountsOnlyAvailableOriginalsUntilRestored(inTrash: Bool) async throws {
        let other = try files.makeFile("other.txt")
        let file = try files.makeFile("original.txt", contents: "ORIGINAL")
        let trash = files.storage.root.appendingPathComponent(".Trash", isDirectory: true)
        let dropped = inTrash ? trash.appendingPathComponent("original.txt") : file
        if inTrash {
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: file, to: dropped)
        } else {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        }
        try #require(clipboard.board.writeObjects([other as NSURL, dropped as NSURL]))
        let accepted = reader.read(clipboard.board) { [shelf] in shelf.append($0) }
        try #require(accepted)
        let all = try #require(controller.dragAllOrigin)
        #expect(all.accessibilityLabel() == "ドラッグで渡せる全1件をコピー")
        let title = inTrash ? "ゴミ箱の中" : "読み取れません"
        #expect(messages.contains(title))
        try controller.press("全選択")
        let available = try #require(shelf.items.first)
        #expect(controller.selectedIDs == [available.id])

        if inTrash {
            try FileManager.default.moveItem(at: dropped, to: file)
        } else {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        try await shelf.refreshFilesAndWait()
        #expect(!messages.contains(title))
        #expect(all.accessibilityLabel() == "ドラッグで渡せる全2件をコピー")
        let drag = try controller.drag(all)
        #expect(drag.writers as? [URL] == [other, file])
        drag.end([])
        all.mouseUp(with: try event(.leftMouseUp, in: all, x: all.bounds.midX, y: all.bounds.midY))
        #expect(controller.selectedIDs == [available.id])
    }

    @Test func nothingInFrontOfTheShelfOrTheCatTakesTheDropsForItself() throws {
        try addText()
        controller.view.layoutSubtreeIfNeeded()
        let dropView = try #require(controller.view.descendants(of: ShelfDropView.self).first)
        for target in [dropView, controller.pocket] {
            #expect(target.registeredDraggedTypes.contains(.fileURL))
            #expect(target.descendants.allSatisfy { !$0.registeredDraggedTypes.contains(.fileURL) })
        }
    }

    /// A small shelf has no room for the button, so the menu and the pin on the cat do its work.
    @Test(arguments: [2, 4])
    func keepingCanBeTurnedOnAndSeenInEverySize(columns: Int) throws {
        controller.shelfLayout = ShelfLayout(columns: columns)
        controller.view.layoutSubtreeIfNeeded()
        let button = controller.footer.keepButton
        #expect(button.isHidden == (columns == 2))
        try addFile("a.txt")
        controller.reload()
        for isOn in [true, false] {
            if columns == 2 {
                let menu = try #require(controller.view.menu)
                menu.delegate?.menuNeedsUpdate?(menu)
                #expect(menu.items[0].state == (isOn ? .off : .on))
                menu.performActionForItem(at: 0)
            } else {
                button.performClick(nil)
            }
            #expect(controller.cat.keepsItems == isOn && button.isOn == isOn)
            #expect(button.accessibilityRole() == .checkBox && button.accessibilityValue() as? Int == (isOn ? 1 : 0))
            #expect(controller.pocket.papers.toolTip?.contains("残ります") == isOn)
            #expect(controller.pocket.keepsItems == isOn)
        }
    }
}
