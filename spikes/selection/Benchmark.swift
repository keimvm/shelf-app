import AppKit

@MainActor
func benchmark(mode: String, token: UUID) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(token.uuidString)
    let storage = TemporaryStorage(root: root)
    let board = NSPasteboard(name: .init("SelectionSpike." + token.uuidString))
    let names = (0..<100).map { String(format: "sample-%03d.txt", $0) }
    if mode == "seed" {
        let files = try names.map { try storage.write(Data($0.utf8), named: $0).url as NSURL }
        board.clearContents()
        precondition(board.writeObjects(files))
        print("seed pid=\(getpid()) count=\(files.count)")
        return
    }

    defer { board.releaseGlobally(); storage.removeAll() }
    let trials = [Trial(.current, size: ShelfController.size), Trial(.reorder, size: ShelfController.size)]
    print("measure pid=\(getpid())")
    for trial in trials {
        precondition(trial.drop.onDrop!(board))
        trial.view.view.layoutSubtreeIfNeeded()
        precondition(trial.shelf.items.map(\.name) == names)
        for item in trial.shelf.items {
            guard case .file(let reference) = item else { fatalError("not an original") }
            precondition(reference.bookmark != nil && reference.isAtKnownLocation)
            let data = try Data(contentsOf: item.url)
            precondition(data == Data(item.name.utf8))
        }
        trial.click(1)
        precondition(trial.orderedSelectionIDs.count == (trial.variant == .current ? 0 : 1))
    }

    let repeats = mode == "profile" ? 250 : 9
    var times = [[Double](), [Double]()]
    for run in 0...repeats {
        for (side, trial) in trials.enumerated() {
            try autoreleasepool {
                let origin = trial.origin(0)
                let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: trial.panel.windowNumber, context: nil,
                                                  eventNumber: 0, trackingNumber: 0, userData: nil)!
                let down = event(.leftMouseDown, in: origin)
                let drag = event(.leftMouseDragged, in: origin, dx: 4)
                let expected = trial.shelf.items[0]
                let before = trial.orderedSelectionIDs
                let start = DispatchTime.now().uptimeNanoseconds
                trial.view.mouseEntered(with: enter)
                origin.mouseDown(with: down)
                origin.mouseDragged(with: drag)
                let elapsed = Double(trial.started!.time - start) / 1_000_000
                trial.verifyDrag([expected])
                let data = try Data(contentsOf: expected.url)
                precondition(data == Data(names[0].utf8))
                precondition(trial.orderedSelectionIDs == before && trial.shelf.items.count == 100)
                if run != 0 { times[side].append(elapsed) }
            }
        }
    }
    guard mode == "bench" else { return }
    for (i, samples) in times.enumerated() {
        let sorted = samples.sorted()
        print("\(trials[i].variant) ms", samples.map { String(format: "%.4f", $0) }.joined(separator: " "))
        print(String(format: "median %.4f min %.4f max %.4f", sorted[4], sorted[0], sorted[8]))
    }
    let base = times[0].sorted()[4], change = times[1].sorted()[4] - base
    print(String(format: "delta %.4f ms (%+.2f%%), checked %d/side plus warmup", change, change * 100 / base, repeats))
    precondition(change <= 1 || change <= 0.2 * base, "regression exceeds #7 threshold")
}
