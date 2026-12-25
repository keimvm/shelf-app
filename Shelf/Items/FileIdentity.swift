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
    /// Not part of `==`, as a file that was written to is still the same one. Nil for a record of an earlier run.
    let version: Version?

    /// Tells what a file holds now from what it held before.
    ///
    /// An app can put the modification date back. The time of the last change of any kind still moves then.
    struct Version: Hashable, Sendable {
        private let device: dev_t
        private let number: ino_t
        private let size: off_t
        private let modified: Int
        private let changed: Int

        fileprivate init(_ info: stat) {
            // A file can have any date, even one that does not fit.
            func nanoseconds(_ time: timespec) -> Int { time.tv_sec &* 1_000_000_000 &+ time.tv_nsec }
            device = info.st_dev
            number = info.st_ino
            size = info.st_size
            modified = nanoseconds(info.st_mtimespec)
            changed = nanoseconds(info.st_ctimespec)
        }
    }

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
        version = Version(info)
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
        version = nil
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

    /// The creation date as Foundation gives it, without its look at the extended attributes, which asks a server again.
    ///
    /// A safe save copies this rounded date, which can change some nanoseconds of the time itself (verification.md §57).
    var creationDate: Date {
        Date(timeIntervalSinceReferenceDate: Double(created.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate
             + Double(created.tv_nsec) / 1_000_000_000)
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
