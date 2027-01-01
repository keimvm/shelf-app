import AppKit
import Carbon.HIToolbox

/// Calls the shelf during real drags between other apps and while it opens and closes. Then looks at what stayed on
/// screen, what was delivered, and where the next key went. The events enter at the HID tap, like those of a mouse.
@main @MainActor
enum Driver {
    static let arguments = CommandLine.arguments
    static let record = URL(fileURLWithPath: arguments[1] == "release" ? arguments[2] : arguments[4], isDirectory: true)
    static let product = App(URL(fileURLWithPath: arguments[1]), name: "product")
    static let source = App(URL(fileURLWithPath: arguments[2]), name: "source")
    static let receiver = App(URL(fileURLWithPath: arguments[3]), name: "receiver")
    /// Without input, only the calls to the shelf are tried.
    static let usesInput = !arguments.contains("--without-input")
    /// Shakes the pointer, instead of telling the test build to take the next movement for a shake.
    static let shakes = arguments.contains("--real-shake")
    static let sorts = arguments.contains("--cats")
    static let rests = arguments.contains("--box")
    static let transfers = arguments.contains("--transfer")
    static var results: [[String: Any]] = []
    static var failures = 0
    static var trial = ""
    static var signals: [any DispatchSourceSignal] = []

    /// Beside the windows of the other apps. The shelf shows up on the right.
    static let shakePoint = CGPoint(x: 390, y: 330)

    static func main() async throws {
        setlinebuf(stdout)
        if arguments[1] == "release" {
            guard arguments.count == 3 else { exit(2) }
            return Input.releaseButton()
        }
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { stop() } }
            source.resume()
            signals.append(source)
        }
        guard !usesInput || CGPreflightPostEventAccess() else {
            print("FAIL このプロセスには、ポインタとキーを操作する許可がありません。付け方は docs/development.md にあります")
            exit(1)
        }
        let start = ContinuousClock.now
        let pointer = CGEvent(source: nil)!.location
        if usesInput {
            try receiver.launch(captureErrors: true)
            try source.launch(captureErrors: true)
            let ready = await until("ドラッグ元と受け取り先の表示", seconds: 20) {
                source.place("blank") != nil && receiver.place("drop") != nil && receiver.place("nowhere") != nil
            }
            guard ready else { try await failedToStart() }
        }
        try product.launch(["-newShelfHotKey", "{}", "-SUEnableAutomaticChecks", "NO", "-shakeSensitivity", "standard",
                            "-shakeEnabled", "YES", "-cardSize", "tiny", "-hidesWhenEmpty", "YES"], captureErrors: true)
        guard await until("検証用の Okineko の起動", seconds: 20, { product.last("ready") != nil }) else {
            try await failedToStart()
        }
        if usesInput, let blank = source.place("blank") {
            await click(blank)
            // Anything else would go to the app that the user has open.
            guard source.events("click").count == 1, await isSourceInFront() else {
                print("最初のクリックがドラッグ元に届きません")
                stop()
            }
        }
        await command("at \(Int(shakePoint.x)) \(Int(shakePoint.y))")
        if sorts {
            for series in Series.allCases { await sortIntoCats(series) }
        } else if rests {
            for series in Series.allCases { await carryToBox(series) }
        } else if transfers {
            await transferBetweenCats()
        } else {
            await checkShelf()
        }
        if usesInput { Input.mouse(.mouseMoved, at: pointer) }
        let seconds = Int((ContinuousClock.now - start) / .seconds(1))
        await quit()
        try save(["seconds": seconds])
        print(failures == 0 ? "PASS \(seconds) 秒" : "FAIL \(failures) 件")
        exit(failures == 0 ? 0 : 1)
    }

    static func checkShelf() async {
        for reduced in [false, true] {
            let mode = reduced ? "視差効果を減らす" : "通常"
            await command("reduceMotion \(reduced ? "on" : "off")")
            await calls(mode, reduced: reduced)
            if usesInput {
                if !reduced { await pocket(mode) }
                await drags(mode, reduced: reduced)
                await keyboard(mode)
            }
        }
    }

    static func save(_ more: [String: Any]) throws {
        let ready = product.last("ready") ?? [:]
        let result: [String: Any] = [
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString, "screen": "\(NSScreen.screens[0].frame.size)",
            "hz": ready["hz"] ?? 0, "reducedBySystem": ready["reducedBySystem"] ?? false,
            "shake": !usesInput || rests || transfers ? "none" : sorts ? "on/off" : shakes ? "real" : "signal", "failures": failures, "trials": results,
        ].merging(more) { $1 }
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: record.appendingPathComponent("result.json"))
    }

    static func isSourceInFront() async -> Bool {
        for _ in 0..<20 {
            if await command("report")["front"] as? String == source.id { return true }
            await pause(0.05)
        }
        return false
    }

    /// Ends early, without leaving the button down or the apps running.
    static func stop() -> Never {
        if usesInput { Input.releaseButton() }
        for app in [product, source, receiver] { app.running?.terminate() }
        failures += 1
        try? save(["stopped": true])
        print("中断しました")
        exit(130)
    }

    static func failedToStart() async throws -> Never {
        await quit()
        try save(["stopped": true])
        exit(1)
    }

    static func quit() async {
        for app in [product, source, receiver] {
            app.running?.terminate()
            await until("\(app.id) の終了") { app.running == nil }
        }
    }

    // MARK: Results

    static func expect(_ condition: Bool, _ message: String) {
        if !condition { failures += 1 }
        print("  \(condition ? "ok  " : "FAIL") \(message)")
        results.append(["trial": trial, "check": message, "ok": condition])
    }

    static func measure(_ name: String, _ value: Double?, _ unit: String = "ms") {
        print("       \(name) \(value.map { String(format: "%.0f", $0) } ?? "—") \(unit)")
        results.append(["trial": trial, "measure": name, "value": value.map { ($0 * 10).rounded() / 10 } ?? NSNull(), "unit": unit])
    }

    static func begin(_ name: String) async {
        trial = name
        print(name)
        await command("reset")
        await pause(0.1)
        if usesInput {
            guard await isSourceInFront() else {
                print("ドラッグ元が前面から外れました")
                stop()
            }
        }
        await command("at \(Int(shakePoint.x)) \(Int(shakePoint.y))")
    }

    @discardableResult
    static func command(_ text: String) async -> [String: Any] {
        let count = product.events.count
        DistributedNotificationCenter.default().postNotificationName(
            .init(product.id + ".command"), object: text, userInfo: nil, deliverImmediately: true)
        await until("コマンド \(text) の応答") { product.last("state", from: count) != nil }
        return product.last("state", from: count) ?? [:]
    }

    // MARK: Calls in quick succession

    static func calls(_ mode: String, reduced: Bool) async {
        for (name, offsets) in [
            ("開いてから隠す", [0, 600]), ("開き始めに隠す", [0, 20]), ("開く途中で隠す", [0, 60]), ("開き終わりに隠す", [0, 110]),
            ("閉じ始めに呼び戻す", [0, 600, 620]), ("閉じる途中で呼び戻す", [0, 600, 645]), ("閉じ終わりに呼び戻す", [0, 600, 670]),
            ("60 ms おきに 9 回", Array(stride(from: 0, to: 540, by: 60))), ("20 ms おきに 20 回", Array(stride(from: 0, to: 400, by: 20))),
        ] {
            await begin("\(mode)：\(name)")
            let count = product.events.count
            await command("toggle " + offsets.map(String.init).joined(separator: " "))
            await until("呼び出しの完了") { product.events("toggled", from: count).count == offsets.count }
            await pause(0.6)
            checkFrames(Array(product.events[count...]), visible: !offsets.count.isMultiple(of: 2), reduced: reduced)
            if offsets == [0, 600] {
                measure("表示にかかった時間", duration(from: 0, to: 1, count))
                measure("隠れるまでの時間", duration(from: 1, to: 0, count))
            }
        }
    }

    /// From the toggle at `index` to the last frame before it is at rest.
    static func duration(from index: Int, to visible: Double, _ count: Int) -> Double? {
        let toggles = product.events("toggled", from: count)
        guard toggles.indices.contains(index), let start = toggles[index]["time"] as? Double else { return nil }
        let end = index + 1 < toggles.count ? toggles[index + 1]["time"] as? Double ?? .infinity : .infinity
        return product.events("frame", from: count).last {
            let time = $0["time"] as! Double
            return time >= start - 0.005 && time < end - 0.005 && $0["visible"] as? Double == visible
        }.map { ($0["time"] as! Double - start) * 1000 }
    }

    /// Every state that Core Animation committed is in `events`, after the call that led to it.
    /// The shelf may only grow after it was called and only shrink after it was hidden.
    static func checkFrames(_ events: [[String: Any]], visible: Bool, reduced: Bool) {
        var last: [String: Any]?
        var opens = false, jump = 0.0, gaps = 0, shift = 0.0, states = 0
        var place: (x: Double, y: Double)?
        for event in events {
            if event["event"] as? String == "toggled" { opens = event["visible"] as! Bool }
            guard event["event"] as? String == "frame" else { continue }
            func value(_ key: String, _ event: [String: Any]?) -> Double { event?[key] as? Double ?? 0 }
            states += 1
            let wasVisible = value("visible", last) == 1, isVisible = value("visible", event) == 1
            if isVisible {
                if place == nil { place = (value("x", event), value("y", event)) }
                shift = max(shift, abs(value("x", event) - place!.x), max(value("y", event) - place!.y, place!.y - value("y", event) - 24))
            }
            if wasVisible {
                for key in ["scaleX", "opacity"] where isVisible {
                    let change = value(key, event) - value(key, last)
                    jump = max(jump, opens ? -change : change)
                }
                if !isVisible, opens { gaps += 1 }
            }
            last = event
        }
        measure("動きに逆らう変化の最大", jump * 100, "%")
        expect(jump < 0.03, "途中で全表示に跳んだり縮んだりしない")
        expect(gaps == 0, "呼び戻したシェルフが途中で消えない")
        expect(shift < 1, "位置がずれない")
        if reduced { expect(states <= events.count { $0["event"] as? String == "toggled" } + 1, "動きを見せない（\(states) コマ）") }
        expect(rests(last, visible: visible), visible ? "最後は元の大きさで、操作を受け取る" : "最後は消えている")
    }

    static func rests(_ frame: [String: Any]?, visible: Bool) -> Bool {
        guard let frame, frame["visible"] as? Double == (visible ? 1 : 0), frame["ignoresMouse"] as? Double == 0,
              frame["children"] as? Double == 0 else { return false }
        return !visible || frame["scaleX"] as? Double == 1 && frame["scaleY"] as? Double == 1 && frame["opacity"] as? Double == 1
    }

    // MARK: Drags

    enum End { case receiver, nowhere, escape, escapeOverShelf, shelf }

    static func drags(_ mode: String, reduced: Bool) async {
        if let blank = source.place("blank") { await click(blank) }
        await drag("\(mode)：別のアプリに落とす", to: .receiver, stays: false)
        await drag("\(mode)：受け取り先で静止してから落とす", to: .receiver, hold: true, stays: false)
        await drag("\(mode)：シェルフの上を通って別のアプリに落とす", over: true, to: .receiver, stays: false)
        await drag("\(mode)：受け取らない場所で離す", to: .nowhere, stays: false)
        await drag("\(mode)：シェルフの外で Esc を押す", to: .escape, stays: false)
        await drag("\(mode)：シェルフの上で Esc を押す", to: .escapeOverShelf, stays: false)
        await drag("\(mode)：手で呼んだ猫の上で Esc でドラッグだけをやめる", before: ["toggle 0"], shaking: false, to: .escapeOverShelf, stays: true)
        await drag("\(mode)：ファイルをシェルフに落とす", to: .shelf, stays: true)
        await drag("\(mode)：テキストをシェルフに落とす", "text", to: .shelf, stays: true)
        await drag("\(mode)：渡すのに 1.5 秒かかる内容をシェルフに落とす", "lazy", to: .shelf, stays: true)
        await drag("\(mode)：表示した直後に落とす", to: .shelf, at: 0.03, stays: true)
        if !reduced { await drag("\(mode)：開く途中で落とす", to: .shelf, at: 0.12, stays: true) }
        await drag("\(mode)：手で開き、シェイクせずに別のアプリに落とす", before: ["toggle 0"], shaking: false, to: .receiver, stays: true)
        await drag("\(mode)：手で開いたシェルフをシェイクで移す", before: ["at 420 560", "toggle 0"], to: .receiver, stays: true)
        await drag("\(mode)：項目がある", before: ["add"], to: .receiver, stays: true)
        await drag("\(mode)：ドラッグ中に隠して開き直す", during: ["toggle 0 400"], to: .receiver, stays: true)
        await drag("\(mode)：空のまま表示する設定", before: ["keepEmpty"], to: .receiver, stays: true)

        await drag("\(mode)：受信待ち", "promise", to: .shelf, stays: true)
        await command("toggle 0")
        await pause(0.5)
        await drag(nil, to: .receiver, stays: true)
        var state = await command("report")
        for _ in 0..<20 where state["pending"] as? Int != 0 {
            await pause(0.5)
            state = await command("report")
        }
        expect((state["items"] as? [String])?.contains(encoded("promise")) == true, "受信したファイルが届く")
    }

    static func encoded(_ sample: String) -> String { Data("Okineko \(sample)\n".utf8).base64EncodedString() }

    /// Without a `name`, goes on from the last trial.
    static func drag(_ name: String?, _ sample: String = "file", before: [String] = [], shaking: Bool = true, over: Bool = false,
                     during: [String] = [], to end: End, at delay: Double = 0.6, hold: Bool = false, stays: Bool) async {
        if let name { await begin(name) }
        for step in before { await command(step) }
        if !before.isEmpty {
            await command("at \(Int(shakePoint.x)) \(Int(shakePoint.y))")
            await pause(0.5)
        }
        let items = (product.last("state")?["items"] as? [String])?.count ?? 0
        let (sourceCount, receiverCount, count) = (source.events.count, receiver.events.count, product.events.count)
        guard let tile = source.place(sample), let drop = receiver.place("drop"), let nowhere = receiver.place("nowhere") else {
            return expect(false, "ドラッグ元（\(sample)）と受け取り先の座標がそろう")
        }

        await Input.move(to: tile)
        await command("trace")
        Input.mouse(.leftMouseDown, at: tile)
        // Let the monitor take its initial pasteboard count before the source starts a drag.
        guard await until("ボタンを押した通知", { product.last("press", from: count) != nil }) else {
            return Input.releaseButton()
        }
        let approach = CGPoint(x: shakePoint.x - (shakes ? 60 : 2), y: shakePoint.y)
        Input.drag(from: tile, to: shaking ? approach : shakePoint)
        expect(!source.events("began", from: sourceCount).isEmpty, "ドラッグが始まる")
        if shaking {
            guard await until("別アプリからのドラッグの認識", { product.last("external", from: count) != nil }) else {
                return Input.releaseButton()
            }
            func detected() -> Bool { product.last("shake", from: count) != nil }
            if shakes {
                for swing in 0..<6 {
                    let end = swing.isMultiple(of: 2) ? shakePoint : approach
                    Input.drag(from: Input.position, to: end, steps: 8, over: 0.064, until: detected)
                    if detected() { break }
                }
            } else {
                await command("shake")
                // A single 1 pt movement can be lost. Finish the approach in a straight line, with just one signal.
                let end = CGPoint(x: shakePoint.x + 2, y: shakePoint.y)
                Input.drag(from: approach, to: end, steps: 4, over: 0.032, until: detected)
            }
            guard await until("シェイクの成立", detected) else { return Input.releaseButton() }
        }
        for step in during {
            await command(step)
            await pause(1)
        }

        // A shelf that was already visible may still have its old position when the shake is reported.
        let firstFrame = shaking ? count : 0
        guard await until("シェルフの表示", { product.last("frame", from: firstFrame)?["visible"] as? Double == 1 }),
              let shelf = product.last("frame", from: firstFrame), shelf["visible"] as? Double == 1,
              let shaken = (product.last("shake", from: count) ?? shelf)["time"] as? Double else {
            return Input.releaseButton()
        }
        if shaking {
            let (x, y) = (shelf["x"] as! Double - 32, shelf["y"] as! Double + (shelf["height"] as! Double) / 2)
            // The last movement can go a little beyond the point at which the shake is complete.
            expect(abs(x - shakePoint.x) < (shakes ? 70 : 3) && abs(y - shakePoint.y) < 3, "ポインタの横に表示する")
        }
        let target = CGPoint(x: (shelf["x"] as! Double) + 70, y: (shelf["y"] as! Double) + 100)
        if delay < 0.6 {
            Input.wait(until: shaken + delay - 0.016)
        } else {
            await pause(max(0, delay - (CACurrentMediaTime() - shaken) - 0.02))
        }
        var at = Input.position
        if end == .shelf || end == .escapeOverShelf || over {
            Input.drag(from: at, to: target, steps: delay < 0.6 ? 2 : 12, over: delay < 0.6 ? 0.016 : 0.2)
            at = target
            if delay >= 0.6 { await pause(0.3) }
        }
        switch end {
        case .receiver, .nowhere:
            let destination = end == .receiver ? drop : nowhere
            Input.drag(from: at, to: destination)
            at = destination
            await pause(hold ? 1.2 : 0.3)
            if hold {
                let hover = await command("report")
                expect(hover["front"] as? String == source.id && hover["key"] as? Bool == false,
                       "受け取り先で静止中もドラッグ元が前面にあり、シェルフはキーウインドウにならない")
            }
        case .escape, .escapeOverShelf:
            Input.key(kVK_Escape)
            await pause(0.4)
        case .shelf: break
        }
        let released = CACurrentMediaTime()
        Input.mouse(.leftMouseUp, at: at)
        func hasEnded() -> Bool { !source.events("ended", from: sourceCount).isEmpty }
        while !hasEnded(), CACurrentMediaTime() - released < 4 { await pause(0.005) }
        if !hasEnded() {
            // Tells a drop that waits for the next event from one that is lost.
            expect(false, "離した後にポインタが止まったままでも、4 秒以内にドラッグが終わる")
            await sampleStacks()
            let nudged = CACurrentMediaTime()
            Input.mouse(.mouseMoved, at: CGPoint(x: at.x + 1, y: at.y))
            if await until("ドラッグの終了", seconds: 12, hasEnded) {
                measure("ポインタを 1 pt 動かしてからドラッグの終了まで", (CACurrentMediaTime() - nudged) * 1000)
            }
        }
        await pause(1.2)
        let ended = source.events("ended", from: sourceCount).first?["time"] as? Double
        measure("離してからドラッグの終了まで", ended.map { ($0 - released) * 1000 })

        let state = await command("report")
        let events = product.events[count...]
        expect(state["visible"] as? Bool == stays, stays ? "シェルフが残る" : "シェルフが隠れる")
        expect(rests(product.last("frame"), visible: stays), "動きの途中の状態が残らない")
        let contents = state["items"] as? [String] ?? []
        if end == .shelf, sample != "promise" {
            expect(contents.count == items + 1 && contents.last == encoded(sample), "落とした内容が一致する")
        } else {
            expect(contents.count == items, "項目が増えない")
        }
        let received = receiver.events("received", from: receiverCount).compactMap { $0["contents"] as? String }
        expect(received == (end == .receiver ? [encoded(sample)] : []), end == .receiver ? "受け取り先の内容が一致する" : "受け取り先には届かない")
        let requests = source.events("requested", from: sourceCount).compactMap { $0["time"] as? Double }
        expect(requests.allSatisfy { $0 >= released - 0.005 }, "落とす前に内容を求めない")
        let callbacks = events.compactMap { event -> String? in
            switch event["event"] as? String {
            case "drag": "\(event["callback"]!)(\(event["inside"]!))"
            case "release": "release"
            default: nil
            }
        }
        print("       順序 " + callbacks.joined(separator: " → "))
        results.append(["trial": trial, "order": callbacks])
        if shaking, let shown = events.first(where: { $0["event"] as? String == "frame" && $0["visible"] as? Double == 1 && $0["time"] as! Double >= shaken - 0.005 }) {
            measure("シェイクから表示の開始まで", (shown["time"] as! Double - shaken) * 1000)
        }
        if end == .shelf {
            if let entered = events.first(where: { $0["callback"] as? String == "entered" }) {
                measure("シェイクからドロップ先になるまで", (entered["time"] as! Double - shaken) * 1000)
            }
            if delay < 0.6 { measure("シェイクから離すまでの目標", delay * 1000) }
            measure("シェイクから離すまで", (released - shaken) * 1000)
        }
        if !stays, let gone = events.last(where: { $0["event"] as? String == "frame" && $0["visible"] as? Double == 0 }) {
            measure("離してから消えるまで", (gone["time"] as! Double - released) * 1000)
        }
        await checkFocus(state, "")
    }

    /// Shows whether the product or the source is busy while a drop does not arrive.
    static func sampleStacks() async {
        let number = results.count
        let samples = [("product", product), ("source", source)].compactMap { name, app -> Process? in
            guard let id = app.running?.processIdentifier else { return nil }
            let sample = Process()
            sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            sample.arguments = ["\(id)", "1", "-file", record.appendingPathComponent("\(name)-\(number).sample.txt").path]
            sample.standardOutput = FileHandle.nullDevice
            sample.standardError = FileHandle.nullDevice
            return (try? sample.run()).map { sample }
        }
        for sample in samples {
            while sample.isRunning { await pause(0.05) }
            if sample.terminationStatus != 0 { print("       スタックを記録できませんでした") }
        }
    }

    // MARK: Focus

    static func checkFocus(_ state: [String: Any], _ step: String) async {
        expect(state["front"] as? String == source.id && state["key"] as? Bool == false, "\(step)ドラッグ元が前面のまま、シェルフはキーウインドウにならない")
        expect(await type() == (1, 0), "\(step)次のキーはドラッグ元に届く")
    }

    /// Presses a letter without naming an application and counts where it arrives.
    static func type() async -> (source: Int, shelf: Int) {
        let (before, own) = (source.events("key").count, product.events("key").count)
        Input.key(kVK_ANSI_A)
        await pause(0.4)
        return (source.events("key").count - before, product.events("key").count - own)
    }

    /// Hides the shelf by its command while it has the keyboard after a click on a card.
    static func keyboard(_ mode: String) async {
        await begin("\(mode)：シェルフがキー入力を受けている間に隠す")
        guard let blank = source.place("blank") else { return }
        await click(blank)
        await command("add")
        await command("toggle 0")
        await pause(0.6)
        guard let place = await command("open")["card"] as? [Double], place.count == 2 else {
            return expect(false, "開いたシェルフがない")
        }
        let card = CGPoint(x: place[0], y: place[1])
        await click(card)
        expect(await type() == (0, 1), "カードのクリック後はシェルフがキー入力を受ける")
        await command("toggle 0")
        let during = await type()
        measure("隠し始めてすぐのキーがドラッグ元に届いた数", Double(during.source), "回")
        measure("隠し始めてすぐのキーがシェルフに届いた数", Double(during.shelf), "回")
        await checkFocus(await command("report"), "隠した後、")
        // Called back while it closes, the shelf does not take the keyboard again.
        await command("toggle 0")
        await pause(0.6)
        await command("open")
        await click(card)
        await command("toggle 0 60")
        await pause(0.8)
        await checkFocus(await command("report"), "呼び戻した後、")
    }

    /// The lower left corner of the cat. Its window gets lower when the shelf opens.
    static func corner() -> CGPoint? {
        guard let frame = product.last("frame"), let x = frame["x"] as? Double, let y = frame["y"] as? Double,
              let height = frame["height"] as? Double else { return nil }
        return CGPoint(x: x, y: y + height)
    }

    /// The windows of the product from front to back.
    static func widths() -> [Double] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == product.running?.processIdentifier
            && ($0[kCGWindowLayer as String] as? Int).map { $0 < 25 } == true
        }.compactMap { ($0[kCGWindowBounds as String] as? [String: Double])?["Width"] }
    }

    /// Moves, opens and folds the cat by its face, clicks beside its head, and hands over what its papers stand for.
    static func pocket(_ mode: String) async {
        await begin("\(mode)：猫の顔と紙")
        guard let blank = source.place("blank"), let drop = receiver.place("drop") else { return }
        await click(blank)
        await command("add")
        await command("toggle 0")
        await pause(0.6)
        func face(_ corner: CGPoint) -> CGPoint { CGPoint(x: corner.x + 74, y: corner.y - 68) }
        func dragFace(_ step: String) async {
            guard let start = corner() else { return expect(false, "猫がない") }
            let from = face(start), to = CGPoint(x: from.x + 120, y: from.y + 40)
            await Input.move(to: from)
            Input.mouse(.leftMouseDown, at: from)
            Input.drag(from: from, to: to)
            await pause(0.2)
            Input.mouse(.leftMouseUp, at: to)
            await pause(0.4)
            await command("report")
            guard let end = corner() else { return expect(false, "猫がない") }
            measure("\(step)動いた距離（横）", end.x - start.x, "pt")
            measure("\(step)動いた距離（縦）", end.y - start.y, "pt")
            expect(abs(end.x - start.x - 120) <= 4 && abs(end.y - start.y - 40) <= 4, "\(step)顔のドラッグで猫が動く")
        }
        func card() async -> [Double] { await command("report")["card"] as? [Double] ?? [] }

        await dragFace("たたんだ")
        expect(await card().isEmpty, "顔のドラッグでは開かない")
        guard let place = corner() else { return }
        await click(face(place))
        let opened = await card()
        expect(opened.count == 2, "顔のクリックで開く")
        expect(widths().first == 148, "開いたシェルフの手前に猫がある \(widths())")
        await checkFocus(await command("report"), "開いた後、")
        await dragFace("開いた")
        let moved = await card()
        expect(opened.count == 2 && moved.count == 2 && abs(moved[0] - opened[0] - 120) <= 4 && abs(moved[1] - opened[1] - 40) <= 4,
               "開いたシェルフも一緒に動く")
        if moved.count == 2 {
            await click(CGPoint(x: moved[0], y: moved[1]))
            expect(await type() == (0, 1), "カードのクリック後はシェルフがキー入力を受ける")
            expect(widths().first == 148, "キー入力を受けても猫が手前にある \(widths())")
        }
        if let place = corner() { await click(face(place)) }
        expect(await card().isEmpty, "もう一度のクリックでたたむ")
        await checkFocus(await command("report"), "たたんだ後、")

        // The upper left corner of the window is clear, and the window of the source is behind it.
        await command("toggle 0")
        await pause(0.5)
        await command("at \(Int(blank.x) - 35) \(Int(blank.y) + 83)")
        await command("toggle 0")
        await pause(0.6)
        let clicks = source.events("click").count
        await click(blank)
        expect(source.events("click").count == clicks + 1, "頭の外側の透明な部分のクリックが後ろのアプリに届く")
        expect(await card().isEmpty, "そのクリックでは開かない")
        await command("toggle 0")
        await pause(0.5)

        await command("at \(Int(shakePoint.x)) \(Int(shakePoint.y))")
        await command("toggle 0")
        await pause(0.6)
        guard let last = corner() else { return expect(false, "猫がない") }
        let paper = CGPoint(x: last.x + 74, y: last.y - 145)
        let received = receiver.events("received").count
        let kept = Data("Kept".utf8).base64EncodedString()
        func delivered() -> [String] {
            receiver.events("received").dropFirst(received).compactMap { $0["contents"] as? String }
        }
        func dragPaper(cancel: Bool) async {
            await Input.move(to: paper)
            Input.mouse(.leftMouseDown, at: paper)
            Input.drag(from: paper, to: drop)
            await pause(0.3)
            if cancel {
                Input.key(kVK_Escape)
                await pause(0.4)
            }
            Input.mouse(.leftMouseUp, at: drop)
            await pause(1.2)
        }
        func hideAndShow(_ step: String) async -> Bool {
            guard await isSourceInFront() else { stop() }
            Input.key(kVK_Escape)
            await pause(0.4)
            let hidden = await command("report")["visible"] as? Bool == false
            expect(hidden, "\(step)後の Esc で猫が隠れる")
            guard hidden else { return false }
            await command("toggle 0")
            await pause(0.6)
            return true
        }
        await dragPaper(cancel: true)
        let cancelled = await command("report")
        expect(cancelled["visible"] as? Bool == true && cancelled["items"] as? [String] == [kept]
               && receiver.events("received").count == received, "紙を渡す途中の Esc はドラッグだけを取り消す")
        guard await hideAndShow("取り消した") else { return }
        await command("keepItems on")
        await dragPaper(cancel: false)
        let pinned = await command("report")
        expect(pinned["visible"] as? Bool == true && pinned["items"] as? [String] == [kept] && delivered() == [kept],
               "「渡しても残す」がオンなら受け取り先と猫の両方に内容が残る")
        guard await hideAndShow("渡した") else { return }
        await command("keepItems off")
        await dragPaper(cancel: false)
        let state = await command("report")
        expect(delivered() == [kept, kept], "紙のドラッグで受け取り先に届いた内容が一致する")
        expect((state["items"] as? [String])?.isEmpty == true && state["visible"] as? Bool == false, "渡した項目が外れ、空になった猫が隠れる")
        await checkFocus(state, "渡した後、")
    }

    static func click(_ point: CGPoint) async {
        await Input.move(to: point)
        Input.mouse(.leftMouseDown, at: point)
        await pause(0.05)
        Input.mouse(.leftMouseUp, at: point)
        await pause(0.4)
    }
}

extension Driver {
    /// As in the defaults of the product (`CatDesign`).
    enum Series: String, CaseIterable {
        case classic, wool, crayon, matte

        var title: String {
            switch self {
            case .classic: "きりり"
            case .wool: "もこもこ"
            case .crayon: "らくがき"
            case .matte: "さらり"
            }
        }
    }

    enum Destination: Equatable {
        case crowded(Int), outerCheek, cheek, ear, tag, paper, crossing, escape
        case tip(open: Bool), holdTip(cancel: Bool), escapePaper, hold(cancel: Bool)
    }

    static func sortIntoCats(_ series: Series) async {
        await command("design \(series.rawValue)")
        for monitor in ["on", "off"] {
            for dx in [17, 24] {
                await dropOnCat(.crowded(dx), monitor: monitor, filled: false, series: series)
                await dropOnCat(.crowded(dx), monitor: monitor, filled: true, series: series)
            }
            for open in [false, true] {
                await dropOnCat(.tip(open: open), monitor: monitor, filled: true, series: series)
            }
            await dropOnCat(.tip(open: false), monitor: monitor, filled: false, series: series)
            await dropOnCat(.escapePaper, monitor: monitor, filled: true, series: series)
            for cancel in [false, true] {
                await dropOnCat(.holdTip(cancel: cancel), monitor: monitor, filled: true, series: series)
                await dropOnCat(.hold(cancel: cancel), monitor: monitor, filled: true, series: series)
            }
            for destination in [Destination.outerCheek, .cheek, .ear, .tag, .paper, .crossing, .escape] {
                await dropOnCat(destination, monitor: monitor, filled: destination == .paper, series: series)
            }
        }
        await command("reset")
    }

    static func dropOnCat(_ destination: Destination, monitor: String, filled: Bool, series: Series) async {
        await begin("仕分け \(series.title) \(destination) シェイク \(monitor) \(filled ? "紙あり" : "空")")
        let narrow = switch destination { case .crowded, .outerCheek, .tag: true; default: false }
        let hold = switch destination { case .hold, .holdTip: true; default: false }
        let fast = switch destination { case .tip, .holdTip: true; default: false }
        let cancel = switch destination {
        case .escape, .escapePaper, .hold(true), .holdTip(true): true
        default: false
        }
        let sample = if case .hold = destination { "text" } else { "file" }
        var state = await command("row \(monitor) \(narrow ? "narrow" : "wide") \(filled ? "filled" : "empty")")
        if fast || hold { state = await command("add") }
        if destination == .tip(open: true) { state = await command("open") }
        guard let x = state["x"] as? [Double], x.count == 4, let bottom = state["bottom"] as? Double,
              let tag = state["tagBottom"] as? Double, var expected = state["contents"] as? [[String]],
              expected.count == 4, let tile = source.place(sample) else { stop() }
        if narrow { expect(x[2] - x[1] == 56, "隣の猫まで 56 pt") }
        let (to, target): (CGPoint, Int?) = switch destination {
        case .crowded(let dx): (CGPoint(x: x[1] + Double(dx), y: bottom - 60), 1)
        case .outerCheek: (CGPoint(x: x[3] + 34, y: bottom - 60), 3)
        case .cheek: (CGPoint(x: x[0] + 52, y: bottom - 70), 0)
        case .ear: (CGPoint(x: x[0] + (series == .classic ? 58 : 40), y: bottom - 110), 0)
        case .tag: (CGPoint(x: x[1] + 18, y: tag - 3), nil)
        case .tip(let open): (CGPoint(x: x[3], y: bottom - (open ? 118 : 142)), filled ? 3 : nil)
        case .holdTip: (CGPoint(x: x[3], y: bottom - 142), 3)
        case .escapePaper, .paper: (CGPoint(x: x[1], y: bottom - 142), 1)
        case .hold, .escape: (CGPoint(x: x[1], y: bottom - 60), 1)
        case .crossing: (CGPoint(x: x[2], y: bottom - 60), 2)
        }
        let first: CGPoint = switch destination {
        case .tip, .hold, .holdTip: CGPoint(x: x[0], y: bottom - 78)
        case .crossing, .paper, .escapePaper: CGPoint(x: x[1], y: bottom - 60)
        default: CGPoint(x: to.x, y: to.y - 170)
        }
        let sourceCount = source.events.count
        await Input.move(to: tile)
        await command("trace")
        Input.mouse(.leftMouseDown, at: tile)
        await pause(0.1)
        // Slow down near the intended cat. With uniform steps the very last event can be the only one
        // on the ear, and AppKit can report entry only on mouse-up or the next movement.
        Input.drag(from: tile, to: first, easeOut: fast || hold || destination == .crossing || destination == .paper || destination == .escapePaper)
        guard await until("\(sample) のドラッグ", { source.last("began", from: sourceCount) != nil }) else { return Input.releaseButton() }
        await pause(0.15)
        let slow = destination == .crossing
        if slow {
            let start = await command("report")
            expect(start["targets"] as? [Bool] == [false, true, false, false]
                && ((start["scales"] as? [Double])?.first ?? 1) < 1, "手元の隣の猫から移り始める")
        }
        let count = product.events.count
        let recipient = cancel ? nil : target
        if fast {
            // A report or a late wake-up must not extend the deadline for drawing the outline.
            let last = Input.drag(from: first, to: to, steps: series == .classic ? 10 : 6, over: 0.16)
            Input.wait(until: last + 0.13)
            let frame = product.events("frame", from: count).last { ($0["time"] as? Double ?? .infinity) <= last + 0.13 }
            expect(x.indices.allSatisfy { frame?["target\($0)"] as? Int == ($0 == target ? 1 : 0) },
                   "離す前の描画で受け取れる猫だけに輪郭が付く")
            if hold { Input.wait(until: last + 1.2) }
            else { measure("最後の移動から離すまで", (CACurrentMediaTime() - last) * 1000) }
        } else {
            Input.drag(from: first, to: to, steps: slow ? 96 : 24, over: slow ? 1.6 : 0.35, easeOut: !slow)
            await pause(hold ? 1.2 : 0.12)
        }
        let hover = fast && !hold ? [:] : await command("report")
        if !fast || hold {
            expect(hover["targets"] as? [Bool] == x.indices.map { $0 == target }, "受け取れる猫だけに輪郭が付く")
        }
        if hold {
            expect(hover["front"] as? String == source.id && product.last("active", from: count) == nil,
                   "静止中もドラッグ元が前面にある")
            expect(hover["key"] as? Bool == false, "静止中にシェルフはキーウインドウを持たない")
        }
        if destination == .cheek || destination == .ear {
            let callbacks = product.events("drag", from: count).compactMap { $0["callback"] as? String }
            expect(callbacks == ["entered"], "手元に入った後は出入りを繰り返さない")
        }
        if slow {
            let scales = product.events("frame", from: count).compactMap { $0["handScale"] as? Double }
            expect(!scales.contains(1) && ((hover["scales"] as? [Double])?.first ?? 1) < 1, "猫の間で手元が大きく戻らない")
        }
        var release = to
        if cancel {
            guard let front = hover["front"] as? String, front == source.id || front == product.id else { stop() }
            Input.key(kVK_Escape)
            await pause(0.3)
            let cancelled = await command("report")
            expect(cancelled["targets"] as? [Bool] == [false, false, false, false], "Esc でボタンを離す前に輪郭が消える")
            if destination == .escapePaper {
                release = CGPoint(x: x[2], y: to.y)
                Input.drag(from: to, to: release, steps: 24, over: 0.35)
                await pause(0.25)
                let moved = await command("report")
                expect(moved["targets"] as? [Bool] == [false, false, false, false], "Esc 後に別の紙へ移っても輪郭が戻らない")
            }
        }
        Input.mouse(.leftMouseUp, at: release)
        guard await until("追加の入力なしでドラッグが終了", seconds: 4, { source.last("ended", from: sourceCount) != nil }) else { stop() }
        await pause(0.4)
        let after = await command("report")
        let ends = source.events("ended", from: sourceCount)
        if cancel {
            expect(source.events("began", from: sourceCount).count == 1 && ends.count == 1,
                   "Esc 後に押し直すまでドラッグは 1 回だけ")
        }
        let operation = ends.last?["operation"] as? Int
        expect(operation == (recipient == nil ? 0 : Int(NSDragOperation.copy.rawValue)), "ドラッグ元にも結果が届く")
        if let recipient { expected[recipient].append(encoded(sample)) }
        expect(after["contents"] as? [[String]] == expected, "全員の件数とファイルの内容が一致する")
        expect(after["scales"] as? [Double] == [1, 1, 1, 1] && after["targets"] as? [Bool] == [false, false, false, false],
               "輪郭が消えて猫の大きさが戻る")
        if hold {
            guard let front = after["front"] as? String, front == source.id || front == product.id else { stop() }
            await checkFocus(after, "終了後、")
            expect(after["accessory"] as? Bool == true, "通常のメニューバーアプリの状態に戻る")
        }
    }
}

extension Driver {
    private enum Transfer: String, CaseIterable {
        case move = "カードを移す"
        case copy = "ドラッグの途中から Option を押して両方に置く"
        case stationary = "猫の上で止めてから Option を押して両方に置く"
        case held = "最初から Option を押し、ドロップ直後に離す"
        case released = "猫の上で Option を離して移す"
        case pdf = "作った PDF を置く"
    }

    /// Use AppKit's real drag loop, including changes to Option after the drag has started.
    static func transferBetweenCats() async {
        for transfer in Transfer.allCases {
            let pdf = transfer == .pdf
            let option = transfer == .copy || transfer == .stationary || transfer == .held
            await begin(transfer.rawValue)
            let row = await command("row off wide empty")
            let text: String
            if transfer == .copy {
                // Start with a real file URL received from another app. The other trials use a temporary text.
                guard let tile = source.place("file"), let x = row["x"] as? [Double], let hand = x.first,
                      let bottom = row["bottom"] as? Double else { stop() }
                let target = CGPoint(x: hand, y: bottom - 60)
                let before = source.events.count
                await Input.move(to: tile)
                Input.mouse(.leftMouseDown, at: tile)
                await pause(0.1)
                Input.drag(from: tile, to: target, easeOut: true)
                await pause(0.2)
                Input.mouse(.leftMouseUp, at: target)
                guard await until("手元に原本を置く", { source.last("ended", from: before) != nil }) else { stop() }
                text = encoded("file")
            } else {
                await command("add")
                text = Data("Kept".utf8).base64EncodedString()
            }
            await command("open")
            if pdf || option { await command("pdf") }
            await pause(0.3)
            let state = await command("report")
            guard let start = state[pdf ? "result" : "card"] as? [Double], start.count == 2,
                  let x = state["x"] as? [Double], x.count == 4,
                  let bottom = state["bottom"] as? Double else { stop() }
            let data = state["data"] as? String ?? ""
            if pdf || option { expect(!data.isEmpty, "PDF ができた") }
            // A button can cover the middle of a tiny text card on hover.
            let from = CGPoint(x: start[0] - (pdf ? 0 : 24), y: start[1])
            let to = CGPoint(x: x[1], y: bottom - 60)
            await Input.move(to: from)
            if transfer == .held || transfer == .released { Input.option(true) }
            Input.mouse(.leftMouseDown, at: from)
            await pause(0.1)
            let midway = CGPoint(x: from.x, y: (from.y + to.y) / 2)
            Input.drag(from: from, to: midway)
            if transfer == .copy { Input.option(true) }
            Input.drag(from: midway, to: to, easeOut: true)
            await pause(0.2)
            if transfer == .stationary {
                expect(product.last("frame")?["move1"] as? Int == 1, "押す前は移動と表示")
                Input.option(true)
                await pause(0.2)
            } else if transfer == .released {
                expect(product.last("frame")?["copy1"] as? Int == 1, "離す前は両方に置くと表示")
                Input.option(false)
                await pause(0.2)
            }
            let frame = product.last("frame")
            expect((0..<4).filter { frame?["target\($0)"] as? Int == 1 } == [1], "置く先だけが反応する")
            let label = pdf ? "pdf1" : option ? "copy1" : "move1"
            expect(frame?[label] as? Int == 1, "離す前に猫が操作名を表示")
            Input.mouse(.leftMouseUp, at: to)
            if transfer == .copy || transfer == .stationary { await pause(0.2) }
            if option { Input.option(false) }
            await pause(0.4)
            let after = await command("report")
            let expected = [pdf || option ? [text] : [], [pdf ? data : text], [], []]
            expect(after["contents"] as? [[String]] == expected, "すべての猫で保存先の中身が一致")
            if transfer == .copy { expect(after["sameOriginal"] as? Bool == true, "2 枚のカードが同じ原本を参照する") }
            if pdf || option { expect(after["data"] as? String == data, "作成結果をそのまま使える") }
            await checkFocus(after, "操作後も")
        }
        for onHead in [true, false] { await returnPapers(onHead: onHead) }
        await command("reset")
    }

    private static func returnPapers(onHead: Bool) async {
        await begin(onHead ? "小さい猫の紙を開いた猫の頭へ" : "小さい猫の紙を開いたシェルフへ")
        await command("row off wide filled")
        let state = await command("open")
        guard let x = state["x"] as? [Double], x.count == 4, let bottom = state["bottom"] as? Double,
              var expected = state["contents"] as? [[String]], expected.count == 4,
              expected[0].isEmpty, expected[1].count == 1 else { stop() }
        let from = CGPoint(x: x[1], y: bottom - 98)
        let to = onHead ? CGPoint(x: x[0], y: bottom - 60) : CGPoint(x: x[1], y: bottom - 220)
        await Input.move(to: from)
        Input.mouse(.leftMouseDown, at: from)
        await pause(0.1)
        Input.drag(from: from, to: to, easeOut: true)
        await pause(0.2)
        let frame = product.last("frame")
        expect(frame?[onHead ? "target0" : "shelf0"] as? Int == 1, "狙った場所が反応する")
        expect(frame?["move0"] as? Int == 1, "大きい猫に移動と表示")
        Input.option(true)
        await pause(0.2)
        expect(product.last("frame")?["copy0"] as? Int == 1, "大きい猫に両方に置くと表示")
        Input.mouse(.leftMouseUp, at: to)
        Input.option(false)
        await pause(0.4)
        let after = await command("report")
        expected[0] = expected[1]
        expect(after["contents"] as? [[String]] == expected, "手元と元の猫の両方に同じ内容が残る")
        await checkFocus(after, "操作後も")
    }

    /// Carries the cat next to the hand to places in the frame of the box and above it. The offsets start at the middle
    /// of the floor. Only the first is on the closed box. The last is on the outline above it.
    static func carryToBox(_ series: Series) async {
        await command("design \(series.rawValue)")
        for (dx, up) in [(0, 15), (30, 15), (-41, 5), (36, 45), (0, 49), (0, 82)] {
            await begin("箱へ運ぶ \(series.title) 横 \(dx) pt 高さ \(up) pt")
            await command("row off wide empty")
            let state = await command("open")
            guard let x = state["x"] as? [Double], x.count == 4, let bottom = state["bottom"] as? Double,
                  let names = state["names"] as? [String], let box = state["box"] as? [Double], box.count == 4 else { stop() }
            expect((state["resting"] as? [String])?.isEmpty == true, "箱が空")
            let cat = CGPoint(x: x[1], y: bottom - 60)
            let to = CGPoint(x: box[0] + box[2] / 2 + Double(dx), y: box[1] + box[3] - 14 - Double(up))
            let isInside = CGRect(x: box[0], y: box[1], width: box[2], height: box[3]).contains(to)
            await Input.move(to: cat)
            Input.mouse(.leftMouseDown, at: cat)
            await pause(0.1)
            // From above, so that the pointer does not cross the picture on its way.
            let first = CGPoint(x: to.x, y: to.y - 60)
            Input.drag(from: cat, to: first)
            await pause(0.15)
            Input.drag(from: first, to: to, steps: 24, over: 0.35, easeOut: true)
            await pause(0.15)
            Input.mouse(.leftMouseUp, at: to)
            await pause(0.8)
            let after = await command("report")
            expect(after["resting"] as? [String] == (isInside ? [names[1]] : []),
                   isInside ? "箱の枠の中で離すと、運んだ猫だけが休む" : "枠の上で離すと、猫は列に戻る")
            expect(after["front"] as? String == source.id, "ドラッグ元が前面にある")
        }
        await command("reset")
    }
}

@MainActor
enum Input {
    private static let origin = CGEventSource(stateID: .hidSystemState)
    // The shell can finish an interrupted press even if the driver crashed. Each run has its own folder.
    private static let press = Driver.record.appendingPathComponent("left-button-down")
    private static let held = Driver.record.appendingPathComponent("held")
    private static var optionDown = false
    private(set) static var position = CGPoint.zero

    static func mouse(_ type: CGEventType, at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: origin, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
            fatalError("マウスイベントを作成できません")
        }
        if type == .leftMouseDown {
            guard !CGEventSource.buttonState(.combinedSessionState, button: .left) else {
                print("FAIL 左ボタンがすでに押されています")
                exit(1)
            }
            markPressed(true)
        }
        position = point
        if optionDown { event.flags.insert(.maskAlternate) }
        event.post(tap: .cghidEventTap)
        if type == .leftMouseUp { markPressed(false) }
    }

    private static func markPressed(_ down: Bool) {
        do {
            if down {
                try Data().write(to: press, options: .withoutOverwriting)
            } else {
                try FileManager.default.removeItem(at: press)
            }
        } catch {
            print("FAIL 左ボタンの状態を記録できません。\(error.localizedDescription)")
            exit(1)
        }
    }

    static func move(to point: CGPoint) async {
        mouse(.mouseMoved, at: point)
        await Driver.pause(0.15)
    }

    /// Only the driver waits. A separate Task.sleep per point can stretch a swing beyond the detector's time window.
    static func wait(until deadline: Double) {
        let remaining = deadline - CACurrentMediaTime()
        if remaining > 0 { usleep(useconds_t(remaining * 1_000_000)) }
    }

    @discardableResult
    static func drag(from start: CGPoint, to end: CGPoint, steps: Int = 16, over seconds: Double = 0.24, easeOut: Bool = false,
                     until done: () -> Bool = { false }) -> Double {
        let began = CACurrentMediaTime()
        var sent: [Double] = []
        for step in 1...steps {
            let elapsed = CGFloat(step) / CGFloat(steps)
            let part = easeOut ? 1 - (1 - elapsed) * (1 - elapsed) : elapsed
            sent.append(CACurrentMediaTime())
            mouse(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
            wait(until: began + seconds * elapsed)
            if done() { break }
        }
        Driver.results.append(["trial": Driver.trial, "from": [start.x, start.y], "to": [end.x, end.y],
                               "steps": steps, "seconds": seconds, "easeOut": easeOut, "sent": sent])
        return sent.last ?? began
    }

    static func key(_ code: Int) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: origin, virtualKey: CGKeyCode(code), keyDown: down)
            event?.flags = []
            event?.post(tap: .cghidEventTap)
        }
    }

    static func option(_ down: Bool) {
        if down {
            guard !CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate),
                  (try? Data().write(to: held, options: .withoutOverwriting)) != nil else {
                print("FAIL Option キーを押せません")
                Driver.stop()
            }
        }
        let event = CGEvent(keyboardEventSource: origin, virtualKey: CGKeyCode(kVK_Option), keyDown: down)
        event?.flags = down ? .maskAlternate : []
        event?.post(tap: .cghidEventTap)
        optionDown = down
        if !down { try? FileManager.default.removeItem(at: held) }
    }

    static func releaseButton() {
        if FileManager.default.fileExists(atPath: held.path) { option(false) }
        guard FileManager.default.fileExists(atPath: press.path) else { return }
        guard CGEventSource.buttonState(.combinedSessionState, button: .left) else {
            return markPressed(false)
        }
        // Esc first, so that nothing is dropped where the pointer happens to be.
        key(kVK_Escape)
        usleep(200_000)
        mouse(.leftMouseUp, at: CGEvent(source: nil)!.location)
    }
}

extension App {
    func place(_ name: String) -> CGPoint? {
        guard let place = events("place").last(where: { $0["name"] as? String == name }) else { return nil }
        return CGPoint(x: place["x"] as! Double, y: place["y"] as! Double)
    }
}
