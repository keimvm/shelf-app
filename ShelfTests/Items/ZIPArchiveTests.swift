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
            #expect {
                _ = try ZIPArchive.make([first, item])
            } throws: { error in
                guard let failure = error as? ZIPArchive.Failure else { return false }
                return failure.index == 1 && !failure.reason.isEmpty
            }
        }
        #expect(try Data(contentsOf: replaced.url) == Data("replacement".utf8))
        #expect(try Data(contentsOf: original) == Data("x".utf8))
    }

    @Test(arguments: [65_534, 65_535])
    func entryCountIsCheckedBeforeReadingFiles(count: Int) throws {
        let missing = FileReference(url: files.storage.root.appendingPathComponent("missing"))
        let entries = Array(repeating: ShelfItem.file(missing), count: count)
        #expect {
            _ = try ZIPArchive.make(entries)
        } throws: { error in
            guard let failure = error as? ZIPArchive.Failure else { return false }
            // At the limit it reaches the missing first file. The next count is reserved for ZIP64.
            if count == 65_534 { return failure.index == 0 && failure.reason.contains(ItemProblem.missing.advice) }
            return failure.index == 65_534 && failure.reason.contains("65,534")
        }
    }

    @Test func theCombinedSizeLimitIncludesTheLastByte() throws {
        let first = try files.makeFile("1.txt")
        let large = try files.makeFile("2.bin")
        let handle = try FileHandle(forWritingTo: large)
        defer { try? handle.close() }
        let limit = 64 * 1024 * 1024
        try handle.truncate(atOffset: UInt64(limit - 1))
        func selection() -> [ShelfItem] { [.file(FileReference(url: first)), .file(FileReference(url: large))] }
        let archive = try ZIPArchive.make(selection())
        #expect(archive.names == ["1.txt", "2.bin"])
        #expect(archive.data.count > limit)

        try handle.truncate(atOffset: UInt64(limit))
        let items = selection()
        #expect {
            _ = try ZIPArchive.make(items)
        } throws: { error in
            guard let failure = error as? ZIPArchive.Failure else { return false }
            return failure.index == 1 && failure.reason.contains("合計が 64 MiB（約 67 MB）を超える")
        }
    }

    @Test func editsAfterSelectionUseTheSizeOfTheOpenFile() throws {
        let first = ShelfItem.file(FileReference(url: try files.makeFile("1.txt")))
        let url = try files.makeFile("2.bin")
        let small = ShelfItem.file(FileReference(url: url))
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(ZIPArchive.sizeLimit))
        let large = ShelfItem.file(FileReference(url: url))
        #expect(small.identity == large.identity)
        #expect {
            _ = try ZIPArchive.make([first, small])
        } throws: { error in
            guard let failure = error as? ZIPArchive.Failure else { return false }
            return failure.index == 1 && failure.reason.contains(ZIPArchive.sizeLimitDescription)
        }

        try handle.truncate(atOffset: 0)
        let zip = try ZIPArchive.make([first, large])
        let archive = try files.storage.write(zip.data, named: "Okineko.zip")
        try files.storage.checkZIP(at: archive.url, contents: ["1.txt": Data("x".utf8), "2.bin": Data()])
    }

    @Test func anUnreachableOriginalIsReportedWithItsProblem() throws {
        let missing = try files.storage.directory().appendingPathComponent("未取得.pdf")
        let item = ShelfItem.file(FileReference(url: missing))
        #expect {
            _ = try ZIPArchive.make([item])
        } throws: { error in
            (error as? ZIPArchive.Failure)?.reason == "見つかりません：" + ItemProblem.missing.advice
        }
    }

    @Test func cancellationDoesNotProduceAnArchive() async throws {
        let items = try ["a.txt", "b.txt"].map { ShelfItem.file(FileReference(url: try files.makeFile($0))) }
        let task = Task { try ZIPArchive.make(items) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
