import Foundation

@MainActor
final class Output {
    enum Policy { case whileCurrent, untilFinished }

    let file: GeneratedFile
    private let storage: TemporaryStorage
    private let folderID: FileIdentity
    private let policy: Policy
    private var pending: Set<UUID> = []
    private var retired = false

    init(in results: URL, number: Int, policy: Policy = .untilFinished) throws {
        self.policy = policy
        storage = TemporaryStorage(root: results.appendingPathComponent(UUID().uuidString, isDirectory: true))
        file = try storage.write(page(number), named: "index.html")
        guard let identity = FileIdentity(storage.root) else { throw Failure("missing result directory") }
        folderID = identity
        try allowRecovery()
    }

    private var matches: Bool {
        FileIdentity(storage.root) == folderID && file.identity != nil && FileIdentity(file.url) == file.identity
    }

    func begin() throws -> UUID {
        guard !retired, matches else { throw CocoaError(.fileReadNoPermission) }
        if pending.isEmpty, removexattr(storage.root.path, Self.cleanupAllowedAttribute, XATTR_NOFOLLOW) != 0 {
            throw Failure("cannot protect result")
        }
        let token = UUID()
        pending.insert(token)
        return token
    }

    func finish(_ token: UUID) throws {
        guard pending.remove(token) != nil, pending.isEmpty, matches else { return }
        try allowRecovery()
        if retired { storage.removeAll() }
    }

    func retire() {
        retired = true
        if matches && (policy == .whileCurrent || pending.isEmpty) { storage.removeAll() }
    }

    private static let cleanupAllowedAttribute = "dev.keimvm.ResultLifetime.idle"

    private func allowRecovery() throws {
        let name = storage.root.lastPathComponent
        guard setxattr(storage.root.path, Self.cleanupAllowedAttribute, name, name.utf8.count, 0, XATTR_NOFOLLOW) == 0 else {
            throw Failure("cannot record idle result")
        }
    }

    static func recover(in results: URL) throws {
        guard FileIdentity(results)?.isDirectory == true else { return }
        for folder in try fm.contentsOfDirectory(at: results, includingPropertiesForKeys: nil) {
            let name = folder.lastPathComponent
            var marker = [UInt8](repeating: 0, count: name.utf8.count)
            guard UUID(uuidString: folder.lastPathComponent) != nil, FileIdentity(folder)?.isDirectory == true,
                  getxattr(folder.path, cleanupAllowedAttribute, &marker, marker.count, 0, XATTR_NOFOLLOW) == marker.count,
                  marker.elementsEqual(name.utf8) else { continue }
            TemporaryStorage(root: folder).removeAll()
        }
    }
}
