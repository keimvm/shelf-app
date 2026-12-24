import CryptoKit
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
        /// Folders which may belong to a list that was put aside.
        fileprivate var protectedFolders: [UUID]?
    }

    /// If replacing the list fails, the directory containing the new files may still be writable.
    /// A previous attempt must never take precedence over a newer list.
    private struct Recovery: Codable {
        let base: Data?
        let contents: Contents
    }

    private struct Version: Decodable { let version: Int }
    private struct Newer: Error {}

    private nonisolated static let version = 1
    private static let unreadName = "Workspaces-unread"
    private let folder: URL
    private var list: URL { folder.appendingPathComponent("Workspaces.json") }
    /// Without the suffix, Spotlight would index the received files (verification.md §52).
    private var files: URL { folder.appendingPathComponent("Workspaces.noindex", isDirectory: true) }
    private var recovery: URL { files.appendingPathComponent("Recovery.json") }
    private let log = DiagnosticLog("workspaces")
    private var written: Data?
    private var base: Data? { written.map { Data(SHA256.hash(data: $0)) } }
    private var protectedFolders: [UUID]?
    private var recoveryFile: FileIdentity?
    var needsRecovery: Bool { recoveryFile != nil }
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
        var contents = loadList()
        guard !isBlocked else { return contents }
        do {
            if !hasUnreadList, let pending = try readRecovery(), pending.base == base { contents = pending.contents }
            protectedFolders = contents.protectedFolders
            // After a crash between putting a list aside and saving the next one, take the inventory again.
            if protectedFolders == nil, try names(in: folder).contains(where: { $0.hasPrefix(Self.unreadName) }) {
                let known = Set(contents.entries.map(\.workspace.id))
                protectedFolders = try names(in: files).compactMap(UUID.init(uuidString:)).filter { !known.contains($0) }
            }
        } catch {
            log.error("Could not identify the workspaces to keep", error)
            hasUnreadList = true
            isBlocked = true
        }
        return contents
    }

    private func readRecovery() throws -> Recovery? {
        do {
            let identity = FileIdentity(recovery)
            let pending = try JSONDecoder().decode(Recovery.self, from: Data(contentsOf: recovery))
            guard pending.contents.version <= Self.version else { throw Newer() }
            guard let identity, identity == FileIdentity(recovery) else { throw CocoaError(.fileReadUnknown) }
            recoveryFile = identity
            return pending
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func loadList() -> Contents {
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
                if FileManager.default.fileExists(atPath: recovery.path) {
                    let copy = TemporaryStorage.uniqueURL(for: Self.unreadName + "-recovery.json", in: folder)
                    try FileManager.default.moveItem(at: recovery, to: copy)
                }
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
        if written == nil, contents.entries.isEmpty, !needsRecovery { return }
        guard !isBlocked else { throw CocoaError(.fileWriteNoPermission) }
        var contents = contents
        contents.protectedFolders = protectedFolders
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(contents)
        if data != written {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: list, options: .atomic)
                written = data
            } catch {
                log.error("Could not save the workspaces", error)
                do {
                    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
                    if let existing = FileIdentity(recovery), existing != recoveryFile { throw CocoaError(.fileWriteNoPermission) }
                    try encoder.encode(Recovery(base: base, contents: contents)).write(to: recovery, options: .atomic)
                    guard let identity = FileIdentity(recovery), !identity.isDirectory else { throw CocoaError(.fileWriteUnknown) }
                    recoveryFile = identity
                } catch {
                    log.error("Could not save a recovery copy", error)
                }
                throw error
            }
        }
        if let recoveryFile {
            // A folder or another file may have taken the place of the recovery copy.
            if FileManager.default.fileExists(atPath: recovery.path), !recoveryFile.remove(at: recovery) {
                throw CocoaError(.fileWriteNoPermission)
            }
            self.recoveryFile = nil
        }
    }

    private func names(in directory: URL) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    /// Deletes the files that are not in the list on the disk any more: of items that were taken off, or left by a crash.
    func cleanUp(keeping contents: Contents) {
        guard !isBlocked, !needsRecovery else { return }
        let protected = Set(protectedFolders ?? [])
        for entry in contents.entries where !protected.contains(entry.workspace.id) {
            storage(for: entry.workspace.id).removeAll(keeping: entry.paths)
        }
        let known = protected.union(contents.entries.map(\.workspace.id))
        do {
            for id in try names(in: files).compactMap(UUID.init(uuidString:)) where !known.contains(id) {
                storage(for: id).removeAll()
            }
        } catch {
            log.error("Could not list the workspace folders", error)
        }
    }
}
