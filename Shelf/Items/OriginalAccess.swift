import Foundation
import os

/// The sandbox access to one original. It goes with the item, also while the original is being looked up.
///
/// macOS lets a process have access to about 1,500 dropped files at a time, fewer if their paths are long
/// (verification.md §64). So it ends when the item is gone, and does not include earlier places of the original.
final class OriginalAccess: Sendable {
    private struct Started {
        /// By AppKit when it read the drop. macOS goes on counting it after its end if a folder above was renamed.
        var dropped: [URL] = []
        /// From the bookmark. There are several while the original is looked up, or after it was dropped again.
        var resolved: [URL] = []
        var isOver = false
        var successor: OriginalAccess?
    }

    private let started: OSAllocatedUnfairLock<Started>
    /// The queues of two shelves can look up the same original. The main thread never waits for this.
    private let lookUps = NSLock()

    init(dropped: URL? = nil) {
        started = OSAllocatedUnfairLock(initialState: Started(dropped: [dropped].compactMap(\.self)))
    }

    deinit { end() }

    /// Nothing starts access any more after this, even if a volume answers late (F36).
    func end() {
        stop(started.withLock { started in
            defer { started = Started(isOver: true) }
            return started.dropped + started.resolved
        })
    }

    /// Another item stands for the same original.
    func merge(into other: OriginalAccess) {
        guard other !== self else { return }
        let mine = started.withLock { started in
            defer { started = Started(successor: other) }
            return started
        }
        mine.dropped.forEach { other.keep($0, in: \.dropped) }
        mine.resolved.forEach { other.keep($0, in: \.resolved) }
    }

    /// Looks up the original, and replaces the access from its drop with that from its bookmark.
    ///
    /// Call this on the queue of its volume, which may not answer.
    func refreshed(_ reference: FileReference, followingSaves: Bool) -> FileReference {
        lookUps.withLock {
            let found = reference.isAtKnownLocation ? reference : lookUp(reference, followingSaves: followingSaves)
            // While that lasts, even resolving the bookmark with its scope makes macOS count the file for good.
            // After a second drop, so does the access that the first one's bookmark gave. All of it ends first (§64).
            guard started.withLock({ !$0.dropped.isEmpty }), found.isFoundByBookmark else { return found }
            stop(started.withLock { started in
                defer { (started.dropped, started.resolved) = ([], []) }
                return started.dropped + started.resolved
            })
            return lookUp(found, followingSaves: followingSaves)
        }
    }

    /// Once the original can be used, only the access to the place where it was found stays.
    private func lookUp(_ reference: FileReference, followingSaves: Bool) -> FileReference {
        var new: URL?
        let found = reference.refreshed(followingSaves: followingSaves) { if start($0) { new = $0 } }
        stop(started.withLock { [new] started in
            var others = started.resolved
            if found.isAvailable, let used = others.lastIndex(of: found.url) {
                started.resolved = [others.remove(at: used)]
                return others
            }
            guard let new, let unused = others.lastIndex(of: new) else { return [] }
            started.resolved.remove(at: unused)
            return [new]
        })
        return found
    }

    private func start(_ url: URL) -> Bool {
        guard started.withLock({ !$0.isOver && !$0.resolved.contains(url) }) else { return false }
        if !url.startAccessingSecurityScopedResource() {
            // At the limit, the access to its earlier place has to make room.
            stop(started.withLock { started in
                defer { started.resolved = [] }
                return started.resolved
            })
            guard url.startAccessingSecurityScopedResource() else { return false }
        }
        keep(url, in: \.resolved)
        return true
    }

    private func keep(_ url: URL, in part: WritableKeyPath<Started, [URL]> & Sendable) {
        let (isOver, successor) = started.withLock { started in
            if !started.isOver, started.successor == nil { started[keyPath: part].append(url) }
            return (started.isOver, started.successor)
        }
        if isOver { stop([url]) }
        successor?.keep(url, in: part)
    }

    private func stop(_ urls: [URL]) {
        urls.forEach { $0.stopAccessingSecurityScopedResource() }
    }
}
