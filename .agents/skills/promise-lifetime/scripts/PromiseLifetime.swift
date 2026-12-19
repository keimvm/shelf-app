import AppKit

private let names = ["A", "B"]

private enum Step: Hashable {
    case write(String), success(String), failure(String), remove(String), clear
}

// Enumerate provider and user actions independently of what Shelf actually keeps on disk.
// A failure may leave a partial file. Only a delivered item can be removed by the user.
private func schedules(after steps: [Step] = []) -> [[Step]] {
    var next: [Step] = []
    for name in names where !steps.contains(.success(name)) && !steps.contains(.failure(name)) {
        next.append(steps.contains(.write(name)) ? .success(name) : .write(name))
        next.append(.failure(name))
    }
    guard !next.isEmpty else { return [steps] }
    if !steps.contains(.clear),
       let item = names.first(where: { steps.contains(.success($0)) && !steps.contains(.remove($0)) }) {
        next += [.remove(item), .clear]
    }
    return next.flatMap { schedules(after: steps + [$0]) }
}

// Like FilePromiseTests, hold the provider callback until its turn in the schedule.
private final class Receiver: NSFilePromiseReceiver {
    private let promised: [String]
    private(set) var folder: URL?
    private var callback: ((URL, (any Error)?) -> Void)?

    init(_ promised: [String]) {
        self.promised = promised
        super.init()
    }

    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
        return nil
    }

    override var fileNames: [String] { folder == nil ? [] : promised }

    override func receivePromisedFiles(
        atDestination destinationDir: URL, options: [AnyHashable: Any] = [:],
        operationQueue: OperationQueue, reader: @escaping (URL, (any Error)?) -> Void
    ) {
        folder = destinationDir
        callback = reader
    }

    @MainActor
    func finish(_ url: URL, success: Bool, reader: InboundReader) async {
        await withCheckedContinuation { done in
            let previous = reader.onPendingFilesChanged
            reader.onPendingFilesChanged = {
                reader.onPendingFilesChanged = previous
                previous?()
                done.resume()
            }
            // On error the API leaves the URL unspecified.
            callback!(success ? url : folder!, success ? nil : CocoaError(.fileWriteUnknown))
        }
    }
}

@main @MainActor
private struct PromiseLifetime {
    static func check(_ steps: [Step], layout: [[String]], root: URL) async throws -> String? {
        let controller = ShelfController(storage: TemporaryStorage(root: root))
        let reader = controller.reader
        let receivers = layout.map(Receiver.init)
        guard reader.receivePromises(receivers, completion: { [shelf = controller.shelf] in shelf.append($0) }),
              receivers.allSatisfy({ $0.folder != nil }), reader.pendingFileCount == names.count else {
            throw CheckError.registration
        }

        func receiver(_ name: String) -> Receiver { receivers.first { $0.fileNames.contains(name) }! }
        func file(_ name: String) -> URL { receiver(name).folder!.appendingPathComponent(name) }

        var pending = Set(names)
        // A write stays protected until its failure or the user's explicit removal.
        var protected = Set<String>()
        for (index, step) in steps.enumerated() {
            switch step {
            case .write(let name):
                try Data(name.utf8).write(to: file(name))
                protected.insert(name)
            case .success(let name), .failure(let name):
                let success = step == .success(name)
                await receiver(name).finish(file(name), success: success, reader: reader)
                pending.remove(name)
                if !success { protected.remove(name) }
            case .remove(let name):
                controller.remove([file(name)], keepingFilesFor: 0)
                protected.remove(name)
            case .clear:
                controller.clear()
                protected.formIntersection(pending)
            }

            let trace = steps[...index].map { String(describing: $0) }.joined(separator: " → ")
            // A missed callback or missing shelf item would invalidate later user actions.
            guard reader.pendingFileCount == pending.count,
                  Set(controller.shelf.items.map(\.url)) == Set(protected.subtracting(pending).map(file)) else {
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
                if protected.contains(name) {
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
            guard traces.count == 74, Set(traces).count == 74 else { throw CheckError.incompleteEnumeration }
            let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            var total = 0, failures = 0
            var examples = Set<String>()
            for layout in [[["A"], ["B"]], [["A", "B"]]] {
                for steps in traces {
                    total += 1
                    let root = work.appendingPathComponent("drop-\(total)", isDirectory: true)
                    if let violation = try await check(steps, layout: layout, root: root) {
                        failures += 1
                        examples.insert("\(layout.count) receiver(s): \(violation)")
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
