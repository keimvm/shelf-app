import Foundation

struct GeneratedFile: Equatable, Sendable {
    let id: UUID
    let url: URL
    private(set) var identity: FileIdentity?
    private(set) var isAvailable: Bool
    var cardPreview: String?

    init(url: URL, identity: FileIdentity? = nil) {
        self.init(id: UUID(), url: url, identity: identity ?? FileIdentity(url))
    }

    /// The file that `id` already stands for. Without an identity it is gone.
    init(id: UUID, url: URL, identity: FileIdentity?, cardPreview: String? = nil) {
        self.id = id
        self.url = url
        self.identity = identity
        self.cardPreview = cardPreview
        isAvailable = identity != nil
    }

    mutating func refresh() {
        let seen = FileIdentity(url)
        isAvailable = identity != nil && seen == identity
        if isAvailable { identity = seen }
    }
}

enum ShelfItem: Identifiable, Equatable, Sendable {
    /// What a generated file was made from.
    enum Kind: String, Codable, Sendable {
        case promise, text, webURL, image, pdf
    }

    /// A file dropped by reference.
    case file(FileReference)
    /// A file the app wrote into the shelf's temporary directory.
    case generated(GeneratedFile, Kind)

    var id: UUID {
        switch self {
        case .file(let reference): reference.id
        case .generated(let file, _): file.id
        }
    }

    var url: URL {
        switch self {
        case .file(let reference): reference.url
        case .generated(let file, _): file.url
        }
    }

    var name: String { url.lastPathComponent }

    var supportsQuickLook: Bool {
        // The system would show the page of a link, for which it goes to the network.
        if case .generated(_, .webURL) = self { false } else { true }
    }

    var canQuickLook: Bool { supportsQuickLook && isAvailable && identity != nil }

    var identity: FileIdentity? {
        switch self {
        case .file(let reference): reference.identity
        case .generated(let file, _): file.identity
        }
    }

    /// Which contents the file had at the last look. Nil where a write could go unnoticed. The app's own files are on APFS.
    var version: FileIdentity.Version? {
        switch self {
        case .file(let reference): reference.version
        case .generated(let file, _): file.identity?.version
        }
    }

    /// `==` only tells that it is the same file. What is drawn from its contents needs this.
    func looksLike(_ other: ShelfItem) -> Bool { self == other && version == other.version }

    var generatedFile: GeneratedFile? {
        if case .generated(let file, _) = self { file } else { nil }
    }

    static func webURL(_ link: String) -> URL? {
        guard let parts = URLComponents(string: link, encodingInvalidCharacters: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        if parts.rangeOfPort != nil {
            guard let port = parts.port, UInt16(exactly: port) != nil else { return nil }
        }
        if host.hasPrefix("["), host.hasSuffix("]") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1 else { return nil }
        } else {
            // A percent escape can hide a separator or control character inside the host.
            let invalid = CharacterSet(charactersIn: "%#/:<>?@[\\]^|").union(.controlCharacters).union(.whitespacesAndNewlines)
            guard host.rangeOfCharacter(from: invalid) == nil else { return nil }
        }
        return parts.url
    }

    /// What keeps the item from being dragged out, opened or read (F10).
    var problem: ItemProblem? {
        switch self {
        case .file(let reference): reference.problem
        case .generated(let file, _): file.isAvailable ? nil : .temporaryMissing
        }
    }

    var isAvailable: Bool { problem == nil }

    var draggingURL: NSURL {
        switch self {
        case .file(let reference): reference.draggingURL
        case .generated(let file, _): file.url as NSURL
        }
    }

    /// The kind only. The extension is part of the file's name and stays out of the log.
    var logName: StaticString {
        switch self {
        case .file: "file"
        case .generated(_, .promise): "promise"
        case .generated(_, .text): "text"
        case .generated(_, .webURL): "webURL"
        case .generated(_, .image): "image"
        case .generated(_, .pdf): "pdf"
        }
    }
}

extension Array where Element == ShelfItem {
    var byID: [ShelfItem.ID: ShelfItem] {
        Dictionary(lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

extension String {
    var singleLineFilename: String { components(separatedBy: .newlines).joined(separator: " ") }
}
