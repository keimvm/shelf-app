import AppKit

@MainActor
func receive(_ file: GeneratedFile) throws -> URL {
    let item = NSDraggingItem(pasteboardWriter: file.url as NSURL)
    guard let writer = item.item as? NSPasteboardWriting,
          let value = writer.pasteboardPropertyList(forType: .fileURL) as? String, let url = URL(string: value),
          url.standardizedFileURL == file.url.standardizedFileURL else {
        throw Failure("unexpected dragging item URL")
    }
    return url
}

@MainActor
private func repeatDelivery(in root: URL, policy: Output.Policy) throws {
    let output = try Output(in: root, number: 1, policy: policy)
    let bytes = page(1)
    try measure(root, "\(policy) before", [bytes.count])
    var readers: [UUID] = []
    for _ in 1...10 {
        readers.append(try output.begin())
        let url = try receive(output.file)
        try check(try Data(contentsOf: url) == bytes, "wrong receiver bytes")
        try check(try inventory(root) == [bytes.count], "extra or missing copy")
    }
    try measure(root, "\(policy) after 10", [bytes.count])
    output.retire()
    let pending = policy == .whileCurrent ? [] : [bytes.count]
    try measure(root, "\(policy) retired, pending", pending)
    let last = readers.removeLast()
    for token in readers { try output.finish(token) }
    try check(try inventory(root) == pending, "cleanup before last release")
    try output.finish(last)
    try measure(root, "\(policy) released", [])
}

@MainActor
func compare(_ work: URL) async throws {
    let bytes = page(1)
    let results = work.appendingPathComponent("Results")
    let controls = work.appendingPathComponent("Controls")
    for round in 0...9 {
        log(round == 0 ? "warmup" : "round \(round)")
        let storage = TemporaryStorage(root: controls.appendingPathComponent(String(round)))
        let controller = ShelfController(storage: storage)
        let file = try storage.write(bytes, named: "index.html")
        controller.shelf.append([.generated(file, .text)])
        try measure(storage.root, "main before", [bytes.count])
        try check(try Data(contentsOf: receive(file)) == bytes, "main receiver bytes")
        controller.remove([file.id], keepingFilesFor: ShelfController.temporaryFilesGrace)
        try check(controller.shelf.items.isEmpty, "main unexpectedly reusable")
        try measure(storage.root, "main after 1", [bytes.count])
        for policy in [Output.Policy.whileCurrent, .untilFinished] {
            try repeatDelivery(in: results, policy: policy)
        }
    }

    let short = try Output(in: results, number: 1, policy: .whileCurrent)
    let held = try Output(in: results, number: 1)
    _ = try short.begin()
    let lost = try receive(short.file)
    let copy = try held.begin()
    let source = try receive(held.file)
    let reload = try held.begin()
    let other = try receive(held.file)
    let start = ContinuousClock.now
    let next = try Output(in: results, number: 2)
    try check(next.file.url != source && other == source, "reused path across conversions")
    short.retire()
    held.retire()
    try expectMissing(lost)
    try measure(results, "retired, two users pending + new result", [bytes.count, page(2).count])
    try check(try Data(contentsOf: next.file.url) == page(2), "replacement bytes")
    next.retire()
    try lifecycle(work)
    try await safety(work)
    try await Task.sleep(until: start + .seconds(32), tolerance: .milliseconds(10), clock: .continuous)
    try measure(controls, "main after grace, all rounds", [])
    try expectMissing(lost)
    let destination = work.appendingPathComponent("receiver.html")
    try fm.copyItem(at: source, to: destination)
    try check(try Data(contentsOf: destination) == bytes, "delayed copy")
    try held.finish(copy)
    try held.finish(copy)
    try measure(results, "copied at \(start.duration(to: .now)), reload pending", [bytes.count])
    try check(try Data(contentsOf: other) == bytes, "delayed reopen")
    try held.finish(reload)
    try expectMissing(source)
    try measure(results, "last user finished", [])
    try check(try Data(contentsOf: destination) == bytes, "copy after cleanup")
}

@MainActor
private func lifecycle(_ work: URL) throws {
    let results = work.appendingPathComponent("Events")
    let storage = TemporaryStorage(root: work.appendingPathComponent("Shelves"))
    let controller = ShelfController(storage: storage)
    enum Event: CaseIterable { case changeSelection, hide, remove, clear, quit }
    for event in Event.allCases {
        let material = try storage.write(page(1), named: "source.txt")
        controller.shelf.append([.generated(material, .text)])
        let output = try Output(in: results, number: 1)
        let cancelled = try output.begin()
        let retry = try output.begin()
        let url = try receive(output.file)
        try check(controller.shelf.items.map(\.id) == [material.id], "retry consumed source")
        switch event {
        case .hide:
            controller.hide()
            let again = try output.begin()
            try check(try receive(output.file) == url, "hidden result lost")
            try output.finish(again)
        case .changeSelection: output.retire()
        case .remove:
            controller.remove([material.id], keepingFilesFor: 0)
            output.retire()
        case .clear:
            controller.clear()
            output.retire()
        case .quit:
            output.retire()
            storage.removeAll()
            try Output.recover(in: results)
        }
        try check(try Data(contentsOf: url) == page(1), "lost retry during \(event)")
        try output.finish(retry)
        try check(try Data(contentsOf: url) == page(1), "unconfirmed cancellation")
        try output.finish(cancelled)
        if event == .hide {
            try check(try Data(contentsOf: url) == page(1), "hidden result expired")
            output.retire()
        }
        try expectMissing(url)
        controller.clear()
        log("\(event): retry intact, retired + both releases removed it")
    }
}

@MainActor
private func safety(_ work: URL) async throws {
    let root = work.appendingPathComponent("Safety")
    let inbox = TemporaryStorage(root: work.appendingPathComponent("Shelves"))
    let reader = InboundReader(storage: inbox)
    let receiver = DeferredPromiseReceiver(names: ["one.png"])
    guard reader.receivePromises([receiver], completion: { _ in }), let folder = receiver.folder else {
        throw Failure("missing receiving folder")
    }
    let sibling = try Output(in: root, number: 2)
    let active = try Output(in: root, number: 3)
    let token = try active.begin()
    active.retire()
    let extra = sibling.file.url.deletingLastPathComponent().appendingPathComponent("unrecorded")
    let original = Data("unowned".utf8)
    try original.write(to: extra, options: .withoutOverwriting)
    let replaced = try Output(in: root, number: 1)
    let linked = try Output(in: root, number: 1)
    let moved = work.appendingPathComponent("moved")
    try fm.moveItem(at: replaced.file.url, to: moved)
    try original.write(to: replaced.file.url, options: .withoutOverwriting)
    let target = work.appendingPathComponent("original")
    try fm.moveItem(at: linked.file.url, to: target)
    try fm.createSymbolicLink(at: linked.file.url, withDestinationURL: target)
    for output in [linked, replaced] {
        do {
            _ = try output.begin()
            throw Failure("substitute offered")
        } catch CocoaError.fileReadNoPermission {}
        output.retire()
    }
    inbox.removeAll()
    try Output.recover(in: root)
    try check(try Data(contentsOf: active.file.url) == page(3), "removed pending result")
    try active.finish(token)
    try expectMissing(active.file.url)
    try expectMissing(sibling.file.url)
    try check(try Data(contentsOf: extra) == original, "removed unrecorded file")
    try check(try Data(contentsOf: replaced.file.url) == original, "removed substitute")
    try check(try fm.destinationOfSymbolicLink(atPath: linked.file.url.path) == target.path, "removed link")
    for url in [moved, target] {
        try check(try Data(contentsOf: url) == page(1), "removed original")
    }
    try check(FileIdentity(folder)?.isDirectory == true, "lost receiving folder")
    let promised = try receiver.writeNextFile()
    await receiver.deliver(to: reader)
    try check(try Data(contentsOf: promised) == Data("promised contents".utf8), "delivery failed")
    inbox.removeAll()
    try expectMissing(promised)
    log("cleanup: substitute, link, originals, unrecorded file and pending drop intact")
}

@MainActor
func interrupt(_ work: URL) throws -> Never {
    let root = work.appendingPathComponent("Results")
    for i in 1...10 {
        let output = try Output(in: root, number: i)
        _ = try output.begin()
    }
    _ = try Output(in: root, number: 11)
    try measure(root, "before abrupt exit", (1...11).map { page($0).count })
    _exit(86)
}

@MainActor
func recover(_ work: URL) throws {
    let root = work.appendingPathComponent("Results")
    try Output.recover(in: root)
    try measure(root, "relaunch, 10 unconfirmed", (1...10).map { page($0).count })
    let folders = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    let files = try folders.map { try Data(contentsOf: $0.appendingPathComponent("index.html")) }
    try check(Set(files) == Set((1...10).map(page)), "lost pending result on restart")
}
