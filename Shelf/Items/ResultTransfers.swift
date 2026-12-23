import AppKit
import os
import UniformTypeIdentifiers

enum HTMLFilename: String, CaseIterable, Sendable {
    case index = "index.html"
    case page = "page.html"
    case preview = "preview.html"
}

struct FileResult: Sendable {
    let name: String
    let type: UTType
    let data: Data

    static func html(_ text: String, filename: HTMLFilename = .index) -> Self {
        Self(name: filename.rawValue, type: .html, data: Data(text.utf8))
    }

    static let zipName = "Okineko.zip"

    static func zip(_ data: Data) -> Self {
        Self(name: zipName, type: .zip, data: data)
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

    @MainActor func offer(_ result: FileResult) -> Offer {
        let promise = Promise(result: result, transfers: self)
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
        let result: FileResult
        let transfers: ResultTransfers

        init(result: FileResult, transfers: ResultTransfers) {
            self.result = result
            self.transfers = transfers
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
            defer { transfers.transition(id, from: .writing, to: nil) }
            do {
                try result.write(to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}
