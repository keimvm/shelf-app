import AppKit

private let names = ["A", "B"]

private enum Step: Hashable {
    case write(String), success(String), failure(String), remove(String), clear, undo, expire

    var isDelivery: Bool {
        switch self {
        case .success, .failure: true
        default: false
        }
    }
}

/// What the user should find after some steps, regardless of what Shelf actually keeps.
private struct Expected {
    /// Delivered items on the shelf in the order of their arrival, and those the last removal can put back.
    var shelf: [String] = []
    var undoable: Set<String> = []
    var deleted: Set<String> = []
    private var arrivals: [String] = []

    init(after steps: some Sequence<Step>) {
        for step in steps {
            switch step {
            case .success(let name):
                arrivals.append(name)
                shelf.append(name)
            case .remove(let name): takeOff([name])
            case .clear: takeOff(Set(shelf))
            case .undo:
                shelf = arrivals.filter { shelf.contains($0) || undoable.contains($0) }
                undoable = []
            case .expire: takeOff([])
            case .write, .failure: break
            }
        }
    }

    private mutating func takeOff(_ names: Set<String>) {
        deleted.formUnion(undoable)
        undoable = names
        shelf.removeAll(where: names.contains)
    }
}

// Enumerate provider and user actions independently of what Shelf actually keeps on disk.
// A failure may leave a partial file. Only a delivered item can be removed by the user, and put back once.
private func schedules(after steps: [Step] = []) -> [[Step]] {
    var next: [Step] = []
    for name in names where !steps.contains(.success(name)) && !steps.contains(.failure(name)) {
        next.append(steps.contains(.write(name)) ? .success(name) : .write(name))
        next.append(.failure(name))
    }
    guard !next.isEmpty else { return [steps] }
    let expected = Expected(after: steps)
    if !steps.contains(.clear), !expected.shelf.isEmpty {
        next.append(.clear)
        if let item = names.first(where: { expected.shelf.contains($0) && !steps.contains(.remove($0)) }) {
            next.append(.remove(item))
        }
    }
    if !expected.undoable.isEmpty { next += [.undo, .expire].filter { !steps.contains($0) } }
    return next.flatMap { schedules(after: steps + [$0]) }
}

@main @MainActor
private struct PromiseLifetime {
    static func check(_ steps: [Step], layout: [[String]], root: URL, together: Bool) async throws -> String? {
        let cat = Cat(storage: TemporaryStorage(root: root))
        let reader = cat.reader
        let receivers = layout.map(DeferredPromiseReceiver.init)
        guard reader.receivePromises(receivers, completion: { [shelf = cat.shelf] in shelf.append($0) }),
              receivers.allSatisfy({ $0.folder != nil }), reader.pendingFileCount == names.count else {
            throw CheckError.registration
        }

        func receiver(_ name: String) -> DeferredPromiseReceiver { receivers.first { $0.fileNames.contains(name) }! }
        func file(_ name: String) -> URL { receiver(name).folder!.appendingPathComponent(name) }

        var pending = Set(names)
        var written = Set<String>()
        var updates = 0
        let previous = reader.onPendingFilesChanged
        reader.onPendingFilesChanged = {
            updates += 1
            previous?()
        }
        for (index, step) in steps.enumerated() {
            let trace = steps[...index].map { String(describing: $0) }.joined(separator: " → ")
            switch step {
            case .write(let name):
                try Data(name.utf8).write(to: file(name))
                written.insert(name)
            case .success(let name), .failure(let name):
                let error = step == .success(name) ? nil : CocoaError(.fileWriteUnknown)
                pending.remove(name)
                if together && !pending.isEmpty {
                    // No main-actor observation or user action between these two callbacks.
                    receiver(name).deliverNext(file(name), error: error)
                    continue
                }
                await receiver(name).deliver(file(name), to: reader, error: error)
                guard updates == (together ? 1 : names.count - pending.count) else {
                    throw CheckError.unexpectedState(trace)
                }
            case .remove(let name):
                let url = file(name)
                guard let item = cat.shelf.items.first(where: { $0.url == url }) else {
                    throw CheckError.unexpectedState(trace)
                }
                cat.remove([item.id])
            case .clear: cat.clear()
            case .undo: cat.undoRemoval()
            case .expire: cat.finishRemoval()
            }

            // A missed callback or missing shelf item would invalidate later user actions.
            let expected = Expected(after: steps[...index])
            guard reader.pendingFileCount == pending.count, cat.undoCount == expected.undoable.count,
                  cat.shelf.items.map(\.url) == expected.shelf.map(file) else {
                throw CheckError.unexpectedState(trace)
            }
            for name in names {
                if pending.contains(name) {
                    var directory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: receiver(name).folder!.path, isDirectory: &directory),
                          directory.boolValue else {
                        return "\(trace) — destination missing while \(name) is pending"
                    }
                }
                if expected.deleted.contains(name) {
                    if FileManager.default.fileExists(atPath: file(name).path) { return "\(trace) — file \(name) left behind" }
                } else if written.contains(name) {
                    guard FileManager.default.fileExists(atPath: file(name).path),
                          try Data(contentsOf: file(name)) == Data(name.utf8) else {
                        return "\(trace) — file \(name) lost or changed"
                    }
                }
            }
        }
        return nil
    }

    enum CheckError: Error { case registration, unexpectedState(String), incompleteEnumeration }

    static func main() async {
        // A missing pending-count notification must not leave the checker suspended.
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
            print("Check incomplete: timed out waiting for the schedule to finish")
            exit(2)
        }
        do {
            let traces = schedules()
            let adjacent = traces.filter { $0.suffix(2).allSatisfy(\.isDelivery) }
            guard traces.count == 218, Set(traces).count == 218, adjacent.count == 26 else {
                throw CheckError.incompleteEnumeration
            }
            let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            var total = 0, failures = 0
            var examples = Set<String>()
            for layout in [[["A"], ["B"]], [["A", "B"]]] {
                for (together, cases) in [(false, traces), (true, adjacent)] {
                    for steps in cases {
                        total += 1
                        let root = work.appendingPathComponent("drop-\(total)", isDirectory: true)
                        if let violation = try await check(steps, layout: layout, root: root, together: together) {
                            failures += 1
                            let mode = together ? "together" : "separate"
                            examples.insert("\(layout.count) receiver(s), \(mode): \(violation)")
                        }
                    }
                }
            }
            print("\(total) schedules, \(failures) failed, \(examples.count) distinct failing prefixes")
            for example in examples.sorted() { print(example) }
            if failures > 0 { exit(1) }
        } catch {
            print("Check incomplete: \(error)")
            exit(2)
        }
    }
}
