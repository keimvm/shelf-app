import Foundation

struct GeneratedFile: Equatable, Sendable {
    let id = UUID()
    let url: URL
    let identity: FileIdentity?
    private(set) var isAvailable: Bool

    init(url: URL, identity: FileIdentity? = nil) {
        self.url = url
        self.identity = identity ?? FileIdentity(url)
        isAvailable = self.identity != nil
    }

    mutating func refresh() {
        isAvailable = identity != nil && FileIdentity(url) == identity
    }
}

/// One entry on a shelf.
enum ShelfItem: Identifiable, Equatable, Sendable {
    /// What a generated file was made from.
    enum Kind: Equatable, Sendable {
        case promise, text, webURL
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

    /// Whether the item can be dragged out. A file whose original is gone cannot (F10).
    var isAvailable: Bool {
        switch self {
        case .file(let reference): !reference.isMissing
        case .generated(let file, _): file.isAvailable
        }
    }

    /// For logs; contains no user data.
    var kindDescription: String {
        switch self {
        case .file: "file"
        case .generated(_, let kind): "\(kind)"
        }
    }
}
