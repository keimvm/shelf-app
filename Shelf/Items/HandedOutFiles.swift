import Foundation

/// Generated files that were dragged out, kept until their receiver is done with them (F9).
///
/// A drag can end long before the receiver opens the last file, and nothing reports that it has finished.
/// Reading a file changes its access time, and cloning it, as Finder does within a volume, changes its
/// clone count (verification.md §45). A file stays while neither has happened, and then for as long as
/// each look finds that it was used since the one before.
@MainActor
final class HandedOutFiles {
    /// Time between the end of the drag, or the last use found, and the next look.
    static let grace: TimeInterval = 30
    /// A receiver may never read a file. Looks for it get rarer, up to this interval.
    static let longestWait: TimeInterval = 600

    private let storage: TemporaryStorage
    private let grace: TimeInterval
    private var offered: [ShelfItem.ID: FileUse] = [:]
    /// Files that stayed on the shelf after they were handed out.
    private var kept: [ShelfItem.ID: FileUse] = [:]
    /// Files handed out again before the receiver of an earlier drag had read them. Nothing tells the receivers apart,
    /// so these stay until the app quits.
    private var untraceable: Set<ShelfItem.ID> = []

    init(storage: TemporaryStorage, grace: TimeInterval = HandedOutFiles.grace) {
        self.storage = storage
        self.grace = grace
    }

    /// Call before a drag starts. The receiver can read a file before the drag ends.
    func offer(_ files: [GeneratedFile]) {
        // The new trace starts by resetting the access time. What an earlier receiver read has to be noted before.
        for file in files { _ = kept[file.id]?.update() }
        offered = Dictionary(uniqueKeysWithValues: files.map { ($0.id, FileUse(of: $0.url)) })
    }

    /// Remembers files whose drag was accepted but that stay on the shelf.
    func keep(_ files: [GeneratedFile]) {
        for file in files { trace(file) }
    }

    /// Takes over files whose drag was accepted.
    func release(_ files: [GeneratedFile]) {
        for file in files { trace(file) }
        discard(files)
    }

    /// Deletes files that are no longer on the shelf. Those that were handed out wait for their receivers.
    func discard(_ files: [GeneratedFile]) {
        var waiting: [(GeneratedFile, FileUse)] = []
        for file in files {
            guard let use = kept.removeValue(forKey: file.id) else {
                storage.discard(file)
                continue
            }
            if untraceable.remove(file.id) == nil { waiting.append((file, use)) }
        }
        look(at: waiting, after: grace)
    }

    private func trace(_ file: GeneratedFile) {
        if let earlier = kept[file.id], !earlier.isComplete { untraceable.insert(file.id) }
        kept[file.id] = offered.removeValue(forKey: file.id) ?? FileUse(of: file.url)
    }

    private func look(at files: [(GeneratedFile, FileUse)], after wait: TimeInterval) {
        guard !files.isEmpty else { return }
        // This clock stops while the Mac sleeps, as the receiver does.
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            var remaining: [(GeneratedFile, FileUse)] = []
            var next = min(wait * 2, Self.longestWait)
            for (file, use) in files {
                var use = use
                if use.update() {
                    next = grace
                } else if use.isComplete {
                    storage.discard(file)
                    continue
                }
                remaining.append((file, use))
            }
            look(at: remaining, after: next)
        }
    }
}

/// Which parts of a file or package another process has read or cloned.
struct FileUse {
    private struct Trace: Equatable {
        let size: off_t
        let accessed: [Int]
        let clones: [UInt32]
    }

    private var unused: [URL: Trace] = [:]
    private var used: [URL: Trace] = [:]

    /// Every file has been used at least once, or is gone.
    var isComplete: Bool { unused.isEmpty }

    init(of url: URL) {
        var files = [url]
        if FileIdentity(url)?.isDirectory == true,
           let contents = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
            files += contents.compactMap { $0 as? URL }
        }
        for file in files { unused[file] = Self.startTrace(file) }
        // Many readers skip an empty file, and cloning one leaves no trace. The rest of its package stands for it.
        let holding = unused.filter { $0.value.size > 0 }
        if !holding.isEmpty { unused = holding }
    }

    /// Returns whether anything was used since the last call.
    mutating func update() -> Bool {
        let changed = unused.merging(used) { $1 }.filter { Self.trace($0.key) != $0.value }.keys
        for file in changed {
            unused[file] = nil
            used[file] = Self.startTrace(file)
        }
        return !changed.isEmpty
    }

    /// APFS updates the access time on a read only when it is not later than the modification time.
    private static func startTrace(_ url: URL) -> Trace? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        var times = [info.st_mtimespec, timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT))]
        times[0].tv_sec -= 1
        utimensat(AT_FDCWD, url.path, times, AT_SYMLINK_NOFOLLOW)
        return trace(url)
    }

    private static func trace(_ url: URL) -> Trace? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS | ATTR_CMNEXT_CLONE_REFCNT)
        // The length, 8 bytes of flags, and the count. Another file system leaves them zero.
        var clones = [UInt32](repeating: 0, count: 4)
        getattrlist(url.path, &request, &clones, clones.count * 4, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
        return Trace(size: info.st_size, accessed: [info.st_atimespec.tv_sec, info.st_atimespec.tv_nsec], clones: clones)
    }
}
