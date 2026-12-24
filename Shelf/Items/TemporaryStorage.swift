import CryptoKit
import Foundation

extension timespec {
    /// iCloud Drive can give a file it downloads its old times a few nanoseconds off (verification.md §46).
    func isSame(as other: timespec) -> Bool {
        let seconds = tv_sec - other.tv_sec
        return abs(seconds) <= 1 && abs(seconds * 1_000_000_000 + tv_nsec - other.tv_nsec) < 1000
    }
}

struct FileIdentity: Equatable, Sendable {
    let isDirectory: Bool
    /// A hint for allocating buffers. Editing a file can change its size without changing its identity.
    let sizeHint: Int
    fileprivate let device: dev_t
    private let number: ino_t
    private let created: timespec

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }

    init?(_ info: stat) {
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFDIR else { return nil }
        isDirectory = type == S_IFDIR
        sizeHint = Int(info.st_size)
        device = info.st_dev
        number = info.st_ino
        created = info.st_birthtimespec
    }

    /// What stays with the file, whatever device number its volume gets.
    struct Record: Codable, Equatable, Sendable {
        let isDirectory: Bool
        let number: UInt64
        let created: Int
        let createdNanoseconds: Int
    }

    var record: Record {
        Record(isDirectory: isDirectory, number: number, created: created.tv_sec, createdNanoseconds: created.tv_nsec)
    }

    /// Only for `isSameAfterRemount` and `wasCreated`, as the device is not known.
    init(_ record: Record) {
        isDirectory = record.isDirectory
        sizeHint = 0
        device = 0
        number = record.number
        created = timespec(tv_sec: record.created, tv_nsec: record.createdNanoseconds)
    }

    static func == (one: FileIdentity, other: FileIdentity) -> Bool {
        one.device == other.device && one.isSameAfterRemount(as: other)
    }

    /// The device number belongs to one mount. The file number and creation time stay with the file.
    func isSameAfterRemount(as other: FileIdentity) -> Bool {
        number == other.number && wasCreated(with: other)
    }

    func wasCreated(with other: FileIdentity) -> Bool {
        isDirectory == other.isDirectory && created.isSame(as: other.created)
    }

    /// Names of the record for `path`, the current one first. A volume can get another device number each
    /// time it is mounted (verification.md §45), so records written since then leave it out.
    fileprivate func attributes(for path: String) -> [String] {
        let digest = Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString()
        let file = "\(number).\(created.tv_sec).\(created.tv_nsec)"
        let legacy = "dev.keimvm.Shelf.\(device).\(file)"
        return ["dev.keimvm.Shelf.\(file).\(digest)", legacy + "." + digest, legacy]
    }

    /// Deletes a file or an empty folder, unless another one has taken its place.
    @discardableResult
    func remove(at url: URL) -> Bool {
        FileIdentity(url) == self && (isDirectory ? rmdir(url.path) : unlink(url.path)) == 0
    }

    /// With `downloading: false`, a file that iCloud Drive has not downloaded stays that way and throws.
    func withVerifiedFile<T>(at url: URL, downloading: Bool = true, read: (FileHandle, Int) throws -> T) throws -> T {
        guard !isDirectory else { throw CocoaError(.fileReadNoSuchFile) }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, FileIdentity(info) == self else { throw CocoaError(.fileReadNoSuchFile) }
        guard downloading || info.st_flags & UInt32(SF_DATALESS) == 0 else { throw CocoaError(.ubiquitousFileUnavailable) }
        let result = try read(handle, Int(info.st_size))
        guard FileIdentity(url) == self else { throw CocoaError(.fileReadNoSuchFile) }
        return result
    }
}

extension Data {
    var strictUTF8: String? {
        let text = String(decoding: self, as: UTF8.self)
        return text.utf8.elementsEqual(self) ? text : nil
    }
}

extension GeneratedFile {
    func readText() throws -> String {
        guard let identity else { throw CocoaError(.fileReadNoSuchFile) }
        return try identity.withVerifiedFile(at: url) { handle, _ in
            guard let data = try handle.readToEnd() else { throw CocoaError(.fileReadCorruptFile) }
            guard let text = data.strictUTF8 else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            return text
        }
    }
}

@MainActor
final class TemporaryStorage {
    nonisolated let root: URL
    private nonisolated let lock: FileHandle?
    private var receivingFolders: Set<String> = []

    // Old versions clear Shelves without locking. Lock the parent so removing the
    // empty data directory and its ownership attributes never releases the lock.
    init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws {
        let parent = temporaryDirectory.appendingPathComponent("Okineko", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // Without the suffix, Spotlight can log the full path of a file that is gone before it is indexed (verification.md §52).
        root = parent.appendingPathComponent("Items.noindex", isDirectory: true)
    }

    nonisolated init(root: URL) {
        self.root = root
        lock = nil
    }

    private nonisolated var ownsParent: Bool {
        guard let lock else { return true }
        var info = stat()
        guard fstat(lock.fileDescriptor, &info) == 0, let identity = FileIdentity(info) else { return false }
        return FileIdentity(root.deletingLastPathComponent()) == identity
    }

    nonisolated func directory() throws -> URL {
        guard ownsParent else { throw CocoaError(.fileWriteNoPermission) }
        if let identity = FileIdentity(root) {
            guard identity.isDirectory else { throw CocoaError(.fileWriteNoPermission) }
        } else {
            try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            guard let identity = FileIdentity(root) else { throw CocoaError(.fileWriteUnknown) }
            do {
                try mark(identity, path: ".")
            } catch {
                identity.remove(at: root)
                throw error
            }
        }
        return root
    }

    func makeFolder(receiving: Bool = false) throws -> URL {
        let url = try directory().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try record(GeneratedFile(url: url))
        if receiving { receivingFolders.insert(url.lastPathComponent) }
        return url
    }

    func write(_ data: Data, named name: String) throws -> GeneratedFile {
        let url = Self.uniqueURL(for: name, in: try directory())
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, let identity = FileIdentity(info) else { throw CocoaError(.fileWriteUnknown) }
        let file = GeneratedFile(url: url, identity: identity)
        try record(file)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
            return file
        } catch {
            discard(file)
            throw error
        }
    }

    // Keep ownership on the directory so copying a file never copies its cleanup record.
    func record(_ file: GeneratedFile) throws {
        guard let path = managedPath(file.url) else { throw CocoaError(.fileWriteNoPermission) }
        do {
            try recordTree(file, path: path)
        } catch {
            // Without its record, for example on a full volume, no later cleanup would delete the file.
            discard(file)
            if let identity = file.identity { deleteUnrecorded(file.url, identity) }
            throw error
        }
    }

    /// Deletes what `recordTree` would have recorded.
    private func deleteUnrecorded(_ url: URL, _ identity: FileIdentity) {
        if identity.isDirectory, FileIdentity(url) == identity,
           let contents = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            for child in contents {
                if let identity = FileIdentity(child) { deleteUnrecorded(child, identity) }
            }
        }
        identity.remove(at: url)
    }

    private func recordTree(_ file: GeneratedFile, path: String) throws {
        guard let identity = file.identity, FileIdentity(file.url) == identity else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try mark(identity, path: path)
        if identity.isDirectory && path.contains("/") {
            let contents = try FileManager.default.contentsOfDirectory(at: file.url, includingPropertiesForKeys: nil)
            for child in contents {
                let entry = GeneratedFile(url: child)
                guard entry.identity != nil else { continue }
                try recordTree(entry, path: path + "/" + child.lastPathComponent)
            }
        }
    }

    private func managedPath(_ url: URL) -> String? {
        guard ownsParent, let base = FileIdentity(root), base.isDirectory else { return nil }
        let folder = url.deletingLastPathComponent()
        guard let identity = FileIdentity(folder), identity.isDirectory else { return nil }
        if identity == base { return url.lastPathComponent }
        guard FileIdentity(folder.deletingLastPathComponent()) == base,
              matchingAttribute(identity, path: folder.lastPathComponent) != nil else { return nil }
        return folder.lastPathComponent + "/" + url.lastPathComponent
    }

    private nonisolated func mark(_ identity: FileIdentity, path: String) throws {
        guard setxattr(root.path, identity.attributes(for: path)[0], path, path.utf8.count, 0, XATTR_NOFOLLOW) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func matchingAttribute(_ identity: FileIdentity, path: String) -> String? {
        guard identity.device == FileIdentity(root)?.device else { return nil }
        var buffer = [UInt8](repeating: 0, count: path.utf8.count)
        return identity.attributes(for: path).first { name in
            getxattr(root.path, name, &buffer, buffer.count, 0, XATTR_NOFOLLOW) == buffer.count
                && buffer.elementsEqual(path.utf8)
        }
    }

    func discard(_ file: GeneratedFile) {
        guard let path = managedPath(file.url) else { return }
        discardTree(file, path: path)
        if path.contains("/") { discardEmptyFolder(file.url.deletingLastPathComponent()) }
    }

    private func discardTree(_ file: GeneratedFile, path: String) {
        guard let identity = file.identity, let attribute = matchingAttribute(identity, path: path) else { return }
        if identity.isDirectory, FileIdentity(file.url) == identity,
           let contents = try? FileManager.default.contentsOfDirectory(at: file.url, includingPropertiesForKeys: nil) {
            for child in contents {
                discardTree(GeneratedFile(url: child), path: path + "/" + child.lastPathComponent)
            }
        }
        removeEntry(file.url, identity: identity, path: path, attribute: attribute)
    }

    private func removeEntry(_ url: URL, identity: FileIdentity, path: String, attribute: String) {
        guard !receivingFolders.contains(path) else { return }
        if FileIdentity(url) == identity {
            guard identity.remove(at: url) else { return }
        }
        removexattr(root.path, attribute, XATTR_NOFOLLOW)
    }

    func finishReceiving(in folder: URL) {
        receivingFolders.remove(folder.lastPathComponent)
        discardEmptyFolder(folder)
    }

    private func discardEmptyFolder(_ folder: URL) {
        guard let identity = FileIdentity(folder), identity.isDirectory,
              let path = managedPath(folder), let attribute = matchingAttribute(identity, path: path) else { return }
        removeEntry(folder, identity: identity, path: path, attribute: attribute)
    }

    /// Deletes what this app has written, except for the files at `kept`, as `path(of:)` gives them.
    func removeAll(keeping kept: Set<String> = []) {
        guard ownsParent, let base = FileIdentity(root), base.isDirectory,
              let contents = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        let folders = Set(kept.compactMap { $0.contains("/") ? $0.prefix { $0 != "/" }.description : nil })
        for url in contents where !kept.contains(url.lastPathComponent) {
            guard folders.contains(url.lastPathComponent) else {
                discardTree(GeneratedFile(url: url), path: url.lastPathComponent)
                continue
            }
            let inside = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            for child in inside ?? [] where !kept.contains(path(of: child)) {
                discardTree(GeneratedFile(url: child), path: path(of: child))
            }
        }
        if kept.isEmpty, matchingAttribute(base, path: ".") != nil, FileIdentity(root) == base { rmdir(root.path) }
    }

    // MARK: Files that outlive the app (F34)

    /// The name of a file in here. A received one has a folder of its own.
    func path(of url: URL) -> String {
        let folder = url.deletingLastPathComponent()
        guard folder.lastPathComponent != root.lastPathComponent else { return url.lastPathComponent }
        return folder.lastPathComponent + "/" + url.lastPathComponent
    }

    /// The file that this app has written to `path`, unless it is gone or another one has taken its place.
    func recordedFile(at path: String) -> (url: URL, identity: FileIdentity?) {
        let url = root.appendingPathComponent(path)
        guard let identity = FileIdentity(url), matchingAttribute(identity, path: path) != nil else { return (url, nil) }
        return (url, identity)
    }

    /// Copies a file of another storage here. On APFS both share their blocks, so even a large one takes no time.
    func copy(_ file: GeneratedFile, ownFolder: Bool) throws -> GeneratedFile {
        guard let source = file.identity, FileIdentity(file.url) == source else { throw CocoaError(.fileReadNoSuchFile) }
        let folder = ownFolder ? try makeFolder() : try directory()
        let url = Self.uniqueURL(for: file.url.lastPathComponent, in: folder)
        do {
            try FileManager.default.copyItem(at: file.url, to: url)
            let copy = GeneratedFile(id: file.id, url: url, identity: FileIdentity(url), cardPreview: file.cardPreview)
            try record(copy)
            return copy
        } catch {
            if let identity = FileIdentity(url) { deleteUnrecorded(url, identity) }
            if ownFolder { discard(GeneratedFile(url: folder)) }
            throw error
        }
    }

    /// A URL for `name` in `directory` that does not exist yet: "name.ext", "name 2.ext", …
    /// Keeps the whole name within 255 UTF-8 bytes, including its extension and number.
    static func uniqueURL(for name: String, in directory: URL) -> URL {
        // File URLs can expose decomposed Unicode, which takes more UTF-8 bytes for e.g. ペ or ジ.
        let base = (name as NSString).deletingPathExtension.decomposedStringWithCanonicalMapping
        let ext = (name as NSString).pathExtension
        let extensionSuffix = ext.isEmpty ? "" : ".\(ext)"
        var number = 1
        while true {
            let suffix = (number == 1 ? "" : " \(number)") + extensionSuffix
            let budget = 255 - suffix.utf8.count
            var bytes = 0
            let shortened = base.prefix { character in
                bytes += character.utf8.count
                return bytes <= budget
            }
            let stem = shortened.isEmpty ? "ファイル" : String(shortened)
            let candidate = directory.appendingPathComponent(stem + suffix)
            var info = stat()
            if lstat(candidate.path, &info) != 0 { return candidate }
            number += 1
        }
    }
}
