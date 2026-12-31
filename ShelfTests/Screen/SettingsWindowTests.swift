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

    @Test func shelfSizesApplyBeforeShowingAndResetWithoutChangingTheSelection() async throws {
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
        #expect(panel.frame.size == NSSize(width: 284, height: 226 + view.toolsHeight))
        try choose("カードのサイズ", "極小")
        #expect(preferences.shelfLayout == ShelfLayout(columns: 2, cardSize: .tiny))
        #expect(defaults.string(forKey: "cardSize") == "tiny")
        #expect(panel.frame.size == NSSize(width: 252, height: 210 + view.toolsHeight))
        #expect(try view.cell(0).view.bounds.size == NSSize(width: 108, height: 134))
        try view.cell(0).onSelect?(file.id, false)
        try await view.showText()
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

    /// The window has a fixed size. Each choice in a scrolling list must fit when brought into view.
    @Test func everyPageFitsAndEveryControlHasAName() throws {
        #expect(settings.window?.title == "Okineko 設定")
        let root = try #require(settings.window?.contentView)
        func fits(_ view: NSView) -> Bool {
            if view.enclosingScrollView != nil {
                view.scrollToVisible(view.bounds)
                guard view.visibleRect.contains(view.bounds) else { return false }
            }
            return root.bounds.contains(view.convert(view.bounds, to: root))
        }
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
                #expect(fits(control), "\(place) \(name)")
                for other in frames.dropFirst(index + 1) {
                    #expect(!frames[index].insetBy(dx: 0.5, dy: 0.5).intersects(other), "\(place) \(name)")
                }
            }
            for field in root.descendants(of: NSTextField.self) where !field.isHiddenOrHasHiddenAncestor {
                if field.cell?.wraps == true {
                    let needed = field.sizeThatFits(NSSize(width: field.frame.width, height: .greatestFiniteMagnitude))
                    #expect(field.frame.height + 0.5 >= needed.height, "\(place) \(field.stringValue)")
                }
                #expect(fits(field), "\(place) \(field.stringValue)")
            }
        }
        for page in SettingsWindow.Page.allCases {
            settings.navigate(to: page)
            try check("\(page)")
        }
    }

    @Test func shakeSensitivityTakesEffectAtOnceAndIsDisabledWithShake() throws {
        func sensitivity() throws -> NSSegmentedControl {
            try #require(views.compactMap { $0 as? NSSegmentedControl }.first { $0.accessibilityLabel() == "シェイクの感度" })
        }
        // Three turns are enough at the highest sensitivity only.
        func shakeBriefly() {
            session.dragMonitor.handle(.down, at: point, time: 0, inThisApp: false)
            clipboard.board.clearContents()
            for (step, x) in [20, 40, 60, 40, 20, 0, 20, 40, 20].enumerated() {
                let place = CGPoint(x: point.x + CGFloat(x), y: point.y)
                session.dragMonitor.handle(.dragged, at: place, time: Double(step) * 0.02, inThisApp: false)
            }
        }
        #expect(try !sensitivity().isEnabled)
        let shake = try #require(views.compactMap { $0 as? NSSwitch }.first { $0.accessibilityLabel() == "シェイクで開く" })
        #expect(shake.accessibilityHelp()?.contains("ドラッグ中") == true)
        try toggle("シェイクで開く")
        #expect(shake.window === settings.window && shake.state == .on)
        #expect(preferences.isShakeEnabled && !session.dragMonitor.monitors.isEmpty)
        #expect(try sensitivity().isEnabled)
        #expect(try sensitivity().label(forSegment: sensitivity().selectedSegment) == ShakeSensitivity.standard.title)
        shakeBriefly()
        #expect(!controller.isVisible)
        try choose("シェイクの感度", ShakeSensitivity.highest.title)
        #expect(preferences.shakeSensitivity == .highest)
        shakeBriefly()
        #expect(controller.isVisible)
        try toggle("シェイクで開く")
        #expect(!preferences.isShakeEnabled && session.dragMonitor.monitors.isEmpty)
        #expect(try !sensitivity().isEnabled)
        #expect(try sensitivity().label(forSegment: sensitivity().selectedSegment) == ShakeSensitivity.highest.title)
    }

    @Test func generalSettingsShowTheAppOptions() throws {
        let automatic = try #require(views.compactMap { $0 as? NSSwitch }.first { $0.accessibilityLabel() == "毎日アップデートを確認" })
        #expect(automatic.state == (session.updater.checksAutomatically ? .on : .off))
        #expect(automatic.isEnabled && automatic.action != nil && automatic.target === settings)
        #expect(views.contains { $0 is NSControl && $0.accessibilityLabel() == "ログイン時に開く" })
        for (name, look) in [("ダーク", NSAppearance.Name.darkAqua), ("ライト", .aqua), ("システム", nil)] as [(String, NSAppearance.Name?)] {
            try choose("表示モード", name)
            #expect(NSApp.appearance?.name == look && preferences.appearance.value?.name == look)
        }
    }

    @Test(arguments: CatDesign.allCases.filter { $0 != .classic })
    func oneSeriesChangesBothCatsAndKeepsTheSelection(design: CatDesign) throws {
        try press("ねこ")
        let root = try #require(settings.window?.contentView)
        func checkSelection(_ selected: CatDesign) {
            root.layoutSubtreeIfNeeded()
            let choices = settings.content.descendants(of: SettingsButton.self)
            #expect(choices.count == CatDesign.allCases.count)
            #expect(choices.allSatisfy { $0.cell?.accessibilityRole() == .radioButton })
            #expect(choices.allSatisfy { !$0.bounds.isEmpty && $0.visibleRect.contains($0.bounds) })
            #expect(choices.allSatisfy { $0.bounds.size == choices.first?.bounds.size })
            for option in CatDesign.allCases {
                #expect(root.button(option.title)?.state == (option == selected ? .on : .off))
            }
            #expect(root.button("標準に戻す")?.isEnabled == (selected != .classic))
            #expect(controller.catDesign == selected)
            #expect(Preferences(defaults: defaults).catDesign == selected)
        }
        checkSelection(.classic)
        let button = try #require(session.menu.statusItem.button)
        let asleep = try #require(button.image?.tiffRepresentation)
        let item = ShelfItem.file(FileReference(url: try files.makeFile("資料.txt")))
        shelf.append([item])
        controller.unfold(near: point)
        let content = try #require(controller.viewController)
        content.pickOnly(item.id)
        let awake = try #require(button.image?.tiffRepresentation)
        let original = try pixels(pocket.face)

        try press(design.title)
        checkSelection(design)
        #expect(try pixels(pocket.face) != original)
        let other = try #require(button.image)
        #expect(other.isTemplate && other.tiffRepresentation != awake)
        #expect(button.title == "1" && button.accessibilityLabel() == "Okineko（1 項目）")
        #expect(controller.isOpen && content.selectedIDs == [item.id] && shelf.items == [item])

        try press("シェルフ")
        try press("ねこ")
        checkSelection(design)
        try press("きりりシリーズ")
        checkSelection(.classic)
        #expect(try pixels(pocket.face) == original)
        #expect(button.image?.tiffRepresentation == awake)

        try press(design.title)
        controller.hand.clear()
        let sleeping = try #require(button.image)
        #expect(sleeping.isTemplate && sleeping.tiffRepresentation != asleep && sleeping.tiffRepresentation != other.tiffRepresentation)
        #expect(button.title.isEmpty)
        try press("標準に戻す")
        checkSelection(.classic)
        #expect(button.image?.tiffRepresentation == asleep)
    }

    @Test func arrowKeysFollowTheRowsAndColumnsOfTheCatPreviews() throws {
        try press("ねこ")
        let window = try #require(settings.window)
        let root = try #require(window.contentView)
        let first = try #require(root.button("きりりシリーズ"))
        if NSApp.isFullKeyboardAccessEnabled {
            #expect(first.nextValidKeyView === root.button("もこもこシリーズ"))
        }
        try #require(window.makeFirstResponder(first))
        try ShelfTests.press(kVK_RightArrow)
        #expect(preferences.catDesign == .wool)
        try ShelfTests.press(kVK_DownArrow, characters: "\u{F701}", [.function, .numericPad])
        #expect(preferences.catDesign == .matte)
        #expect(window.firstResponder === root.button("さらりシリーズ"))
        try ShelfTests.press(kVK_RightArrow)
        #expect(preferences.catDesign == .matte)
        try ShelfTests.press(kVK_LeftArrow)
        #expect(preferences.catDesign == .crayon)
        try ShelfTests.press(kVK_UpArrow, characters: "\u{F700}", [.function, .numericPad])
        #expect(preferences.catDesign == .classic && window.firstResponder === first)
    }

    @Test func outputOptionsCanBeChangedAndReset() throws {
        try press("渡す形")
        for form in ShelfForm.allCases {
            #expect(settings.window?.contentView?.texts.contains(form.title) == true)
        }
        #expect(settings.window?.contentView?.button("標準に戻す")?.isEnabled == false)
        let names = try #require(views.compactMap { $0 as? NSPopUpButton }.first)
        #expect(names.itemTitles == HTMLFilename.allCases.map(\.rawValue))
        let other = try #require(HTMLFilename.allCases.first { $0 != ToolSettings().htmlFilename })
        names.selectItem(withTitle: other.rawValue)
        #expect(names.sendAction(names.action, to: names.target))
        #expect(preferences.toolSettings.htmlFilename == other && controller.toolSettings.htmlFilename == other)
        try toggle("名前のコピーに拡張子を含める")
        #expect(!controller.toolSettings.includesExtension)
        try press("標準に戻す")
        #expect(preferences.toolSettings.htmlFilename == ToolSettings().htmlFilename)
        #expect(controller.toolSettings.includesExtension)
    }

    @Test func scriptedPDFButtonIsOptInAndUpdatesTheCurrentSelection() async throws {
        let page = ShelfItem.file(FileReference(url: try files.makeFile("Report.html", contents: "<p>Report</p>")))
        shelf.append([page])
        controller.unfold(near: point)
        let view = try #require(controller.viewController)
        view.pickOnly(page.id)
        let title = "JavaScript を実行して PDF にする"
        let option = "「\(title)」ボタンを表示"
        try press("渡す形")
        #expect(!preferences.toolSettings.showsScriptedPDFButton)
        #expect(views.compactMap { $0 as? NSSwitch }.first { $0.accessibilityLabel() == option }?.state == .off)
        #expect(view.button(title) == nil && view.button("PDF にする") != nil)
        #expect(!view.view.texts.contains("信頼できる HTML だけに使ってください。"))
        try toggle(option)
        #expect(Preferences(defaults: defaults).toolSettings.showsScriptedPDFButton)
        #expect(view.selectedIDs == [page.id] && view.button(title) != nil)
        #expect(view.view.texts.contains("信頼できる HTML だけに使ってください。"))
        #expect(view.cat.workbench.task == nil)
        try toggle(option)
        #expect(view.button(title) == nil && view.button("PDF にする") != nil)
        #expect(!Preferences(defaults: defaults).toolSettings.showsScriptedPDFButton)
        try toggle(option)
        try view.press("PDF にする")
        await view.cat.workbench.task?.value
        let pages = try #require(view.tools.pageStrip)
        try press("標準に戻す")
        #expect(!preferences.toolSettings.showsScriptedPDFButton && view.tools.pageStrip === pages)
        try view.press("戻る")
        #expect(view.selectedIDs == [page.id] && view.button(title) == nil)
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
        try press("渡す形")
        try toggle("名前のコピーに拡張子を含める")
        #expect(view.selectedIDs == [file.id])
        #expect(!view.toolSettings.includesExtension)
    }
}
