import AppKit

extension FileHandle {
    func tracedRead(upToCount count: Int) throws -> Data? {
        var info = stat()
        precondition(fstat(fileDescriptor, &info) == 0)
        MainActor.assumeIsolated { Panel.reads.append(info.st_ino) }
        return try read(upToCount: count)
    }
}

@main @MainActor
enum Panel {
    static var reads: [ino_t] = []

    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let id = Bundle.main.bundleIdentifier!
        precondition(id.hasPrefix("dev.keimvm.MarkdownSpike.") && NSHomeDirectory().contains("/Containers/\(id)/Data"))
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let fm = FileManager.default
        let token = UUID(uuidString: CommandLine.arguments[2])!.uuidString
        let root = fm.temporaryDirectory.appendingPathComponent("Markdown-" + token)
        let board = NSPasteboard(name: .init("Markdown." + token))
        let code = "<pre>\n```\n</pre>\n"
        let files = (0..<98).map { root.appendingPathComponent("sample\($0).html") }
        if CommandLine.arguments[1] == "seed" {
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            for (index, file) in files.enumerated() {
                try Data((index == 0 ? code : "UNSELECTED").utf8).write(to: file)
            }
            board.clearContents()
            precondition(board.writeObjects(files as [NSURL]))
            return
        }
        defer { board.releaseGlobally() }
        let controller = ShelfController(storage: TemporaryStorage(root: root.appendingPathComponent("generated")))
        let shelf = controller.shelf
        controller.show(near: CGPoint(x: 160, y: 460))
        let view = controller.viewController!.view
        let drop = view.subviews.compactMap { $0 as? ShelfDropView }.first!

        let quote = "行頭から引用\r\n\r\n末尾に絵文字 🐈\n"
        let source = "https://example.org/source?a=1&b=2"
        precondition(drop.onDrop!(board) && shelf.items.map(\.name) == files.map(\.lastPathComponent))
        for (value, type) in [(quote, NSPasteboard.PasteboardType.string), (source, .URL)] {
            board.clearContents()
            precondition(board.setString(value, forType: type) && drop.onDrop!(board))
        }
        view.layoutSubtreeIfNeeded()
        precondition(controller.isVisible && shelf.items.count == 100 && reads.isEmpty)
        let indices = [98, 99, 0]
        let ids = indices.map { shelf.items[$0].id }
        func check(_ name: String) {
            reads.removeAll()
            let preview = shelf.markdown(for: ids)
            precondition(preview.ids == ids && preview.omissions.isEmpty)
            let expected = indices.map { index in
                var info = stat()
                precondition(lstat(shelf.items[index].url.path, &info) == 0)
                return info.st_ino
            }
            let outside = reads.filter { !expected.contains($0) }
            print("items=\(shelf.items.count) selected=\(ids.count) reads=\(reads.count) outside=\(outside.count) name=\(name)")
            precondition(Set(expected).count == ids.count && reads == expected)
            let body = preview.body
            guard let q = body.range(of: quote), let s = body.range(of: source),
                  let f = body.range(of: name), let c = body.range(of: code) else {
                fatalError("Missing material")
            }
            precondition(q.upperBound <= s.lowerBound && s.upperBound <= f.lowerBound && f.upperBound <= c.lowerBound)
            precondition(!body.contains("UNSELECTED") && !body.contains("REPLACEMENT"))
            print(body)
        }
        check("sample0.html")
        let moved = root.appendingPathComponent("renamed.html")
        try fm.moveItem(at: files[0], to: moved)
        try Data("REPLACEMENT".utf8).write(to: files[0])
        check("renamed.html")
        try await Task.sleep(for: .milliseconds(300))
        precondition(controller.isVisible && view.window?.isKeyWindow == false)
        precondition(front != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
        controller.clear()
        let original = try Data(contentsOf: moved)
        let replacement = try Data(contentsOf: files[0])
        precondition(original == Data(code.utf8) && replacement == Data("REPLACEMENT".utf8))
        try fm.removeItem(at: root)
        print("PASS originals unchanged, non-key panel, same frontmost app")
    }
}
