import AppKit
import os

@MainActor
protocol ShelfClipboard {
    var pasteboardItems: [NSPasteboardItem]? { get }
    var types: [NSPasteboard.PasteboardType]? { get }
    @discardableResult func clearContents() -> Int
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool
}

extension NSPasteboard: ShelfClipboard {}

@MainActor
final class InboundReader {
    static let urlNameType = NSPasteboard.PasteboardType("public.url-name")

    private static let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// Types a drop target should register for.
    static let readableTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string] + promiseTypes

    private static let fileTypeNames = Set((promiseTypes + [
        .fileURL, .fileContents, .init("NSFileContentsPboardType"),
        .init(kPasteboardTypeFileURLPromise as String), .init(kPasteboardTypeFilePromiseContent as String),
        .init("NSFilenamesPboardType"), .init("Apple files promise pasteboard type"), .init("NSPromiseContentsPboardType"),
    ]).map { $0.rawValue.lowercased() })

    /// Password managers mark confidential text with this type (https://nspasteboard.org).
    private static let concealedTypeName = "org.nspasteboard.ConcealedType".lowercased()

    enum PasteError: Error {
        case empty, unsupported, concealed, unavailable, saveFailed
    }

    let storage: TemporaryStorage

    struct PromiseStatus {
        private(set) var pending = 0
        private(set) var failed = 0

        mutating func beginReceiving(_ count: Int) {
            if pending == 0 { failed = 0 }
            pending += count
        }

        mutating func finishFile(failed: Bool) {
            pending -= 1
            if failed { self.failed += 1 }
        }
    }

    private(set) var promiseStatus = PromiseStatus() {
        didSet { onPendingFilesChanged?() }
    }
    var pendingFileCount: Int { promiseStatus.pending }
    var onPendingFilesChanged: (() -> Void)?

    init(storage: TemporaryStorage) {
        self.storage = storage
    }

    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()
    nonisolated private static let log = Logger(subsystem: "dev.keimvm.Shelf", category: "inbound")

    func readPaste(_ pasteboard: any ShelfClipboard) -> Result<ShelfItem, PasteError> {
        guard let items = pasteboard.pasteboardItems else { return .failure(.unavailable) }
        guard let item = items.first else { return .failure(.empty) }
        guard items.count == 1 else { return .failure(.unsupported) }
        guard let boardTypes = pasteboard.types else { return .failure(.unavailable) }
        // AppKit can expose legacy file types only on the board. Check both before requesting a value.
        let types = item.types
        let visibleTypes = types + boardTypes
        // PasteboardType compares raw strings, but type identifiers are case-insensitive.
        let names = Set(visibleTypes.map { $0.rawValue.lowercased() })
        guard !names.contains(Self.concealedTypeName) else { return .failure(.concealed) }
        guard Self.fileTypeNames.isDisjoint(with: names),
              !visibleTypes.contains(where: { $0.representedPathExtension != nil }) else { return .failure(.unsupported) }

        let saved: ShelfItem?
        if types.contains(.URL) {
            guard let value = item.string(forType: .URL) else { return .failure(.unavailable) }
            guard let url = ShelfItem.webURL(value) else { return .failure(.unsupported) }
            saved = writeWebloc(url, name: nil)
        } else {
            guard types.contains(.string) else { return .failure(.unsupported) }
            guard let text = item.string(forType: .string) else { return .failure(.unavailable) }
            guard !text.isEmpty else { return .failure(.empty) }
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.prefix(5).lowercased() != "file:" else { return .failure(.unsupported) }
            // A rich text editor describes a copied image alone as one placeholder character.
            guard body.isEmpty || !body.allSatisfy({ $0 == "\u{FFFC}" || $0.isWhitespace }) else {
                return .failure(.unsupported)
            }
            saved = writeText(text)
        }
        guard let saved else { return .failure(.saveFailed) }
        return .success(saved)
    }

    /// Reads `pasteboard` and reports the items through `completion` on the main actor.
    /// Call this while handling the drop: promises are requested before returning. Files,
    /// URLs, and text are reported once, before returning; each promised file is reported when it arrives.
    /// Returns `false` when the pasteboard has nothing this app accepts.
    func read(_ pasteboard: NSPasteboard, completion: @escaping @MainActor @Sendable ([ShelfItem]) -> Void) -> Bool {
        let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !fileURLs.isEmpty {
            completion(fileURLs.map { .file(FileReference(unchecked: $0)) })
            return true
        }

        let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        if !receivers.isEmpty {
            return receivePromises(receivers, completion: completion)
        }

        let webURLs = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).filter { !$0.isFileURL }
        if !webURLs.isEmpty {
            let names = pasteboard.pasteboardItems?.map { $0.string(forType: Self.urlNameType) } ?? []
            let items = webURLs.enumerated().compactMap { index, url in
                writeWebloc(url, name: names.count == webURLs.count ? names[index] : nil)
            }
            guard items.count == webURLs.count else {
                // The refused drop goes back whole, so none of it may stay on the shelf.
                items.compactMap(\.generatedFile).forEach(storage.discard)
                return false
            }
            completion(items)
            return true
        }

        if let text = pasteboard.string(forType: .string), !text.isEmpty, let item = writeText(text) {
            completion([item])
            return true
        }
        return false
    }

    @discardableResult
    func receivePromises(_ receivers: [NSFilePromiseReceiver], completion: @escaping @MainActor @Sendable ([ShelfItem]) -> Void) -> Bool {
        // A fresh folder per drop, so promised files with the same name do not collide.
        let destination: URL
        do {
            destination = try storage.makeFolder(receiving: true)
        } catch {
            Self.log.error("Could not create promise folder: \(error.localizedDescription, privacy: .public)")
            return false
        }

        @MainActor final class Reception {
            var remainingFileCount = 0
        }
        let reception = Reception()
        let folder = destination.resolvingSymlinksInPath().path
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: Self.promiseQueue) { @Sendable url, error in
                // AppKit provides no usable file URL when a promise fails.
                let delivery = Result {
                    if let error { throw error }
                    return GeneratedFile(url: url)
                }
                Task { @MainActor in
                    let failed: Bool
                    do {
                        let file = try delivery.get()
                        guard file.url.deletingLastPathComponent().resolvingSymlinksInPath().path == folder else {
                            throw CocoaError(.fileReadNoPermission)
                        }
                        try self.storage.record(file)
                        completion([.generated(file, .promise)])
                        failed = false
                    } catch {
                        failed = true
                        Self.log.error("Promised file failed: \(error.localizedDescription, privacy: .public)")
                    }
                    reception.remainingFileCount -= 1
                    if reception.remainingFileCount == 0 {
                        self.storage.finishReceiving(in: destination)
                    }
                    // Add a delivered item before allowing the shelf to close.
                    self.promiseStatus.finishFile(failed: failed)
                }
            }
            // fileNames is populated by receivePromisedFiles; fileTypes can undercount legacy promises.
            // Even a request that fails without a file name reports an error through its callback.
            let fileCount = max(1, receiver.fileNames.count)
            reception.remainingFileCount += fileCount
            promiseStatus.beginReceiving(fileCount)
        }
        return true
    }

    private func writeText(_ text: String) -> ShelfItem? {
        do {
            var file = try storage.write(Data(text.utf8), named: "\(Self.fileName(fromText: text)).txt")
            file.cardPreview = String(text.prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .generated(file, .text)
        } catch {
            Self.log.error("Could not write text: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func writeWebloc(_ webURL: URL, name: String?) -> ShelfItem? {
        let title = Self.sanitized(name ?? "") ?? Self.sanitized(webURL.host() ?? "") ?? "リンク"
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: ["URL": webURL.absoluteString], format: .xml, options: 0)
            var file = try storage.write(data, named: "\(title).webloc")
            file.cardPreview = webURL.host()
            return .generated(file, .webURL)
        } catch {
            Self.log.error("Could not write webloc: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A file name from the first non-empty line of `text`, at most 40 characters.
    nonisolated static func fileName(fromText text: String) -> String {
        let firstLine = text.drop(while: \.isNewline).prefix(40).prefix { !$0.isNewline }
        return sanitized(String(firstLine)) ?? "テキスト"
    }

    /// `name` without path separators and surrounding whitespace, or `nil` when nothing is left.
    nonisolated static func sanitized(_ name: String) -> String? {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? nil : cleaned
    }
}
