import AVFoundation
import ImageIO
import os
import UniformTypeIdentifiers

enum CardCover: Sendable {
    case text(title: String, body: String), web(String), excerpt(String)
    case image(CGImage), video(CGImage), pdf(CGImage)
    case html, folder, file, missing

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
            guard let text = data.prefix(scalarBoundary).strictUTF8,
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
