import AppKit

/// Starts and quits like the product, with its cats and its storage, but without any window. Without the sandbox it stands
/// for the other apps: the Finder that hands over originals, and an editor that saves one.
@main
enum Workspaces {
    @MainActor
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments[0] {
        case "hand":
            let board = NSPasteboard(name: .init(arguments[1]))
            board.clearContents()
            guard board.writeObjects(arguments.dropFirst(2).map { URL(fileURLWithPath: $0) as NSURL }) else { exit(1) }
            print("ready")
            fflush(stdout)
            // Once its writer has quit, a pasteboard cannot extend sandbox access (verification.md §44).
            _ = readLine()
        case "date":
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: arguments[1])
        case "save":
            // As NSDocument and most editors do it.
            let url = URL(fileURLWithPath: arguments[1])
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            let draft = folder.appendingPathComponent(url.lastPathComponent)
            try Data(arguments[2].utf8).write(to: draft)
            var error: NSError?
            var saved: Result<URL?, Error>?
            NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { target in
                saved = Result { try FileManager.default.replaceItemAt(target, withItemAt: draft) }
            }
            if let error { throw error }
            guard let saved else { fatalError("保存を開始できません") }
            _ = try saved.get()
            try FileManager.default.removeItem(at: folder)
        default:
            try await run(arguments)
        }
    }

    private struct Shown: Encodable {
        struct Item: Encodable { let name: String, problem: String?, text: String? }
        struct Cat: Encodable { let name: String, items: [Item], path: String }
        let current: String, cats: [Cat], resting: [String]
        var couldReadWhileResting: Bool?
    }

    /// A thousand originals take longer than the shelf waits for them.
    @MainActor
    private static func settle(_ controller: WorkspaceController) async throws {
        guard controller.cats.contains(where: { $0.shelf.items.count > 100 }) else { return }
        for _ in 0..<200 where controller.cats.contains(where: { $0.shelf.items.contains { $0.problem == .unanswered } }) {
            try await Task.sleep(for: .milliseconds(100))
        }
        controller.cats.forEach { $0.shelf.refreshFiles() }
        try await Task.sleep(for: .seconds(2))
    }

    @MainActor
    private static func run(_ arguments: [String]) async throws {
        guard let container = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"], container == Bundle.main.bundleIdentifier
        else { fatalError("専用のコンテナで動かしてください") }
        let storage = try TemporaryStorage()
        storage.removeAll()
        let controller = WorkspaceController(storage: storage, store: try WorkspaceStore())
        var couldReadWhileResting: Bool?
        switch arguments[0] {
        case "register":
            for name in arguments.dropFirst() {
                let board = NSPasteboard(name: .init(name))
                controller.use(controller.hand)
                guard controller.hand.receive(board) else { fatalError("\(name) を置けません") }
                let text = NSPasteboard.withUniqueName()
                text.setString("メモ", forType: .string)
                guard controller.hand.receive(text) else { fatalError("メモを置けません") }
                text.releaseGlobally()
                _ = controller.hand.shelf.refreshedItems(controller.hand.shelf.items.map(\.id))
                guard let cat = controller.register() else { fatalError("\(name) を作業場にできません") }
                cat.rename(name)
            }
            // Left at hand, this one does not come back.
            controller.hand.shelf.append([.generated(try storage.write(Data("手元".utf8), named: "手元.txt"), .text)])
        case "rest": controller.rest(controller.cats[1])
        case "undo":
            let cat = controller.current
            let url = URL(fileURLWithPath: arguments[1])
            // Remove an original whose bookmark has already granted access.
            let item = cat.shelf.items[0]
            guard cat.shelf.refreshedItem(id: item.id)?.isAvailable == true, (try? Data(contentsOf: url)) != nil
            else { fatalError("原本を読み取れません") }
            cat.remove([item.id])
            controller.rest(cat)
            couldReadWhileResting = (try? Data(contentsOf: url)) != nil
            controller.wake(cat.id)
            cat.undoRemoval()
        case "wake": controller.wake(controller.resting[0].workspace.id)
        case "crowd":
            // Each of them fits, but not both.
            for name in arguments[1...2] {
                controller.use(controller.hand)
                guard controller.hand.receive(NSPasteboard(name: .init(name))), let cat = controller.register()
                else { fatalError("\(name) を作業場にできません") }
                cat.rename(name)
                try await settle(controller)
                controller.rest(cat)
            }
            for name in arguments[1...2] { controller.wake(controller.resting.first { $0.workspace.name == name }!.workspace.id) }
        case "relieve":
            try await settle(controller)
            controller.rest(controller.cats[1])
        case "copy-opened":
            let source = controller.cats[1]
            let hand = controller.hand
            guard let item = source.shelf.items.first(where: { $0.name == arguments[1] }),
                  let opened = source.shelf.refreshedItem(id: item.id)?.original else { fatalError("原本がありません") }
            source.shelf.observeSaves(of: opened)
            guard controller.transfer(.copy([.file(opened)]), from: source, to: hand) else { fatalError("手元に追加できません") }
            // Let another process save, keeping the main actor free to answer the file coordinator.
            FileHandle.standardOutput.write(Data("ready\n".utf8))
            for _ in 0..<100 {
                if hand.shelf.items.first?.identity != opened.identity,
                   source.shelf.items.first(where: { $0.id == opened.id })?.identity != opened.identity { break }
                try await Task.sleep(for: .milliseconds(100))
            }
        case "copy":
            let source = controller.current
            let items = source.shelf.refreshedItems(source.shelf.items.map(\.id))
            guard let target = controller.register(),
                  controller.transfer(.copy(items), from: source, to: target),
                  controller.transfer(.copy(items.filter { $0.original != nil }), from: source, to: target),
                  controller.rest(source) else { fatalError("別の猫にも置けません") }
            target.rename(arguments[1])
        case "finish-copy":
            let target = controller.current
            guard let source = controller.wake(controller.resting[0].workspace.id) else { fatalError("元の猫がいません") }
            try await settle(controller)
            target.clear()
            guard controller.delete(target), controller.current === source else { fatalError("追加先を片付けられません") }
        case "move":
            // By way of the hand, where nothing is written down.
            let source = controller.current
            for (from, to) in [(source, controller.hand), (controller.hand, controller.cats[1])] {
                let items = from.shelf.refreshedItems(from.shelf.items.map(\.id))
                let left = items.filter { !$0.isAvailable }.map(\.id)
                guard controller.transfer(.move(items.filter(\.isAvailable)), from: from, to: to), from.shelf.items.map(\.id) == left
                else { fatalError("\(from.name) から \(to.name) へ移せません") }
            }
        case "forget":
            for cat in controller.cats.dropFirst() {
                cat.clear()
                controller.delete(cat)
            }
        default: break
        }
        // Several changes are written together a moment later.
        try await Task.sleep(for: .seconds(1))
        try await settle(controller)
        let cats = controller.cats.map { cat in
            Shown.Cat(name: cat.name, items: cat.shelf.refreshedItems(cat.shelf.items.map(\.id)).map { item in
                Shown.Item(name: item.url.lastPathComponent, problem: item.problem.map { "\($0)" },
                           text: item.isAvailable ? try? String(contentsOf: item.url, encoding: .utf8) : nil)
            }, path: cat.storage.root.path)
        }
        if arguments[0] == "rest" {
            couldReadWhileResting = (try? Data(contentsOf: URL(fileURLWithPath: arguments[1]))) != nil
        }
        let shown = Shown(current: controller.current.name, cats: cats, resting: controller.resting.map(\.workspace.name),
                          couldReadWhileResting: couldReadWhileResting)
        FileHandle.standardOutput.write(try JSONEncoder().encode(shown) + Data("\n".utf8))
        guard readLine() != nil else { return }
        controller.finish()
        storage.removeAll()
    }
}
