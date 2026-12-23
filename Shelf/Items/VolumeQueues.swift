import Foundation

/// Does file work off the main thread, one piece at a time on each disk or server.
///
/// A server that stops answering can hold a thread for minutes (verification.md §46). It then holds up only its own files.
/// The path of a single file works as a volume too.
@MainActor final class VolumeQueues {
    struct Work<Output: Sendable> {
        fileprivate let volume: String
        fileprivate let started: DispatchTime
        fileprivate let item: DispatchWorkItem
        fileprivate let output: Box<Output>
    }

    /// The queue writes it once. It is read only after the work item is done.
    fileprivate final class Box<Value>: @unchecked Sendable {
        var value: Value?
    }

    private var queues: [String: DispatchQueue] = [:]
    /// Volumes with work that was not done in time, since when, and how much of it is left.
    private var late: [String: (since: DispatchTime, count: Int)] = [:]

    func isLate(_ volume: String) -> Bool { late[volume] != nil }

    /// Returns nil if the volume has not answered earlier work for a second. One that is only slow can get more.
    func start<Output: Sendable>(on volume: String, _ work: @escaping @Sendable () -> Output) -> Work<Output>? {
        let now = DispatchTime.now()
        if let since = late[volume]?.since, now > since + .seconds(1) { return nil }
        let queue = queues[volume] ?? Self.makeQueue()
        queues[volume] = queue
        let output = Box<Output>()
        let item = DispatchWorkItem { @Sendable in output.value = work() }
        queue.async(execute: item)
        return Work(volume: volume, started: now, item: item, output: output)
    }

    /// Waits until `deadline` at most. Work that is not done by then goes to `otherwise`.
    func finish<Output: Sendable>(_ work: Work<Output>, by deadline: DispatchTime,
                                  otherwise: @escaping @MainActor (Output) -> Void) -> Output? {
        if work.item.wait(timeout: deadline) == .success { return work.output.value }
        late[work.volume] = (since: late[work.volume]?.since ?? work.started, count: (late[work.volume]?.count ?? 0) + 1)
        let (volume, output) = (work.volume, work.output)
        work.item.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                self?.late[volume]?.count -= 1
                if self?.late[volume]?.count == 0 { self?.late[volume] = nil }
                if let value = output.value { otherwise(value) }
            }
        }
        return nil
    }

    nonisolated static func makeQueue(qos: DispatchQoS = .userInteractive) -> DispatchQueue {
        DispatchQueue(label: "dev.keimvm.Shelf.files", qos: qos, autoreleaseFrequency: .workItem)
    }

    /// Finds the mount point from the table the system keeps, without asking the disk or server.
    nonisolated static func mountPoint(of url: URL) -> String {
        let path = url.path
        var table: [statfs] = Array(repeating: statfs(), count: max(0, Int(getfsstat(nil, 0, MNT_NOWAIT))))
        let count = getfsstat(&table, Int32(table.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        var longest = "/"
        for var volume in table.prefix(max(0, Int(count))) {
            let root = withUnsafeBytes(of: &volume.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if root.utf8.count > longest.utf8.count, path == root || path.hasPrefix(root + "/") { longest = root }
        }
        return longest
    }
}
