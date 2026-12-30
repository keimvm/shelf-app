import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Operates Source and the product like a user: the events enter at the HID tap, without naming a recipient.
@main @MainActor
enum Driver {
    static let products = CommandLine.arguments
    static let record = URL(fileURLWithPath: products[3], isDirectory: true)
    static var failures = 0
    /// Whether the system was told to ask, as it does not by itself.
    static let asks = products.contains("--ask")
    static let source = App(URL(fileURLWithPath: products[1]), name: "source")
    static let shelf = App(URL(fileURLWithPath: products[2]), name: "shelf")

    static func main() async throws {
        setlinebuf(stdout)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            print("FAIL このプロセスには、ほかのアプリを操作する許可がありません")
            exit(1)
        }
        let screen = NSScreen.screens[0].frame
        print("screen \(Int(screen.width))x\(Int(screen.height)) macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        try source.launch([])
        await source.wait("the window") { $0.contains { $0.hasPrefix("button=終了") } }
        // Leaves room for the shelf below Source, even on a small screen.
        source.element("text")?.window?.move(to: CGPoint(x: 8, y: 40))
        Input.move(to: CGPoint(x: 40, y: screen.height * 0.8))
        try shelf.launch(["-shakeEnabled", "NO", "-newShelfHotKey", "{}", "-SUEnableAutomaticChecks", "NO",
                          "-cardSize", "tiny"])
        await until("the shelf", seconds: 20) { shelf.element("ペースト") != nil }
        screenshot("start")

        Prompt.known = Prompt.windows().map(\.id)
        await nothingIsReadBeforeThePress()
        if asks {
            await permission()
        } else {
            await pastes()
            await markdownAndHTML()
            await finder()
            await sample("text")
            await click(card: 0)
            await paste(nil, inShelf: true, byKey: true, expects: "added=txt", adds: 1)
            await screenshotAndQuickLook()
        }
        expect(readsOutsidePastes() == 0, "ペーストの操作以外の読み取り 0 回")
        await settingsPane()
        await finish()
    }

    static func finish() async -> Never {
        await source.quit()
        await shelf.quit()
        print(failures == 0 ? "PASS" : "FAIL \(failures) 件")
        exit(failures == 0 ? 0 : 1)
    }

    static func expect(_ condition: Bool, _ message: String) {
        print(condition ? "ok   \(message)" : "FAIL \(message)")
        if !condition { failures += 1 }
    }

    // MARK: Steps

    static func nothingIsReadBeforeThePress() async {
        await sample("text")
        guard let frame = shelf.element("ペースト")?.window?.frame else { return expect(false, "シェルフの位置を取得できない") }
        for step in 0..<130 {
            Input.move(to: CGPoint(x: frame.minX + 20 + CGFloat(step * 37 % Int(frame.width - 40)), y: frame.minY + 70 + CGFloat(step * 13 % Int(max(1, frame.height - 90)))))
            await pause(0.5)
        }
        expect(shelf.lines.filter { $0.contains("report read") || $0.contains("report paste") }.isEmpty, "65 秒のポインタ移動では読み取り 0 回")
    }

    static let body = "Shelf #9\n<p>検証用</p>"
    static let link = "https://example.invalid/shelf-9"

    /// Gives each answer the system offers, with one item selected.
    static func permission() async {
        await paste("text", expects: nil, answer: .allow)
        guard Prompt.seen else { return print("note 許可画面は出なかった。許可・拒否・キャンセルの選択は未確認") }
        await click(card: 0)
        await paste("text", expects: "refused=unavailable", adds: 0, answer: .cancel)
        // Trying again is up to the user. The same copy is asked about anew.
        await paste(nil, expects: "added=txt", adds: 1, answer: .allow)
        for byKey in [false, true] { await paste("text", inShelf: true, byKey: byKey, expects: "added=txt", adds: 1, answer: .allow) }
        // This ⌘V only arrives if the shelf still has the keyboard after the questions.
        await paste(nil, inShelf: true, byKey: true, expects: "added=txt", adds: 1, answer: .allow)
        await paste("text", expects: "refused=unavailable", adds: 0, answer: .deny)
        await paste(nil, expects: "added=txt", adds: 1, answer: .allowByKey)
        await paste("web", expects: "added=webloc", adds: 1, answer: .allow)
        expect(shelf.texts.contains("1件選択中"), "拒否と再試行の後も選択が残る")
        guard await denyInSettings() else { return expect(false, "検証用の Okineko の拒否設定を選べない") }
        await paste("text", expects: "refused=unavailable", adds: 0, answer: .deniedInSettings)
        expect(shelf.texts.contains("1件選択中"), "設定で拒否した後も選択が残る")
    }

    /// The test build has a unique name. Only operate on the control in its row.
    static func denyInSettings() async -> Bool {
        guard shelf.id.hasPrefix("dev.keimvm.ShelfClipboard."),
              let suffix = shelf.id.split(separator: ".").last else { return false }
        let name = "Okineko-\(suffix)"
        guard shelf.running?.localizedName == name else { return false }
        let settings = await openSettings()
        defer { settings?.terminate() }
        guard let settings else { return false }
        let app = Element(settings.processIdentifier)
        let elements = app.descendants
        let labels = elements.filter { $0.role == kAXStaticTextRole && $0.text == name }
        guard labels.count == 1, let label = labels.first, let frame = label.frame,
              let window = label.window else { return false }
        let popups = elements.filter {
            guard $0.role == kAXPopUpButtonRole, let owner = $0.window, CFEqual(owner.ax, window.ax),
                  let control = $0.frame else { return false }
            return control.midX > frame.midX && frame.minY <= control.midY && control.midY <= frame.maxY
        }
        guard popups.count == 1, let popup = popups.first, popup.press() else { return false }
        await pause(1.5)
        screenshot("settings-choices")
        let items = app.descendants.filter { $0.role == kAXMenuItemRole }
        print("settings choices=\(items.compactMap(\.title))")
        let deny = items.filter { $0.title == "Deny" || $0.title == "拒否" }
        guard deny.count == 1, let item = deny.first, item.press() else {
            Input.key(kVK_Escape)
            return false
        }
        print("settings chose \(name) \(item.title ?? "")")
        await pause(1.5)
        screenshot("settings-chosen")
        return true
    }

    /// Drags the HTML into folders shown by Finder: an empty one, the same again, and one without permission to write.
    static func finder() async {
        let folders = ["empty", "locked"].map { record.appendingPathComponent($0, isDirectory: true) }
        do {
            for folder in folders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folders[1].path)
        } catch {
            return expect(false, "Finder の保存先を準備できない \(error)")
        }
        defer { expect(chmod(folders[1].path, 0o700) == 0, "検証用フォルダの書き込み権限を戻した") }
        for (index, folder) in [folders[0], folders[0], folders[1]].enumerated() {
            show(folder)
            await pause(2)
            guard let origin = shelf.element("index.html をドラッグしてコピー")?.frame else { return expect(false, "結果がない") }
            await drag(from: CGPoint(x: origin.midX, y: origin.midY), to: CGPoint(x: 790, y: 330))
            await pause(6)
            screenshot("finder-\(index)")
            let new = Prompt.find()
            let texts = shelf.texts
            print("     finder \(folder.lastPathComponent) dialog=\(new.map { "\($0.owner) \(Element($0.pid).texts)" } ?? "none")")
            print("     shelf \(texts)")
            do {
                try checkFolder(folders[0], copies: min(index + 1, 2))
                if index == 2 {
                    try checkFolder(folders[1], copies: 0)
                    expect(texts.contains("渡し先のフォルダに書き込めません。別のフォルダにドラッグしてください"),
                           "シェルフに書き込み拒否の理由と次の手順が表示された")
                }
            } catch {
                expect(false, "Finder の保存結果を読み取れない \(error)")
            }
            if new != nil { Input.key(kVK_Escape); await pause(1) }
            expect(shelf.element("index.html をドラッグしてコピー") != nil, "渡した後も結果が残る")
        }
    }

    static func checkFolder(_ folder: URL, copies: Int) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != ".DS_Store" }.sorted()
        if copies == 0 {
            return expect(names.isEmpty, "書き込みを拒否したフォルダには何も残らない \(names)")
        }
        expect(names.count == copies && names.contains("index.html"), "Finder に渡した HTML が \(copies) 件ある \(names)")
        for name in names {
            let file = folder.appendingPathComponent(name)
            let data = try Data(contentsOf: file)
            expect(file.pathExtension == "html" && !data.isEmpty && data.base64EncodedString() == copiedMarkdown,
                   "Finder に渡した \(name) の内容が一致する")
        }
    }

    private static func show(_ folder: URL) {
        let script = """
        tell application "Finder"
            close every window
            open (POSIX file "\(folder.path)" as alias)
            set bounds of front window to {580, 60, 1000, 600}
        end tell
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        try? process.run()
        process.waitUntilExit()
        Prompt.known += Prompt.windows().map(\.id)
    }

    static var copiedMarkdown = ""

    static func readsOutsidePastes() -> Int {
        var pasting = false, reads = 0
        for line in shelf.lines {
            if line.contains("report paste begin") { pasting = true }
            if line.contains("report paste end") { pasting = false }
            if line.contains("report read"), !pasting { reads += 1 }
        }
        return reads
    }

    static func pastes() async {
        await paste("text", expects: "added=txt contents=\(Data(body.utf8).base64EncodedString())", adds: 1)
        // Card 0 stays selected from here on. Clicking a sample in Source takes the keyboard back.
        await click(card: 0)
        expect(shelf.texts.contains("1件選択中"), "1 件目を選択した")
        await paste("text", expects: "added=txt contents=\(Data(body.utf8).base64EncodedString())", adds: 1)
        await paste("web", expects: "added=webloc", adds: 1)
        for (name, reason) in [("mixed", "refused=file"), ("promise", "refused=file"), ("unsupported", "refused=unsupported"), ("empty", "refused=empty"),
                               ("noValue", "refused=unavailable")] {
            await paste(name, expects: reason, adds: 0)
        }
        await paste("text", expects: "added=txt", adds: 1)
        expect(shelf.texts.contains("1件選択中"), "失敗と再試行の後も選択が残る")
    }

    static func markdownAndHTML() async {
        let reads = shelf.lines.count { $0.contains("report read") }
        await click(card: 2, command: true)
        await press("テキストにする")
        await until("the format choices") { shelf.element("Markdown") != nil }
        await press("Markdown")
        await press("コピー")
        await until("the copy") { shelf.lines.contains { $0.contains("report write string=") } }
        guard let copied = shelf.lines.last(where: { $0.contains("report write string=") })?.value("string") else {
            return expect(false, "Markdown をコピーできない")
        }
        let markdown = Data(base64Encoded: copied).map { String(decoding: $0, as: UTF8.self) } ?? ""
        copiedMarkdown = copied
        print("markdown \(markdown.debugDescription)")
        expect(markdown.contains("検証用") && markdown.contains(link), "引用とリンクを含む Markdown をコピーした")
        expect(shelf.lines.count { $0.contains("report read") } == reads, "コピーでは読み取りが増えない")
        await paste(nil, expects: "added=txt contents=\(copied)", adds: 1)
        await press("選択解除")
        // Four cards fit. The strip has scrolled to the fifth.
        await click(card: 3)
        await press("テキストにする")
        await until("the HTML option") { shelf.element("HTML ファイルにする") != nil }
        await press("HTML ファイルにする")
        await until("the HTML") { shelf.element("index.html をドラッグしてコピー") != nil }
        expect(shelf.element("index.html をドラッグしてコピー") != nil, "貼り付けた Markdown から index.html を作成した")
        screenshot("html")
        // A click on a card moves the keyboard to the shelf, so the key does not reach Source.
        let keys = source.lines.count { $0.contains("source keys=") }
        Input.key(kVK_ANSI_A)
        await pause(0.5)
        expect(source.lines.count { $0.contains("source keys=") } == keys, "カードのクリック後は、クリックし直すまで Source にキーが届かない")
    }

    /// Pastes an image as Safari copies it and a part of the screen taken with ⌃⇧⌘4. Then looks at that and at the text before it.
    static func screenshotAndQuickLook() async {
        await paste("image", expects: "added=png", adds: 1)
        await paste("text", expects: "added=txt", adds: 1)
        let board = NSPasteboard.general
        let count = board.changeCount
        Input.key(kVK_ANSI_4, flags: [.maskCommand, .maskShift, .maskControl])
        await pause(1)
        await drag(from: CGPoint(x: 60, y: 120), to: CGPoint(x: 300, y: 280))
        await until("the screenshot on the pasteboard") { board.changeCount != count }
        await pause(0.5)
        print("screenshot types=\(board.pasteboardItems?.map { $0.types.map(\.rawValue) } ?? [])")
        guard let png = board.data(forType: .png) else { return expect(false, "スクリーンショットの PNG がない") }
        await paste(nil, called: "スクリーンショット", expects: "added=png contents=\(png.base64EncodedString())", adds: 1)

        // The space bar needs a single card. The strip has scrolled to the new one.
        await press("選択解除")
        await click(card: 3)
        Input.key(kVK_Space)
        await look("画像 ", "スペースキーで画像を見る")
        Input.key(kVK_LeftArrow)
        await look("Shelf #9", "← でテキストを見る")
        Input.key(kVK_Escape)
        await pause(0.5)
        expect(shelf.windowTitles.allSatisfy { !$0.hasPrefix("Shelf #9") }, "Esc でプレビューだけを閉じる")
        expect(shelf.element("ペースト") != nil, "シェルフは開いたまま")
    }

    private static func look(_ title: String, _ step: String) async {
        await until(step) { shelf.windowTitles.contains { $0.hasPrefix(title) } }
        await pause(1.5)
        expect(shelf.windowTitles.contains { $0.hasPrefix(title) }, "\(step) \(shelf.windowTitles)")
        expect(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == source.id, "\(step)：Source が前面のまま")
        screenshot("look-\(title.trimmingCharacters(in: .whitespaces))")
    }

    /// Lists what the system offers for this permission. Nothing is changed here.
    static func settingsPane() async {
        let running = await openSettings()
        screenshot("settings")
        if let running { print("settings " + Element(running.processIdentifier).texts.joined(separator: " | ")) }
        running?.terminate()
    }

    static func openSettings() async -> NSRunningApplication? {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!)
        await pause(8)
        Prompt.known += Prompt.windows().map(\.id)
        return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
    }

    // MARK: Actions

    static func sample(_ name: String) async {
        let count = source.lines.count
        await click(source.element(name), "Source の \(name)")
        await until("\(name) on the pasteboard") { source.lines.dropFirst(count).contains { $0.contains("written=true") } }
        await pause(0.3)
    }

    static func press(_ title: String) async {
        await until(title) { shelf.element(title) != nil }
        await click(shelf.element(title), title)
        await pause(0.6)
    }

    /// Pastes `name`, or what is already on the pasteboard, and checks the count, the selection and where a key goes.
    /// Without an expected outcome, whatever was added or refused has to match the count.
    /// With `inShelf`, a click beside the cards gives the shelf the keyboard first. `byKey` presses ⌘V, not the button.
    static func paste(_ name: String?, called: String? = nil, inShelf: Bool = false, byKey: Bool = false, expects outcome: String?, adds: Int? = nil, answer: Prompt.Answer? = nil) async {
        if let name {
            await sample(name)
            if inShelf { await click(card: nil) }
        }
        let title = (name ?? called ?? (asks ? "同じ内容" : "コピーした Markdown")) + (byKey ? "（⌘V）" : inShelf ? "（シェルフの操作中）" : "")
        let start = shelf.lines.count
        if byKey { Input.key(kVK_ANSI_V, command: true) } else { await click(shelf.element("ペースト"), "ペースト") }
        let clicked = ContinuousClock.now
        var asked = false, late = false
        while !shelf.lines.dropFirst(start).contains(where: { $0.contains("paste after") }), clicked.duration(to: .now) < .seconds(60) {
            await pause(0.1)
            // The read does not return while the system waits for an answer.
            if !asked, let pid = shelf.running?.processIdentifier, let prompt = Prompt.find(pid: pid) {
                asked = true
                print("     prompt after \(clicked.duration(to: .now)) front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")")
                await pause(0.5)
                let response = answer ?? .cancel
                screenshot("prompt-\(title)-\(response)")
                await prompt.give(response)
            }
            if !asked, !late, clicked.duration(to: .now) > .seconds(5) {
                late = true
                screenshot("waiting-\(title)")
                for window in Prompt.windows() { print("     window \(window) known=\(Prompt.known.contains(window.id))") }
            }
        }
        let lines = shelf.lines.dropFirst(start)
        for line in lines { print("     \(line.prefix(400))") }
        guard let begin = lines.first(where: { $0.contains("paste begin") }), let end = lines.first(where: { $0.contains("paste end") }),
              let after = lines.first(where: { $0.contains("paste after") }) else { return expect(false, "\(title)：結果が出ない") }
        print("     prompt=\(asked)" + (asked ? " answer=\(answer ?? .cancel)" : ""))
        if answer == .cancel || answer == .deny || answer == .allowByKey {
            expect(asked, "\(title)：操作対象の許可画面が出た")
        }
        if answer == .deniedInSettings {
            expect(!asked && begin.value("access") == "3" && end.value("access") == "3",
                   "検証用の Okineko が常に拒否に設定され、許可画面が出ない")
        }
        if let outcome { expect(end.contains(outcome), "\(title)：\(outcome.prefix(40))") }
        let before = Int(begin.value("items") ?? "") ?? -1
        let adds = adds ?? (end.contains("added=") ? 1 : 0)
        expect(after.value("items") == "\(before + adds)", "\(title)：\(before) 件から \(before + adds) 件")
        expect(after.value("selected") == begin.value("selected"), "\(title)：選択 \(begin.value("selected") ?? "") を保つ")
        expect(lines.count { $0.contains("paste begin") } == 1, "\(title)：自動で再試行しない")
        if name != nil || asks || inShelf {
            let focus = "front=\(source.id) key=\(inShelf)"
            // The system's question comes to the front itself. What counts is where the next key goes.
            expect(begin.contains(focus) && (asked || end.contains(focus) && after.contains(focus)), "\(title)：Source が前面のまま")
            if asked { await pause(0.5) }
            await type(title, toSource: !inShelf)
        }
    }

    /// Presses a letter without naming an application and looks where it arrives.
    static func type(_ step: String, toSource: Bool) async {
        let before = source.lines.count { $0.contains("source keys=") }
        Input.key(kVK_ANSI_A)
        await pause(0.5)
        let arrived = source.lines.count { $0.contains("source keys=") } - before
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil"
        print("     key arrived=\(arrived) front=\(front)")
        expect(front == source.id, "\(step)：操作の後も Source が前面")
        expect(arrived == (toSource ? 1 : 0), "\(step)：次のキーを \(toSource ? "Source" : "シェルフ") が受け取る")
    }

    /// `index` counts visible cards. The left margin gives the shelf the keyboard without changing the selection.
    static func click(card index: Int?, command: Bool = false) async {
        guard let frame = shelf.element("カード一覧")?.frame else { return expect(false, "カード一覧がない") }
        // This fixture uses four tiny cards, 108 pt wide and 4 pt apart. The tools above them change height.
        // The eye for Quick Look covers the lower right of a narrow card, so press left of the middle.
        let offset = index.map { 16 + CGFloat($0) * 112 + 40 } ?? 8
        await click(CGPoint(x: frame.minX + offset, y: frame.midY), command: command)
    }

    static func click(_ element: Element?, _ name: String) async {
        guard let frame = element?.frame else { return expect(false, "\(name) が見つからない") }
        await click(CGPoint(x: frame.midX, y: frame.midY))
    }

    static func drag(from start: CGPoint, to end: CGPoint) async {
        Input.move(to: start)
        await pause(0.3)
        Input.mouse(.leftMouseDown, at: start)
        for step in 1...30 {
            let part = CGFloat(step) / 30
            Input.mouse(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
            await pause(0.03)
        }
        await pause(0.7)
        Input.mouse(.leftMouseUp, at: end)
    }

    static func click(_ point: CGPoint, command: Bool = false) async {
        Input.move(to: point)
        await pause(0.15)
        Input.mouse(.leftMouseDown, at: point, command: command)
        await pause(0.05)
        Input.mouse(.leftMouseUp, at: point, command: command)
        await pause(0.2)
    }

    static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    static func until(_ what: String, seconds: Double = 10, _ condition: () -> Bool) async {
        for _ in 0..<Int(seconds * 10) {
            if condition() { return }
            await pause(0.1)
        }
        expect(false, "\(what) を待ったが現れない")
        screenshot("missing-\(what)")
    }

    static func screenshot(_ name: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", record.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".png").path]
        try? process.run()
        process.waitUntilExit()
    }
}

@MainActor
enum Input {
    private static let origin = CGEventSource(stateID: .hidSystemState)

    static func move(to point: CGPoint) { mouse(.mouseMoved, at: point) }

    static func mouse(_ type: CGEventType, at point: CGPoint, command: Bool = false) {
        let event = CGEvent(mouseEventSource: origin, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.flags = command ? .maskCommand : []
        event?.post(tap: .cghidEventTap)
    }

    static func key(_ code: Int, command: Bool = false) { key(code, flags: command ? .maskCommand : []) }

    static func key(_ code: Int, flags: CGEventFlags) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: origin, virtualKey: CGKeyCode(code), keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// An app started through Launch Services, so that the system asks for its permissions and not for this process's.
@MainActor
final class App {
    let url: URL
    let id: String
    private let log: URL

    init(_ url: URL, name: String) {
        self.url = url
        id = Bundle(url: url)!.bundleIdentifier!
        log = Driver.record.appendingPathComponent(name + ".log")
    }

    var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: id).first }
    var lines: [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var texts: [String] { running.map { Element($0.processIdentifier).texts } ?? [] }
    var windowTitles: [String] {
        running.map { Element($0.processIdentifier).children.filter { $0.role == kAXWindowRole }.compactMap(\.title) } ?? []
    }

    func launch(_ arguments: [String]) throws {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", "--stdout", log.path, "--stderr", log.path, url.path, "--args"] + arguments
        try open.run()
        open.waitUntilExit()
        if open.terminationStatus != 0 { throw CocoaError(.executableLoad) }
    }

    func element(_ title: String) -> Element? {
        running.flatMap { Element($0.processIdentifier).first { $0.title == title } }
    }

    func wait(_ what: String, _ condition: ([String]) -> Bool) async {
        await Driver.until(what, seconds: 20) { condition(lines) }
    }

    func quit() async {
        running?.terminate()
        await Driver.until("\(id) の終了") { running == nil }
    }
}

@MainActor
struct Element {
    let ax: AXUIElement

    init(_ pid: pid_t) { ax = AXUIElementCreateApplication(pid) }
    init(ax: AXUIElement) { self.ax = ax }

    private func value(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(ax, name as CFString, &value) == .success ? value : nil
    }

    var children: [Element] { ((value(kAXChildrenAttribute) as? [AXUIElement]) ?? []).map(Element.init(ax:)) }
    var window: Element? { value(kAXWindowAttribute).map { Element(ax: $0 as! AXUIElement) } }
    /// What identifies the element to a user: its title, or else its accessibility label.
    var title: String? {
        [kAXTitleAttribute, kAXDescriptionAttribute].lazy.compactMap { value($0) as? String }.first { !$0.isEmpty }
    }

    var frame: CGRect? {
        guard let position = value(kAXPositionAttribute), let size = value(kAXSizeAttribute) else { return nil }
        var rect = CGRect.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &rect.origin)
        AXValueGetValue(size as! AXValue, .cgSize, &rect.size)
        return rect
    }

    var role: String? { value(kAXRoleAttribute) as? String }
    var text: String? { (value(kAXValueAttribute) as? String) ?? title }

    func press() -> Bool { AXUIElementPerformAction(ax, kAXPressAction as CFString) == .success }

    func move(to point: CGPoint) {
        var point = point
        AXUIElementSetAttributeValue(ax, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &point)!)
    }

    /// All elements below this one, without the menu bar.
    var descendants: [Element] {
        children.filter { $0.role != kAXMenuBarRole }.flatMap { [$0] + $0.descendants }
    }

    func first(where condition: (Element) -> Bool) -> Element? { descendants.first(where: condition) }

    var texts: [String] {
        descendants.compactMap(\.text).filter { !$0.isEmpty }
    }
}

/// A window that appears during a paste: where the system asks.
@MainActor
struct Prompt {
    enum Answer { case cancel, deny, allow, allowByKey, deniedInSettings }

    static var known: [Int] = []
    static var seen = false
    let id: Int
    let owner: String
    let pid: pid_t
    let frame: CGRect

    static func windows() -> [Prompt] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard let id = window[kCGWindowNumber as String] as? Int, let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Prompt(id: id, owner: window[kCGWindowOwnerName as String] as? String ?? "nil", pid: pid, frame: frame)
        }
    }

    /// Tooltips are smaller than any question.
    static func find(pid: pid_t? = nil) -> Prompt? {
        windows().first { (pid == nil || pid == $0.pid) && !known.contains($0.id) && $0.frame.width > 200 && $0.frame.height > 100 }
    }

    func give(_ answer: Answer) async {
        Self.seen = true
        let app = Element(pid)
        let choices = app.descendants.filter { $0.role == kAXButtonRole }
        print("     prompt owner=\(owner) frame=\(frame) buttons=\(choices.map { $0.title ?? "" }) texts=\(app.texts)")
        if answer == .cancel || answer == .deniedInSettings {
            let keys = Driver.source.lines.count { $0.contains("source keys=") }
            Input.key(kVK_Escape)
            await Driver.pause(2)
            let closed = !Self.windows().contains { $0.id == id && $0.pid == pid }
            let received = Driver.source.lines.count { $0.contains("source keys=") } - keys
            Driver.expect(closed && received == 0, "Esc だけで許可画面が閉じ、Source には届かない")
            // The next step would answer the same question with Allow.
            if !closed { await Driver.finish() }
            return
        }
        if answer == .allowByKey { return Input.key(kVK_Return) }
        // The question has to be answered for the paste to end.
        let denies = answer != .allow
        let choice = choices.first {
            guard let title = $0.title, title.contains("Allow") || title.contains("許可") else { return false }
            return denies == (title.contains("Don") || title.contains("しない"))
        }
        print("     answer \(choice?.title ?? "by position") denies=\(denies)")
        // Without names, go by the layout seen on macOS 27.0: allow above deny, at the bottom.
        await Driver.click(choice?.frame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: frame.midX, y: frame.maxY - (denies ? 30 : 64)))
        await Driver.pause(1)
        if Self.find() != nil { print("     note 許可画面が残っている") }
    }
}

private extension String {
    func value(_ key: String) -> String? {
        guard let start = range(of: " \(key)=")?.upperBound else { return nil }
        let rest = self[start...]
        return String(rest.first == "[" ? rest.prefix { $0 != "]" } + "]" : rest.prefix { $0 != " " })
    }
}
