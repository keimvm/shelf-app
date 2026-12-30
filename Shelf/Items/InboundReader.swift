import AppKit
import ImageIO
import os
import UniformTypeIdentifiers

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

    /// Kept as they are. A screenshot is a PNG, while Safari copies an image as TIFF only (verification.md §83).
    private static let imageFormats: [UTType] = [.png, .jpeg, .heic]
    private static let imageTypes = (imageFormats + [.tiff]).map { NSPasteboard.PasteboardType($0.identifier) }

    enum PasteError: Error, Equatable {
        case empty, multiple, file, link, unsupported, concealed, unavailable
        case saveFailed(WriteFailure)
    }

    let storage: TemporaryStorage

    private(set) var promiseStatus = PromiseStatus()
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
    nonisolated private static let log = DiagnosticLog("inbound")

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
        }
        // Copied text can come with a picture of itself, so an image counts only without any text.
        let imageType = Self.imageTypes.first(where: types.contains)
        if types.contains(.string) {
            guard let text = item.string(forType: .string) else { return .failure(.unavailable) }
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.prefix(5).lowercased() != "file:" else { return .failure(.file) }
            // A rich text editor describes a copied image alone as one placeholder character.
            let isPlaceholder = !body.isEmpty && body.allSatisfy { $0 == "\u{FFFC}" || $0.isWhitespace }
            if !text.isEmpty, !isPlaceholder { return writeText(text).mapError(PasteError.saveFailed) }
            guard imageType != nil else { return .failure(text.isEmpty ? .empty : .unsupported) }
        }
        guard let imageType else { return .failure(.unsupported) }
        guard let data = item.data(forType: imageType), let image = Self.imageFile(data) else { return .failure(.unavailable) }
        return writeImage(image.data, as: image.format).mapError(PasteError.saveFailed)
    }

    /// Reads `pasteboard` and reports the items through `completion` on the main actor.
    /// Call this while handling the drop: promises are requested before returning. Files,
    /// URLs, and text are reported once, before returning. Promised files that arrive together are reported together.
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

    /// One drop can have several receivers, each promising one or more files in the same folder.
    @MainActor private final class Reception {
        let destination: URL
        let folder: String
        let completion: @MainActor @Sendable ([ShelfItem]) -> Void
        var remainingFileCount = 0

        init(_ destination: URL, completion: @escaping @MainActor @Sendable ([ShelfItem]) -> Void) {
            self.destination = destination
            folder = destination.resolvingSymlinksInPath().path
            self.completion = completion
        }
    }

    private struct Delivery: Sendable {
        let reception: Reception
        let request: UUID
        let result: Result<GeneratedFile, any Error>
    }

    private nonisolated let deliveries = OSAllocatedUnfairLock(initialState: [Delivery]())

    @discardableResult
    func receivePromises(_ receivers: [NSFilePromiseReceiver], onSaveFailure: (WriteFailure) -> Void = { _ in },
                         completion: @escaping @MainActor @Sendable ([ShelfItem]) -> Void) -> Bool {
        // A fresh folder per drop, so promised files with the same name do not collide.
        let destination: URL
        do {
            destination = try storage.makeFolder(receiving: true)
        } catch {
            Self.log.error("Could not create promise folder", error)
            onSaveFailure(WriteFailure(error))
            return false
        }

        let reception = Reception(destination, completion: completion)
        for receiver in receivers {
            let request = UUID()
            receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: Self.promiseQueue) { @Sendable url, error in
                // AppKit provides no usable file URL when a promise fails.
                let delivery = Result {
                    if let error { throw error }
                    return GeneratedFile(url: url)
                }
                // The first callback schedules a turn on the main queue. Others need not wait for it.
                let first = self.deliveries.withLock { pending in
                    pending.append(Delivery(reception: reception, request: request, result: delivery))
                    return pending.count == 1
                }
                if first { DispatchQueue.main.async { self.finishDeliveries() } }
            }
            // fileNames is populated by receivePromisedFiles; fileTypes can undercount legacy promises.
            // Even a request that fails without a file name reports an error through its callback.
            let names = receiver.fileNames
            reception.remainingFileCount += max(1, names.count)
            promiseStatus.beginReceiving(request, names: names)
        }
        onPendingFilesChanged?()
        return true
    }

    private func finishDeliveries() {
        var pending = deliveries.withLock { deliveries in
            defer { deliveries = [] }
            return deliveries[...]
        }
        // Only consecutive deliveries of the same drop can share a completion without changing their order.
        while let reception = pending.first?.reception {
            let batch = pending.prefix { $0.reception === reception }
            let outcomes = batch.map { ($0.request, accept($0.result, in: reception.folder)) }
            let items = outcomes.compactMap { _, outcome -> ShelfItem? in
                guard case .success(let file) = outcome else { return nil }
                return .generated(file, .promise)
            }
            // Add the delivered files before allowing the shelf to close.
            if !items.isEmpty { reception.completion(items) }
            for (request, outcome) in outcomes {
                // An extra file cannot take another receiver's turn and release their shared folder early.
                guard promiseStatus.finishFile(of: request, outcome) else { continue }
                reception.remainingFileCount -= 1
                if reception.remainingFileCount == 0 {
                    storage.finishReceiving(in: reception.destination)
                }
            }
            pending = pending.dropFirst(batch.count)
        }
        onPendingFilesChanged?()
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
            Self.log.error("Promised file failed", error)
            // The source writes into the shelf's folder, so a full disk is the only cause it shares with the shelf.
            return .failure(.init(cause: WriteFailure(error) == .full ? .notSaved(.full) : .notReceived))
        }
        do {
            try storage.record(file)
            return .success(file)
        } catch {
            Self.log.error("Could not record promised file", error)
            return .failure(.init(cause: .notSaved(WriteFailure(error)), name: file.url.lastPathComponent))
        }
    }

    private func writeText(_ text: String) -> Result<ShelfItem, WriteFailure> {
        do {
            var file = try storage.write(Data(text.utf8), named: "\(Self.fileName(fromText: text)).txt")
            file.cardPreview = String(text.prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(.generated(file, .text))
        } catch {
            Self.log.error("Could not write text", error)
            return .failure(WriteFailure(error))
        }
    }

    /// The contents of a file for an image from the clipboard, or nil when there is none in `data`. Few apps and sites take a TIFF.
    private static func imageFile(_ data: Data) -> (data: Data, format: UTType)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil,
              let format = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }) else { return nil }
        if imageFormats.contains(format) { return (data, format) }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        return CGImageDestinationFinalize(destination) ? (png as Data, .png) : nil
    }

    private func writeImage(_ data: Data, as format: UTType) -> Result<ShelfItem, WriteFailure> {
        // The clipboard has no name for it. With the time, several can go to the same folder one after the other.
        let time = Date.now.formatted(Date.VerbatimFormatStyle(
            format: """
                \(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \
                \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)
                """,
            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        do {
            let file = try storage.write(data, named: "画像 \(time).\(format.preferredFilenameExtension ?? "png")")
            return .success(.generated(file, .image))
        } catch {
            Self.log.error("Could not write image", error)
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
            Self.log.error("Could not write webloc", error)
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
