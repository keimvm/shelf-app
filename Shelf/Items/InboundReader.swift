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

    enum PasteError: Error, Equatable {
        case empty, multiple, file, link, unsupported, concealed, unavailable
        case saveFailed(WriteFailure)
    }

    let storage: TemporaryStorage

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

        mutating func finishFile(of id: UUID, _ outcome: Outcome) {
            guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
            requests[index].pending = max(0, requests[index].pending - 1)
            let name = switch outcome {
            case .success(let file): file.url.lastPathComponent
            case .failure(let loss): loss.name
            }
            if let name, let known = requests[index].names.firstIndex(of: name) {
                requests[index].names.remove(at: known)
            }
            if case .failure(let loss) = outcome { requests[index].add(loss) }
            requests[index].nameTheRest()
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
        guard let boardTypes = pasteboard.types else { return .failure(.unavailable) }
        // AppKit can expose legacy file types only on the board. Check both before requesting a value.
        let types = item.types
        let visibleTypes = items.flatMap(\.types) + boardTypes
        // PasteboardType compares raw strings, but type identifiers are case-insensitive.
        let names = Set(visibleTypes.map { $0.rawValue.lowercased() })
        guard !names.contains(Self.concealedTypeName) else { return .failure(.concealed) }
        guard Self.fileTypeNames.isDisjoint(with: names),
              !visibleTypes.contains(where: { $0.representedPathExtension != nil }) else { return .failure(.file) }
        guard items.count == 1 else { return .failure(.multiple) }

        if types.contains(.URL) {
            guard let value = item.string(forType: .URL) else { return .failure(.unavailable) }
            guard let url = ShelfItem.webURL(value) else {
                return .failure(value.lowercased().hasPrefix("file:") ? .file : .link)
            }
            return writeWebloc(url, name: nil).mapError(PasteError.saveFailed)
        } else {
            guard types.contains(.string) else { return .failure(.unsupported) }
            guard let text = item.string(forType: .string) else { return .failure(.unavailable) }
            guard !text.isEmpty else { return .failure(.empty) }
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.prefix(5).lowercased() != "file:" else { return .failure(.file) }
            // A rich text editor describes a copied image alone as one placeholder character.
            guard body.isEmpty || !body.allSatisfy({ $0 == "\u{FFFC}" || $0.isWhitespace }) else {
                return .failure(.unsupported)
            }
            return writeText(text).mapError(PasteError.saveFailed)
        }
    }

    /// Reads `pasteboard` and reports the items through `completion` on the main actor.
    /// Call this while handling the drop: promises are requested before returning. Files,
    /// URLs, and text are reported once, before returning; each promised file is reported when it arrives.
    /// Returns `false` when the pasteboard has nothing this app accepts, or after `onSaveFailure` when the
    /// contents could not be saved. The whole drop is then refused.
    func read(_ pasteboard: NSPasteboard, onSaveFailure: (WriteFailure) -> Void = { _ in },
              completion: @escaping @MainActor @Sendable ([ShelfItem]) -> Void) -> Bool {
        let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !fileURLs.isEmpty {
            completion(fileURLs.map { .file(FileReference(unchecked: $0)) })
            return true
        }

        let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        if !receivers.isEmpty {
            return receivePromises(receivers, onSaveFailure: onSaveFailure, completion: completion)
        }

        let webURLs = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).filter { !$0.isFileURL }
        if !webURLs.isEmpty {
            let names = pasteboard.pasteboardItems?.map { $0.string(forType: Self.urlNameType) } ?? []
            var items: [ShelfItem] = []
            for (index, url) in webURLs.enumerated() {
                switch writeWebloc(url, name: names.count == webURLs.count ? names[index] : nil) {
                case .success(let item): items.append(item)
                case .failure(let reason):
                    // The refused drop goes back whole, so none of it may stay on the shelf.
                    items.compactMap(\.generatedFile).forEach(storage.discard)
                    onSaveFailure(reason)
                    return false
                }
            }
            completion(items)
            return true
        }

        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return false }
        switch writeText(text) {
        case .success(let item):
            completion([item])
            return true
        case .failure(let reason):
            onSaveFailure(reason)
            return false
        }
    }

    @discardableResult
    func receivePromises(_ receivers: [NSFilePromiseReceiver], onSaveFailure: (WriteFailure) -> Void = { _ in },
                         completion: @escaping @MainActor @Sendable ([ShelfItem]) -> Void) -> Bool {
        // A fresh folder per drop, so promised files with the same name do not collide.
        let destination: URL
        do {
            destination = try storage.makeFolder(receiving: true)
        } catch {
            Self.logFailure("Could not create promise folder", error)
            onSaveFailure(WriteFailure(error))
            return false
        }

        @MainActor final class Reception {
            var remainingFileCount = 0
        }
        let reception = Reception()
        let folder = destination.resolvingSymlinksInPath().path
        for receiver in receivers {
            let request = UUID()
            receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: Self.promiseQueue) { @Sendable url, error in
                // AppKit provides no usable file URL when a promise fails.
                let delivery = Result {
                    if let error { throw error }
                    return GeneratedFile(url: url)
                }
                Task { @MainActor in
                    let outcome = self.accept(delivery, in: folder)
                    if case .success(let file) = outcome { completion([.generated(file, .promise)]) }
                    reception.remainingFileCount -= 1
                    if reception.remainingFileCount == 0 {
                        self.storage.finishReceiving(in: destination)
                    }
                    // Add a delivered item before allowing the shelf to close.
                    self.promiseStatus.finishFile(of: request, outcome)
                }
            }
            // fileNames is populated by receivePromisedFiles; fileTypes can undercount legacy promises.
            // Even a request that fails without a file name reports an error through its callback.
            let names = receiver.fileNames
            reception.remainingFileCount += max(1, names.count)
            promiseStatus.beginReceiving(request, names: names)
        }
        return true
    }

    /// Records a delivered file, or says how far it came.
    private func accept(_ delivery: Result<GeneratedFile, any Error>, in folder: String) -> PromiseStatus.Outcome {
        let file: GeneratedFile
        do {
            file = try delivery.get()
            guard file.url.deletingLastPathComponent().resolvingSymlinksInPath().path == folder else {
                throw CocoaError(.fileReadNoPermission)
            }
            guard file.identity != nil else { throw CocoaError(.fileReadNoSuchFile) }
        } catch {
            Self.logFailure("Promised file failed", error)
            // The source writes into the shelf's folder, so a full disk is the only cause it shares with the shelf.
            return .failure(.init(cause: WriteFailure(error) == .full ? .notSaved(.full) : .notReceived))
        }
        do {
            try storage.record(file)
            return .success(file)
        } catch {
            Self.logFailure("Could not record promised file", error)
            return .failure(.init(cause: .notSaved(WriteFailure(error)), name: file.url.lastPathComponent))
        }
    }

    /// The description of an error can contain a file name, so the log gets only its code.
    private static func logFailure(_ message: StaticString, _ error: any Error) {
        let error = error as NSError
        log.error("\(message, privacy: .public): \(error.domain, privacy: .public) \(error.code)")
    }

    private func writeText(_ text: String) -> Result<ShelfItem, WriteFailure> {
        do {
            var file = try storage.write(Data(text.utf8), named: "\(Self.fileName(fromText: text)).txt")
            file.cardPreview = String(text.prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(.generated(file, .text))
        } catch {
            Self.logFailure("Could not write text", error)
            return .failure(WriteFailure(error))
        }
    }

    private func writeWebloc(_ webURL: URL, name: String?) -> Result<ShelfItem, WriteFailure> {
        let title = Self.sanitized(name ?? "") ?? Self.sanitized(webURL.host() ?? "") ?? "リンク"
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: ["URL": webURL.absoluteString], format: .xml, options: 0)
            var file = try storage.write(data, named: "\(title).webloc")
            file.cardPreview = webURL.host()
            return .success(.generated(file, .webURL))
        } catch {
            Self.logFailure("Could not write webloc", error)
            return .failure(WriteFailure(error))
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
