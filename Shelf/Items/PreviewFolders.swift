import Foundation

/// A folder explicitly chosen for the local resources of a web preview (F29).
/// A bookmark alone can follow a rename, or resolve to a replacement at the old path (§57).
struct PreviewFolder: Codable, Equatable, Sendable {
    let path: String
    private let bookmark: Data
    private let identity: FileIdentity.Record
    private let volume: String

    init(_ folder: URL, for page: ShelfItem) throws {
        path = folder.path
        guard page.original != nil, Self.contains(page.url, in: path),
              let original = page.identity, FileIdentity(page.url) == original,
              let directory = FileIdentity(folder), directory.isDirectory,
              let uuid = try folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString else {
            throw CocoaError(.fileReadNoPermission)
        }
        identity = directory.record
        volume = uuid
        bookmark = try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                           includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func contains(_ page: URL, in folder: String) -> Bool {
        page.isFileURL && folder.hasPrefix("/") && folder != "/" && page.path.hasPrefix(folder + "/")
    }

    func contains(_ page: URL) -> Bool { Self.contains(page, in: path) }

    /// Open the scope only for a read that needs it. Never mount a volume or show a dialog to restore it.
    func withAccess<T>(for page: URL, read: () throws -> T) throws -> T {
        var stale = false
        guard contains(page), let folder = try? URL(
            resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &stale),
              !stale, folder.path == path, folder.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        defer { folder.stopAccessingSecurityScopedResource() }
        guard let directory = FileIdentity(folder), directory.isSameAfterRemount(as: FileIdentity(identity)),
              try folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString == volume else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try read()
    }
}

/// Shared by the settings and all the cats. Standalone shelves keep no settings on disk.
@MainActor
final class PreviewFolders {
    private static let key = "previewFolders"
    private let defaults: UserDefaults?
    private(set) var folders: [PreviewFolder]
    var onChange: (() -> Void)?

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        folders = defaults?.data(forKey: Self.key).flatMap {
            try? PropertyListDecoder().decode([PreviewFolder].self, from: $0)
        } ?? []
    }

    func allow(_ folder: PreviewFolder) {
        folders.removeAll { $0.path == folder.path }
        folders.insert(folder, at: 0)
        save()
    }

    func forget(_ folder: PreviewFolder) {
        folders.removeAll { $0 == folder }
        save()
    }

    private func save() {
        if folders.isEmpty {
            defaults?.removeObject(forKey: Self.key)
        } else {
            defaults?.set(try? PropertyListEncoder().encode(folders), forKey: Self.key)
        }
        onChange?()
    }
}
