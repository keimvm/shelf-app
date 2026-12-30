import AppKit
import ServiceManagement

extension SettingsWindow {
    func showGeneral() {
        // All eight rows must fit without scrolling or resizing the window.
        let rowHeight: CGFloat = 46
        heading(page.title)

        section("ショートカット")
        let key = shortcut(preferences.shelfHotKey, registered: shelfHotKey.hotKey, action: #selector(changeShortcut))
        let keyboard = shortcut(preferences.keyboardHotKey, registered: keyboardHotKey.hotKey,
                                action: #selector(changeKeyboardShortcut))
        keyboard.toolTip = "矢印キーと Return で操作します。Esc でシェルフをたたんで入力先を戻し、もう一度押すと猫も隠れます"
        group([
            option("シェルフの呼び出し", icon: "keyboard", control: key),
            option("キーボード操作の開始と終了", icon: "arrowkeys", control: keyboard),
        ], rowHeight: rowHeight)

        section("シェイクと自動非表示")
        let shake = toggle(isOn: preferences.isShakeEnabled, action: #selector(shakeChanged))
        let levels = ShakeSensitivity.allCases
        let sensitivity = NSSegmentedControl(labels: levels.map(\.title), trackingMode: .selectOne,
                                             target: self, action: #selector(changeSensitivity))
        sensitivity.selectedSegment = levels.firstIndex(of: preferences.shakeSensitivity)!
        sensitivity.isEnabled = preferences.isShakeEnabled
        sensitivityControl = sensitivity
        let hide = toggle(isOn: preferences.hidesWhenEmpty, action: #selector(changeHiding))
        group([
            option("シェイクで開く", icon: "cursorarrow.motionlines", control: shake,
                   hint: "ドラッグ中にポインタを振ると猫が現れます"),
            option("シェイクの感度", icon: "waveform.path", control: sensitivity),
            option("空になったら隠す", icon: "tray", control: hide),
        ], rowHeight: rowHeight)

        section("アプリ")
        let appearance = NSSegmentedControl(labels: ["システム", "ライト", "ダーク"], trackingMode: .selectOne,
                                            target: self, action: #selector(changeAppearance))
        appearance.selectedSegment = Preferences.Appearance.allCases.firstIndex(of: preferences.appearance)!
        let login = SMAppService.mainApp.status
        let loginControl: NSControl = login == .requiresApproval
            ? NSButton(title: "システム設定で許可…", target: self, action: #selector(loginChanged))
            : toggle(isOn: login == .enabled, action: #selector(loginChanged))
        let automatic = toggle(isOn: updater.checksAutomatically, action: #selector(changeAutomaticChecks))
        group([
            option("表示モード", icon: "circle.lefthalf.filled", control: appearance),
            option("ログイン時に開く", icon: "power", control: loginControl),
            option("毎日アップデートを確認", icon: "arrow.down.circle", control: automatic),
        ], rowHeight: rowHeight)
    }

    private func shortcut(_ saved: HotKey?, registered: HotKey?, action: Selector) -> NSButton {
        let title = (saved?.displayName ?? "なし") + (saved == registered ? "" : "（未登録）")
        let button = NSButton(title: title, target: self, action: action)
        button.setAccessibilityValue(title)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        return button
    }

    @objc private func changeShortcut() {
        record("シェルフを表示するショートカット", for: shelfHotKey, saved: \.shelfHotKey, other: \.keyboardHotKey)
    }

    @objc private func changeKeyboardShortcut() {
        record("キーボード操作のショートカット", for: keyboardHotKey, saved: \.keyboardHotKey, other: \.shelfHotKey)
    }

    private func record(_ title: String, for globalHotKey: GlobalHotKey,
                        saved: ReferenceWritableKeyPath<Preferences, HotKey?>, other: KeyPath<Preferences, HotKey?>) {
        if let shortcutRecorder, shortcutRecorder.title == title { return shortcutRecorder.show() }
        shortcutRecorder?.close()
        // Released while recording so that pressing a combination of the app reaches the recorder.
        shelfHotKey.register(nil)
        keyboardHotKey.register(nil)
        let recorder = HotKeyRecorder(title: title, hotKey: preferences[keyPath: saved])
        recorder.onCommit = { [unowned self] hotKey in
            guard hotKey == nil || hotKey != preferences[keyPath: other], globalHotKey.register(hotKey) else { return false }
            preferences[keyPath: saved] = hotKey
            return true
        }
        recorder.onClose = { [unowned self] in
            shelfHotKey.register(preferences.shelfHotKey)
            keyboardHotKey.register(preferences.keyboardHotKey)
            shortcutRecorder = nil
            refreshGeneral()
        }
        shortcutRecorder = recorder
        recorder.show()
    }

    @objc private func shakeChanged(_ sender: NSSwitch) {
        preferences.isShakeEnabled = sender.state == .on
        onShakeChanged(preferences.isShakeEnabled)
        sensitivityControl?.isEnabled = preferences.isShakeEnabled
    }

    @objc private func changeSensitivity(_ sender: NSSegmentedControl) {
        preferences.shakeSensitivity = ShakeSensitivity.allCases[sender.selectedSegment]
    }

    @objc private func changeHiding(_ sender: NSSwitch) {
        updateShelf { $0.hidesWhenEmpty = sender.state == .on }
    }

    @objc private func changeAppearance(_ sender: NSSegmentedControl) {
        preferences.appearance = Preferences.Appearance.allCases[sender.selectedSegment]
        NSApp.appearance = preferences.appearance.value
    }

    @objc private func changeAutomaticChecks(_ sender: NSSwitch) {
        updater.checksAutomatically = sender.state == .on
    }

    @objc private func loginChanged() {
        defer { refreshGeneral() }
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: break
            default: try service.register()
            }
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
            return
        }
        // Registered but turned off in System Settings: only the user can allow it there.
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            yieldToSystemSettings()
        }
    }
}
