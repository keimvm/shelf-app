import AppKit
import Carbon.HIToolbox

/// Runs the product through screens, Spaces and a crowded menu bar and compares what it reports with the window server.
@main @MainActor
enum Driver {
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let results = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    static let options = Set(CommandLine.arguments.dropFirst(3))
    static let app = folder.appendingPathComponent("product/Okineko.app")
    static let productID = "dev.keimvm.OkinekoDisplays"
    static let canPost = CGPreflightPostEventAccess()
    static var product: Peer!
    static var desk: Peer!
    static var steps: [[String: Any]] = []
    static var environment: [String: Any] = [:]

    static func main() async throws {
        setlinebuf(stdout)
        signal(SIGPIPE, SIG_IGN)
        product = try launchProduct()
        let state = product.ask()
        environment = ["macOS": ProcessInfo.processInfo.operatingSystemVersionString, "screens": state["screens"].value ?? [],
                       "canPostEvents": canPost, "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                       "separateSpaces": state["separateSpaces"].bool]
        print("環境 \(text(environment))")
        await realScreens()
        if options.contains("all") {
            desk = try Peer(folder.appendingPathComponent("Desk.app/Contents/MacOS/Desk"))
            await activate("Desk")
            await focus("検証の開始", front: desk)
            await pointer()
            await shelf("デスクトップ")
            await settings("デスクトップ")
            try await fullScreen()
            await stageManager()
            if options.contains("dock") { await dock() }
            try await virtualScreen()
            try await menuBar()
            await desk.end()
        }
        await product.end()
        let failures = steps.filter { $0["result"] as? String == "FAIL" }.count
        for step in steps where step["result"] as? String == "未確認" { print("未確認 \(step["name"]!)：\(step["detail"]!)") }
        print(failures == 0 ? "PASS" : "FAIL \(failures) 件")
        exit(failures == 0 ? 0 : 1)
    }

    static func launchProduct() throws -> Peer {
        try Peer(app.appendingPathComponent("Contents/MacOS/Okineko"), ["-SUEnableAutomaticChecks", "NO"],
                 environment: ["OKINEKO_DISPLAYS": "1"])
    }

    // MARK: Results

    /// Saved after every step, so that an interrupted run still tells how far it got.
    static func record(_ result: String, _ name: String, _ detail: String) {
        print("\(result) \(name)" + (detail.isEmpty ? "" : "  \(detail)"))
        steps.append(["result": result, "name": name, "detail": detail])
        let report: [String: Any] = ["environment": environment, "steps": steps]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: results.appendingPathComponent("result.json"))
    }

    static func check(_ ok: Bool, _ name: String, _ detail: String = "") { record(ok ? "ok" : "FAIL", name, detail) }
    static func note(_ name: String, _ detail: String) { record("記録", name, detail) }
    static func skip(_ name: String, _ reason: String) { record("未確認", name, reason) }

    static func screenshot(_ name: String) {
        guard CGPreflightScreenCaptureAccess() else { return }
        let count = product.ask()["screens"].array.count
        run("/usr/sbin/screencapture", ["-x"] + (0..<max(1, count)).map {
            results.appendingPathComponent("\(name)-\($0).png").path
        })
    }

    // MARK: Steps

    /// Does not take the focus or move the pointer. The shelf is transparent.
    static func realScreens() async {
        let front = product.ask()["front"].string
        product.ask("fill")
        let sweep = product.ask("sweep")
        check(sweep["misses"].array.isEmpty && sweep["count"].double > 0, "実画面の端と境界 \(Int(sweep["count"].double)) か所で 1 つの作業領域に収まる",
              sweep["misses"].array.map { "\($0)" }.joined(separator: "\n"))
        note("どの画面にも含まれない端の座標", "\(Set(sweep["outside"].array.map { "\($0)" }).sorted())")
        for screen in product.ask()["screens"].array.map(JSON.init) {
            let center = screen["visible"].rect.center
            product.ask("opacity", ["value": 0])
            product.ask("show", ["x": center.x, "y": center.y])
            product.ask("opacity", ["value": 0])
            await pause(0.6)
            let state = product.ask()
            check(isShown(state["shelf"], in: state), "\(screen["name"].string) の中央に出る", describe(state["shelf"]))
            product.ask("hide")
            await pause(0.4)
            let area = screen["visible"].rect
            product.ask("show", ["x": area.maxX - 1, "y": area.minY + 1])
            product.ask("opacity", ["value": 0])
            await pause(0.6)
            openTools()
            await pause(0.3)
            let tall = product.ask()
            check(isShown(tall["shelf"], in: tall) && contains(area, tall["shelf"]["frame"].rect) && !tall["shelf"]["text"].string.isEmpty,
                  "\(screen["name"].string) の右下の角で、操作欄を開いて伸びても収まる", describe(tall["shelf"]))
            check(tall["front"].string == front && !tall["shelf"]["key"].bool, "\(screen["name"].string)：前面のアプリが変わらない", tall["front"].string)
            product.ask("hide")
            await pause(0.4)
        }
        product.ask("opacity", ["value": 1])
    }

    static func openTools() {
        product.ask("selectAll")
        product.ask("press", ["title": "Markdown にまとめる"])
    }

    /// Moves the pointer to the edges, where a real mouse stops, and shows the shelf there.
    static func pointer() async {
        guard let origin = CGEvent(source: nil)?.location else { return }
        defer { CGWarpMouseCursorPosition(origin) }
        var reported: [String] = [], misses: [String] = []
        let screens = product.ask()["screens"].array.map(JSON.init)
        let height = screens[0]["frame"].rect.height
        for screen in screens {
            let frame = screen["frame"].rect
            for x in [frame.minX, frame.midX, frame.maxX] {
                for y in [frame.minY, frame.midY, frame.maxY] {
                    // A little inside, so that the pointer does not go to the next screen. The system stops it at the edge.
                    let target = CGPoint(x: min(max(x, frame.minX + 0.01), frame.maxX - 0.01), y: height - min(max(y, frame.minY + 0.01), frame.maxY - 0.01))
                    CGWarpMouseCursorPosition(target)
                    await pause(0.15)
                    let state = product.ask("toggleAtPointer")
                    reported.append("\(state["pointer"].array)")
                    if !contains(screen["visible"].rect, state["shelf"]["frame"].rect) { misses.append("\(target) \(state["shelf"]["frame"].rect)") }
                    product.ask("hide")
                }
            }
        }
        check(misses.isEmpty, "ポインタを各画面の端に置いて呼び出すと、その画面に出る", misses.joined(separator: "\n"))
        note("端で macOS が返したポインタの座標", reported.joined(separator: " "))
    }

    /// Shows and hides the shelf where the user works.
    static func shelf(_ place: String, on peer: Peer? = nil) async {
        let peer = peer ?? desk!
        let center = peer.ask()["frame"].rect.center
        product.ask("show", ["x": center.x, "y": center.y])
        await pause(0.8)
        let state = product.ask()
        check(isShown(state["shelf"], in: state) && state["shelf"]["activeSpace"].bool, "\(place)：シェルフが見える", describe(state["shelf"]))
        screenshot("\(place)-シェルフ")
        await focus("\(place)：シェルフの表示後", front: peer)
        product.ask("hide")
        await pause(0.6)
        check(!product.ask()["shelf"]["visible"].bool, "\(place)：シェルフを隠す")
        await focus("\(place)：シェルフを隠した後", front: peer)
    }

    static func settings(_ place: String, on peer: Peer? = nil) async {
        let peer = peer ?? desk!
        product.ask("settings")
        await pause(0.8)
        settingsAreUsable("\(place)：設定画面が見える")
        screenshot("\(place)-設定")
        await focus("\(place)：設定画面の表示後", front: peer, key: .settings)
        let minimized = await minimizeSettings(place)
        await focus("\(place)：設定画面の最小化操作後", front: peer)
        if minimized {
            product.ask("settings")
            await until { !product.ask()["settings"]["minimized"].bool }
            await pause(0.8)
            settingsAreUsable("\(place)：最小化した設定画面を戻す")
            await focus("\(place)：設定画面を戻した後", front: peer, key: .settings)
        } else {
            skip("\(place)：最小化した設定画面を戻す", "最小化を確認できない")
        }
        product.ask("closeSettings")
        await pause(0.5)
        await focus("\(place)：設定画面を閉じた後", front: peer)
    }

    static func minimizeSettings(_ place: String) async -> Bool {
        let start = ContinuousClock.now
        var observed = product.ask("minimizeSettings")["settings"]["minimized"].bool
        await until {
            observed = observed || product.ask()["settings"]["minimized"].bool
            return observed
        }
        let elapsed = start.duration(to: .now)
        await pause(0.5)
        let window = product.ask()["settings"]
        let minimized = window["minimized"].bool
        check(minimized, "\(place)：設定画面を最小化", "待ち時間 \(elapsed) 最小化の観測=\(observed) その 0.5 秒後 \(describe(window))")
        if !minimized { screenshot("\(place)-最小化失敗") }
        return minimized
    }

    static func fullScreen() async throws {
        let full = try Peer(folder.appendingPathComponent("Full.app/Contents/MacOS/Full"))
        await activate("Full")
        full.ask(["fullScreen": true])
        await until(seconds: 8) { full.ask()["fullScreen"].bool }
        await pause(2)
        guard full.ask()["fullScreen"].bool, full.ask()["activeSpace"].bool else {
            skip("別アプリのフルスクリーン", "フルスクリーンにならない")
            return await full.end()
        }
        await shelf("フルスクリーン", on: full)
        await settings("フルスクリーン", on: full)

        // At the top, where the menu bar of the other Space may need room again.
        let window = full.ask()["frame"].rect
        product.ask("show", ["x": window.midX, "y": window.maxY - 1])
        product.ask("settings")
        let areas = visibleFrames()
        await pause(0.8)
        await activate("Desk")
        await pause(2)
        if desk.ask()["activeSpace"].bool, !full.ask()["activeSpace"].bool {
            let state = product.ask()
            note("Space の切り替え前後の作業領域", "\(areas) → \(visibleFrames())")
            check(isShown(state["shelf"], in: state), "Space の切り替え後もシェルフが作業領域に収まる", describe(state["shelf"]))
            note("Space の切り替え後の設定画面", describe(state["settings"]))
            await focus("Space の切り替え後", front: desk)
            product.ask("settings")
            await pause(1)
            settingsAreUsable("別の Space にあった設定画面を今の Space に出す")
            check(desk.ask()["activeSpace"].bool, "設定画面を開いても Space は切り替わらない")
            screenshot("Space の切り替え")
            await activate("Full")
            await pause(2)
            let back = product.ask()
            check(isShown(back["shelf"], in: back), "フルスクリーンに戻ってもシェルフが見える", describe(back["shelf"]))
        } else {
            skip("Space の切り替え", "アプリを切り替えても Space が変わらない")
        }
        product.ask("closeSettings")
        product.ask("hide")
        full.ask(["fullScreen": false])
        await until(seconds: 8) { !full.ask()["fullScreen"].bool }
        await pause(1.5)
        await full.end()
        await activate("Desk")
        await focus("フルスクリーンを終えた後", front: desk)
    }

    /// run.py puts the setting back, even if this process is killed.
    static func stageManager() async {
        for on in [true, false] {
            run("/usr/bin/defaults", ["write", "com.apple.WindowManager", "GloballyEnabled", "-bool", "\(on)"])
            await pause(3)
            await activate("Desk")
            let place = "Stage Manager \(on ? "オン" : "オフ")"
            // Tells whether macOS took the setting: Stage Manager draws through WindowManager.
            note(place, "WindowManager のウインドウ \(list().count { $0[kCGWindowOwnerName as String] as? String == "WindowManager" }) 枚")
            await shelf(place)
            await settings(place)
        }
    }

    static func dock() async {
        run("/usr/bin/defaults", ["write", "com.apple.dock", "autohide", "-bool", "false"])
        var areas: [String] = []
        for side in ["left", "right", "bottom"] {
            let screen = JSON(product.ask()["screens"].array[0])
            // At the edge that the Dock is about to take.
            let frame = screen["frame"].rect
            let x = side == "right" ? frame.maxX - 1 : frame.minX, y = side == "bottom" ? frame.minY + 1 : frame.midY
            product.ask("show", ["x": x, "y": y])
            run("/usr/bin/defaults", ["write", "com.apple.dock", "orientation", side])
            run("/usr/bin/killall", ["Dock"])
            await until(seconds: 10) { product.ask()["screens"].array.first.map { JSON($0)["visible"].rect } != screen["visible"].rect }
            await pause(1)
            let state = product.ask()
            areas.append("\(side) \(JSON(state["screens"].array[0])["visible"].rect)")
            check(isShown(state["shelf"], in: state), "Dock を \(side) に移してもシェルフが重ならない", describe(state["shelf"]))
            product.ask("hide")
        }
        note("Dock の位置ごとの作業領域", areas.joined(separator: " "))
        await activate("Desk")
    }

    static func virtualScreen() async throws {
        let before = product.ask()["screens"].array.count
        let main = JSON(product.ask()["screens"].array[0])
        let scale = main["scale"].double > 1 ? 1 : 2
        var id = 0.0
        func connect() async throws -> Peer? {
            let screen = try Peer(folder.appendingPathComponent("stage"), ["screen", "\(scale)"])
            await pause(2)
            // Also ends mirroring, with which a new screen can start.
            screen.ask(["origin": [Int(main["frame"].rect.width), 90]])
            await until(seconds: 10) { product.ask()["screens"].array.count > before }
            let state = screen.ask(["size": [1280, 800]])
            id = state["id"].double
            await pause(1)
            guard product.ask()["screens"].array.count > before, state["problem"].string.isEmpty, state["error"].double == 0 else {
                skip("仮想ディスプレイ", "接続できない \(state.value ?? "")")
                await screen.end()
                return nil
            }
            return screen
        }
        func disconnect(_ screen: Peer) async {
            await screen.end()
            await until(seconds: 10) { product.ask()["screens"].array.count == before }
            await pause(2)
            check(product.ask()["screens"].array.count == before, "仮想ディスプレイを外した")
        }
        func virtual() -> JSON { product.ask()["screens"].array.map(JSON.init).first { $0["id"].double == id } ?? JSON(nil) }

        guard var screen = try await connect() else { return }
        let size = main["frame"].rect.size
        for (name, origin) in [("左", [-1280, 90]), ("下", [130, Int(size.height)]), ("右", [Int(size.width), 90])] {
            let state = screen.ask(["origin": origin])
            await pause(1.5)
            let sweep = product.ask("sweep")
            let place = "\(scale) 倍の画面を\(name)に置く \(virtual()["frame"].rect)"
            check(state["error"].double == 0 && virtual()["scale"].double == Double(scale), place, "\(state.value ?? "")")
            check(sweep["misses"].array.isEmpty && sweep["count"].double > 0, "\(name)：端と境界 \(Int(sweep["count"].double)) か所",
                  sweep["misses"].array.map { "\($0)" }.joined(separator: "\n"))
        }
        await pointer()
        await activate("Desk")

        // Open tools, a preview and the settings are on the screen that goes away.
        for (name, prepare) in [("開いた", nil), ("最小化した", "minimizeSettings"), ("閉じた", "closeSettings")] as [(String, String?)] {
            let area = virtual()["visible"].rect
            product.ask("layout", ["columns": 4, "size": "standard"])
            product.ask("show", ["x": area.minX, "y": area.midY])
            openTools()
            product.ask("quickLook")
            product.ask("settings")
            product.ask("placeSettings", ["x": area.minX + 300, "y": area.minY + 100])
            if let prepare { product.ask(prepare) }
            await pause(2)
            await activate("Desk")
            let shown = product.ask()
            if prepare == "minimizeSettings", !shown["settings"]["minimized"].bool {
                check(false, "画面の解除前に設定画面を最小化", describe(shown["settings"]))
                product.ask("closeSettings")
                product.ask("hide")
                await pause(0.5)
                continue
            }
            check(isShown(shown["shelf"], in: shown) && contains(area, shown["shelf"]["frame"].rect), "\(name)設定画面と一緒に、シェルフを仮想ディスプレイに出す", describe(shown["shelf"]))
            // Opening Quick Look gives the shelf the keyboard, even while Desk is frontmost (P2).
            let key = KeyWindow(shown)
            await focus("\(name)：画面の解除前", front: desk, key: key)
            screenshot("解除の前-\(name)")
            await disconnect(screen)
            let state = product.ask()
            check(isShown(state["shelf"], in: state), "\(name)：解除後のシェルフが残った画面に収まる", describe(state["shelf"]))
            check(state["shelf"]["selected"].double == shown["shelf"]["selected"].double && state["shelf"]["text"].string == shown["shelf"]["text"].string
                  && !state["shelf"]["text"].string.isEmpty, "\(name)：選択と確認中の本文が残る", "\(state["shelf"]["selected"].double)")
            check(isShown(state["preview"], in: state), "\(name)：クイックルックが残った画面に収まる", describe(state["preview"]))
            note("\(name)設定画面：解除の直後", describe(state["settings"]))
            await focus("\(name)：画面の解除後", front: desk, key: key)
            product.ask("settings")
            await until { !product.ask()["settings"]["minimized"].bool }
            await pause(0.8)
            settingsAreUsable("\(name)設定画面を、画面の解除後に出す")
            screenshot("解除の後-\(name)")
            product.ask("closeSettings")

            guard let again = try await connect() else { return }
            screen = again
            screen.ask(["origin": [Int(size.width), 90]])
            await pause(1.5)
            let reconnected = product.ask()
            check(isShown(reconnected["shelf"], in: reconnected) && reconnected["shelf"]["frame"].rect.size == state["shelf"]["frame"].rect.size,
                  "\(name)：再接続してもシェルフは勝手に広がらない", "\(state["shelf"]["frame"].rect) → \(describe(reconnected["shelf"]))")
            let returned = virtual()["visible"].rect
            product.ask("show", ["x": returned.minX, "y": returned.midY])
            await pause(0.5)
            let last = product.ask()
            check(contains(returned, last["shelf"]["frame"].rect) && last["shelf"]["columns"].double == 4 && last["shelf"]["size"].string == "standard",
                  "\(name)：再接続した画面に呼び出すと設定サイズに戻る", describe(last["shelf"]))
            product.ask("hide")
            await pause(0.5)
        }

        product.ask("layout", ["columns": 6, "size": "large"])
        let wide = virtual()["visible"].rect
        product.ask("show", ["x": wide.minX, "y": wide.midY])
        await pause(0.5)
        let columns = product.ask()["shelf"]["columns"].double
        let lower = screen.ask(["size": [800, 600]])
        if lower["problem"].string.isEmpty, lower["error"].double == 0 {
            await until { virtual()["frame"].rect.width == 800 }
            await pause(1.5)
            let small = product.ask()
            check(isShown(small["shelf"], in: small) && contains(virtual()["visible"].rect, small["shelf"]["frame"].rect)
                  && small["shelf"]["columns"].double < columns, "表示中に解像度を下げると枚数を減らして収まる", describe(small["shelf"]))
            screen.ask(["size": [1280, 800]])
            await until { virtual()["frame"].rect.width == 1280 }
            await pause(1.5)
            let restored = product.ask()
            check(isShown(restored["shelf"], in: restored) && restored["shelf"]["columns"].double == small["shelf"]["columns"].double,
                  "解像度を戻しても勝手に広がらない", describe(restored["shelf"]))
            let area = virtual()["visible"].rect
            product.ask("hide")
            product.ask("show", ["x": area.minX, "y": area.midY])
            await pause(0.5)
            check(product.ask()["shelf"]["columns"].double == columns, "次に呼び出すと元の枚数に戻る", describe(product.ask()["shelf"]))
        } else {
            skip("表示中の解像度の変更", "\(lower.value ?? "")")
        }
        product.ask("hide")
        product.ask("layout", ["columns": 4, "size": "standard"])
        await activate("Desk")
        let area = virtual()["visible"].rect
        product.ask("show", ["x": area.minX, "y": area.midY])
        await pause(0.5)
        let shown = product.ask()
        check(isShown(shown["shelf"], in: shown) && contains(area, shown["shelf"]["frame"].rect),
              "シェルフだけを仮想ディスプレイに出す", describe(shown["shelf"]))
        await focus("シェルフのみ：画面の解除前", front: desk)
        await disconnect(screen)
        let moved = product.ask()
        check(isShown(moved["shelf"], in: moved), "シェルフだけのときも残った画面に収まる", describe(moved["shelf"]))
        await focus("シェルフのみ：画面の解除後", front: desk)
        product.ask("hide")
        await activate("Desk")
    }

    static func shortcut(_ place: String) async {
        let state = product.ask()
        let registered = state["shortcutRegistered"].bool
        check(registered, "\(place)：⌃⌥⌘F19 を登録できる")
        guard registered else { return }
        guard canPost else { return skip(place, "キー入力を送る許可がない") }
        guard !state["shelf"]["visible"].bool else { return check(false, "\(place)：呼び出す前はシェルフが隠れている") }
        for visible in [true, false] {
            let step = "\(place)：ショートカットでシェルフを\(visible ? "開く" : "隠す")"
            let before = product.ask()["shortcutPresses"].double
            Input.shortcut()
            await until { product.ask()["shortcutPresses"].double > before }
            await pause(0.5)
            let after = product.ask()
            let presses = after["shortcutPresses"].double - before
            check(presses == 1, "\(step)操作が 1 回届く", "\(presses) 回")
            let shelf = after["shelf"]
            let changed = shelf["visible"].bool == visible && (!visible || isShown(shelf, in: after))
            check(changed, step, describe(shelf))
            await focus("\(step)操作の後", front: desk)
            if !changed { break }
        }
    }

    static func menuBar() async throws {
        await shortcut("項目を増やす前")
        await product.end()
        let crowd = try Peer(folder.appendingPathComponent("stage"), ["crowd", "10"])
        for count in [10, 20, 40] {
            crowd.ask(["count": count])
            await pause(2)
            product = try launchProduct()
            await pause(2)
            let item = product.ask()["menuItem"]
            note("ほかの項目が \(count) 個あるときの猫", describe(item))
            // The status item's window number need not be a WindowServer ID, even for a visible button.
            if !item["seen"].bool { break }
            if count == 40 {
                skip("猫が隠れた状態", "40 個追加しても macOS は表示中と報告。画像で要確認")
            } else {
                await product.end()
            }
        }
        screenshot("メニューバー")
        await activate("Desk")
        product.ask("fill")
        await shortcut("項目を増やした後")
        for step in ["もう一度開く", "最小化した後にもう一度開く"] {
            run("/usr/bin/open", [app.path])
            await until { product.ask()["settings"]["visible"].bool }
            await pause(1)
            settingsAreUsable("\(step)と設定画面が出る")
            // Opening an app is the user's own request to bring it to the front.
            await focus(step, front: product, key: .settings)
            if step == "もう一度開く" {
                guard await minimizeSettings("もう一度開く前") else { break }
                await activate("Desk")
            }
        }
        screenshot("もう一度開く")
        product.ask("closeSettings")
        await pause(0.8)
        note("もう一度開いて設定画面を閉じた後の前面のアプリ", product.ask()["front"].string)
        await arrival("もう一度開いて設定画面を閉じた後のキー")
        await crowd.end()

        // A second copy, as with an installed and a development version. The first one holds the storage lock.
        await activate("Desk")
        let copy = folder.appendingPathComponent("copy/Okineko.app")
        run("/usr/bin/open", [copy.path])
        await pause(5)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: productID)
        check(running.count == 1 && running[0].bundleURL?.resolvingSymlinksInPath() == app.resolvingSymlinksInPath(),
              "別の場所のコピーを後から開くと、先の Okineko だけが残る", "\(running.map { $0.bundleURL?.path ?? "" })")
        note("別の場所のコピーを開いた後の設定画面", describe(product.ask()["settings"]))
        await product.end()

        // Without the driver's environment this is a plain launch, as from the Finder.
        run("/usr/bin/open", [app.path, "--args", "-SUEnableAutomaticChecks", "NO"])
        await pause(4)
        let started = NSRunningApplication.runningApplications(withBundleIdentifier: productID).first
        check(started != nil && windows(of: started!.processIdentifier).isEmpty, "起動しただけではウインドウを出さない")
        run("/usr/bin/open", [app.path])
        await until { !windows(of: started?.processIdentifier ?? 0).isEmpty }
        check(!windows(of: started?.processIdentifier ?? 0).isEmpty, "通常の起動の後、もう一度開くと設定画面が出る",
              "\(windows(of: started?.processIdentifier ?? 0))")
        started?.terminate()
        await until { started?.isTerminated ?? true }
        product = try launchProduct()
    }

    // MARK: Observations

    /// The product's view of its window has to match what the window server has on screen, inside one visible frame.
    static func isShown(_ window: JSON, in state: JSON) -> Bool {
        guard window["visible"].bool, let bounds = server(window["number"].double) else { return false }
        let frame = window["frame"].rect
        let height = JSON(state["screens"].array[0])["frame"].rect.height
        let shown = CGRect(x: bounds.minX, y: height - bounds.maxY, width: bounds.width, height: bounds.height)
        return shown == frame && state["screens"].array.contains { contains(JSON($0)["visible"].rect, frame) }
    }

    static func settingsAreUsable(_ name: String) {
        let state = product.ask(), window = state["settings"]
        let areas = state["screens"].array.map { JSON($0)["visible"].rect }
        check(window["visible"].bool && !window["minimized"].bool && window["activeSpace"].bool && server(window["number"].double) != nil
              && areas.contains { $0.contains(window["frame"].rect.center) }, name, describe(window))
    }

    static func server(_ number: Double) -> CGRect? {
        list().first { $0[kCGWindowNumber as String] as? Double == number }.flatMap(bounds)
    }

    /// The windows a user would notice, without the menu bar item.
    static func windows(of pid: pid_t) -> [CGRect] {
        list().filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }.compactMap(bounds).filter { $0.height > 100 }
    }

    private static func list() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private static func bounds(_ window: [String: Any]) -> CGRect? {
        (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }

    static func visibleFrames() -> [CGRect] { product.ask()["screens"].array.map { JSON($0)["visible"].rect } }

    static func contains(_ area: CGRect, _ frame: CGRect) -> Bool { !frame.isEmpty && area.contains(frame) }

    static func describe(_ window: JSON) -> String {
        guard let value = window.value as? [String: Any] else { return "なし" }
        return text(value.filter { $0.key != "text" && $0.key != "exists" })
    }

    static func text(_ value: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    enum KeyWindow {
        case otherApp, shelf, settings

        init(_ state: JSON) {
            self = state["settings"]["key"].bool ? .settings : state["shelf"]["key"].bool ? .shelf : .otherApp
        }
    }

    /// The front app and the app receiving keystrokes can be different.
    static func focus(_ step: String, front: Peer, key: KeyWindow = .otherApp) async {
        let state = product.ask()
        check(state["front"].string == front.id, "\(step)：前面のアプリは \(front.name)", state["front"].string)
        check(state["settings"]["key"].bool == (key == .settings) && state["shelf"]["key"].bool == (key == .shelf), "\(step)：キーウインドウ",
              "設定=\(state["settings"]["key"].bool) シェルフ=\(state["shelf"]["key"].bool)")
        guard canPost else {
            if !steps.contains(where: { $0["name"] as? String == "キーの届き先" }) { skip("キーの届き先", "キー入力を送る許可がない") }
            return
        }
        let target = key == .otherApp ? front : product!
        await arrival("\(step)：次のキーは \(target.name) に届く", alongside: front === product ? desk : front, expected: target)
    }

    static func arrival(_ name: String, alongside other: Peer? = nil, expected: Peer? = nil) async {
        guard canPost else { return skip(name, "キー入力を送る許可がない") }
        let peer = other ?? desk!
        let before = (peer.ask()["keys"].double, product.ask()["keys"].double)
        Input.key(kVK_F18)
        await pause(0.4)
        let received = (peer.ask()["keys"].double - before.0, product.ask()["keys"].double - before.1)
        let detail = "\(peer.name)=\(received.0) Okineko=\(received.1)"
        guard let expected else { return note(name, detail) }
        check(received == (expected === product ? (0, 1) : (1, 0)), name, detail)
    }

    // MARK: Actions

    static func activate(_ name: String) async {
        run("/usr/bin/open", [folder.appendingPathComponent("\(name).app").path])
        let id = "\(productID).\(name)"
        await until { product.ask()["front"].string == id }
        if product.ask()["front"].string != id { check(false, "\(name) を前面に出す", product.ask()["front"].string) }
        await pause(0.5)
    }

    @discardableResult
    static func run(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    static func until(seconds: Double = 5, _ ready: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !ready(), ContinuousClock.now < deadline { await pause(0.1) }
    }
}

@MainActor
enum Input {
    private static let source = CGEventSource(stateID: .hidSystemState)

    static func key(_ code: Int) {
        for down in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)?.post(tap: .cghidEventTap)
        }
    }

    /// A global shortcut includes the modifier transitions, not just the flags of the F19 event.
    static func shortcut() {
        let control: CGEventFlags = .maskControl
        let option = control.union(.maskAlternate)
        let command = option.union(.maskCommand)
        let chord: [(Int, Bool, CGEventFlags)] = [
            (kVK_Control, true, control), (kVK_Option, true, option), (kVK_Command, true, command),
            (kVK_F19, true, command), (kVK_F19, false, command),
            (kVK_Command, false, option), (kVK_Option, false, control), (kVK_Control, false, []),
        ]
        let events = chord.compactMap { code, down, flags -> CGEvent? in
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
            event?.flags.formUnion(flags)
            return event
        }
        guard events.count == chord.count else { return Driver.check(false, "ショートカットの入力を作る") }
        for event in events { event.post(tap: .cghidEventTap) }
    }
}

/// A process that answers Commands. It ends when its input closes.
@MainActor
final class Peer {
    let name: String
    let id: String
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var received = Data()

    init(_ binary: URL, _ arguments: [String] = [], environment: [String: String] = [:]) throws {
        name = binary.lastPathComponent
        id = name == "Okineko" ? Driver.productID : "\(Driver.productID).\(name)"
        process.executableURL = binary
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        if ask(seconds: 20).value == nil { throw CocoaError(.executableLoad) }
    }

    @discardableResult
    func ask(_ name: String, _ values: [String: Any] = [:]) -> JSON { ask(values.merging(["do": name]) { $1 }) }

    @discardableResult
    func ask(_ command: [String: Any] = [:], seconds: Double = 10) -> JSON {
        let line = try! JSONSerialization.data(withJSONObject: command) + Data("\n".utf8)
        guard process.isRunning, (try? input.fileHandleForWriting.write(contentsOf: line)) != nil else {
            Driver.check(false, "\(name) が応答する", "終了している")
            return JSON(nil)
        }
        let deadline = Date(timeIntervalSinceNow: seconds)
        while true {
            if let end = received.firstIndex(of: 10) {
                let reply = received[..<end]
                received = Data(received[received.index(after: end)...])
                return JSON(try? JSONSerialization.jsonObject(with: reply))
            }
            var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, Int32(max(0, deadline.timeIntervalSinceNow) * 1000)) > 0,
                  case let data = output.fileHandleForReading.availableData, !data.isEmpty else {
                Driver.check(false, "\(name) が応答する", "\(command)")
                return JSON(nil)
            }
            received += data
        }
    }

    func end() async {
        try? input.fileHandleForWriting.close()
        await Driver.until { !process.isRunning }
        if process.isRunning { process.terminate() }
    }
}

struct JSON {
    let value: Any?
    init(_ value: Any?) { self.value = value }

    subscript(key: String) -> JSON { JSON((value as? [String: Any])?[key]) }
    var string: String { value as? String ?? "" }
    var bool: Bool { value as? Bool ?? false }
    var double: Double { value as? Double ?? 0 }
    var array: [Any] { value as? [Any] ?? [] }
    var rect: CGRect {
        guard let numbers = value as? [Double], numbers.count == 4 else { return .null }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
