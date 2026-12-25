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

    @MainActor
    func deliver(_ url: URL? = nil, to reader: InboundReader, error: (any Error)? = nil) async {
        // The failure URL is unspecified by the API; cleanup must not use it to delete a file.
        let result = error == nil ? (url ?? nextURL) : folder!
        nextFile += 1
        await withCheckedContinuation { done in
            let previous = reader.onPendingFilesChanged
            reader.onPendingFilesChanged = {
                reader.onPendingFilesChanged = previous
                previous?()
                done.resume()
            }
            callback!(result, error)
        }
    }

    func writeNextFile() throws -> URL {
        let url = nextURL
        try Data("promised contents".utf8).write(to: url)
        return url
    }
}
