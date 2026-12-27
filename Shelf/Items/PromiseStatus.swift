import Foundation

/// How far the promised files have come since the shelf last waited for none.
struct PromiseStatus {
    enum Cause: Hashable {
        case notReceived, notSaved(WriteFailure)
    }

    struct Failure: Equatable {
        let cause: Cause
        var names: [String] = []
        /// Failed files that no announced name can be given to.
        var unnamed = 0
    }

    struct Loss: Error {
        let cause: Cause
        /// Nil when AppKit reported an error. The URL it passes along then names no file.
        var name: String?
    }

    typealias Outcome = Result<GeneratedFile, Loss>

    /// What one receiver announced. Several of its files can fail without saying which ones.
    private struct Request {
        let id: UUID
        /// The announced names that no file has arrived under.
        var names: [String]
        var pending: Int
        var failures: [Failure] = []

        mutating func add(_ loss: Loss) {
            let index = failures.firstIndex { $0.cause == loss.cause } ?? failures.endIndex
            if index == failures.endIndex { failures.append(Failure(cause: loss.cause)) }
            if let name = loss.name { failures[index].names.append(name) } else { failures[index].unnamed += 1 }
        }

        /// Once every file is accounted for, the names left over are those of the failed ones. If a file came
        /// under another name, or failures differ in their cause, the names stay unknown.
        mutating func nameTheRest() {
            let unnamed = failures.indices.filter { failures[$0].unnamed > 0 }
            guard pending == 0, unnamed.count == 1, failures[unnamed[0]].unnamed == names.count else { return }
            failures[unnamed[0]].names += names
            failures[unnamed[0]].unnamed = 0
            names = []
        }
    }

    private var requests: [Request] = []

    var pending: Int { requests.reduce(0) { $0 + $1.pending } }
    var failed: Int { requests.flatMap(\.failures).reduce(0) { $0 + $1.names.count + $1.unnamed } }

    /// The failures of the receivers that have finished, by cause. Until then a missing file may still arrive.
    var failures: [Failure] {
        requests.filter { $0.pending == 0 }.flatMap(\.failures).reduce(into: []) { result, failure in
            if let index = result.firstIndex(where: { $0.cause == failure.cause }) {
                result[index].names += failure.names
                result[index].unnamed += failure.unnamed
            } else {
                result.append(failure)
            }
        }
    }

    mutating func beginReceiving(_ id: UUID, names: [String]) {
        if pending == 0 { requests = [] }
        requests.append(Request(id: id, names: names, pending: max(1, names.count)))
    }

    /// Whether this callback accounted for a file the receiver was still expected to deliver.
    mutating func finishFile(of id: UUID, _ outcome: Outcome) -> Bool {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return false }
        let expected = requests[index].pending > 0
        if expected { requests[index].pending -= 1 }
        let name = switch outcome {
        case .success(let file): file.url.lastPathComponent
        case .failure(let loss): loss.name
        }
        if let name, let known = requests[index].names.firstIndex(of: name) {
            requests[index].names.remove(at: known)
        }
        if case .failure(let loss) = outcome { requests[index].add(loss) }
        requests[index].nameTheRest()
        return expected
    }
}
