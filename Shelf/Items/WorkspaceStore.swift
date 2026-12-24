import Foundation

/// Keeps the workspaces while the app is not running (F34): a list of them with what is needed to find their originals
/// again, and the files that Okineko has made for them.
///
/// The app must hold the lock of its `TemporaryStorage`, so that only one process writes here.
@MainActor
final class WorkspaceStore {
    struct Entry: Codable, Equatable {
        var workspace: Workspace
        var items: [SavedItem] = []

        fileprivate var paths: Set<String> {
            Set(items.compactMap { if case .generated(let file) = $0 { file.path } else { nil } })
        }
    }

    struct Contents: Codable, Equatable {
        fileprivate(set) var version = WorkspaceStore.version
        /// The workspace that was used last. Nil stands for what is at hand.
        var current: UUID?
        /// In the order of the cats.
        var entries: [Entry] = []
    }

    private struct Version: Decodable { let version: Int }
    private struct Newer: Error {}

    private nonisolated static let version = 1
    private static let unreadName = "Workspaces-unread"
    private let folder: URL
    private var list: URL { folder.appendingPathComponent("Workspaces.json") }
    /// Without the suffix, Spotlight would index the received files (verification.md §52).
    private var files: URL { folder.appendingPathComponent("Workspaces.noindex", isDirectory: true) }
    private let log = DiagnosticLog("workspaces")
    private var written: Data?
    private var storages: [UUID: TemporaryStorage] = [:]
    /// The list of an earlier run could not be read. It was put aside with all its files, and nothing of it is shown.
    private(set) var hasUnreadList = false
    /// Not even that worked, so writing would destroy it.
    private var isBlocked = false

    init(folder: URL) {
        self.folder = folder
    }

    convenience init() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        self.init(folder: support.appendingPathComponent("Okineko", isDirectory: true))
    }

    func storage(for id: UUID) -> TemporaryStorage {
        if let storage = storages[id] { return storage }
        let storage = TemporaryStorage(root: files.appendingPathComponent(id.uuidString, isDirectory: true))
        storages[id] = storage
        return storage
    }

    func load() -> Contents {
        do {
            let data = try Data(contentsOf: list)
            guard try JSONDecoder().decode(Version.self, from: data).version <= Self.version else { throw Newer() }
            let contents = try JSONDecoder().decode(Contents.self, from: data)
            written = data
            return contents
        } catch CocoaError.fileReadNoSuchFile {
            return Contents()
        } catch {
            log.error("Could not read the workspaces", error)
            hasUnreadList = true
            do {
                try FileManager.default.moveItem(at: list, to: TemporaryStorage.uniqueURL(for: Self.unreadName + ".json", in: folder))
            } catch {
                log.error("Could not put the workspaces aside", error)
                isBlocked = true
            }
            return Contents()
        }
    }

    /// Replaces the list on the disk, unless nothing has changed.
    func save(_ contents: Contents) throws {
        // Who has no workspaces gets no list.
        if written == nil, contents.entries.isEmpty { return }
        guard !isBlocked else { throw CocoaError(.fileWriteNoPermission) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(contents)
        guard data != written else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: list, options: .atomic)
            written = data
        } catch {
            log.error("Could not save the workspaces", error)
            throw error
        }
    }

    /// Deletes the files that are not in the list on the disk any more: of items that were taken off, or left by a crash.
    func cleanUp(keeping contents: Contents) {
        for entry in contents.entries { storage(for: entry.workspace.id).removeAll(keeping: entry.paths) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard !isBlocked, !names.contains(where: { $0.hasPrefix(Self.unreadName) }) else { return }
        let known = Set(contents.entries.map(\.workspace.id))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: files.path)) ?? [] {
            if let id = UUID(uuidString: name), !known.contains(id) { storage(for: id).removeAll() }
        }
    }
}
