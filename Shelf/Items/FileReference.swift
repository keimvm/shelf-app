import Foundation

/// A file put on the shelf, kept by reference only (F8). The original is never written to (N1).
///
/// The file reference follows the original. A security-scoped bookmark can grant access after a move (F10).
struct FileReference: Equatable, Sendable {
    enum Availability: Sendable {
        case available, missing, unreadable
    }

    let id: UUID
    let identity: FileIdentity?
    private(set) var url: URL
    private(set) var bookmark: Data?
    private(set) var availability: Availability
    var isMissing: Bool { availability != .available }
    /// Swift's URL bridge converts a file reference to a path, losing its ability to follow renames.
    private let fileReferenceURL: NSURL?

    init(url: URL) {
        self.init(url: url, id: UUID())
    }

    private init(url: URL, id: UUID) {
        self.id = id
        var url = url
        url.removeAllCachedResourceValues()
        self.url = url
        identity = FileIdentity(url)
        fileReferenceURL = CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue() as NSURL?
        availability = fileReferenceURL == nil ? .missing : Self.availability(at: url)
        bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    var isAtKnownLocation: Bool {
        !isMissing && fileReferenceURL?.filePathURL == url && Self.availability(at: url) == .available
    }

    var verifiedCreationDate: Date? {
        guard let identity, !identity.isDirectory, isAtKnownLocation,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              FileIdentity(url) == identity else { return nil }
        return attributes[.creationDate] as? Date
    }

    // A safe save can replace the inode while preserving the document's creation date.
    func afterCoordinatedWrite(createdAt date: Date) -> FileReference? {
        let saved = FileReference(url: url, id: id)
        guard saved.verifiedCreationDate == date,
              saved.identity == identity || fileReferenceURL?.filePathURL == nil else { return nil }
        return saved
    }

    enum Location: Hashable {
        case current(URL), lastKnown(URL)
    }

    var location: Location {
        let path = url.standardizedFileURL
        if availability == .missing, fileReferenceURL?.filePathURL == nil { return .lastKnown(path) }
        return .current(path)
    }

    /// The caller stops any access it starts here.
    func refreshed(startAccess: (URL) -> Void) -> FileReference {
        var copy = self
        copy.availability = .missing
        guard let fileReferenceURL else { return copy }

        // A bookmark can resolve to a different file that took the original's old path.
        var isStale = false
        if let bookmark, let resolved = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ), resolved == fileReferenceURL.filePathURL {
            startAccess(resolved)
        }
        guard let current = fileReferenceURL.filePathURL else { return copy }
        copy.url = current
        copy.availability = Self.availability(at: current)
        guard !copy.isMissing else { return copy }
        if isStale, let fresh = try? current.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            copy.bookmark = fresh
        }
        return copy
    }

    private static func availability(at url: URL) -> Availability {
        if url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) { return .missing }
        return FileManager.default.isReadableFile(atPath: url.path) ? .available : .unreadable
    }
}
