import AVFoundation
import ImageIO
import os
import UniformTypeIdentifiers

enum CardCover: Sendable {
    case text(title: String, body: String), web(String), excerpt(String)
    case image(CGImage), video(CGImage), pdf(CGImage)
    case html, folder, file, missing

    /// Keeps the covers of files that have not been written to since, so that drawing the cards anew does not read them again.
    @MainActor final class Store {
        static let shared = Store()
        /// In bytes, enough for about 40 photos.
        static let limit = 32 * 1024 * 1024

        var read: @MainActor (URL, FileIdentity?) async -> CardCover = { await Loader.shared.load($0, identity: $1) }
        /// Everything that is on a shelf or can still come back. Only their covers stay.
        var heldItems: (@MainActor () -> [ShelfItem])?

        /// Hard links share a version, but the extension decides how a file is read.
        private struct Key: Hashable {
            private let version: FileIdentity.Version
            private let ext: String

            init?(_ item: ShelfItem) {
                guard let version = item.version else { return nil }
                self.version = version
                ext = item.url.pathExtension.lowercased()
            }
        }

        private struct Entry {
            let cover: CardCover
            let size: Int
            var lastUse: Int
        }
        private var entries: [Key: Entry] = [:]
        private var size = 0
        private var uses = 0

        func cover(of item: ShelfItem) -> CardCover? {
            guard let key = Key(item), let entry = entries[key] else { return nil }
            uses += 1
            entries[key]?.lastUse = uses
            return entry.cover
        }

        /// The cover has to be read after the shelf looked at `item`. If the file was written to in between, the next look
        /// gives the item another version, so a cover never stays with later contents.
        func keep(_ cover: CardCover, of item: ShelfItem) {
            // What could not be read now might be read the next time.
            if case .file = cover { return }
            guard let key = Key(item) else { return }
            // The item can have gone while its file was read.
            if let heldItems, !heldItems().contains(where: { Key($0) == key }) { return }
            uses += 1
            let entry = Entry(cover: cover, size: cover.size, lastUse: uses)
            size += entry.size - (entries.updateValue(entry, forKey: key)?.size ?? 0)
            while size > Self.limit, let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key { remove(oldest) }
        }

        /// Has to follow every write and everything that takes an item away for good.
        func forgetUnheld() {
            guard let heldItems else { return }
            let held = Set(heldItems().compactMap(Key.init))
            for key in entries.keys where !held.contains(key) { remove(key) }
        }

        private func remove(_ key: Key) {
            size -= entries.removeValue(forKey: key)?.size ?? 0
        }
    }

    /// The bytes in memory. Only pictures take much.
    private var size: Int {
        switch self {
        case .image(let image), .video(let image), .pdf(let image): image.bytesPerRow * image.height
        case .text, .web, .excerpt, .html, .folder, .file, .missing: 1024
        }
    }

    /// Reads one file at a time on each disk or server, so one that does not answer holds up only its own covers.
    ///
    /// A cover never makes iCloud Drive download a file.
    actor Loader {
        static let shared = Loader()
        private static let maxPixels = 512
        private var queues: [String: DispatchQueue] = [:]

        func load(_ url: URL, identity: FileIdentity?) async -> CardCover {
            guard !Task.isCancelled, let identity else { return .file }
            if identity.isDirectory { return .folder }
            let ext = url.pathExtension.lowercased()
            switch ext {
            case "html", "htm": return .html
            case "txt", "text", "md", "markdown", "log":
                let text = await read(url, identity) { handle, _ in try Self.excerpt(handle) }
                return text.map(CardCover.excerpt) ?? .file
            case "mp4", "mov", "m4v":
                let mime = ext == "mov" ? "video/quicktime" : "video/mp4"
                guard let handle = await read(url, identity, { handle, _ in handle }),
                      let image = try? await Self.frame(from: handle, mimeType: mime),
                      await read(url, identity, { _, _ in true }) == true, !Task.isCancelled else { return .file }
                return .video(image)
            case "png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "pdf":
                let image = await read(url, identity) { handle, size -> CGImage? in
                    guard size > 0, size <= 24 * 1024 * 1024,
                          let data = try handle.read(upToCount: size), data.count == size,
                          let source = CGImageSourceCreateWithData(data as CFData, nil),
                          ext != "pdf" || CGImageSourceGetType(source) as String? == UTType.pdf.identifier else { return nil }
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: Self.maxPixels,
                    ] as CFDictionary)
                }
                guard let image, !Task.isCancelled else { return .file }
                return ext == "pdf" ? .pdf(image) : .image(image)
            default: return .file
            }
        }

        private func read<Value: Sendable>(_ url: URL, _ identity: FileIdentity,
                                           _ body: @escaping @Sendable (FileHandle, Int) throws -> Value?) async -> Value? {
            let volume = VolumeQueues.mountPoint(of: url)
            let queue = queues[volume] ?? VolumeQueues.makeQueue(qos: .userInitiated)
            queues[volume] = queue
            let isCancelled = OSAllocatedUnfairLock(initialState: false)
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    queue.async {
                        guard !isCancelled.withLock({ $0 }) else { return continuation.resume(returning: nil) }
                        continuation.resume(returning: try? identity.withVerifiedFile(at: url, downloading: false, read: body))
                    }
                }
            } onCancel: {
                isCancelled.withLock { $0 = true }
            }
        }

        private static func excerpt(_ handle: FileHandle) throws -> String? {
            let limit = 1024
            guard let data = try handle.read(upToCount: limit + 1) else { return nil }
            var scalarBoundary = min(limit, data.count)
            while scalarBoundary > 0, scalarBoundary < data.count, data[scalarBoundary] & 0xc0 == 0x80 {
                scalarBoundary -= 1
            }
            guard let text = String(validating: data.prefix(scalarBoundary), as: UTF8.self),
                  !text.utf8.contains(where: { $0 < 32 && ![9, 10, 13].contains($0) }) else { return nil }
            let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(["\u{feff}"]))
            return trimmed.isEmpty ? nil : String(trimmed.prefix(256))
        }

        private static func frame(from handle: FileHandle, mimeType: String) async throws -> CGImage {
            defer { try? handle.close() }
            let verifiedDescriptorURL = URL(filePath: "/dev/fd/\(handle.fileDescriptor)")
            let asset = AVURLAsset(url: verifiedDescriptorURL, options: [
                AVURLAssetOverrideMIMETypeKey: mimeType,
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let duration = try await asset.load(.duration)
                let time = duration.isNumeric ? CMTimeMultiplyByFloat64(duration, multiplier: 0.1) : .zero
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
                try Task.checkCancellation()
                return try await generator.image(at: time).image
            } onCancel: {
                asset.cancelLoading()
            }
        }
    }
}
