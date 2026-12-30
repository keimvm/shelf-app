import AppKit

/// Exercise the same entry point as ⌘V and read the saved bytes.
@MainActor
func checkPaste(_ sample: Sample, on board: NSPasteboard) throws -> Bool {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).noindex", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let result = InboundReader(storage: TemporaryStorage(root: root)).readPaste(board)
    let error: InboundReader.PasteError
    switch sample {
    case .text:
        guard case .success(.generated(let file, .text)) = result else { return false }
        return try Data(contentsOf: file.url) == Data(Sample.body.utf8)
    case .web:
        guard case .success(.generated(let file, .webURL)) = result else { return false }
        let link = try PropertyListSerialization.propertyList(from: Data(contentsOf: file.url), format: nil)
        return link as? [String: String] == ["URL": Sample.link]
    case .image:
        guard case .success(.generated(let file, .image)) = result, file.url.pathExtension == "png" else { return false }
        let image = NSBitmapImageRep(data: try Data(contentsOf: file.url))
        return image?.pixelsWide == Int(Sample.imageSize.width) && image?.pixelsHigh == Int(Sample.imageSize.height)
    case .empty: error = .empty
    case .unsupported: error = .unsupported
    case .noValue: error = .unavailable
    case .mixed, .promise, .missing, .sibling, .missingWeb, .separate: error = .file
    }
    return result == .failure(error) && !FileManager.default.fileExists(atPath: root.path)
}

@MainActor
func runTests() -> Bool {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let probe = Probe { board }
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        if !ok { failures += 1 }
        report("\(ok ? "PASS" : "FAIL") \(name) \(probe.summary)")
    }

    _ = probe.summary
    for _ in 0..<100 { probe.hover() }
    probe.select()
    let copied = probe.copyBody()
    check("summary-hover-select-copy", probe.moves == 100 && probe.selected &&
          copied && board.string(forType: .string) == Sample.body && probe.queries == 0)
    check("retry", probe.paste() == .text(Sample.body) && probe.paste() == .text(Sample.body) &&
          probe.accepted == 2 && probe.selected)

    func test(_ name: String, _ items: [NSPasteboardItem], _ expected: Input?, _ queries: Int) {
        let before = probe.accepted
        let reads = probe.queries
        precondition(write(items, to: board))
        let result = probe.paste()
        check(name, result == expected && probe.accepted == before + (expected == nil ? 0 : 1) &&
              probe.queries - reads == queries && probe.outside == 0 && probe.selected)
    }

    test("text", Sample.text.items, .text(Sample.body), 4)
    test("web-over-label", Sample.web.items, .web(Sample.link), 4)
    test("empty", [], nil, 1)
    test("empty-text", [item([.string: ""])], nil, 4)
    test("unavailable-text", Sample.noValue.items, nil, 4)
    // A live data provider cannot be passed through the short-lived Source process.
    precondition(write(Sample.noValue.items, to: board))
    check("product-unavailable-text", (try? checkPaste(.noValue, on: board)) == true)
    test("unsupported", Sample.unsupported.items, nil, 3)
    test("file", [item([.fileURL: Sample.file])], nil, 3)
    test("file-with-text", Sample.mixed.items, nil, 3)
    test("missing-file-with-text", Sample.missing.items, nil, 3)
    test("separate-items", Sample.separate.items, nil, 4)
    test("file-as-url", [item([.URL: Sample.file, .string: Sample.body])], nil, 4)
    test("non-web", [item([.URL: "mailto:test@example.invalid", .string: Sample.body])], nil, 4)
    test("missing-host", [item([.URL: "https:///bad", .string: Sample.body])], nil, 4)
    test("unknown-text", [item([.string: "other"])], nil, 4)
    for (i, type) in NSFilePromiseReceiver.readableDraggedTypes.enumerated() {
        test("promise-\(i)", [item([TypeID(type): "x", .string: Sample.body])], nil, 3)
    }
    check("no-outside-reads", probe.outside == 0)

    let control = Probe { board }
    board.clearContents()
    _ = control.read()
    check("outside-control=\(control.outside)", control.outside == 1 && control.queries == 1)
    func classify(_ name: String, _ types: [TypeID: String], _ expected: Input?) {
        precondition(write([item(types)], to: board))
        check(name, control.read() == expected)
    }
    classify("plain-link", [.string: Sample.link], .text(Sample.link))
    classify("file-as-text", [.string: Sample.file], nil)
    classify("http", [.URL: "http://example.invalid"], .web("http://example.invalid"))
    report("failures=\(failures) sandbox=\(sandboxed)")
    return failures == 0 && sandboxed
}
