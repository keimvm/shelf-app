import AppKit
import os
import UniformTypeIdentifiers

enum HTMLFilename: String, CaseIterable, Sendable {
    case index = "index.html"
    case page = "page.html"
    case preview = "preview.html"
}

struct FileResult: Sendable {
    /// Tells results apart that were made one after the other under the same name.
    var id = UUID()
    let name: String
    let type: UTType
    let data: Data

    static func html(_ text: String, filename: HTMLFilename = .index) -> Self {
        Self(name: filename.rawValue, type: .html, data: Data(text.utf8))
    }

    static let zipName = "Okineko.zip"

    static func zip(_ archive: ZIPArchive) -> Self {
        Self(id: archive.id, name: zipName, type: .zip, data: archive.data)
    }

    fileprivate func write(to url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        let identity = fstat(fd, &info) == 0 ? FileIdentity(info) : nil
        do {
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            // A cut-off page or archive looks complete in Finder, and blocks the next try at the same name.
            identity?.remove(at: url)
            throw error
        }
    }
}

final class ResultTransfers: Sendable {
    struct Offer {
        let provider: NSFilePromiseProvider
        let end: @Sendable (NSDragOperation) -> Void
    }

    /// A write that the receiver asked for and that did not finish. A cancelled drag or request is none.
    struct Failure: Identifiable, Sendable {
        let id = UUID()
        let resultID: UUID
        let name: String
        let reason: WriteFailure
    }

    private enum Phase { case waiting, writing, reportingFailure }
    private let phases = OSAllocatedUnfairLock(initialState: [UUID: Phase]())
    private let onChange: @MainActor @Sendable (Failure?) -> Void

    /// `onChange` runs whenever `counts` changed, with the failure if a write ended in one.
    init(onChange: @escaping @MainActor @Sendable (Failure?) -> Void = { _ in }) {
        self.onChange = onChange
    }

    var counts: (waiting: Int, writing: Int) {
        phases.withLock { phases in
            (phases.values.count { $0 == .waiting }, phases.values.count { $0 == .writing })
        }
    }

    /// A queued start notification can run after the write has already failed. Keep the transfer
    /// outstanding for quit until the main thread delivers that failure.
    var countsForTermination: (waiting: Int, writing: Int) {
        phases.withLock { phases in
            let waiting = phases.values.count { $0 == .waiting }
            return (waiting, phases.count - waiting)
        }
    }

    /// `onWrite` runs on the main thread after each write that was started, with its failure or nil.
    @MainActor func offer(_ result: FileResult, onWrite: @escaping @MainActor @Sendable (Failure?) -> Void = { _ in }) -> Offer {
        let promise = Promise(result: result, transfers: self, onWrite: onWrite)
        let provider = NSFilePromiseProvider(fileType: result.type.identifier, delegate: promise)
        provider.userInfo = promise // AppKit holds the delegate weakly.
        phases.withLock { $0[promise.id] = .waiting }
        notify()
        return Offer(provider: provider) { [self, id = promise.id] operation in
            // A successful drag can end before the receiver asks for the file.
            if !operation.contains(.copy) { transition(id, from: .waiting, to: nil) }
        }
    }

    func cancelWaiting() {
        let cancelled = phases.withLock { phases in
            let count = phases.count
            phases = phases.filter { $0.value != .waiting }
            return phases.count != count
        }
        if cancelled { notify() }
    }

    @discardableResult
    private func transition(_ id: UUID, from: Phase, to: Phase?) -> Bool {
        let changed = phases.withLock { phases in
            guard phases[id] == from else { return false }
            phases[id] = to
            return true
        }
        if changed { notify() }
        return changed
    }

    private func finishWriting(_ promise: Promise, _ failure: Failure?) {
        let id = promise.id
        phases.withLock { $0[id] = failure == nil ? nil : .reportingFailure }
        notify(failure) { [self, onWrite = promise.onWrite] in
            onWrite(failure)
            if failure != nil { phases.withLock { $0[id] = nil } }
        }
    }

    private func notify(_ failure: Failure? = nil, beforeChange: (@MainActor @Sendable () -> Void)? = nil) {
        // terminate(_:) can be waiting for a reply inside its modal run loop.
        RunLoop.main.perform(inModes: [.default, .modalPanel]) { [onChange] in
            MainActor.assumeIsolated {
                beforeChange?()
                onChange(failure)
            }
        }
    }

    private final class Promise: NSObject, NSFilePromiseProviderDelegate, Sendable {
        private static let writes = OperationQueue()
        private static let log = Logger(subsystem: "dev.keimvm.Shelf", category: "transfers")
        let id = UUID()
        let result: FileResult
        let transfers: ResultTransfers
        let onWrite: @MainActor @Sendable (Failure?) -> Void

        init(result: FileResult, transfers: ResultTransfers, onWrite: @escaping @MainActor @Sendable (Failure?) -> Void) {
            self.result = result
            self.transfers = transfers
            self.onWrite = onWrite
        }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
            result.name
        }

        // AppKit may request the queue from an XPC thread.
        nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
            Self.writes
        }

        nonisolated func filePromiseProvider(
            _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void
        ) {
            guard transfers.transition(id, from: .waiting, to: .writing) else {
                return completionHandler(CocoaError(.userCancelled))
            }
            var failure: Failure?
            defer { transfers.finishWriting(self, failure) }
            do {
                try result.write(to: url)
                completionHandler(nil)
            } catch {
                let cause = error as NSError
                Self.log.error("Could not write a result: \(cause.domain, privacy: .public) \(cause.code)")
                failure = Failure(resultID: result.id, name: result.name, reason: WriteFailure(error))
                completionHandler(error)
            }
        }
    }
}
