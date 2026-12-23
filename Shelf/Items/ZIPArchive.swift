import Foundation
import zlib

struct ZIPArchive: Sendable {
    let id = UUID()
    let data: Data
    let names: [String]

    struct Failure: Error {
        let index: Int
        let reason: String
    }

    static let sizeLimit = 64 * 1024 * 1024
    /// Finder counts in decimal megabytes, so both units are given.
    static let sizeLimitDescription = "64 MiB（約 67 MB）"

    static func make(_ items: [ShelfItem]) throws -> ZIPArchive {
        try Task.checkCancellation()
        guard items.count < UInt16.max else {
            throw Failure(index: 65_534, reason: "65,534 件までまとめられます")
        }

        var remaining = sizeLimit
        var names = Names()
        var entries: [String] = []
        var archive = Data(capacity: try estimatedSize(of: items))
        var directory = Data()
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            if let problem = item.problem { throw Failure(index: index, reason: "\(problem.title)：\(problem.advice)") }
            guard let identity = item.identity, !identity.isDirectory else {
                throw Failure(index: index, reason: "通常のファイルだけを収録できます")
            }
            let name = try names.take(item.name, index: index)
            entries.append(name)
            do {
                try identity.withVerifiedFile(at: item.url) { handle, size in
                    guard (0...remaining).contains(size) else {
                        throw Failure(index: index, reason: "ここまでの合計が \(sizeLimitDescription)を超えるため、ZIP を作れません。選ぶ項目を減らしてください")
                    }
                    remaining -= size
                    try append(handle, size: size, name: Data(name.utf8), to: &archive, directory: &directory)
                }
            } catch let failure as Failure {
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Failure(index: index, reason: "読み取れないか、ファイルが変更されました")
            }
        }

        let offset = archive.count
        archive.append(directory)
        archive.zip32(0x06054b50)
        archive.zip16(0, 0, UInt16(items.count), UInt16(items.count))
        archive.zip32(UInt32(directory.count))
        archive.zip32(UInt32(offset))
        archive.zip16(0)
        try Task.checkCancellation()
        return ZIPArchive(data: archive, names: entries)
    }

    /// Growing a large Data repeatedly leaves freed buffers in the process footprint (verification.md §44).
    /// The estimate never decides whether an item fits. Check the open file in selection order above.
    private static func estimatedSize(of items: [ShelfItem]) throws -> Int {
        var contents = 0
        var headers = 22 // End of central directory.
        for item in items {
            try Task.checkCancellation()
            guard let size = item.identity?.sizeHint, (0...sizeLimit - contents).contains(size) else { break }
            contents += size
            // Local header and directory entry each include the name, possibly with a suffix up to " 65534".
            headers += 30 + 46 + 2 * (item.name.utf8.count + 6)
        }
        return contents + headers
    }

    private static func append(_ handle: FileHandle, size: Int, name: Data,
                               to archive: inout Data, directory: inout Data) throws {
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

        let offset = archive.count
        archive.zip32(0x04034b50)
        let fields = archive.count
        archive.zip16(20, 1 << 11, 0, dosTime, dosDate) // ZIP 2.0, UTF-8, stored
        let checksum = archive.count
        archive.zip32(0)
        archive.zip32(UInt32(size))
        archive.zip32(UInt32(size))
        archive.zip16(UInt16(name.count), 0)
        let end = archive.count
        archive.append(name)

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
                archive.append(chunk)
                left -= chunk.count
            }
        }
        let after = try modificationTime()
        guard before.isSame(as: after) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        archive.withUnsafeMutableBytes {
            $0.storeBytes(of: UInt32(crc).littleEndian, toByteOffset: checksum, as: UInt32.self)
        }

        directory.zip32(0x02014b50)
        directory.zip16(20)
        directory.append(archive[fields..<end])
        directory.zip16(0, 0, 0)
        directory.zip32(0)
        directory.zip32(UInt32(offset))
        directory.append(name)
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
