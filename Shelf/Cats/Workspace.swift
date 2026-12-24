import Foundation

/// The fur of a cat. The black one has what is at hand, and the others tell the workspaces apart (F33).
enum Coat: String, Codable, CaseIterable, Sendable {
    case kuro, chatora, mike, hachiware, shiro, saba

    /// The one that the fewest of the workspaces have.
    static func next(besides taken: [Coat]) -> Coat {
        func count(_ coat: Coat) -> Int { taken.count { $0 == coat } }
        return allCases.filter { $0 != .kuro }.min { count($0) < count($1) } ?? .chatora
    }
}

/// Something the user works on for longer. Its cat keeps the items until they are taken off by hand (F33).
struct Workspace: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    let coat: Coat
    /// Since when the cat sleeps in the box, as the work is over for now (F36).
    var restingSince: Date?

    init(name: String, coat: Coat) {
        id = UUID()
        self.name = name
        self.coat = coat
    }
}

/// Names for a workspace.
extension Workspace {
    private static let nameLimit = 60

    /// `name` in one line and without the spaces around it, or nil when nothing is left.
    static func cleaned(_ name: String) -> String? {
        let line = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(nameLimit))
    }

    /// The name of the only folder, or of the folder that most of the originals are in. A folder that has a bit of
    /// everything in it, such as the desktop, says nothing about the work.
    static func suggestedName(for items: [ShelfItem], besides taken: [String], home: String = userHome) -> String {
        let originals = items.compactMap { item -> FileReference? in if case .file(let original) = item { original } else { nil } }
        if originals.count == 1, originals[0].identity?.isDirectory == true, let name = cleaned(originals[0].url.lastPathComponent) {
            return unused(name, besides: taken)
        }
        var folders: [(path: String, count: Int)] = []
        for original in originals {
            let path = original.url.deletingLastPathComponent().standardizedFileURL.path
            if let index = folders.firstIndex(where: { $0.path == path }) { folders[index].count += 1 } else { folders.append((path, 1)) }
        }
        let general = Set(["", "/Desktop", "/Documents", "/Downloads", "/Library/Mobile Documents/com~apple~CloudDocs"].map { home + $0 } + ["/"])
        let best = folders.filter { !general.contains($0.path) }.max { $0.count < $1.count }
        if let best, let name = cleaned((best.path as NSString).lastPathComponent) { return unused(name, besides: taken) }
        return (1...).lazy.map { "作業場 \($0)" }.first { !taken.contains($0) }!
    }

    private static func unused(_ name: String, besides taken: [String]) -> String {
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains($0) }!
    }

    /// The home folder of the sandbox is the container.
    static let userHome: String = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
}

/// An item of a workspace as it is written down, so that it can be found again after the app was quit (F34).
enum SavedItem: Codable, Equatable, Sendable {
    /// The original itself stays where it is.
    case original(FileReference.Record)
    case generated(GeneratedFile.Record)
}

extension GeneratedFile {
    struct Record: Codable, Equatable, Sendable {
        let id: UUID
        /// In the folder of the workspace.
        let path: String
        /// A later text or link can have the same file name.
        let identity: FileIdentity.Record?
        let kind: ShelfItem.Kind
        let cardPreview: String?
    }
}
