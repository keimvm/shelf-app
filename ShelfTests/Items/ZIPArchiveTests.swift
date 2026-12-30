import Foundation
import Testing
@testable import Shelf

@MainActor
struct ZIPArchiveTests {
    private let files = TestFiles()

    @Test func extractsOnlyTheSelectedFilesWithTheirOriginalBytesAndDistinctNames() throws {
        let storage = files.storage
        let first = try storage.makeFolder().appendingPathComponent("資料.pdf")
        let second = try storage.makeFolder().appendingPathComponent("資料.pdf")
        let binary = Data((0...255).map(UInt8.init)) + Data(repeating: 0xFF, count: 1024 * 1024)
        try binary.write(to: first)
        try Data("別の資料".utf8).write(to: second)
        let text = try storage.write(Data("本文\r\n".utf8), named: "メモ.txt")
        let link = try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.org/"], format: .xml, options: 0)
        let web = try storage.write(link, named: "出典.webloc")
        let empty = try storage.write(Data(), named: "空.png")
        let other = try files.makeFile("資料 2.PDF", contents: "先着")
        _ = try files.makeFile("選択外.txt")
        let zip = try ZIPArchive.make([
            .file(FileReference(url: second)), .file(FileReference(url: other)), .file(FileReference(url: first)),
            .generated(text, .text), .generated(web, .webURL), .generated(empty, .promise),
        ])
        #expect(zip.names == ["資料.pdf", "資料 2.PDF", "資料 3.pdf", "メモ.txt", "出典.webloc", "空.png"])
        let archive = try storage.write(zip.data, named: "Okineko.zip")
        let expected = [
            "資料.pdf": Data("別の資料".utf8), "資料 2.PDF": Data("先着".utf8), "資料 3.pdf": binary,
            "メモ.txt": Data("本文\r\n".utf8), "出典.webloc": link, "空.png": Data(),
        ]
        try storage.checkZIP(at: archive.url, contents: expected)
        #expect(try Data(contentsOf: first) == binary)
        #expect(try Data(contentsOf: second) == Data("別の資料".utf8))
    }

    @Test func refusesToFollowLinksOrReadAReplacementAndReportsTheFailingItem() throws {
        let folder = try files.storage.makeFolder()
        let original = try files.makeFile("原本.png")
        let first = ShelfItem.file(FileReference(url: original))
        let link = folder.appendingPathComponent("参照.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let replaced = try files.storage.write(Data(), named: "受信.pdf")
        try Data("replacement".utf8).write(to: replaced.url, options: .atomic)
        let hidden = try files.makeFile("._photo")
        let unsafe = try files.makeFile("..\\escape")
        let missing = try files.makeFile("削除.pdf")
        let stale = FileReference(url: missing)
        try FileManager.default.removeItem(at: missing)
        let invalid: [ShelfItem] = [
            .file(FileReference(url: folder)), .file(FileReference(url: link)), .generated(replaced, .promise),
            .file(FileReference(url: hidden)), .file(FileReference(url: unsafe)), .file(stale),
        ]
        for item in invalid {
            let failure = #expect(throws: ZIPArchive.Failure.self) { try ZIPArchive.make([first, item]) }
            #expect(failure?.index == 1, "\(item.name)")
            #expect(failure?.reason.isEmpty == false, "\(item.name)")
        }
        #expect(try Data(contentsOf: replaced.url) == Data("replacement".utf8))
        #expect(try Data(contentsOf: original) == Data("x".utf8))
    }

    @Test(arguments: [65_534, 65_535])
    func entryCountIsCheckedBeforeReadingFiles(count: Int) throws {
        let missing = FileReference(url: files.storage.root.appendingPathComponent("missing"))
        let entries = Array(repeating: ShelfItem.file(missing), count: count)
        let failure = try #require(throws: ZIPArchive.Failure.self) { try ZIPArchive.make(entries) }
        // At the limit it reaches the missing first file. The next count is reserved for ZIP64.
        #expect(failure.index == (count == 65_534 ? 0 : 65_534))
        #expect(failure.reason.contains(count == 65_534 ? ItemProblem.missing.advice : "65,534"))
    }

    @Test func theCombinedSizeLimitIncludesTheLastByteAndIsCheckedBeforeReadingFiles() throws {
        // Reading this one fails, so nothing is copied even when the sizes fit.
        let replaced = try files.storage.write(Data(), named: "1.txt")
        try Data("x".utf8).write(to: replaced.url, options: .atomic)
        let large = try files.makeFile("2.bin")
        let handle = try FileHandle(forWritingTo: large)
        defer { try? handle.close() }
        let items: [ShelfItem] = [.generated(replaced, .text), .file(FileReference(url: large))]
        try handle.truncate(atOffset: 3_999_999_999)
        var failure = try #require(throws: ZIPArchive.Failure.self) { try ZIPArchive.make(items) }
        #expect(failure.index == 0)
        #expect(!failure.reason.contains("4 GB"))

        try handle.truncate(atOffset: 4_000_000_000)
        failure = try #require(throws: ZIPArchive.Failure.self) { try ZIPArchive.make(items) }
        #expect(failure.index == 1)
        #expect(failure.reason.contains("合計が 4 GB を超える"))
    }

    @Test func aLargeArchiveStaysOutOfMemoryAndLeavesNoFile() throws {
        let large = try files.makeFile("動画.mov")
        let size = 100_000_000
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(size))
        try handle.seek(toOffset: UInt64(size - 4))
        try handle.write(contentsOf: Data("last".utf8))
        try handle.close()
        let items = [large, try files.makeFile("後.txt")].map { ShelfItem.file(FileReference(url: $0)) }
        let folder = try files.storage.makeFolder()
        let memory = try footprint()
        let zip = try ZIPArchive.make(items, in: folder)
        #expect(try footprint() - memory < size / 4)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(zip.data.count > size)
        let archive = try files.storage.write(zip.data, named: "Okineko.zip")
        try files.storage.checkZIP(at: archive.url, contents: ["動画.mov": try Data(contentsOf: large, options: .alwaysMapped), "後.txt": Data("x".utf8)])
    }

    private func footprint() throws -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        try #require(result == KERN_SUCCESS)
        return Int(info.phys_footprint)
    }

    @Test func editsAfterSelectionUseTheSizeOfTheOpenFile() throws {
        let first = ShelfItem.file(FileReference(url: try files.makeFile("1.txt")))
        let url = try files.makeFile("2.bin")
        let small = ShelfItem.file(FileReference(url: url))
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        // Together with the first file, one byte more than fits.
        try handle.truncate(atOffset: UInt64(ZIPArchive.sizeLimit))
        let large = ShelfItem.file(FileReference(url: url))
        #expect(small.identity == large.identity)
        let failure = #expect(throws: ZIPArchive.Failure.self) { try ZIPArchive.make([first, small]) }
        #expect(failure?.index == 1)
        #expect(failure?.reason.contains(ZIPArchive.sizeLimitDescription) == true)

        try handle.truncate(atOffset: 0)
        let zip = try ZIPArchive.make([first, large])
        let archive = try files.storage.write(zip.data, named: "Okineko.zip")
        try files.storage.checkZIP(at: archive.url, contents: ["1.txt": Data("x".utf8), "2.bin": Data()])
    }

    @Test func anUnreachableOriginalIsReportedWithItsProblem() throws {
        let missing = try files.storage.directory().appendingPathComponent("未取得.pdf")
        let item = ShelfItem.file(FileReference(url: missing))
        let failure = try #require(throws: ZIPArchive.Failure.self) { try ZIPArchive.make([item]) }
        #expect(failure.reason == "見つかりません：" + ItemProblem.missing.advice)
    }

    @Test func cancellationDoesNotProduceAnArchive() async throws {
        let items = try ["a.txt", "b.txt"].map { ShelfItem.file(FileReference(url: try files.makeFile($0))) }
        let task = Task { try ZIPArchive.make(items) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
