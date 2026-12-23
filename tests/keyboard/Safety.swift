import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Before the start

@MainActor
enum Preflight {
    /// What keeps the run from starting.
    static func obstacles() -> [String] { conditions().filter { !$0.isMet }.map(\.text) }

    static func report() -> Bool {
        let conditions = conditions()
        for condition in conditions { print("  \(condition.isMet ? "ok" : "NG")   \(condition.text)") }
        print("       日本語入力：\(InputSource.japanese ?? "使えるものがないため、その項目は未確認になります")")
        return conditions.allSatisfy(\.isMet)
    }

    private static func conditions() -> [(isMet: Bool, text: String)] {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let isOpen = session != nil && session?["CGSSessionScreenIsLocked"] as? Bool != true && CGDisplayIsAsleep(CGMainDisplayID()) == 0
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.executableURL?.lastPathComponent }.filter(["Okineko", "Shelf"].contains)
        let clipboard = Clipboard.obstacle
        let isTrusted = AXIsProcessTrusted() && CGPreflightPostEventAccess() && CGPreflightListenEventAccess()
        let isSecure = IsSecureEventInputEnabled()
        return [
            (isOpen, isOpen ? "画面のロックが解除されている" : "画面がロックされているか、スリープしている"),
            (isTrusted, "実行するアプリ（ターミナルなど）にアクセシビリティの許可が\(isTrusted ? "ある" : "ない")"),
            (running.isEmpty, running.isEmpty ? "ほかの Okineko と Shelf が起動していない" : "起動中：\(running.joined(separator: "、"))。終了してから始める"),
            (!isSecure, "パスワード欄などがキー入力を保護して\(isSecure ? "いる" : "いない")"),
            (Focus.keys != nil, "キー入力の届き先を調べられる"),
            (InputSource.latin != "", "英字の入力ソース：\(InputSource.latin == "" ? "なし" : InputSource.latin)"),
            (clipboard == nil, clipboard ?? "クリップボードを後で元に戻せる"),
        ]
    }
}

// MARK: - Where the keys go

@MainActor
enum Focus {
    static var front: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    /// The process that gets the next key, which a panel of another app can be without coming to the front. There is no
    /// public way to ask; only this test uses it.
    static var keys: pid_t? {
        typealias Get = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutableRawPointer?) -> Int32
        typealias GetPID = @convention(c) (UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>) -> Int32
        guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let get = dlsym(sky, "SLPSGetKeyFocusProcess"),
              let getPID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessPID") else { return nil }
        var serial = ProcessSerialNumber(), pid: pid_t = 0
        var scratch = [UInt64](repeating: 0, count: 8)
        let status = scratch.withUnsafeMutableBytes { unsafeBitCast(get, to: Get.self)(&serial, $0.baseAddress) }
        guard status == 0, unsafeBitCast(getPID, to: GetPID.self)(&serial, &pid) == 0, pid > 0 else { return nil }
        return pid
    }

    /// The app whose element is at `point`, in front of everything else there.
    static func owner(at point: CGPoint) -> pid_t? {
        var element: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element, AXUIElementGetPid(element, &pid) == .success else { return nil }
        return pid
    }
}

/// Only the windows of the folders this test has made get any keys.
@MainActor
enum Finder {
    private static var pid: pid_t? { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier }

    private static func isFront(_ folder: URL) -> Bool {
        guard let pid, Focus.front == pid, Focus.keys == pid else { return false }
        var window: CFTypeRef?, title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
              AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return false }
        // The title is the path when Finder is set to show it.
        return title as? String == folder.lastPathComponent || title as? String == folder.path
    }

    static func shows(_ folder: URL) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(8)
        while !isFront(folder) {
            guard ContinuousClock.now < deadline else { return false }
            await Driver.pause(0.1)
        }
        await Driver.pause(0.7)
        return isFront(folder)
    }

    static func press(_ code: Int, _ modifiers: [Input.Modifier], in folder: URL) async {
        await Input.press(code, modifiers) { isFront(folder) }
        await Driver.pause(0.4)
    }

    /// Finder can move away what it pastes, so that has to be the file of this test up to the last moment.
    static func paste(_ modifiers: [Input.Modifier], in folder: URL) async {
        await Input.press(kVK_ANSI_V, modifiers) { isFront(folder) && Clipboard.allowChange() }
        await Driver.pause(0.4)
    }
}

// MARK: - Events

/// Tells the events of the user from those of the driver, which have a mark.
@MainActor
enum Touch {
    static let mark: Int64 = 0x4F4B_4944
    static var own = 0
    static var keys = 0
    private static var tap: CFMachPort?

    static func watch() -> Bool {
        let types: [CGEventType] = [.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                    .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: types.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) },
            callback: { _, type, event, _ in
                MainActor.assumeIsolated { Touch.take(type, event) }
                return Unmanaged.passUnretained(event)
            }, userInfo: nil)
        guard let tap else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        return CGEvent.tapIsEnabled(tap: tap)
    }

    private static func take(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Driver.stop("利用者の操作を見張れなくなりました")
        }
        if event.getIntegerValueField(.eventSourceUserData) == mark {
            own += 1
            if type == .keyDown { keys += 1 }
            return
        }
        // Windows that come and go under the pointer can report a movement by nothing.
        if type == .mouseMoved, event.getIntegerValueField(.mouseEventDeltaX) == 0, event.getIntegerValueField(.mouseEventDeltaY) == 0 { return }
        Driver.stop("キーボードかポインタの操作を見つけました")
    }
}

@MainActor
enum Input {
    enum Modifier {
        case control, option, command, shift

        var key: (code: Int, flag: CGEventFlags) {
            switch self {
            case .control: (kVK_Control, .maskControl)
            case .option: (kVK_Option, .maskAlternate)
            case .command: (kVK_Command, .maskCommand)
            case .shift: (kVK_Shift, .maskShift)
            }
        }
    }

    static var sent = 0
    private static let origin: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = Touch.mark
        return source
    }()
    private static var pointer: CGPoint?
    /// The shell can finish an interrupted press even if the driver crashed. Each run has its own folder.
    private static let held = Driver.record.appendingPathComponent("held")

    static var secondsSinceTouch: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Presses and releases without a break, so that nothing can come between. Stops unless a test app is in front and
    /// gets the keys, or `isExpected` says that another one may.
    static func press(_ code: Int, _ modifiers: [Modifier] = [], _ isExpected: @MainActor () -> Bool = isTestApp) async {
        // The front can still be changing hands.
        for _ in 0..<40 where !isExpected() { await Driver.pause(0.05) }
        guard isExpected() else { Driver.stop("検証用の画面が前面にないため、キーを送らずに止めました") }
        var flags: CGEventFlags = switch code {
        case kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow: [.maskSecondaryFn, .maskNumericPad]
        case kVK_F17, kVK_F18: .maskSecondaryFn
        default: []
        }
        hold(modifiers.map(\.key.code) + [code])
        for modifier in modifiers {
            flags.insert(modifier.key.flag)
            post(modifier.key.code, down: true, flags.subtracting([.maskSecondaryFn, .maskNumericPad]))
        }
        post(code, down: true, flags)
        sent += 1
        usleep(15_000)
        post(code, down: false, flags)
        for modifier in modifiers.reversed() {
            flags.remove(modifier.key.flag)
            post(modifier.key.code, down: false, flags.subtracting([.maskSecondaryFn, .maskNumericPad]))
        }
        hold([])
        await Driver.pause(0.05)
    }

    static func isTestApp() -> Bool {
        guard let front = Focus.front, let keys = Focus.keys else { return false }
        return front == Driver.field.pid && (keys == Driver.field.pid || keys == Driver.product.pid)
    }

    private static func post(_ code: Int, down: Bool, _ flags: CGEventFlags) {
        let event = CGEvent(keyboardEventSource: origin, virtualKey: CGKeyCode(code), keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        usleep(3_000)
    }

    static func move(to point: CGPoint) async {
        if pointer == nil { pointer = CGEvent(source: nil)?.location }
        mouse(.mouseMoved, at: point)
        await Driver.pause(0.12)
    }

    static func click(_ point: CGPoint, _ modifiers: [Modifier] = []) async {
        await move(to: point)
        guard let owner = Focus.owner(at: point), owner == Driver.field.pid || owner == Driver.product.pid else {
            Driver.stop("クリックする場所に別の画面があるため、クリックせずに止めました")
        }
        let flags = modifiers.reduce(into: CGEventFlags()) { $0.insert($1.key.flag) }
        hold([Self.button])
        mouse(.leftMouseDown, at: point, flags)
        usleep(40_000)
        mouse(.leftMouseUp, at: point, flags)
        hold([])
        await Driver.pause(0.35)
    }

    private static func mouse(_ type: CGEventType, at point: CGPoint, _ flags: CGEventFlags = []) {
        let event = CGEvent(mouseEventSource: origin, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }

    private static let button = -1

    private static func hold(_ codes: [Int]) {
        if codes.isEmpty {
            try? FileManager.default.removeItem(at: held)
        } else {
            try? Data(codes.map(String.init).joined(separator: " ").utf8).write(to: held)
        }
    }

    /// Lets go of what a press has left down.
    static func letGo() {
        guard let codes = try? String(contentsOf: held, encoding: .utf8) else { return }
        for code in codes.split(separator: " ").compactMap({ Int($0) }).reversed() {
            if code == button {
                mouse(.leftMouseUp, at: CGEvent(source: nil)?.location ?? .zero)
            } else {
                post(code, down: false, [])
            }
        }
        hold([])
    }

    static func restorePointer() {
        if let pointer { mouse(.mouseMoved, at: pointer) }
    }
}

// MARK: - What belongs to the user

/// Keeps the clipboard of the user in memory for the time of the run. Nothing of it is written down.
@MainActor
enum Clipboard {
    private static let board = NSPasteboard.general
    private static var saved: [[(type: NSPasteboard.PasteboardType, data: Data)]] = []
    /// The last change that this test knows about.
    private static var known: Int?
    /// From a key that makes an app copy or paste until the result was right. A change in between is the test's own, even
    /// a wrong or a late one.
    private static var isChanging = false

    /// Why the clipboard could not be put back. Looks at the types alone.
    static var obstacle: String? {
        let types = Set((board.pasteboardItems?.flatMap(\.types) ?? []).map(\.rawValue) + (board.types ?? []).map(\.rawValue))
        if types.contains(where: { $0.localizedCaseInsensitiveContains("promise") }) {
            return "クリップボードに、受け取るまで中身のないファイルがある。別のものをコピーしてから始める"
        }
        // A password manager clears these after a while, which it would no longer do.
        if !types.isDisjoint(with: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]) {
            return "クリップボードに、パスワードなどの一時的なコピーがある。別のものをコピーしてから始める"
        }
        return nil
    }

    static func save() -> Bool {
        let count = board.changeCount
        for item in board.pasteboardItems ?? [] {
            var values: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { return false }
                values.append((type, data))
            }
            saved.append(values)
        }
        guard board.changeCount == count else { return false }
        known = count
        return true
    }

    static func restore() -> String {
        guard let known else { return "触れていません" }
        defer { saved = [] }
        guard board.changeCount == known || isOwn else { return "検証中に別のコピーが入ったため、新しいほうを残しました" }
        let items = saved.map { values in
            let item = NSPasteboardItem()
            for (type, data) in values { item.setData(data, forType: type) }
            return item
        }
        board.clearContents()
        guard items.isEmpty || board.writeObjects(items) else { return "元に戻せませんでした。必要なものをもう一度コピーしてください" }
        let now = (board.pasteboardItems ?? []).map { item in item.types.map { (type: $0, data: item.data(forType: $0) ?? Data()) } }
        let isSame = now.count == saved.count && zip(now, saved).allSatisfy { new, old in
            old.allSatisfy { value in new.contains { $0.type == value.type && $0.data == value.data } }
        }
        return isSame ? "元に戻しました（\(saved.count) 件）" : "元に戻しましたが、内容の一部が一致しません"
    }

    /// Stops when somebody else has copied something.
    private static func checkOwner() {
        guard board.changeCount != known else { return }
        guard isOwn else { Driver.stop("検証中に別のコピーが入りました") }
        known = board.changeCount
        isChanging = false
    }

    /// Whether this test has caused the last change. Finder can write more than once for a copy.
    private static var isOwn: Bool { isChanging || file.map(isOfTest) == true }

    private static func isOfTest(_ file: URL) -> Bool {
        file.path.contains(Driver.product.id) || file.path.contains(Driver.record.lastPathComponent)
    }

    /// Stops unless the clipboard still holds exactly what this test put there. From then on Finder may change it.
    static func allowChange() -> Bool {
        isChanging = board.changeCount == known
        if !isChanging { Driver.stop("貼り付ける前に、クリップボードの内容が変わりました") }
        return true
    }

    static func write(_ text: String) -> Bool {
        checkOwner()
        board.clearContents()
        let isWritten = board.setString(text, forType: .string)
        known = board.changeCount
        return isWritten
    }

    static var file: URL? {
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }

    /// Finder may empty the clipboard after moving a file away, or name its new place. True if it has changed something.
    static func settle() -> Bool {
        let isChanged = board.changeCount != known
        if board.pasteboardItems?.isEmpty != false { known = board.changeCount }
        isChanging = false
        checkOwner()
        return isChanged
    }

    static func receive(_ what: String, _ matches: (String) -> Bool, from action: () async -> Void) async {
        await receive(what, from: action) { board.string(forType: .string).map(matches) == true }
    }

    /// Any file of the test, if none is named.
    @discardableResult
    static func receiveFile(_ what: String, _ url: URL?, from action: () async -> Void) async -> Bool {
        await receive(what, from: action) {
            guard let file, board.pasteboardItems?.count == 1 else { return false }
            return url.map { $0.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() } ?? isOfTest(file)
        }
    }

    @discardableResult
    private static func receive(_ what: String, from action: () async -> Void, _ matches: () -> Bool) async -> Bool {
        checkOwner()
        let before = board.changeCount
        isChanging = true
        await action()
        let deadline = ContinuousClock.now + .seconds(3)
        while board.changeCount == before || !matches(), ContinuousClock.now < deadline { await Driver.pause(0.02) }
        // An app can write in more than one step.
        await Driver.pause(0.1)
        let isRight = board.changeCount != before && matches()
        if isRight { checkOwner() }
        Driver.expect(isRight, what)
        return isRight
    }
}

/// Only sources that are already enabled are selected.
@MainActor
enum InputSource {
    private static var original: TISInputSource?

    private static func id(_ source: TISInputSource) -> String { string(source, kTISPropertyInputSourceID) ?? "" }

    private static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        TISGetInputSourceProperty(source, key).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
    }

    private static func flag(_ source: TISInputSource, _ key: CFString) -> Bool {
        TISGetInputSourceProperty(source, key).map { CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque($0).takeUnretainedValue()) } ?? false
    }

    private static var enabled: [TISInputSource] {
        (TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] ?? [])
            .filter { flag($0, kTISPropertyInputSourceIsEnabled) && flag($0, kTISPropertyInputSourceIsSelectCapable) }
    }

    /// Hiragana typed with Latin letters.
    static var japanese: String? {
        enabled.first { string($0, kTISPropertyInputModeID) == "com.apple.inputmethod.Japanese" && !id($0).contains("KanaTyping") }.map(id)
    }

    /// Where the letter keys give letters.
    static var latin: String {
        enabled.first { source in
            string(source, kTISPropertyInputSourceType) == kTISTypeKeyboardLayout as String && flag(source, kTISPropertyInputSourceIsASCIICapable)
                && ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(id(source))
        }.map(id) ?? ""
    }

    static func save() { original = TISCopyCurrentKeyboardInputSource().takeRetainedValue() }
    static var saved: String { original.map(id) ?? latin }

    static func restore() -> Bool {
        guard let original else { return true }
        // Even if it seems to be selected: this process can be late in seeing what another one has selected.
        TISSelectInputSource(original)
        return id(TISCopyCurrentKeyboardInputSource().takeRetainedValue()) == id(original)
    }
}

// MARK: - Apps

/// A test app that writes a JSON object per line and takes commands.
@MainActor
final class App {
    let url: URL
    let id: String
    private let log: URL

    init(_ url: URL, name: String) {
        self.url = url
        id = Bundle(url: url)?.bundleIdentifier ?? ""
        log = Driver.record.appendingPathComponent(name + ".jsonl")
    }

    var running: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: id).first }
    var pid: pid_t? { running?.processIdentifier }

    private lazy var handle = try? FileHandle(forReadingFrom: log)
    private var rest = Data()
    private var read: [[String: Any]] = []

    /// Everything the app has written so far.
    var events: [[String: Any]] {
        guard let new = try? handle?.readToEnd() else { return read }
        rest.append(new)
        while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
            if let event = (try? JSONSerialization.jsonObject(with: rest[..<end])) as? [String: Any] { read.append(event) }
            rest = Data(rest[(end + 1)...])
        }
        return read
    }

    func events(_ name: String, from count: Int = 0) -> [[String: Any]] {
        events.dropFirst(count).filter { $0["event"] as? String == name }
    }

    func last(_ name: String, from count: Int = 0) -> [String: Any]? { events(name, from: count).last }

    /// The middle of the text field.
    var center: CGPoint {
        let ready = last("ready")
        return CGPoint(x: ready?["x"] as? Double ?? 0, y: ready?["y"] as? Double ?? 0)
    }

    /// Only the text field comes to the front.
    func launch(_ arguments: [String] = []) throws {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = (self === Driver.product ? ["-g"] : []) + ["-n", "--stdout", log.path, url.path, "--args"] + arguments
        try open.run()
        open.waitUntilExit()
        if open.terminationStatus != 0 { throw CocoaError(.executableLoad) }
    }

    @discardableResult
    func command(_ text: String) async -> [String: Any] {
        let count = events.count
        DistributedNotificationCenter.default().postNotificationName(
            .init(id + ".command"), object: text, userInfo: nil, deliverImmediately: true)
        await Driver.until("コマンド \(text) の応答") { last("state", from: count) != nil }
        return last("state", from: count) ?? [:]
    }
}
