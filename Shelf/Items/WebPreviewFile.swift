import Foundation
import UniformTypeIdentifiers

/// A private URL space for one preview. The random directory is important: WebKit resolves "../"
/// and absolute paths before asking for them. Neither may turn into a different file next to the page.
struct WebPreviewFile: Sendable {
    static let scheme = "okineko-preview"
    static let fileLimit = 24 * 1024 * 1024
    let item: ShelfItem
    let mimeType: String
    let url: URL

    static func htmlMIMEType(for type: UTType) -> String? {
        if type.conforms(to: .html) { return "text/html" }
        if type.identifier == "public.xhtml" { return "application/xhtml+xml" }
        return nil
    }

    init?(_ item: ShelfItem) {
        let ext = item.url.pathExtension.lowercased()
        guard item.canQuickLook, item.identity?.isDirectory == false, ext != "svgz",
              let type = UTType(filenameExtension: ext) else { return nil }
        if let html = Self.htmlMIMEType(for: type) { mimeType = html }
        else if type.conforms(to: .svg) { mimeType = "image/svg+xml" }
        else { return nil }
        self.item = item
        url = URL(string: "\(Self.scheme)://local/\(UUID().uuidString)/document")!
    }

    struct Resource: Sendable {
        let data: Data
        let mimeType: String
        let encoding: String?

        init(_ data: Data, _ mimeType: String) {
            self.data = data
            self.mimeType = mimeType
            // A charset in the response overrides the document, and legacy bytes can be valid UTF-8 too.
            // ISO-2022-JP uses only ASCII bytes. Let WebKit see the declaration in that case.
            let text = mimeType.hasPrefix("text/") || mimeType.hasSuffix("+xml")
            encoding = text && data.contains { $0 >= 128 } && String(validating: data, as: UTF8.self) != nil
                && !Self.declaresEncoding(data, mimeType) ? "utf-8" : nil
        }

        private static func declaresEncoding(_ data: Data, _ mimeType: String) -> Bool {
            // HTML requires the declaration within the first 1024 bytes. Latin-1 reads any byte.
            var head = String(data: data.prefix(1024), encoding: .isoLatin1) ?? ""
            if head.hasPrefix("\u{EF}\u{BB}\u{BF}") { return false } // A byte order mark wins over it.
            let pattern: String
            if mimeType == "text/css" {
                pattern = #"^@charset ""#
            } else if mimeType.hasSuffix("+xml") {
                pattern = #"^<\?xml\s[^>]*\sencoding\s*="#
            } else {
                head = head.replacingOccurrences(of: #"(?s)<!--.*?(-->|$)"#, with: "", options: .regularExpression)
                // Step over whole attributes so that "charset=" inside a description does not count.
                let attributes = #"(?:[\s/]+[^\s/>=]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+))?)*?"#
                pattern = #"(?i)<meta"# + attributes + #"[\s/]+charset\s*="#
                    + #"|<meta(?=[^>]*http-equiv\s*=\s*["']?content-type)[^>]*charset\s*="#
            }
            return head.range(of: pattern, options: .regularExpression) != nil
        }
    }

    enum Failure: Error { case empty, tooLarge, needsPermission, noPersistentAccess, unavailable }

    func read(_ request: URL, folders: [PreviewFolder], remaining: Int, runsScripts: Bool = false) throws -> Resource {
        guard let identity = item.identity else { throw Failure.unavailable }
        let limit = min(Self.fileLimit, remaining)
        if request == url {
            return try identity.withVerifiedFile(at: item.url, downloading: false) { handle, size in
                let page = try Self.read(handle, size: size, limit: limit, mime: mimeType)
                // Earlier items in a PDF may have taken several seconds to render.
                if runsScripts, let expected = item.version {
                    var info = stat()
                    guard fstat(handle.fileDescriptor, &info) == 0, FileIdentity(info)?.version == expected else {
                        throw Failure.unavailable
                    }
                }
                return page
            }
        }

        guard let file = neighbour(request) else { throw Failure.unavailable }
        let ext = file.pathExtension.lowercased()
        let script = runsScripts && (ext == "js" || ext == "mjs")
        guard let mime = script ? "text/javascript" : Self.types[ext] else { throw Failure.unavailable }
        func load() throws -> Resource {
            guard FileIdentity(item.url) == identity else { throw Failure.unavailable }
            // Opening the parent first would require permission even for an image dropped with the page.
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == EPERM || errno == EACCES { throw Failure.needsPermission }
                throw Failure.unavailable
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(SF_DATALESS) == 0,
                  info.st_dev == identity.device else { throw Failure.unavailable }
            let result = try Self.read(handle, size: Int(info.st_size), limit: limit, mime: mime)
            guard FileIdentity(item.url) == identity else { throw Failure.unavailable }
            return result
        }
        do {
            return try load()
        } catch Failure.needsPermission {
            guard let original = item.original else { throw Failure.unavailable }
            guard original.record.volume != nil else { throw Failure.noPersistentAccess }
            for folder in folders where folder.contains(item.url) {
                do {
                    return try folder.withAccess(for: item.url, read: load)
                } catch CocoaError.fileReadNoPermission { continue }
                catch Failure.needsPermission {
                    // We already used the grant. Asking for it again cannot fix filesystem permissions.
                    throw Failure.unavailable
                }
            }
            throw Failure.needsPermission
        }
    }

    private static func read(_ handle: FileHandle, size: Int, limit: Int, mime: String) throws -> Resource {
        guard size <= limit else { throw Failure.tooLarge }
        // An empty style sheet is valid. Unlike an empty image or document, it has nothing to display.
        if size == 0 && mime == "text/css" { return Resource(Data(), mime) }
        guard size > 0 else { throw Failure.empty }
        guard let data = try handle.read(upToCount: size), data.count == size else {
            throw Failure.unavailable
        }
        return Resource(data, mime)
    }

    private func neighbour(_ request: URL) -> URL? {
        let root = url.deletingLastPathComponent().absoluteString
        guard request.absoluteString.hasPrefix(root) else { return nil }
        let parts = request.path(percentEncoded: true).split(separator: "/").dropFirst()
        var file = item.url.deletingLastPathComponent()
        for part in parts {
            // The filesystem interprets separators as bytes, even next to a combining character.
            guard let name = part.removingPercentEncoding, name.utf8.first != UInt8(ascii: "."),
                  !name.utf8.contains(UInt8(ascii: "/")), !name.utf8.contains(UInt8(ascii: "\\")),
                  !name.utf8.contains(0) else { return nil }
            file.appendPathComponent(name, isDirectory: false)
        }
        return parts.isEmpty ? nil : file
    }

    private static let types = [
        "css": "text/css", "svg": "image/svg+xml", "png": "image/png", "apng": "image/apng",
        "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "avif": "image/avif", "heic": "image/heic", "heif": "image/heif", "ico": "image/x-icon",
        "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
    ]
}
