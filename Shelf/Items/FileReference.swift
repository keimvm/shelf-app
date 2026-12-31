import Foundation

/// A file put on the shelf, kept by reference only (F8). The original is never written to (N1).
///
/// The file reference follows the original. A security-scoped bookmark can grant access after a move (F10).
struct FileReference: Equatable, Sendable {
    private(set) var id: UUID
    private(set) var identity: FileIdentity?
    private(set) var url: URL
    private(set) var bookmark: Data?
    /// Waiting for a disk must not make a lost original and its replacement look like the same file.
    private var lastProblem: ItemProblem?
    private var awaitingAnswer = false
    var problem: ItemProblem? { awaitingAnswer ? .unanswered : lastProblem }
    var isAvailable: Bool { problem == nil }
    /// Swift's URL bridge converts a file reference to a path, losing its ability to follow renames.
    private let fileReferenceURL: NSURL?
    private let volume: Volume?
    /// Whether anything has looked at the file yet.
    let isChecked: Bool
    /// What an earlier run of the app knew about the file, until it is found again.
    private let saved: Record?
    /// A bookmark may spell グ as ク and a combining mark. Keep the spelling already written to the list (§57).
    private var recordedPath: String?

    /// Looks at the file right away. Its disk or server can keep the caller waiting.
    init(url: URL) {
        self.init(url: url, id: UUID())
    }

    /// At the limit of access, no bookmark can be made. An `earlier` one still leads back to the same file (§64).
    private init(url: URL, id: UUID, earlier: Data? = nil, recordedPath: String? = nil) {
        self.id = id
        self.recordedPath = recordedPath
        var url = url
        url.removeAllCachedResourceValues()
        self.url = url
        isChecked = true
        saved = nil
        identity = FileIdentity(url)
        fileReferenceURL = CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue() as NSURL?
        volume = Volume(containing: url)
        lastProblem = fileReferenceURL == nil ? .missing : Self.problem(at: url)
        bookmark = Self.bookmark(for: url) ?? earlier
    }

    /// Remembers a dropped file without looking at it. `refreshed` does that.
    init(unchecked url: URL) {
        id = UUID()
        self.url = url
        isChecked = false
        saved = nil
        recordedPath = nil
        awaitingAnswer = true
        fileReferenceURL = nil
        volume = nil
    }

    /// What tells the file from all others after the app was quit (F34). Nothing of its contents.
    struct Record: Codable, Equatable, Sendable {
        let id: UUID
        let path: String
        let bookmark: Data?
        let identity: FileIdentity.Record?
        let volume: String?
        let mountPoint: String?
    }

    var record: Record {
        if let saved { return saved }
        var path = url.path
        if let recordedPath, recordedPath == path { path = recordedPath }
        return Record(id: id, path: path, bookmark: bookmark, identity: identity?.record, volume: volume?.uuid,
                      mountPoint: mountPoint)
    }

    /// Remembers a file from an earlier run without looking for it. `refreshed` does that.
    init(_ record: Record) {
        id = record.id
        url = URL(fileURLWithPath: record.path, isDirectory: record.identity?.isDirectory == true)
        isChecked = false
        saved = record
        recordedPath = record.path
        identity = record.identity.map { FileIdentity($0) }
        bookmark = record.bookmark
        awaitingAnswer = true
        fileReferenceURL = nil
        volume = nil
    }

    /// What a drag hands out. A path would lead to whatever is there when the destination reads it (verification.md §46).
    var draggingURL: NSURL { fileReferenceURL ?? url as NSURL }

    /// The mount point the file was found on.
    var mountPoint: String? { volume?.root.path }
    var isOnNetwork: Bool { volume?.isLocal == false }

    /// Nil on volumes whose times are too coarse to show every write (verification.md §65).
    var version: FileIdentity.Version? { volume?.isAPFS == true ? identity?.version : nil }

    var isAtKnownLocation: Bool { atKnownLocation != nil }

    /// A separate card for the same live file. It must acquire access from the bookmark even while the
    /// other card still makes the file readable. Keep the file reference, not just the path at the drop.
    func forAnotherCat() -> FileReference {
        var copy = with(.unanswered)
        copy.id = UUID()
        return copy
    }

    /// The same file with the version that it has now. Nil if it has to be looked for.
    var atKnownLocation: FileReference? {
        let seen = FileIdentity(url)
        guard isAvailable, Self.problem(at: url) == nil, seen == identity, let current = fileReferenceURL?.filePathURL else { return nil }
        var copy = self
        if current != url {
            // The same path can have different Unicode spellings. Use the disk's name for copying and its URL for folders.
            guard seen != nil, current.path == url.path else { return nil }
            copy.useFilePathURL(current)
        }
        copy.identity = seen
        return copy
    }

    /// A move while the app was closed may already have written a new path to the list.
    /// Keep its spelling before switching to the disk's URL. `record` ignores it if the file moves again.
    private mutating func useFilePathURL(_ current: URL) {
        if current != url { recordedPath = record.path }
        url = current
    }

    // A safe save can replace the inode while preserving the document's creation date.
    func afterCoordinatedWrite() -> FileReference? {
        let saved = FileReference(url: url, id: id, recordedPath: recordedPath)
        guard let identity, let now = saved.identity, !now.isDirectory, now.creationDate == identity.creationDate,
              saved.isAtKnownLocation, now == identity || fileReferenceURL?.filePathURL == nil else { return nil }
        return saved
    }

    enum Location: Hashable {
        case current(URL), lastKnown(URL)
    }

    var location: Location {
        let path = url.standardizedFileURL
        return switch lastProblem {
        case .disconnected, .unverified, .missing, .temporaryMissing: .lastKnown(path)
        case nil, .trashed, .unanswered, .unreadable: .current(path)
        }
    }

    func with(_ problem: ItemProblem?) -> FileReference {
        var copy = self
        copy.awaitingAnswer = problem == .unanswered
        if !copy.awaitingAnswer { copy.lastProblem = problem }
        return copy
    }

    /// The caller stops any access it starts here.
    ///
    /// With `followingSaves`, a file that was put in the place of the original by saving it counts as the original.
    func refreshed(followingSaves: Bool = false, startAccess: (URL) -> Void) -> FileReference {
        if let saved { return foundAgain(saved, startAccess: startAccess) }
        guard isChecked else { return FileReference(url: url, id: id) }
        guard let fileReferenceURL else { return lost() }
        guard let found = fileReferenceURL.filePathURL else {
            if volume?.isMounted == false { return reconnected(startAccess: startAccess) }
            if followingSaves {
                let now = FileReference(url: url, id: id, recordedPath: recordedPath)
                if now.isSaved(over: self, on: volume?.uuid) { return now }
            }
            return lost()
        }

        // A bookmark can resolve to a different file that took the original's old path.
        let resolved = resolveBookmark()
        if resolved?.url == found { startAccess(found) }

        // The original can move while its path is looked at. What was seen counts only if it is still there.
        for _ in 0..<3 {
            guard let current = fileReferenceURL.filePathURL else { return lost() }
            let seen = FileIdentity(current)
            var copy = with(Self.problem(at: current))
            guard fileReferenceURL.filePathURL == current else { continue }
            // A volume without lasting file numbers can have another file in the place this one is known by.
            if volume?.hasPersistentIDs == false, let seen, let identity, !seen.wasCreated(with: identity) {
                return with(.unverified)
            }
            copy.useFilePathURL(current)
            copy.identity = seen ?? identity
            // One that was dropped again has had no access before, or a bookmark to another file at its old path.
            if copy.isAvailable, resolved?.url != current || resolved?.isStale == true, let fresh = Self.bookmark(for: current) {
                copy.bookmark = fresh
            }
            return copy
        }
        return with(.missing)
    }

    private static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func resolveBookmark(_ scope: URL.BookmarkResolutionOptions = .withSecurityScope) -> (url: URL, isStale: Bool)? {
        var isStale = false
        guard let bookmark, let url = try? URL(
            resolvingBookmarkData: bookmark, options: [scope, .withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &isStale) else { return nil }
        return (url, isStale)
    }

    /// Whether the bookmark leads to the original, as far as that shows without its access.
    var isFoundByBookmark: Bool {
        guard let found = fileReferenceURL?.filePathURL else { return false }
        return resolveBookmark([])?.url == found
    }

    private func lost() -> FileReference {
        with(FileIdentity(url) == nil ? .missing : .unverified)
    }

    /// File references stop working when their volume is unmounted, even after it returns.
    ///
    /// The bookmark then leads to the old path, which can be on another disk with the same name (verification.md §46).
    private func reconnected(startAccess: (URL) -> Void) -> FileReference {
        guard let volume else { return lost() }
        if let resolved = resolveBookmark() {
            startAccess(resolved.url)
            let found = FileReference(url: resolved.url, id: id, earlier: bookmark, recordedPath: record.path)
            if volume.isSame(as: found.volume), let identity, found.identity?.isSameAfterRemount(as: identity) == true {
                return found
            }
        }
        return volume.isBack ? lost() : with(.disconnected)
    }

    /// The bookmark leads to whatever has the old path now, and only then to where the original has gone (verification.md
    /// §57). So it has to be shown that this is the same file.
    private func foundAgain(_ saved: Record, startAccess: (URL) -> Void) -> FileReference {
        // A server without a UUID cannot be distinguished from another one at the same mount point.
        guard let uuid = saved.volume else { return with(.unverified) }
        let resolved = resolveBookmark()?.url
        if let resolved { startAccess(resolved) }
        for place in [resolved, url].compactMap(\.self) {
            let found = FileReference(url: place, id: id, earlier: bookmark, recordedPath: saved.path)
            // FAT32 can reuse both the number and the creation time for a different file (§46).
            guard let identity, let seen = found.identity, let volume = found.volume, volume.uuid == uuid,
                  volume.hasPersistentIDs else { continue }
            if seen.isSameAfterRemount(as: identity) || found.isSaved(over: self, on: uuid) { return found }
        }
        if let mountPoint = saved.mountPoint, VolumeQueues.mountPoint(of: url) != mountPoint { return with(.disconnected) }
        return lost()
    }

    /// Most apps save by putting a new file in the place of the old one. It has another number, but the creation time of
    /// the document stays (verification.md §57). So it does in a copy that Finder puts there.
    private func isSaved(over original: FileReference, on originalVolume: String?) -> Bool {
        guard let identity, let earlier = original.identity, !identity.isDirectory, isAvailable, let volume, let originalVolume else { return false }
        return volume.hasPersistentIDs && volume.uuid == originalVolume && url.path == original.url.path
            && identity.wasCreated(with: earlier)
    }

    private static func problem(at url: URL) -> ItemProblem? {
        if url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) { return .trashed }
        return FileManager.default.isReadableFile(atPath: url.path) ? nil : .unreadable
    }
}

private extension FileReference {
    /// One mount of a disk or server.
    struct Volume: Equatable, Sendable {
        let root: URL
        private let rootReference: NSURL
        /// Network volumes have none.
        let uuid: String?
        let hasPersistentIDs: Bool
        let isLocal: Bool
        let isAPFS: Bool

        init?(containing url: URL) {
            let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeUUIDStringKey, .volumeSupportsPersistentIDsKey, .volumeIsLocalKey,
                                             .volumeTypeNameKey]
            guard let values = try? url.resourceValues(forKeys: keys), let root = values.volume,
                  let reference = CFURLCreateFileReferenceURL(nil, root as CFURL, nil)?.takeRetainedValue() else { return nil }
            self.root = root
            rootReference = reference as NSURL
            uuid = values.volumeUUIDString
            hasPersistentIDs = values.volumeSupportsPersistentIDs == true
            isLocal = values.volumeIsLocal == true
            isAPFS = isLocal && values.volumeTypeName == "apfs"
        }

        var isMounted: Bool { rootReference.filePathURL != nil }

        /// Whether this volume, or one that cannot be told from it, is mounted at the same place again.
        var isBack: Bool {
            guard let current = Volume(containing: URL(fileURLWithPath: root.path)), current.root.path == root.path else { return false }
            return uuid == nil || isSame(as: current)
        }

        func isSame(as other: Volume?) -> Bool { uuid != nil && uuid == other?.uuid }
    }
}
