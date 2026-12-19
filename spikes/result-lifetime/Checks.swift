import AppKit

func page(_ number: Int) -> Data {
    Data("""
    <!doctype html><meta charset="utf-8"><title>Shelf result #\(number)</title>
    <h1>Shelf result #\(number)</h1><p id="timestamp"></p>
    <script>document.getElementById("timestamp").textContent = "Loaded " + new Date().toISOString()</script>
    """.utf8)
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
    if try !condition() { throw Failure(label) }
}

func log(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

var fm: FileManager { .default }

func inventory(_ root: URL) throws -> [Int] {
    let contents: [URL]
    do {
        contents = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
        return []
    }
    return try contents.flatMap { url -> [Int] in
        let attributes = try fm.attributesOfItem(atPath: url.path)
        switch attributes[.type] as? FileAttributeType {
        case .typeDirectory: return try inventory(url)
        case .typeRegular:
            guard let size = attributes[.size] as? Int else { throw Failure("missing size: \(url)") }
            return [size]
        default: throw Failure("unexpected entry \(url)")
        }
    }.sorted()
}

func measure(_ root: URL, _ label: String, _ sizes: [Int]) throws {
    let actual = try inventory(root)
    log("\(label): \(actual.count) files, \(actual.reduce(0, +)) B")
    try check(actual == sizes.sorted(), "\(label): \(actual) expected \(sizes)")
}

func expectMissing(_ url: URL) throws {
    do {
        _ = try Data(contentsOf: url)
        throw Failure("unexpected read: \(url)")
    } catch CocoaError.fileReadNoSuchFile {}
}

@MainActor
func current(_ root: URL) async throws {
    let storage = TemporaryStorage(root: root)
    let controller = ShelfController(storage: storage)
    let bytes = page(1)
    let file = try storage.write(bytes, named: "index.html")
    controller.shelf.append([.generated(file, .text)])
    try measure(root, "main before", [bytes.count])
    let url = try receive(file)
    let reader = try FileHandle(forReadingFrom: url)
    let prefix = try reader.read(upToCount: 32)
    try check(prefix == bytes.prefix(32), "initial read")
    let start = ContinuousClock.now
    controller.remove([file.id], keepingFilesFor: ShelfController.temporaryFilesGrace)
    try check(controller.shelf.items.isEmpty, "main did not remove item")
    try await Task.sleep(until: start + .seconds(29), tolerance: .milliseconds(10), clock: .continuous)
    try check(try Data(contentsOf: url) == bytes, "early cleanup")
    log("main reopen at \(start.duration(to: .now)): OK")
    try await Task.sleep(until: start + .seconds(32), tolerance: .milliseconds(10), clock: .continuous)
    try expectMissing(url)
    try check(try reader.readToEnd() == bytes.dropFirst(32), "open handle lost bytes")
    try reader.close()
    try measure(root, "main at \(start.duration(to: .now)), reopen failed, open handle intact", [])
    for phase in ["quit", "launch"] {
        let next = try storage.write(bytes, named: "index.html")
        controller.shelf.append([.generated(next, .text)])
        controller.remove([next.id], keepingFilesFor: ShelfController.temporaryFilesGrace)
        let cleaner = phase == "quit" ? storage : TemporaryStorage(root: root)
        cleaner.removeAll()
        try expectMissing(next.url)
        try measure(root, "main \(phase) before 30 s", [])
    }
}

@main @MainActor
struct Checks {
    static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count >= 2, args.count == (["interrupt", "recover"].contains(args[1]) ? 3 : 2) else {
                throw Failure("run via run.sh")
            }
            let run = args.count == 3 ? UUID(uuidString: args[2]) : UUID()
            guard let run, let id = Bundle.main.bundleIdentifier, id.hasPrefix("dev.keimvm.ResultLifetime."),
                  fm.temporaryDirectory.pathComponents.contains(id) else { throw Failure("unexpected sandbox") }
            let work = fm.temporaryDirectory.appendingPathComponent(run.uuidString, isDirectory: true)
            log("\(args[1]) \(work.path)")
            if args[1] == "accept-only" {
                AcceptOnly.run()
                return
            }
            if args[1] == "receive" {
                try fm.createDirectory(at: work, withIntermediateDirectories: false)
                AcceptOnly.run(destination: work)
                return
            }
            if let mode = PanelMode(rawValue: args[1]) {
                try runPanel(mode, results: work.appendingPathComponent("Results"))
                return
            }
            if args[1] != "recover" {
                try fm.createDirectory(at: work, withIntermediateDirectories: false)
            }
            switch args[1] {
            case "current": try await current(work.appendingPathComponent("Shelves"))
            case "compare": try await compare(work)
            case "interrupt": try interrupt(work)
            case "recover": try recover(work)
            case "destinations": try checkDestinations(work)
            default: throw Failure("unknown command")
            }
            try fm.removeItem(at: work)
            log("PASS \(args[1])")
        } catch {
            log("FAIL \(error)")
            exit(1)
        }
    }
}
