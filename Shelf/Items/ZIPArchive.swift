import Foundation
import zlib

struct ZIPArchive: Sendable {
    let id = UUID()
    /// Mapped from a file that no longer has a name (`Output`), so even a large archive takes up next to no memory.
    let data: Data
    let names: [String]

    struct Failure: Error {
        let index: Int
        let reason: String
    }

    /// In decimal units, as Finder counts. ZIP32 can address 4 GiB. The rest of it is more than the headers of
    /// 65,534 files with the longest names take.
    static let sizeLimit = 4_000_000_000
    static let sizeLimitDescription = "4 GB"

    static func make(_ items: [ShelfItem]) throws -> ZIPArchive {
        try make(items, in: FileManager.default.temporaryDirectory)
    }

    static func make(_ items: [ShelfItem], in folder: URL) throws -> ZIPArchive {
        try Task.checkCancellation()
        guard items.count < UInt16.max else {
            throw Failure(index: 65_534, reason: "65,534 件までまとめられます")
        }

        let entries = try entries(for: items)
        var archive = try Output(in: folder, expecting: entries.reduce(0) { $0 + $1.size })
        var directory = Data()
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            do {
                try entry.identity.withVerifiedFile(at: items[index].url) { handle, size in
                    guard size == entry.size else { throw CocoaError(.fileReadCorruptFile) }
                    try append(handle, size: size, name: Data(entry.name.utf8), to: &archive, directory: &directory)
                }
            } catch let failure as FormFailure {
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Failure(index: index, reason: "読み取れないか、ファイルが変更されました")
            }
        }

        let offset = archive.count
        var end = Data()
        end.zip32(0x06054b50)
        end.zip16(0, 0, UInt16(items.count), UInt16(items.count))
        end.zip32(UInt32(directory.count))
        end.zip32(UInt32(offset))
        end.zip16(0)
        try archive.append(directory + end)
        try Task.checkCancellation()
        return ZIPArchive(data: try archive.map(), names: entries.map(\.name))
    }

    private struct Entry {
        let identity: FileIdentity
        let name: String
        let size: Int
    }

    /// Finds what cannot be included before gigabytes are copied for nothing. No contents are read for this.
    private static func entries(for items: [ShelfItem]) throws -> [Entry] {
        var remaining = sizeLimit
        var names = Names()
        return try items.enumerated().map { index, item in
            try Task.checkCancellation()
            if let problem = item.problem { throw Failure(index: index, reason: "\(problem.title)：\(problem.advice)") }
            guard let identity = item.identity, !identity.isDirectory else {
                throw Failure(index: index, reason: "通常のファイルだけを収録できます")
            }
            let name = try names.take(item.name, index: index)
            // The file can have been edited since it was put on the shelf. Reading it reports any other change.
            let size = FileIdentity(item.url)?.size ?? 0
            guard (0...remaining).contains(size) else {
                throw Failure(index: index, reason: "ここまでの合計が \(sizeLimitDescription) を超えるため、ZIP を作れません。選ぶ項目を減らしてください")
            }
            remaining -= size
            return Entry(identity: identity, name: name, size: size)
        }
    }

    private static func append(_ handle: FileHandle, size: Int, name: Data,
                               to archive: inout Output, directory: inout Data) throws {
        func modificationTime() throws -> timespec {
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0, info.st_size == size else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return info.st_mtimespec
        }

        var before = try modificationTime()
        var date = tm()
        guard localtime_r(&before.tv_sec, &date) != nil else { throw CocoaError(.fileReadUnknown) }
        let year = min(127, max(0, date.tm_year - 80))
        let dosDate = UInt16(year << 9 | (date.tm_mon + 1) << 5 | date.tm_mday)
        let dosTime = UInt16(date.tm_hour << 11 | date.tm_min << 5 | date.tm_sec / 2)

        /// The local header and the directory entry have these in common.
        func fields(checksum: UInt32) -> Data {
            var fields = Data()
            fields.zip16(20, 1 << 11, 0, dosTime, dosDate) // ZIP 2.0, UTF-8, stored
            fields.zip32(checksum)
            fields.zip32(UInt32(size))
            fields.zip32(UInt32(size))
            fields.zip16(UInt16(name.count), 0)
            return fields
        }

        let offset = archive.count
        var header = Data()
        header.zip32(0x04034b50)
        let start = offset + header.count
        try archive.append(header + fields(checksum: 0) + name)

        var crc: uLong = 0
        var left = size
        while left > 0 {
            try Task.checkCancellation()
            // Otherwise every chunk stays in memory until the whole archive is made.
            try autoreleasepool {
                guard let chunk = try handle.read(upToCount: min(left, 512 * 1024)), !chunk.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                crc = chunk.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
                try archive.append(chunk)
                left -= chunk.count
            }
        }
        let after = try modificationTime()
        guard before.isSame(as: after) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let complete = fields(checksum: UInt32(crc))
        try archive.overwrite(at: start, with: complete)

        directory.zip32(0x02014b50)
        directory.zip16(20)
        directory.append(complete)
        directory.zip16(0, 0, 0)
        directory.zip32(0)
        directory.zip32(UInt32(offset))
        directory.append(name)
    }

    /// The archive while it is written. Its file loses the name before anything is in it, so there is nothing to clean
    /// up: macOS frees the space with the last use of the archive, even if the app crashes.
    private struct Output {
        private let file: FileHandle
        private(set) var count = 0

        init(in folder: URL, expecting size: Int) throws {
            // Fail now rather than after filling up the disk for every other app. Some volumes give 0 or nothing.
            let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let room = values?.volumeAvailableCapacityForImportantUsage, room > 0, room < size {
                try Self.writing { throw POSIXError(.ENOSPC) }
            }
            // Without the suffix, Spotlight can log the path of a file that is already gone (verification.md §52).
            let url = folder.appendingPathComponent(UUID().uuidString + ".noindex")
            file = try Self.writing {
                let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                guard unlink(url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return file
            }
        }

        mutating func append(_ data: Data) throws {
            try Self.writing { try file.write(contentsOf: data) }
            count += data.count
        }

        func overwrite(at offset: Int, with data: Data) throws {
            try Self.writing {
                let written = data.withUnsafeBytes { pwrite(file.fileDescriptor, $0.baseAddress, $0.count, off_t(offset)) }
                guard written == data.count else { throw CocoaError(.fileWriteUnknown) }
            }
        }

        /// The mapping keeps the file after its descriptor is closed.
        func map() throws -> Data {
            try Self.writing {
                guard let start = mmap(nil, count, PROT_READ, MAP_PRIVATE, file.fileDescriptor, 0), start != MAP_FAILED else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                return Data(bytesNoCopy: start, count: count, deallocator: .unmap)
            }
        }

        /// A failure here is not about any of the items.
        private static func writing<T>(_ work: () throws -> T) throws -> T {
            do {
                return try work()
            } catch {
                throw FormFailure(reason: WriteFailure(error) == .full
                    ? "Mac の空き容量が足りず、ZIP を作れません。空きを作り、もう一度試してください" : ShelfForm.zip.failure)
            }
        }
    }

    private struct Names {
        var next: [String: Int] = [:]

        mutating func take(_ raw: String, index: Int) throws -> String {
            let name = raw.precomposedStringWithCanonicalMapping
            let invalid = Failure(index: index, reason: "ZIP に使えないファイル名です")
            // macOS extractors can consume ._ files as AppleDouble metadata.
            guard !name.isEmpty, name != ".", name != "..", !name.utf8.starts(with: "._".utf8),
                  name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.newlines)) == nil,
                  !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.isBidiControl }),
                  name.utf16.count <= 255 else { throw invalid }

            let key = name.folding(options: .caseInsensitive, locale: nil)
            guard var number = next[key] else {
                next[key] = 2
                return name
            }
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            while true {
                try Task.checkCancellation()
                let suffix = " \(number)" + (ext.isEmpty ? "" : ".\(ext)")
                var available = 255 - suffix.utf16.count
                let stem = base.prefix { character in
                    available -= character.utf16.count
                    return available >= 0
                }
                guard !stem.isEmpty else { throw invalid }
                let candidate = String(stem) + suffix
                let folded = candidate.folding(options: .caseInsensitive, locale: nil)
                number += 1
                if next[folded] == nil {
                    next[key] = number
                    next[folded] = 2
                    return candidate
                }
            }
        }
    }
}

private extension Data {
    mutating func zip16(_ values: UInt16...) {
        for value in values {
            Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
        }
    }

    mutating func zip32(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
