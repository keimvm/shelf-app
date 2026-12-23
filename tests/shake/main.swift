import AppKit

let app = NSApplication.shared
let arguments = CommandLine.arguments.dropFirst()

switch arguments.first {
case "observe":
    observe()
case "record", "rehearse":
    measure(into: URL(fileURLWithPath: arguments.last!), rehearsing: arguments.first == "rehearse")
case "exercise":
    try exercise(URL(fileURLWithPath: arguments.last!))
case "snapshot":
    try snapshot(URL(fileURLWithPath: arguments.last!, isDirectory: true))
default:
    fatalError("run tests/shake/run.py")
}

/// Prints a line of JSON for each drag in another app, until standard input closes.
@MainActor
func observe() {
    app.setActivationPolicy(.prohibited)
    let pasteboard = NSPasteboard(name: .drag)
    let observer = Observer { pasteboard.changeCount }
    observer.onMovement = { movement in
        let line = try! JSONEncoder().encode(movement) + Data("\n".utf8)
        try! FileHandle.standardOutput.write(contentsOf: line)
    }
    observer.start()
    Thread.detachNewThread {
        while readLine() != nil {}
        exit(0)
    }
    withExtendedLifetime(observer) { app.run() }
}

@MainActor
func measure(into file: URL, rehearsing: Bool) {
    app.setActivationPolicy(.regular)
    let measuring = MeasuringWindow(session: Session(file: file))

    // A separate process, so that it sees the card the way Okineko sees a file of another app.
    let process = Process()
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["observe"]
    let (input, output) = (Pipe(), Pipe())
    process.standardInput = input
    process.standardOutput = output
    try! process.run()
    Task {
        do {
            for try await line in output.fileHandleForReading.bytes.lines {
                measuring.observed(try JSONDecoder().decode(Movement.self, from: Data(line.utf8)))
            }
        } catch {
            print(error)
        }
        // The process lives as long as `input` stays open, so it must have failed.
        print("動きを記録するプロセスが終了しました。保存済みの記録は残っています。")
        exit(1)
    }

    let rehearsal = rehearsing ? Rehearsal(measuring) : nil
    measuring.open()
    rehearsal?.start()
    withExtendedLifetime((input, rehearsal)) { app.run() }
}

/// Follows made-up events through everything but AppKit, for the check that needs no display.
@MainActor
func exercise(_ file: URL) throws {
    try retryAfterWriteFailure()
    let session = Session(file: file)
    var changeCount = 0
    let observer = Observer { changeCount }
    var reported: [Movement] = []
    observer.onMovement = { reported.append($0) }
    var time = 1000.123456789

    func drag(_ operation: Operation, moving: Bool = false) {
        observer.handle(.down, at: .zero, time: time)
        for step in 0..<120 {
            time += 1.0 / 120
            // The pasteboard changes a few points into a drag, and never while a window is moved.
            if step == 3, !moving { changeCount += 1 }
            let swing = operation == .shake ? 60 * sin(Double(step) / 120 * 10 * .pi) : Double(step) * 5
            observer.handle(.dragged, at: CGPoint(x: 100 + swing / 3, y: 200.3 + swing), time: time)
        }
        observer.handle(.up, at: .zero, time: time)
    }

    drag(.shake, moving: true)
    guard reported.isEmpty else { fatalError("recorded a press that was not a drag") }
    for device in [Device.trackpad, .mouse] {
        session.begin(with: device)
        while let operation = session.operation {
            // Leaves the mouse half way, after making one of its trials twice.
            if device == .mouse, session.step == 7 { break }
            drag(operation)
            try session.record(reported.removeLast())
            if device == .mouse, session.step == 5 {
                try session.redo()
                drag(operation)
                try session.record(reported.removeLast())
            }
        }
    }
}

/// Make the destination unavailable for both a new trial and a redo, then retry each.
@MainActor
private func retryAfterWriteFailure() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let file = folder.appendingPathComponent("trials.jsonl")
    let session = Session(file: file)
    let movement = Movement(points: [], displays: [])
    do {
        try session.record(movement)
        fatalError("saved to a missing folder")
    } catch {
        precondition(session.trials.isEmpty && !session.canRedo && session.step == 0)
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try session.record(movement)
    precondition(session.trials.count == 1 && session.step == 1)
    let saved = folder.appendingPathExtension("saved")
    try FileManager.default.moveItem(at: folder, to: saved)
    do {
        try session.redo()
        fatalError("saved to a missing folder")
    } catch {
        precondition(session.trials.count == 1 && session.canRedo && session.step == 1)
    }
    try FileManager.default.moveItem(at: saved, to: folder)
    try session.redo()
    let data = try Data(contentsOf: file)
    precondition(session.trials.isEmpty && session.step == 0 && data.isEmpty)
    try FileManager.default.removeItem(at: folder)
}

/// Draws the window without showing it.
@MainActor
func snapshot(_ folder: URL) throws {
    let session = Session(file: folder.appendingPathComponent("trials.jsonl"))
    let measuring = MeasuringWindow(session: session)
    let content = measuring.window.contentView!

    func save(_ name: String) throws {
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            measuring.window.appearance = NSAppearance(named: appearance)
            content.layoutSubtreeIfNeeded()
            let image = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            measuring.window.appearance!.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
                NSColor.windowBackgroundColor.setFill()
                content.bounds.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            content.cacheDisplay(in: content.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("\(name)-\(suffix).png"))
        }
    }

    try save("0-start")
    measuring.begin(with: .threeFinger)
    var saved: Set<Operation> = []
    while let operation = session.operation {
        if saved.insert(operation).inserted { try save("\(saved.count)-\(operation.rawValue)") }
        try session.record(Movement(points: [], displays: []))
        measuring.refresh()
    }
    try save("8-next")
}
