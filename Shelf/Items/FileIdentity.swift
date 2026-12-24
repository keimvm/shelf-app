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
    let device: dev_t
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
