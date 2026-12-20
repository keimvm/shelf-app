import AppKit
import os
import UniformTypeIdentifiers

enum HTMLFilename: String, CaseIterable, Sendable {
    case index = "index.html"
    case page = "page.html"
    case preview = "preview.html"
}

struct HTMLResult: Sendable {
    let name: String
    let data: Data

    init(text: String, filename: HTMLFilename = .index) {
        name = filename.rawValue
        data = Data(text.utf8)
    }

    fileprivate func write(to url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
    }
}

final class ResultTransfers: Sendable {
    struct Offer {
        let provider: NSFilePromiseProvider
        let end: @Sendable (NSDragOperation) -> Void
    }

    private enum Phase { case waiting, writing }
    private let phases = OSAllocatedUnfairLock(initialState: [UUID: Phase]())
    private let onChange: @MainActor @Sendable () -> Void

    init(onChange: @escaping @MainActor @Sendable () -> Void = {}) {
        self.onChange = onChange
    }

    var counts: (waiting: Int, writing: Int) {
        phases.withLock { phases in
            let waiting = phases.values.count { $0 == .waiting }
            return (waiting, phases.count - waiting)
        }
    }

    @MainActor func offer(_ html: HTMLResult) -> Offer {
        let promise = Promise(html: html, transfers: self)
        let provider = NSFilePromiseProvider(fileType: UTType.html.identifier, delegate: promise)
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
            phases = phases.filter { $0.value == .writing }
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

    private func notify() {
        // terminate(_:) can be waiting for a reply inside its modal run loop.
        RunLoop.main.perform(inModes: [.default, .modalPanel]) { [onChange] in
            MainActor.assumeIsolated { onChange() }
        }
    }

    private final class Promise: NSObject, NSFilePromiseProviderDelegate, Sendable {
        private static let writes = OperationQueue()
        let id = UUID()
        let html: HTMLResult
        let transfers: ResultTransfers

        init(html: HTMLResult, transfers: ResultTransfers) {
            self.html = html
            self.transfers = transfers
        }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
            html.name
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
            defer { transfers.transition(id, from: .writing, to: nil) }
            do {
                try html.write(to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}
