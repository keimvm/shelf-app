import AppKit
#if canImport(Shelf)
@testable import Shelf
#endif

/// Holds deliveries until the test releases them, including multiple files from one legacy promise.
final class DeferredPromiseReceiver: NSFilePromiseReceiver {
    private let names: [String]
    private(set) var folder: URL?
    private var callback: ((URL, (any Error)?) -> Void)?
    private var nextFile = 0

    init(names: [String]) {
        self.names = names
        super.init()
    }

    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
        return nil
    }

    override var fileNames: [String] { folder == nil ? [] : names }

    override func receivePromisedFiles(
        atDestination destinationDir: URL, options: [AnyHashable: Any] = [:],
        operationQueue: OperationQueue, reader: @escaping (URL, (any Error)?) -> Void
    ) {
        folder = destinationDir
        callback = reader
    }

    private var nextURL: URL { folder!.appendingPathComponent(names[nextFile]) }

    /// Sends one callback without waiting for the shelf, so a provider can send several at once.
    func deliverNext(_ url: URL? = nil, error: (any Error)? = nil) {
        // The failure URL is unspecified by the API; cleanup must not use it to delete a file.
        let result = error == nil ? (url ?? nextURL) : folder!
        nextFile += 1
        callback!(result, error)
    }

    func deliverConcurrently(_ urls: [URL]) {
        // InboundReader passes a @Sendable callback, but AppKit's override loses that annotation.
        nonisolated(unsafe) let send = callback!
        nextFile += urls.count
        DispatchQueue.concurrentPerform(iterations: urls.count) { send(urls[$0], nil) }
    }

    @MainActor
    func deliver(_ url: URL? = nil, to reader: InboundReader, error: (any Error)? = nil) async {
        await withCheckedContinuation { done in
            let previous = reader.onPendingFilesChanged
            reader.onPendingFilesChanged = {
                reader.onPendingFilesChanged = previous
                previous?()
                done.resume()
            }
            deliverNext(url, error: error)
        }
    }

    func writeNextFile() throws -> URL {
        let url = nextURL
        try Data("promised contents".utf8).write(to: url)
        return url
    }
}

/// AppKit supplies promises only during a real drag and does not create pasteboards of a subclass.
private final class PromiseBoard: NSPasteboard {
    nonisolated(unsafe) static var receivers: [DeferredPromiseReceiver] = []

    override func readObjects(forClasses classes: [AnyClass], options: [NSPasteboard.ReadingOptionKey: Any]? = nil) -> [Any]? {
        classes.contains { $0 == NSFilePromiseReceiver.self } ? Self.receivers : []
    }
}

/// Substitute receivers on a private board only during this synchronous drop.
@MainActor
func withPromisedFiles<T>(_ receivers: [DeferredPromiseReceiver], on board: NSPasteboard, _ drop: () throws -> T) rethrows -> T {
    let original: AnyClass = object_setClass(board, PromiseBoard.self)!
    let previous = PromiseBoard.receivers
    PromiseBoard.receivers = receivers
    defer {
        PromiseBoard.receivers = previous
        object_setClass(board, original)
    }
    return try drop()
}
