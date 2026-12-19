import Foundation

/// A file put on the shelf, kept by reference only (F8). The original is never written to (N1).
///
/// The file reference follows the original. A security-scoped bookmark can grant access after a move (F10).
struct FileReference: Equatable, Sendable {
    let id = UUID()
    private(set) var url: URL
    private(set) var bookmark: Data?
    private(set) var isMissing: Bool
    /// Swift's URL bridge converts a file reference to a path, losing its ability to follow renames.
    private let fileReferenceURL: NSURL?

    init(url: URL) {
        self.url = url
        fileReferenceURL = CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue() as NSURL?
        isMissing = fileReferenceURL == nil
        bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    var isAtKnownLocation: Bool {
        !isMissing && fileReferenceURL?.filePathURL == url && Self.isReadableOutsideTrash(url)
    }

    /// The caller stops any access it starts here.
    func refreshed(startAccess: (URL) -> Void) -> FileReference {
        var copy = self
        copy.isMissing = true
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
        guard Self.isReadableOutsideTrash(current) else { return copy }
        copy.isMissing = false
        if isStale, let fresh = try? current.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            copy.bookmark = fresh
        }
        return copy
    }

    private static func isReadableOutsideTrash(_ url: URL) -> Bool {
        !url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
            && FileManager.default.isReadableFile(atPath: url.path)
    }
}
