import AppKit
import Carbon.HIToolbox

/// Presses real keys while the shelf is shown, clicked and worked on, and looks where they arrive. Made for the Mac someone
/// works on: every event is held back unless a test app gets it, and the first touch of the user ends the run.
@main @MainActor
enum Driver {
    static let arguments = CommandLine.arguments
    static let record = URL(fileURLWithPath: arguments[2], isDirectory: true)
    static let product = App(URL(fileURLWithPath: arguments[3]), name: "product")
    static let field = App(URL(fileURLWithPath: arguments[4]), name: "field")
    static let original = record.appendingPathComponent("original-\(suffix)/原本.txt")
    static let suffix = record.pathExtension
    static let contents = Data("Okineko の検証用の原本\n".utf8)
    static let texts = ["検証用の引用", "二つ目の引用"]

    static var results: [[String: Any]] = []
    static var failures = 0
    static var untried = 0
    static var trial = ""
    static var began: ContinuousClock.Instant?
    static var isStopping = false
    static var signals: [any DispatchSourceSignal] = []

    static func main() async {
        setlinebuf(stdout)
        // Whoever reads the output can end first, which must not keep the clipboard from being put back.
        signal(SIGPIPE, SIG_IGN)
        // Connects to the window server, which `Focus.keys` asks.
        _ = NSApplication.shared
        switch arguments[1] {
        case "release": Input.letGo()
        case "check": await check()
        case "run": await run()
        default: exit(2)
        }
    }

    /// Everything that can be tried without the pointer, the keys, the clipboard or the front.
    static func check() async {
        let ready = Preflight.report()
        do { try prepareOriginal() } catch { return expect(false, "検証用のファイルを作れない") }
        let own = await launchProduct()
        if own {
            let state = await product.command("state")
            expect(state["names"] as? [String] == [original.lastPathComponent], "原本が検証用の Okineko に渡る")
            expect(state["visible"] as? Bool == false && state["key"] as? Bool == false, "シェルフは出ず、キー入力も受けない")
        }
        await quit()
        guard own, failures == 0 else { exit(1) }
        print(ready ? "始められます。" : "NG を直すまで run は始まりません。")
        exit(ready ? 0 : 2)
    }

    static func run() async {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { stop("中断しました") } }
            source.resume()
            signals.append(source)
        }
        guard Preflight.report() else { return refuse("始める条件がそろっていないため、何も送っていません。") }
        do { try prepareOriginal() } catch { return refuse("検証用のファイルを作れません。") }
        print("10 秒後に始めます。約 2 分、最長 5 分です。終わるまでキーボード、マウス、トラックパッドに触れないでください。")
        print("途中で止めるときは、マウスを動かすか、どれかキーを押してください。")
        await pause(10)
        // Whoever is still working gets no surprise.
        let patience = ContinuousClock.now + .seconds(30)
        while Input.secondsSinceTouch < 3 {
            guard ContinuousClock.now < patience else { return refuse("操作が続いているため、始めませんでした。") }
            await pause(0.2)
        }
        guard Preflight.obstacles().isEmpty else { return refuse("待つ間に条件が変わったため、何も送っていません。") }
        guard Clipboard.save() else { return refuse("クリップボードを退避できないため、何も送っていません。") }
        InputSource.save()
        guard Touch.watch() else { return refuse("利用者の操作を見張れないため、何も送っていません。") }
        began = .now
        let deadline = DispatchSource.makeTimerSource(queue: .main)
        deadline.schedule(deadline: .now() + 300)
        deadline.setEventHandler { MainActor.assumeIsolated { stop("5 分を超えたので止めました") } }
        deadline.resume()

        guard await launchProduct() else { stop("検証用の Okineko を起動できません") }
        do { try field.launch() } catch { stop("検証用の入力欄を起動できません") }
        guard await until("検証用の入力欄が前面に出る", seconds: 20, { field.last("ready") != nil && isFieldInFront })
        else { stop("検証用の入力欄が前面に出ません") }
        // The first event is only a movement. Without its mark, the user's own could not be told apart.
        await Input.move(to: field.center)
        guard await until("送った操作を見分けられる", { Touch.own > 0 }) else { stop("送った操作を見分けられません") }
        await field.command("source " + InputSource.latin)

        await showing()
        await escape()
        await clicking()
        await keys()
        await repeating()
        await failing()
        await composing()
        await tools()
        // These involve more than the text field and the shelf, so they are more likely to be stopped.
        await settings()
        await menu()
        await finder()

        deadline.cancel()
        trial = "全体"
        note("送ったキーと、見張りに見えたキー", "\(Input.sent)、\(Touch.keys)")
        await field.command("source " + InputSource.saved)
        await quit()
        Input.restorePointer()
        cleanUp()
        save()
        print((failures == 0 ? "PASS" : "FAIL \(failures) 件") + (untried == 0 ? "" : "、未確認 \(untried) 件"))
        exit(failures > 0 ? 1 : untried > 0 ? 4 : 0)
    }

    // MARK: Start and end

    static func refuse(_ reason: String) {
        print(reason)
        exit(2)
    }

    static func prepareOriginal() throws {
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: original)
    }

    static func launchProduct() async -> Bool {
        func hotKey(_ code: Int) -> String {
            // As XML, the numbers arrive as numbers.
            "<dict><key>keyCode</key><integer>\(code)</integer><key>modifiers</key><integer>\(NSEvent.ModifierFlags([.control, .option, .command]).rawValue)</integer></dict>"
        }
        do {
            try product.launch(["-newShelfHotKey", hotKey(kVK_F18), "-keyboardHotKey", hotKey(kVK_F17), "-SUEnableAutomaticChecks", "NO",
                                "-shakeEnabled", "NO", "-cardSize", "tiny", "-hidesWhenEmpty", "YES"], inBackground: true)
        } catch { return false }
        guard await until("検証用の Okineko の起動", seconds: 20, { product.last("ready") != nil }) else { return false }
        expect(product.last("ready")?["hotKeys"] as? [Bool] == [true, true], "2 つのショートカット（⌃⌥⌘F18、⌃⌥⌘F17）を登録できる")
        await addOriginal()
        return true
    }

    /// Opening the file gives the sandboxed copy access to it, like a drop.
    static func addOriginal() async {
        let count = product.events.count
        run("/usr/bin/open", ["-g", "-a", product.url.path, original.path])
        await until("原本の受け取り") { product.last("state", from: count) != nil }
    }

    static func run(_ tool: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try? process.run()
        process.waitUntilExit()
    }

    static func stop(_ reason: String) -> Never {
        // A signal can arrive while this is under way.
        if isStopping { while true { sleep(1) } }
        isStopping = true
        print("止めました：\(reason)")
        failures += 1
        results.append(["trial": trial, "stopped": reason])
        Input.letGo()
        // First the apps, so that none of them copies anything after the clipboard is back.
        for app in [product, field] { app.running?.forceTerminate() }
        usleep(300_000)
        cleanUp()
        save()
        exit(3)
    }

    /// Puts back what belongs to the user.
    static func cleanUp() {
        print("クリップボード：\(Clipboard.restore())")
        print("入力ソース：\(InputSource.restore() ? "元に戻しました" : "元に戻せませんでした。メニューバーから選び直してください")")
    }

    static func quit() async {
        for app in [product, field] {
            app.running?.terminate()
            await until("\(app.id) の終了") { app.running == nil }
        }
    }

    static func save() {
        let seconds = began.map { Int((ContinuousClock.now - $0) / .seconds(1)) } ?? 0
        print("占有した時間：\(seconds) 秒")
        let result: [String: Any] = [
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString, "seconds": seconds, "failures": failures, "untried": untried,
            "sent": Input.sent, "seen": Touch.keys, "trials": results,
        ]
        try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: record.appendingPathComponent("result.json"))
    }

    // MARK: Results

    static func expect(_ condition: Bool, _ message: String) {
        if !condition { failures += 1 }
        print("  \(condition ? "ok  " : "FAIL") \(message)")
        results.append(["trial": trial, "check": message, "ok": condition])
    }

    /// An observation that nothing depends on.
    static func note(_ name: String, _ value: Any) {
        print("       \(name)：\(value)")
        results.append(["trial": trial, "note": name, "value": value])
    }

    static func unverified(_ message: String) {
        untried += 1
        print("  未確認 \(message)")
        results.append(["trial": trial, "unverified": message])
    }

    /// Starts with a hidden shelf that has the original and two quotations, and an empty text field in front.
    static func begin(_ name: String) async {
        trial = name
        print(name)
        await Input.move(to: outside)
        await product.command("reset")
        let wasInFront = isFieldInFront
        await addOriginal()
        // Opening the test document can bring its app forward even with open -g. Only undo a switch during setup.
        if wasInFront, Focus.front == product.pid {
            await Input.click(field.center)
            guard await until("原本を開いた後に入力欄を前面に戻す", { isFieldInFront }) else { stop("入力先を戻せません") }
            await Input.move(to: outside)
        }
        for text in texts { await product.command("text " + text) }
        await field.command("clear")
    }

    /// Beside the text field. The shelf shows up on the right.
    static let outside = CGPoint(x: 520, y: 300)

    // MARK: Steps

    enum Place: String { case field = "入力欄", shelf = "シェルフ", both = "両方", nowhere = "どこにも届かない" }

    /// Presses a letter right after `action` and tells where it arrived: in the text, or as a key in the shelf.
    static func type(after action: () async -> Void = {}) async -> Place {
        let text = await field.command("state")["text"] as? String ?? ""
        let (fieldKeys, shelfKeys) = (field.events("key").count, product.events("key").count)
        await action()
        await Input.press(kVK_ANSI_X)
        let deadline = ContinuousClock.now + .seconds(1)
        while field.events("key").count == fieldKeys, product.events("key").count == shelfKeys, ContinuousClock.now < deadline { await pause(0.01) }
        await pause(0.1)
        let inField = await field.command("state")["text"] as? String == text + "x"
        let inShelf = product.events("key").dropFirst(shelfKeys).contains { $0["code"] as? Int == kVK_ANSI_X }
        return switch (inField, inShelf) {
        case (true, false): .field
        case (false, true): .shelf
        case (true, true): .both
        case (false, false): .nowhere
        }
    }

    static func expectType(_ place: Place, _ step: String, after action: () async -> Void = {}) async {
        let arrived = await type(after: action)
        expect(arrived == place && Focus.front == field.pid, "\(step)：次の文字は\(place.rawValue)" + (arrived == place ? "" : "のはずが\(arrived.rawValue)"))
    }

    /// The other app's own shortcuts. The shelf has ⌘A as well.
    static func expectShortcuts(_ step: String) async {
        let count = field.events("shortcut").count
        await Input.press(kVK_ANSI_J, [.command])
        await until("⌘J") { field.events("shortcut").count > count }
        await Input.press(kVK_ANSI_A, [.command])
        await pause(0.1)
        let state = await field.command("state")
        let length = (state["text"] as? String ?? "").utf16.count
        expect(length > 0 && state["selected"] as? Int == length, "\(step)：⌘J と ⌘A が元のアプリに届く")
        await Input.press(kVK_RightArrow)
    }

    static var isFieldInFront: Bool { field.pid != nil && Focus.front == field.pid && Focus.keys == field.pid }

    static func toggleShelf() async { await Input.press(kVK_F18, [.control, .option, .command]) }
    static func toggleKeyboard() async { await Input.press(kVK_F17, [.control, .option, .command]) }

    @discardableResult
    static func expectShelf(_ what: String, _ condition: ([String: Any]) -> Bool) async -> [String: Any] {
        var state = await product.command("state")
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(state), ContinuousClock.now < deadline {
            await pause(0.05)
            state = await product.command("state")
        }
        expect(condition(state), what)
        return state
    }

    static func isKey(_ state: [String: Any]) -> Bool { state["key"] as? Bool == true }
    static func isShown(_ state: [String: Any]) -> Bool { state["visible"] as? Bool == true }
    static func isFolded(_ state: [String: Any]) -> Bool { isShown(state) && state["open"] as? Bool == false && !isKey(state) }
    static func selected(_ state: [String: Any]) -> [Int] { state["selected"] as? [Int] ?? [] }

    /// Shows the shelf with its shortcut, opens it and waits until it is at rest.
    static func show() async {
        await toggleShelf()
        await expectShelf("シェルフが出る", isShown)
        await product.command("open")
        await pause(0.4)
    }

    static func click(card index: Int, _ modifiers: [Input.Modifier] = []) async {
        guard let cards = await product.command("state")["cards"] as? [[Double]], cards.indices.contains(index) else {
            return expect(false, "カード \(index + 1) が見つからない")
        }
        // Below the controls in the corners of the card.
        await Input.click(CGPoint(x: cards[index][0], y: cards[index][1] + 12), modifiers)
    }

    static func click(button name: String) async {
        let buttons = await product.command("state")["buttons"] as? [String: [Double]] ?? [:]
        guard let point = buttons.first(where: { $0.key.hasSuffix(name) })?.value else { return expect(false, "「\(name)」が見つからない") }
        await Input.click(CGPoint(x: point[0], y: point[1]))
    }

    /// Goes to a button with Tab alone, unless it is where the keys already are.
    static func focus(_ name: String) async -> Bool {
        for _ in 0..<15 {
            if (await product.command("state")["focused"] as? String ?? "").hasPrefix(name) { return true }
            await Input.press(kVK_Tab)
        }
        expect(false, "Tab で「\(name)」に移れない")
        return false
    }

    // MARK: Trials

    static func showing() async {
        await begin("表示のショートカット")
        await expectType(.field, "始める前")
        await show()
        await expectType(.field, "表示した後")
        await expectShortcuts("表示した後")
        await expectType(.field, "隠し始めてすぐ") { await toggleShelf() }
        await pause(0.5)
        await expectType(.field, "隠した後")
    }

    static func escape() async {
        await begin("入力欄にキー入力を残したまま Esc を押す")
        await toggleShelf()
        await expectShelf("猫だけが出る", isFolded)
        await Input.press(kVK_Escape, [.shift])
        await expectShelf("⇧Esc では隠れない", isFolded)
        let count = field.events.count
        await Input.press(kVK_Escape, repeating: true)
        await expectShelf("Esc の長押しで猫が隠れる") { !isShown($0) }
        await toggleShelf()
        let cat = await expectShelf("もう一度猫を呼ぶ", isFolded)
        guard let face = cat["face"] as? [Double], face.count == 2 else { return expect(false, "猫の顔が見つからない") }
        let point = CGPoint(x: face[0], y: face[1])
        let start = product.events.count
        await Input.click(point, [.control])
        guard await until("猫のメニューが開く", { product.last("menu", from: start) != nil }) else { return }
        await Input.press(kVK_Escape)
        guard await until("猫のメニューが閉じる", { product.last("menuClosed", from: start) != nil }) else { return }
        await expectShelf("Esc はメニューだけを閉じる", isFolded)
        await Input.click(point)
        await expectShelf("顔をクリックしても入力先を変えずに開く") { $0["open"] as? Bool == true && !isKey($0) }
        await Input.press(kVK_Escape, repeating: true)
        await expectShelf("Esc を長押ししても猫だけの状態で止まる", isFolded)
        await toggleKeyboard()
        await expectShelf("シェルフを開いてキー入力を受ける", isKey)
        await Input.press(kVK_Escape, repeating: true)
        await expectShelf("キー入力を返すときも Esc の長押しで猫が残る", isFolded)
        await Input.press(kVK_Escape)
        await expectShelf("次の Esc で猫も隠れる") { !isShown($0) }
        func escapesInField() -> Int { field.events("key", from: count).filter { $0["code"] as? Int == kVK_Escape }.count }
        expect(isFieldInFront && escapesInField() == 0, "長押しも含めて猫に使った Esc は入力欄に届かない")
        await Input.press(kVK_Escape)
        await until("隠した後の Esc は入力欄に届く") { escapesInField() == 1 }
    }

    static func clicking() async {
        await begin("ポインタの操作")
        await show()
        await click(card: 0)
        // Also shows that the letter is found in the shelf when it does go there.
        await expectType(.shelf, "カードをクリックした後")
        await expectType(.field, "クリックの後に Esc でたたみ始めてすぐ") { await Input.press(kVK_Escape) }
        await expectShelf("猫だけになり、選択が残る") { isFolded($0) && selected($0) == [0] }
        await Input.press(kVK_Escape)
        await expectShelf("もう一度 Esc で猫が隠れ、選択が残る") { !isShown($0) && selected($0) == [0] }
        await Input.move(to: outside)
        await pause(0.5)
        await show()
        await click(card: 1, [.command])
        await expectType(.field, "⌘クリックの後")
        await click(card: 2, [.command])
        await expectShelf("⌘クリックで 3 件目が加わる") { selected($0) == [0, 1, 2] }
        await click(button: "選択解除")
        await expectType(.field, "操作欄のボタンの後")
        await Input.press(kVK_Escape)
        await expectShelf("操作欄のボタンの後も Esc でたためる", isFolded)
        await product.command("open")
        await pause(0.4)
        await click(card: 0)
        await Input.click(field.center)
        await expectType(.field, "カードをクリックし、入力欄をクリックした後")
    }

    static func keys() async {
        await begin("キーだけの操作")
        await toggleKeyboard()
        await expectShelf("隠れたシェルフを出してキー入力を受ける") { isShown($0) && isKey($0) && $0["mark"] as? Int == 0 }
        await Input.press(kVK_RightArrow)
        await expectShelf("→ で印だけが移る") { $0["mark"] as? Int == 1 && selected($0).isEmpty }
        await Input.press(kVK_Return)
        await Input.press(kVK_LeftArrow)
        await Input.press(kVK_Return)
        await expectShelf("Return で印の順に選ぶ") { selected($0) == [1, 0] }
        await Input.press(kVK_Return)
        await expectShelf("もう一度 Return で外す") { selected($0) == [1] }
        await Input.press(kVK_ANSI_A, [.command])
        await expectShelf("⌘A で全件を選ぶ") { selected($0).count == 3 }
        await Input.press(kVK_ANSI_A, [.command])
        await expectShelf("もう一度 ⌘A で解除する") { selected($0).isEmpty }
        await Input.press(kVK_Tab)
        await expectShelf("Tab でボタンへ移る") { $0["focused"] as? String != "" }
        await Input.press(kVK_Tab, [.shift])
        await expectShelf("⇧Tab でカードへ戻る") { $0["focused"] as? String == "" && $0["mark"] as? Int == 0 }
        await Input.press(kVK_Space)
        await expectShelf("Space でクイックルックを開く") { $0["quickLook"] as? Bool == true }
        await Input.press(kVK_Escape)
        await expectShelf("Esc はクイックルックだけを閉じる") { $0["quickLook"] as? Bool == false && isKey($0) && isShown($0) }

        await expectType(.shelf, "操作中")
        await expectType(.field, "Esc でたたみ始めてすぐ") { await Input.press(kVK_Escape) }
        await expectShelf("Esc で猫だけが残る", isFolded)
        await Input.press(kVK_Escape)
        await expectShelf("もう一度 Esc で猫も隠れる") { !isShown($0) && !isKey($0) }
        await pause(0.5)
        await expectType(.field, "Esc で隠した後")
        await expectShortcuts("Esc で隠した後")

        await show()
        await toggleKeyboard()
        await expectShelf("表示中のシェルフがキー入力を受ける", isKey)
        await expectType(.field, "同じショートカットで終えてすぐ") { await toggleKeyboard() }
        await toggleKeyboard()
        await expectShelf("もう一度始める", isKey)
        await expectType(.field, "操作中に隠し始めてすぐ") { await toggleShelf() }
        await pause(0.5)
        await expectType(.field, "操作中に隠した後")
        await expectShortcuts("操作中に隠した後")
    }

    static func repeating() async {
        await begin("開始と終了の繰り返し")
        await show()
        var arrived: [Place] = []
        for round in 0..<10 {
            await toggleKeyboard()
            await Input.press(kVK_RightArrow)
            arrived.append(await type { round.isMultiple(of: 2) ? await Input.press(kVK_Escape) : await toggleKeyboard() })
        }
        expect(arrived.allSatisfy { $0 == .field }, "10 回とも、終えてすぐの文字が入力欄に入る \(arrived.map(\.rawValue))")
    }

    /// The same steps with a copy that keeps the keys must not pass.
    static func failing() async {
        await begin("判定が誤りを見つけること")
        await show()
        await product.command("keep on")
        await toggleKeyboard()
        await expectType(.shelf, "キー入力を返さない版で終える") { await toggleKeyboard() }
        await product.command("keep off")
        await expectType(.field, "元の版に戻して終える") { await toggleKeyboard() }
    }

    static func settings() async {
        await begin("設定画面を開いたまま")
        await product.command("settings")
        await pause(0.6)
        await Input.click(field.center)
        guard await until("入力欄が前面に戻る", { isFieldInFront }) else { return }
        await show()
        await toggleKeyboard()
        await expectShelf("シェルフがキー入力を受ける", isKey)
        await expectType(.field, "同じショートカットで終えた後") { await toggleKeyboard() }
        await expectType(.field, "その後に隠した後") {
            await toggleShelf()
            await pause(0.6)
        }
        await toggleKeyboard()
        await expectShelf("もう一度始める", isKey)
        await expectType(.field, "操作中に隠した後") {
            await toggleShelf()
            await pause(0.6)
        }
        await toggleKeyboard()
        await expectShelf("隠れたシェルフで始める", isKey)
        await expectType(.field, "Esc でたたんだ後") {
            await Input.press(kVK_Escape)
            await pause(0.6)
        }
        await expectShelf("設定を開いたままでも猫だけが残る", isFolded)
        await Input.press(kVK_Escape)
        await expectShelf("設定を開いたままでも次の Esc で隠れる") { !isShown($0) }
        await expectType(.field, "設定を開いたまま猫を隠した後")
        await product.command("closeSettings")
    }

    static func menu() async {
        await begin("カードのメニュー")
        await toggleKeyboard()
        guard let count = await openMenu() else { return }
        note("⌃Return の経路", product.events("menuKey", from: count).compactMap { $0["route"] as? String }.joined(separator: "、"))
        note("メニュー", (product.last("menu", from: count)?["titles"] as? [String] ?? []).joined(separator: "、"))
        await Input.press(kVK_Escape)
        await until("Esc でメニューが閉じる") { product.last("menuClosed", from: count) != nil }
        await pause(0.3)
        expect(product.events("menu", from: count).count == 1, "メニューは 1 回だけ開く")
        await expectShelf("メニューを閉じてもキー入力を受ける", isKey)
        await expectType(.field, "Esc でたたんだ後") { await Input.press(kVK_Escape) }
    }

    /// Opens the menu of the marked card and returns where its events begin.
    static func openMenu() async -> Int? {
        let count = product.events.count
        await Input.press(kVK_Return, [.control])
        return await until("⌃Return でメニューが開く", { product.last("menu", from: count) != nil }) ? count : nil
    }

    static func composing() async {
        await begin("日本語入力の途中")
        guard let japanese = InputSource.japanese else { return unverified("有効な日本語入力（ローマ字入力）がない") }
        func compose() async -> [String: Any] {
            for code in [kVK_ANSI_N, kVK_ANSI_I, kVK_ANSI_H, kVK_ANSI_O, kVK_ANSI_N, kVK_ANSI_G, kVK_ANSI_O] { await Input.press(code) }
            await pause(0.3)
            return await field.command("state")
        }
        func describe(_ state: [String: Any]) -> String {
            "全文「\(state["text"] as? String ?? "")」 未確定「\(state["marked"] as? String ?? "")」"
        }
        /// Goes on typing where the text was left, converts it and settles it.
        func goOn(_ step: String, from before: [String: Any]) async {
            for code in [kVK_ANSI_K, kVK_ANSI_A, kVK_ANSI_N, kVK_ANSI_J, kVK_ANSI_I, kVK_Space] { await Input.press(code) }
            await pause(0.3)
            note("続けて入力して変換", describe(await field.command("state")))
            await Input.press(kVK_Return)
            await pause(0.3)
            var after = await field.command("state")
            // The first Return can choose a candidate and leave the text marked, even without a shelf (§72).
            if (after["marked"] as? String)?.isEmpty == false {
                note("Return 1 回後も未確定", describe(after))
                await Input.press(kVK_Return)
                await pause(0.3)
                after = await field.command("state")
            }
            note("確定", describe(after))
            let text = after["text"] as? String ?? ""
            expect(text.count > (before["text"] as? String ?? "").count && after["marked"] as? String == ""
                       && !text.contains { $0.isASCII }, "\(step)：続けて日本語で入力し、変換して確定できる")
            expect(after["source"] as? String == japanese, "\(step)：入力ソースが変わらない")
        }

        await field.command("source " + japanese)
        await pause(0.5)
        var start = await compose()
        guard (start["marked"] as? String)?.isEmpty == false else {
            await field.command("source " + InputSource.latin)
            return unverified("日本語入力に切り替えられず、未確定の文字列を作れない")
        }
        note("始める前", describe(start))
        await show()
        var state = await field.command("state")
        note("表示した後", describe(state))
        expect(state["marked"] as? String == start["marked"] as? String, "表示しても未確定の文字列がそのまま残る")
        await goOn("表示した後", from: state)

        await field.command("clear")
        start = await compose()
        await Input.press(kVK_Escape)
        await expectShelf("変換中に Esc でたたむ", isFolded)
        await Input.press(kVK_Escape)
        await expectShelf("変換中にもう一度 Esc で猫を隠す") { !isShown($0) }
        let hidden = await field.command("state")
        expect((start["marked"] as? String)?.isEmpty == false && hidden["marked"] as? String == start["marked"] as? String
               && hidden["text"] as? String == start["text"] as? String,
               "シェルフと猫に使った Esc で入力欄の変換は取り消されない")
        await toggleKeyboard()
        await expectShelf("未確定の文字列があっても始められる", isKey)
        let held = await field.command("state")
        note("操作中", describe(held))
        expect((held["text"] as? String)?.isEmpty == false, "始めても入力した文字列が消えない")
        await Input.press(kVK_RightArrow)
        await Input.press(kVK_Return)
        await expectShelf("ひらがな入力のまま → と Return が効く") { selected($0) == [1] }
        await Input.press(kVK_ANSI_A, [.command])
        await expectShelf("ひらがな入力のまま ⌘A が効く") { selected($0).count == 3 }
        await Input.press(kVK_Tab)
        await expectShelf("ひらがな入力のまま Tab が効く") { $0["focused"] as? String != "" }
        await Input.press(kVK_Escape)
        await expectShelf("ひらがな入力のまま Esc でたためる", isFolded)
        await Input.press(kVK_Escape)
        await expectShelf("もう一度 Esc で隠れる") { !isKey($0) && !isShown($0) }
        state = await field.command("state")
        note("終えた後", describe(state))
        expect(state["text"] as? String == held["text"] as? String, "操作中のキーが元の文章に混ざらない")
        await goOn("終えた後", from: state)

        await field.command("source " + InputSource.latin)
        await pause(0.3)
    }

    static func tools() async {
        await begin("ツールをキーだけで使う")
        await toggleKeyboard()
        await Input.press(kVK_Return)
        await Input.press(kVK_RightArrow)
        await Input.press(kVK_Return)
        guard await focus("PDF にする") else { return }
        await Input.press(kVK_Return)
        let pdf = await expectShelf("PDF ができる") { $0["body"] as? String == "pdf" }
        let pages = pdf["pages"] as? [String] ?? []
        let originalText = String(decoding: contents, as: UTF8.self).trimmingCharacters(in: .newlines)
        expect(pages.count == 2 && pages[0].contains(originalText) && pages[1].contains(texts[0]),
               "PDF の 2 ページが選んだ順に並ぶ")
        await Input.press(kVK_Escape)
        await expectShelf("同じ選択で別の形を選べる") { $0["body"] as? String == "idle" && selected($0) == [0, 1] && isKey($0) }
        guard await focus("ZIP にまとめる") else { return }
        await Input.press(kVK_Space)
        let zip = await expectShelf("ZIP ができる") { $0["body"] as? String == "zip" }
        expect(unzipped(zip) == [contents, Data(texts[0].utf8)], "ZIP の中身が選んだ 2 件と一致する")
        await Input.press(kVK_Escape)
        await expectShelf("Esc で戻り、選択とキー入力が残る") { $0["body"] as? String == "idle" && selected($0) == [0, 1] && isKey($0) }

        // For Markdown select only the two quotations.
        await Input.press(kVK_LeftArrow)
        await Input.press(kVK_Return)
        await Input.press(kVK_RightArrow)
        await Input.press(kVK_RightArrow)
        await Input.press(kVK_Return)
        await expectShelf("引用の 2 件を選ぶ") { selected($0) == [1, 2] }
        guard await focus("テキストにする") else { return }
        await Input.press(kVK_Return)
        await expectShelf("複数の本文を確認する") { $0["body"] as? String == "text" }
        guard await focus("Markdown") else { return }
        await Input.press(kVK_Return)
        await expectShelf("Markdown の確認が開く") { $0["body"] as? String == "markdown" }
        guard await focus("コピー") else { return }
        await Clipboard.receive("Markdown をコピーする", { text in texts.allSatisfy { text.contains($0) } }) { await Input.press(kVK_Return) }
        await expectShelf("コピーすると確認が閉じ、キー入力は残る") { $0["body"] as? String == "idle" && isKey($0) }

        // The keys are on the button that led to the preview. An arrow takes them back to the last card.
        await Input.press(kVK_RightArrow)
        await Input.press(kVK_Return)
        await expectShelf("引用を 1 件だけ残す") { selected($0) == [1] }
        guard await focus("テキストにする") else { return }
        await Input.press(kVK_Space)
        guard await focus("コピー") else { return }
        await Clipboard.receive("本文をコピーする", { $0 == texts[0] }) { await Input.press(kVK_Space) }

        guard Clipboard.write("Okineko に貼り付ける文字") else { return expect(false, "貼り付ける文字を用意できない") }
        await Input.press(kVK_ANSI_V, [.command])
        await expectShelf("⌘V で 1 件加わる") { ($0["names"] as? [String])?.count == 4 && isKey($0) }
        await expectType(.field, "Esc でたたんだ後") { await Input.press(kVK_Escape) }
    }

    /// The contents of the archive in the order of its entries.
    static func unzipped(_ state: [String: Any]) -> [Data] {
        guard let data = (state["zip"] as? String).flatMap({ Data(base64Encoded: $0) }), let names = state["entries"] as? [String] else { return [] }
        let file = record.appendingPathComponent("result.zip"), folder = record.appendingPathComponent("unzipped")
        try? data.write(to: file)
        run("/usr/bin/ditto", ["-x", "-k", file.path, folder.path])
        return names.compactMap { try? Data(contentsOf: folder.appendingPathComponent($0)) }
    }

    // MARK: Taking files out

    static func finder() async {
        await begin("ファイルの取り出し")
        await toggleKeyboard()
        guard let count = await openMenu() else { return }
        func highlighted() -> String? { product.last("highlight", from: count)?["title"] as? String }
        for _ in 0..<5 where highlighted() != "Finder に表示" {
            await Input.press(kVK_DownArrow)
            await pause(0.1)
        }
        guard highlighted() == "Finder に表示" else { return expect(false, "↓ で「Finder に表示」に移れない") }
        await Input.press(kVK_Return)
        let folder = original.deletingLastPathComponent()
        guard await Finder.shows(folder) else { return unverified("Finder のウインドウを確かめられない") }
        await Clipboard.receiveFile("Finder の ⌘C で原本をコピーする", original) { await Finder.press(kVK_ANSI_C, [.command], in: folder) }
        await Finder.press(kVK_ANSI_W, [.command], in: folder)

        // What if ⌘C on a card put the file itself on the clipboard?
        await paste("原本を ⌘V", item: 0, [.command], "copy")
        await paste("原本を ⌥⌘V", item: 0, [.option, .command], "move")
        await paste("シェルフの一時ファイルを ⌘V", item: 1, [.command], "copy-generated")
        await paste("シェルフの一時ファイルを ⌥⌘V", item: 1, [.option, .command], "move-generated")

        guard let path = await offer(2) else { return }
        let state = await product.command("reset")
        note("項目を外した後、クリップボードの URL が指すファイル", state["offered"] as? Bool == true ? "残る" : "消える")
        expect(Clipboard.file?.path == path, "外してもクリップボードには URL が残る")
    }

    static func offer(_ index: Int) async -> String? {
        let count = product.events.count
        guard await Clipboard.receiveFile("検証用の Okineko が項目 \(index + 1) の URL を書き込む", nil, from: { await product.command("offer \(index)") })
        else { return nil }
        return product.last("offered", from: count)?["path"] as? String
    }

    static func paste(_ name: String, item: Int, _ modifiers: [Input.Modifier], _ folder: String) async {
        guard let path = await offer(item) else { return expect(false, "\(name)：URL を書き込めない") }
        let source = URL(fileURLWithPath: path)
        let target = record.appendingPathComponent("\(folder)-\(suffix)", isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        run("/usr/bin/open", [target.path])
        guard await Finder.shows(target) else { return unverified("\(name)：Finder のウインドウを確かめられない") }
        await Finder.paste(modifiers, in: target)
        let copy = target.appendingPathComponent(source.lastPathComponent)
        let deadline = ContinuousClock.now + .seconds(6)
        while !FileManager.default.fileExists(atPath: copy.path), ContinuousClock.now < deadline { await pause(0.1) }
        await pause(0.5)
        let arrived = (try? Data(contentsOf: copy)) == (item == 0 ? contents : Data(texts[item - 1].utf8))
        // The system would ask before this process looks into the container of another app. The product can tell.
        let exists = await product.command("state")["offered"] as? Bool == true
        note(name, "保存先に\(arrived ? "同じ内容が届く" : "届かない")、元の場所\(exists ? "に残る" : "から消える")")
        note("Finder がクリップボードを変えた", Clipboard.settle() ? "はい" : "いいえ")
        await Finder.press(kVK_ANSI_W, [.command], in: target)
    }
}
