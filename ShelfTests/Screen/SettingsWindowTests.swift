import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

@MainActor
final class SettingsWindowTests: AppFixture {
    private var settings: SettingsWindow { session.menu.settings! }
    private var views: [NSView] { settings.window?.contentView?.descendants ?? [] }

    init() {
        super.init()
        session.menu.showSettings()
    }

    private func press(_ name: String) throws {
        let button = try #require(settings.window?.contentView?.button(name), "Missing button \(name)")
        try #require(button.isEnabled)
        button.performClick(nil)
    }

    private func toggle(_ name: String) throws {
        let control = try #require(views.compactMap { $0 as? NSSwitch }.first { $0.accessibilityLabel() == name })
        control.state = control.state == .on ? .off : .on
        #expect(control.sendAction(control.action, to: control.target))
    }

    private func choose(_ label: String, _ value: String) throws {
        let control = try #require(views.compactMap { $0 as? NSSegmentedControl }.first { $0.accessibilityLabel() == label })
        let index = try #require((0..<control.segmentCount).first { control.label(forSegment: $0) == value })
        control.selectedSegment = index
        #expect(control.sendAction(control.action, to: control.target))
    }

    @Test func shelfSizesApplyBeforeShowingAndResetWithoutChangingTheSelection() throws {
        #expect(preferences.shelfLayout.size == NSSize(width: 636, height: 252))
        try press("シェルフ")
        try choose("シェルフの幅", "2枚")
        try choose("カードのサイズ", "小")
        #expect(!controller.isVisible)
        #expect(preferences.shelfLayout == ShelfLayout(columns: 2, cardSize: .small))
        let file = try files.storage.write(Data("本文".utf8), named: "ノート.txt")
        shelf.append([.generated(file, .text)])
        controller.unfold(near: .zero)
        let view = try #require(controller.viewController)
        let panel = try #require(view.view.window)
        #expect(panel.frame.size == NSSize(width: 284, height: 226))
        try choose("カードのサイズ", "極小")
        #expect(preferences.shelfLayout == ShelfLayout(columns: 2, cardSize: .tiny))
        #expect(defaults.string(forKey: "cardSize") == "tiny")
        #expect(panel.frame.size == NSSize(width: 252, height: 210))
        #expect(try view.cell(0).view.bounds.size == NSSize(width: 108, height: 134))
        try view.cell(0).onSelect?(file.id, false)
        try view.press("本文を確認")
        #expect(panel.isKeyWindow)
        settings.showWindow(nil)
        try #require(settings.window?.isKeyWindow == true)
        try choose("カードのサイズ", "大")
        #expect(try view.cell(0).view.bounds.size == NSSize(width: 188, height: 216))
        #expect(panel.frame.width == 412)
        try choose("シェルフの幅", "6枚")
        #expect(preferences.shelfLayout == ShelfLayout(columns: 6, cardSize: .large))
        #expect(try #require(panel.screen).visibleFrame.contains(panel.frame))
        try press("標準に戻す")
        #expect(preferences.shelfLayout == ShelfLayout())
        #expect(panel.frame.width == 636)
        #expect(try view.cell(0).view.bounds.size == NSSize(width: 148, height: 176))
        #expect(view.selectedIDs == [file.id])
        #expect(view.textPreview?.string == "本文")
        #expect(!panel.isKeyWindow)
        #expect(settings.window?.isKeyWindow == true)
    }

    @Test func invalidSizeSettingsFallBackIndividually() {
        defaults.set("small", forKey: "cardSize")
        for invalid in [0, 1, 7, 2.5, true, "3"] as [Any] {
            defaults.set(invalid, forKey: "shelfColumns")
            #expect(preferences.shelfLayout == ShelfLayout(columns: 4, cardSize: .small))
        }
        defaults.set(3, forKey: "shelfColumns")
        defaults.set("unknown", forKey: "cardSize")
        #expect(preferences.shelfLayout == ShelfLayout(columns: 3, cardSize: .standard))
    }

    @Test func onlyTheSelectedPreviewFolderIsForgottenAndTheOpenPageIsReloaded() throws {
        try press("シェルフ")
        let page = ShelfItem.file(FileReference(url: try files.makeFile("Page.html")))
        let folder = try PreviewFolder(files.storage.root, for: page)
        let child = try files.storage.makeFolder()
        let url = child.appendingPathComponent("another.html")
        try Data("別のページ".utf8).write(to: url)
        let other = try PreviewFolder(child, for: .file(FileReference(url: url)))
        controller.previewFolders.allow(folder)
        controller.previewFolders.allow(other)
        shelf.append([page])
        controller.unfold(near: point)
        let view = try #require(controller.viewController)
        view.toggleQuickLook(page.id)
        let panel = try #require(view.quickLookPanel)
        let first = try #require(panel.contentView as? WebPreview)
        let list = try #require(views.compactMap { $0 as? NSPopUpButton }.first)
        #expect(list.itemTitles == [child.path, files.storage.root.path])
        list.menu?.update()
        #expect(list.itemArray.allSatisfy { $0.isEnabled })
        list.selectItem(at: 1)
        try press("許可を取り消す")
        #expect(panel.contentView is WebPreview && panel.contentView !== first)
        #expect(Preferences(defaults: defaults).previewFolders.folders == [other])
        try press("許可を取り消す")
        #expect(controller.previewFolders.folders.isEmpty)
        #expect(settings.window?.contentView?.button("許可を取り消す") == nil)
    }

    @Test func hidingTheShelfDoesNotLeaveTheKeyboardToTheOpenSettings() throws {
        settings.showWindow(nil)
        NSApp.deactivate()
        try #require(settings.window?.isVisible == true && NSApp.keyWindow == nil)
        for endsFirst in [true, false] {
            controller.toggleKeyboard(near: .zero)
            try #require(controller.viewController?.view.window?.isKeyWindow == true)
            if endsFirst {
                controller.toggleKeyboard(near: .zero)
                #expect(NSApp.keyWindow == nil)
            }
            controller.hide()
            #expect(!controller.isVisible && NSApp.keyWindow == nil)
        }
        // Settings that are in use keep the keyboard.
        controller.unfold(near: .zero)
        settings.showWindow(nil)
        controller.hide()
        #expect(settings.window?.isKeyWindow == true)
    }

    @Test func openingSystemSettingsLowersThePanelEvenWithoutAnAppSwitch() throws {
        settings.showWindow(nil)
        let panel = try #require(settings.window)
        try #require(panel.isKeyWindow)
        settings.yieldToSystemSettings()
        #expect(panel.level == .normal)
        settings.showWindow(nil)
        #expect(panel.isKeyWindow)
        #expect(panel.level == .floating)
    }

    /// The window cannot be scrolled or made larger.
    @Test func everyPageFitsAndEveryControlHasAName() throws {
        #expect(settings.window?.title == "Okineko 設定")
        let root = try #require(settings.window?.contentView)
        func check(_ place: String) throws {
            root.layoutSubtreeIfNeeded()
            let controls = root.descendants(of: NSControl.self).filter { control in
                !(control is NSTextField && !(control is NSSearchField)) && !(control is NSImageView) && !(control is NSScroller)
                    && !sequence(first: control.superview, next: { $0?.superview }).contains { $0 is NSControl }
            }
            let frames = controls.map { $0.convert($0.bounds, to: root) }
            #expect(controls.count >= SettingsWindow.Page.allCases.count, "\(place)")
            for (index, control) in controls.enumerated() {
                let name = control.accessibilityLabel() ?? (control as? NSButton)?.title ?? ""
                #expect(!name.isEmpty, "\(place) \(type(of: control)) \(frames[index])")
                #expect(root.bounds.contains(frames[index]), "\(place) \(name)")
                for other in frames.dropFirst(index + 1) {
                    #expect(!frames[index].insetBy(dx: 0.5, dy: 0.5).intersects(other), "\(place) \(name)")
                }
            }
            for field in root.descendants(of: NSTextField.self) where !field.isHiddenOrHasHiddenAncestor {
                if field.cell?.wraps == true {
                    let needed = field.sizeThatFits(NSSize(width: field.frame.width, height: .greatestFiniteMagnitude))
                    #expect(field.frame.height + 0.5 >= needed.height, "\(place) \(field.stringValue)")
                }
                #expect(root.bounds.contains(field.convert(field.bounds, to: root)), "\(place) \(field.stringValue)")
            }
        }
        for page in SettingsWindow.Page.allCases {
            for input in page.inputs.isEmpty ? [nil] : page.inputs.map(Optional.some) {
                settings.navigate(to: page, input: input)
                try check("\(page) \(input?.title ?? "")")
            }
        }
        for tool in ShelfTool.allCases {
            settings.openDetails(tool)
            try check("\(tool)")
        }
    }

    @Test func generalSettingsTakeEffectAtOnce() throws {
        func segments(_ label: String) throws -> NSSegmentedControl {
            try #require(views.compactMap { $0 as? NSSegmentedControl }.first { $0.accessibilityLabel() == label })
        }
        #expect(try !segments("シェイクの感度").isEnabled)
        try toggle("シェイクで開く")
        #expect(preferences.isShakeEnabled && !session.dragMonitor.monitors.isEmpty)
        #expect(try segments("シェイクの感度").isEnabled)
        try choose("シェイクの感度", ShakeSensitivity.highest.title)
        #expect(preferences.shakeSensitivity == .highest)
        try toggle("シェイクで開く")
        #expect(!preferences.isShakeEnabled && session.dragMonitor.monitors.isEmpty)
        for (name, look) in [("ダーク", NSAppearance.Name.darkAqua), ("ライト", .aqua), ("システム", nil)] as [(String, NSAppearance.Name?)] {
            try choose("表示モード", name)
            #expect(NSApp.appearance?.name == look && preferences.appearance.value?.name == look)
        }
    }

    @Test func theCatalogCanBeNarrowedAndFindsNothingWithAWayBack() throws {
        func tools() -> [String] {
            ShelfTool.allCases.map(\.title).filter { title in
                settings.catalog.descendants(of: NSButton.self).contains { $0.accessibilityLabel() == title }
            }
        }
        try press("ツール管理")
        #expect(tools() == ShelfTool.allCases.map(\.title))
        try choose("表示するツール", "設定あり")
        #expect(tools() == ["HTML ファイルにする", "ファイル名をコピー"])
        settings.search.stringValue = "該当なし"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: settings.search)
        #expect(tools().isEmpty && settings.catalog.texts.contains("該当するツールはありません。"))
        try press("絞り込みを解除")
        #expect(tools().count == ShelfTool.allCases.count && settings.search.stringValue.isEmpty)
    }

    @Test func theNameOfNewHTMLFilesIsChosenInTheDetails() throws {
        try press("ツール管理")
        try press("HTML ファイルにする")
        #expect(settings.window?.contentView?.button("標準に戻す")?.isEnabled == false)
        let names = try #require(views.compactMap { $0 as? NSPopUpButton }.first)
        #expect(names.itemTitles == HTMLFilename.allCases.map(\.rawValue))
        let other = try #require(HTMLFilename.allCases.first { $0 != ToolSettings().htmlFilename })
        names.selectItem(withTitle: other.rawValue)
        #expect(names.sendAction(names.action, to: names.target))
        #expect(preferences.toolSettings.htmlFilename == other && controller.toolSettings.htmlFilename == other)
        #expect(settings.window?.contentView?.texts.contains(other.rawValue) == true)
        try press("標準に戻す")
        #expect(preferences.toolSettings.htmlFilename == ToolSettings().htmlFilename)
        try press("戻る")
        #expect(settings.catalog.superview != nil)
    }

    @Test func settingsComeInFrontOfTheShelfEachTimeAndYieldWhenFocusChanges() throws {
        controller.unfold(near: .zero)
        let shelfPanel = try #require(controller.viewController?.view.window)
        let panel = try #require(settings.window)
        for _ in 0..<2 {
            settings.showWindow(nil)
            try #require(panel.isKeyWindow)
            let windows = try #require(NSWindow.windowNumbers(options: []))
            let settingsIndex = try #require(windows.firstIndex(of: NSNumber(value: panel.windowNumber)))
            let shelfIndex = try #require(windows.firstIndex(of: NSNumber(value: shelfPanel.windowNumber)))
            #expect(settingsIndex < shelfIndex)
            shelfPanel.makeKey()
            #expect(!panel.isKeyWindow)
            #expect(panel.level == .normal)
        }
    }

    @Test func showingMinimizedSettingsRestoresThePanel() async throws {
        settings.showWindow(nil)
        let panel = try #require(settings.window)
        #expect(panel.collectionBehavior.contains(.canJoinAllApplications))
        try #require(panel.isKeyWindow)
        panel.miniaturize(nil)
        try await waitUntil { panel.isMiniaturized }
        #expect(!panel.isKeyWindow)
        #expect(panel.level == .normal)
        // The screen it was on is gone.
        panel.setFrameOrigin(CGPoint(x: 90_000, y: 300))
        settings.showWindow(nil)
        try await waitUntil { !panel.isMiniaturized }
        #expect(panel.isVisible)
        #expect(NSScreen.screens.contains { $0.visibleFrame.contains(panel.frame.center) })
        #expect(panel.isKeyWindow)
        #expect(panel.level == .floating)
    }

    @Test func openSettingsMoveOnlyWhenTheyAreOutOfReach() throws {
        settings.showWindow(nil)
        let panel = try #require(settings.window)
        let screen = try #require(NSScreen.main).visibleFrame
        // Partly off the screen, as a user can leave it.
        panel.setFrameTopLeftPoint(CGPoint(x: screen.maxX - panel.frame.width * 0.6, y: screen.maxY - 40))
        let place = panel.frame
        settings.showWindow(nil)
        #expect(panel.frame == place)
        for origin in [CGPoint(x: 90_000, y: 300), CGPoint(x: -90_000, y: -90_000)] {
            panel.setFrameOrigin(origin)
            settings.showWindow(nil)
            let shown = try #require(NSScreen.screens.first { $0.visibleFrame.contains(panel.frame.center) }).visibleFrame
            // The buttons at the top stay in reach even on a screen lower than the panel.
            #expect(shown.minX <= panel.frame.minX && panel.frame.maxX <= shown.maxX && panel.frame.maxY <= shown.maxY)
            #expect(panel.isKeyWindow)
        }
    }

    @Test func settingsReopenAndControlAnExistingSelection() throws {
        let file = try files.storage.write(Data("テキスト".utf8), named: "Note.txt")
        shelf.append([.generated(file, .text)])
        controller.unfold(near: .zero)
        let view = try #require(controller.viewController)
        try view.cell(0).onSelect?(file.id, false)
        for _ in 0..<2 {
            settings.showWindow(nil)
            try #require(settings.window?.isVisible == true)
            try toggle("空になったら隠す")
            #expect(!controller.hidesWhenEmpty)
            #expect(!preferences.hidesWhenEmpty)
            try toggle("空になったら隠す")
            settings.close()
        }
        settings.showWindow(nil)
        try press("テキスト")
        let root = try #require(settings.window?.contentView)
        #expect(root.button("「本文を確認」を上へ移動")?.isEnabled == false && root.button("「HTML ファイルにする」を下へ移動")?.isEnabled == false)
        #expect(root.button("標準に戻す")?.isEnabled == false)
        try press("「HTML ファイルにする」を上へ移動")
        try toggle("「本文を確認」を表示")
        #expect(view.button("本文を確認") == nil)
        #expect(view.button("HTML ファイルにする") != nil)
        #expect(view.selectedIDs == [file.id])
        let saved = preferences.toolSettings
        #expect(saved.order(for: .text) == [.html, .text])
        #expect(saved.visible(for: .text) == [.html])
        try press("標準に戻す")
        #expect(view.button("本文を確認") != nil)
        #expect(preferences.toolSettings.visible(for: .text) == [.text, .html])
    }

    @Test func draggingAHandleMovesWholeRowsWithinTheCurrentAssignment() throws {
        try press("複数選択")
        func dragFirstRow(downBy rows: CGFloat) throws {
            settings.window?.contentView?.layoutSubtreeIfNeeded()
            let handles = views.filter { $0.toolTip == "ドラッグで並べ替え" && !$0.isHiddenOrHasHiddenAncestor }
            try #require(handles.count == 2)
            let handle = try #require(handles.max { $0.convert(NSPoint.zero, to: nil).y < $1.convert(NSPoint.zero, to: nil).y })
            let row = try #require(handle.superview)
            try #require(row.bounds.height > 0)
            let x = handle.bounds.midX, y = handle.bounds.midY
            let end = y + (handle.isFlipped ? 1 : -1) * rows * row.bounds.height
            let down = try event(.leftMouseDown, in: handle, x: x, y: y)
            let drag = try event(.leftMouseDragged, in: handle, x: x, y: end)
            let up = try event(.leftMouseUp, in: handle, x: x, y: end)
            handle.mouseDown(with: down)
            handle.mouseDragged(with: drag)
            #expect(row.alphaValue < 1)
            handle.mouseUp(with: up)
            #expect(row.alphaValue == 1)
        }
        for rows: CGFloat in [0.25, -1, 2] {
            try dragFirstRow(downBy: rows)
            #expect(preferences.toolSettings.order(for: .multiple) == [.markdown, .zip])
        }
        try dragFirstRow(downBy: 1)
        #expect(preferences.toolSettings.order(for: .multiple) == [.zip, .markdown])
        #expect(controller.toolSettings.visible(for: .multiple) == [.zip, .markdown])
        #expect(preferences.toolSettings.order(for: .text) == [.text, .html])
    }

    @Test func zipCatalogAndMultipleSelectionShareTheSavedOrderAndVisibility() throws {
        try press("ツール管理")
        try press("ZIP にまとめる")
        #expect(settings.window?.contentView?.texts.contains("Okineko.zip") == true)
        try press("複数選択")
        try press("「ZIP にまとめる」を上へ移動")
        try toggle("「ZIP にまとめる」を表示")
        let saved = preferences.toolSettings
        #expect(saved.order(for: .multiple) == [.zip, .markdown])
        #expect(saved.visible(for: .multiple) == [.markdown])
        try press("標準に戻す")
        #expect(controller.toolSettings.visible(for: .multiple) == [.markdown, .zip])
    }

    @Test func searchingForAFileExtensionOnlyShowsApplicableTools() throws {
        try press("ツール管理")
        let search = try #require(views.compactMap { $0 as? NSSearchField }.first)
        for query in ["TXT", "jpg", ".jpeg", "PNG", ".htm"] {
            search.stringValue = query
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: search)
            let buttons = views.compactMap { ($0 as? NSButton)?.accessibilityLabel() }
            #expect(buttons.contains("ファイル名をコピー"))
            #expect(!buttons.contains("本文を確認"))
            #expect(!buttons.contains("HTML ファイルにする"))
        }
    }

    @Test func commandKeysSelectSearchTextAndCloseOnlyTheSettingsPanel() throws {
        settings.showWindow(nil)
        try press("ツール管理")
        let panel = try #require(settings.window)
        let search = try #require(views.compactMap { $0 as? NSSearchField }.first)
        try #require(panel.makeFirstResponder(search))
        let editor = try #require(search.currentEditor())
        editor.string = ".jpg"
        editor.selectedRange = NSRange(location: 4, length: 0)
        try ShelfTests.press(kVK_ANSI_A, .command)
        #expect(editor.selectedRange == NSRange(location: 0, length: 4))
        try ShelfTests.press(kVK_ANSI_W, .command)
        #expect(!panel.isVisible)
    }

    @Test func catalogLinksToMatchingFormatAndKeepsCommonSettingsSeparate() throws {
        try press("ツール管理")
        try press("ファイル名をコピー")
        try toggle("拡張子を含める")
        #expect(settings.window?.contentView?.button("JPEG")?.accessibilityValue() as? String == "非表示")
        try press("JPEG")
        try toggle("「ファイル名をコピー」を表示")
        let saved = preferences.toolSettings
        #expect(saved.visible(for: .jpeg) == [.copyName])
        #expect(saved.visible(for: .png).isEmpty)
        #expect(!saved.includesExtension)
        try choose("ファイル形式", "PNG")
        #expect(settings.window?.contentView?.button("標準に戻す")?.isEnabled == false)
        try choose("ファイル形式", "JPEG")
        try press("標準に戻す")
        #expect(controller.toolSettings.visible(for: .jpeg).isEmpty)
        #expect(!controller.toolSettings.includesExtension)
        try press("ファイル名をコピーの詳細")
        try press("標準に戻す")
        #expect(controller.toolSettings.includesExtension)
    }
}
