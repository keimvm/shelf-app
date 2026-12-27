import Foundation

/// Does file work off the main thread, one piece at a time on each disk or server.
///
/// A server that stops answering can hold a thread for minutes (verification.md §46). It then holds up only its own files.
/// The path of a single file works as a volume too.
@MainActor final class VolumeQueues {
    private static let responseTimeout: TimeInterval = 1
    var onUnresponsive: ((String) -> Void)?

    struct Work<Output: Sendable> {
        let volume: String
        fileprivate let started: TimeInterval
        fileprivate let completion: DispatchGroup
        fileprivate let output: Box<Output>
    }

    /// The queue writes it once. It is read only after the work item is done.
    fileprivate final class Box<Value>: @unchecked Sendable {
        var value: Value?
    }

    private var queues: [String: DispatchQueue] = [:]
    /// Answers still to be taken on the main queue, including work that has already finished.
    private var pending: [String: [(started: TimeInterval, completion: DispatchGroup)]] = [:]
    private let clock: MainClock

    init(clock: MainClock = MainClock()) {
        self.clock = clock
    }

    var hasPendingAnswers: Bool { !pending.isEmpty }
    func hasPendingAnswer(_ volume: String) -> Bool { pending[volume] != nil }

    func isUnresponsive(_ volume: String) -> Bool {
        guard let work = pending[volume] else { return false }
        let now = clock.now()
        // The main thread may have been waiting for a different disk while this one answered.
        return work.contains { now - $0.started >= Self.responseTimeout && $0.completion.wait(timeout: .now()) == .timedOut }
    }

    /// Returns nil if the volume has not answered earlier work for a second. One that is only slow can get more.
    func start<Output: Sendable>(on volume: String, _ work: @escaping @Sendable () -> Output) -> Work<Output>? {
        guard !isUnresponsive(volume) else { return nil }
        let now = clock.now()
        let queue = queues[volume] ?? Self.makeQueue()
        queues[volume] = queue
        let output = Box<Output>()
        // Both the warning and later operations can check the group again after a bounded wait.
        let completion = DispatchGroup()
        queue.async(group: completion) { output.value = work() }
        return Work(volume: volume, started: now, completion: completion, output: output)
    }

    /// Waits until `deadline` at most. Work that is not done by then goes to `otherwise`.
    func finish<Output: Sendable>(_ work: Work<Output>, by deadline: DispatchTime,
                                  otherwise: @escaping @MainActor (Output) -> Void) -> Output? {
        if work.completion.wait(timeout: deadline) == .success { return work.output.value }
        whenReady(work, otherwise)
        return nil
    }

    /// Take the answer on the main queue, even if it is already there.
    func whenReady<Output: Sendable>(_ work: Work<Output>, _ receive: @escaping @MainActor (Output) -> Void) {
        let (volume, completion, output) = (work.volume, work.completion, work.output)
        pending[volume, default: []].append((work.started, completion))
        // An action can already have spent part or all of this time waiting for its answer.
        let remaining = work.started + Self.responseTimeout - clock.now()
        let warning = clock.after(max(0, remaining)) { [weak self] in
            guard let self, isUnresponsive(volume) else { return }
            onUnresponsive?(volume)
        }
        completion.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                warning.cancel()
                self?.pending[volume]?.removeAll { $0.completion === completion }
                if self?.pending[volume]?.isEmpty == true { self?.pending[volume] = nil }
                if let value = output.value { receive(value) }
            }
        }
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
