import Foundation
import Testing
@testable import Shelf

/// What a workspace is called, and what is left of it for the next start of the app (F33, F34).
@MainActor
final class WorkspaceTests {
    private let files = TestFiles()
    private let workspaces = TestFiles()
    private var folder: URL { workspaces.storage.root }
    private var list: URL { folder.appendingPathComponent("Workspaces.json") }
    private var recovery: URL { folder.appendingPathComponent("Workspaces.noindex/Recovery.json") }

    private func original(_ path: String, isFolder: Bool = false) throws -> ShelfItem {
        let url = try files.storage.directory().appendingPathComponent(path)
        try FileManager.default.createDirectory(at: isFolder ? url : url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !isFolder { try Data("x".utf8).write(to: url) }
        return .file(FileReference(url: url))
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: Names

    @Test func theNameComesFromTheFolderOfTheOriginals() throws {
        let brochure = [try original("会社案内/表紙.png"), try original("会社案内/本文.md")]
        let other = try original("見積/A社.xlsx")
        let text = ShelfItem.generated(try files.storage.write(Data("メモ".utf8), named: "メモ.txt"), .text)
        #expect(Workspace.suggestedName(for: [other] + brochure + [text], besides: []) == "会社案内")
        #expect(Workspace.suggestedName(for: brochure, besides: ["会社案内"]) == "会社案内 2")
        #expect(Workspace.suggestedName(for: brochure, besides: ["会社案内", "会社案内 2"]) == "会社案内 3")
        #expect(Workspace.suggestedName(for: [try original("会社案内/写真", isFolder: true)], besides: []) == "写真")
        #expect(Workspace.suggestedName(for: [text], besides: []) == "作業場 1")
        #expect(Workspace.suggestedName(for: [], besides: ["作業場 1", "会社案内"]) == "作業場 2")
    }

    /// The name of the desktop says nothing about the work.
    @Test(arguments: ["", "Desktop", "Documents", "Downloads"])
    func aFolderThatHasEverythingGivesNoName(folder: String) throws {
        let home = try files.storage.directory().appendingPathComponent("home").path
        let item = try original("home/\(folder)/a.txt")
        #expect(Workspace.suggestedName(for: [item], besides: [], home: home) == "作業場 1")
        #expect(Workspace.suggestedName(for: [try original("home/\(folder)/秋/a.txt")], besides: [], home: home) == "秋")
        #expect(!Workspace.userHome.contains("/Containers/"))
    }

    @Test func aNameIsOneLineWithSomethingInIt() {
        #expect(Workspace.cleaned("  秋の\n案内 ") == "秋の 案内")
        #expect(Workspace.cleaned(" \n ") == nil)
        #expect(Workspace.cleaned(String(repeating: "あ", count: 100))?.count == 60)
    }

    @Test func everyCoatIsUsedBeforeOneComesAgain() {
        var taken: [Coat] = []
        for _ in 1...5 { taken.append(.next(besides: taken)) }
        #expect(Set(taken).count == 5 && !taken.contains(.kuro))
        #expect(Coat.next(besides: taken) == taken[0])
        #expect(Coat.next(besides: Array(taken.dropFirst(2)) + [taken[0]]) == taken[1])
    }

    // MARK: The list

    private func restart() -> (store: WorkspaceStore, contents: WorkspaceStore.Contents) {
        let next = WorkspaceStore(folder: folder)
        let contents = next.load()
        next.cleanUp(keeping: contents)
        return (next, contents)
    }

    @Test func nothingIsWrittenWithoutAWorkspace() throws {
        let store = WorkspaceStore(folder: folder)
        #expect(store.load() == WorkspaceStore.Contents())
        try store.save(WorkspaceStore.Contents())
        store.cleanUp(keeping: WorkspaceStore.Contents())
        #expect(!exists(folder))
    }

    private func cat(_ name: String, in store: WorkspaceStore) -> Cat {
        let workspace = Workspace(name: name, coat: .mike)
        return Cat(workspace, storage: store.storage(for: workspace.id))
    }

    private func save(_ cats: [Cat], in store: WorkspaceStore) throws {
        try store.save(WorkspaceStore.Contents(current: cats.first?.id, entries: cats.compactMap(\.entry)))
        cats.forEach { $0.shelf.releaseAccess() }
    }

    @Test func originalsAndFilesOfTheAppComeBack() throws {
        let store = WorkspaceStore(folder: folder)
        let cat = cat("会社案内", in: store)
        var text = try cat.storage.write(Data("# 見出し".utf8), named: "見出し.md")
        text.cardPreview = "見出し"
        let received = try cat.storage.makeFolder().appendingPathComponent("写真.heic")
        try Data("photo".utf8).write(to: received)
        let photo = GeneratedFile(url: received)
        try cat.storage.record(photo)
        let leftover = try cat.storage.write(Data("old".utf8), named: "外した.txt")
        cat.shelf.append([try original("会社案内/本文.md"), .generated(text, .text), .generated(photo, .promise)])
        let entry = try #require(cat.entry)
        try save([cat], in: store)

        let (next, contents) = restart()
        #expect(contents.current == cat.id && contents.entries == [entry])
        let back = Cat(try #require(contents.entries.first), storage: next.storage(for: cat.id))
        defer { back.shelf.releaseAccess() }
        #expect(back.id == cat.id && back.name == "会社案内" && back.coat == .mike)
        let items = back.shelf.refreshedItems(back.shelf.items.map(\.id))
        #expect(items.map(\.id) == cat.shelf.items.map(\.id))
        #expect(items.allSatisfy { $0.isAvailable })
        #expect(try items[1].generatedFile?.readText() == "# 見出し")
        #expect(items[1].generatedFile?.cardPreview == "見出し")
        #expect(items[2].generatedFile?.url.lastPathComponent == "写真.heic")
        #expect(back.entry == entry)
        #expect(exists(received) && !exists(leftover.url))
    }

    /// v0.4.0 puts the whole list aside when there is a kind in it that it does not know.
    @Test func imagesAndPDFsComeBackAndOlderVersionsCanStillReadTheList() throws {
        let store = WorkspaceStore(folder: folder)
        let cat = cat("会社案内", in: store)
        cat.shelf.append([.generated(try cat.storage.write(try imageData(.png), named: "画像.png"), .image),
                          .generated(try cat.storage.write(Data("%PDF".utf8), named: "報告.pdf"), .pdf),
                          .generated(try cat.storage.write(Data("本文".utf8), named: "本文.txt"), .text)])
        try save([cat], in: store)
        let written = try String(contentsOf: list, encoding: .utf8)
        #expect(written.components(separatedBy: #""kind":"promise""#).count == 3 && written.contains(#""kind":"text""#))
        #expect(written.components(separatedBy: "isImage").count == 2)
        #expect(written.components(separatedBy: "isPDF").count == 2)

        let (next, contents) = restart()
        let back = Cat(try #require(contents.entries.first), storage: next.storage(for: cat.id))
        #expect(back.shelf.items == cat.shelf.items && back.shelf.items.allSatisfy(\.isAvailable))
        #expect(back.entry == contents.entries.first)
    }

    /// Someone else's file at the place of ours is neither shown nor deleted.
    @Test func aFileThatIsNotOursIsNotTakenForOurs() throws {
        let store = WorkspaceStore(folder: folder)
        let cat = cat("会社案内", in: store)
        let text = try cat.storage.write(Data("本文".utf8), named: "本文.txt")
        cat.shelf.append([.generated(text, .text)])
        try save([cat], in: store)
        try FileManager.default.removeItem(at: text.url)
        try Data("OTHER".utf8).write(to: text.url)

        let (next, contents) = restart()
        let back = Cat(try #require(contents.entries.first), storage: next.storage(for: cat.id))
        #expect(back.shelf.items.count == 1 && back.shelf.items[0].isAvailable == false)
        next.cleanUp(keeping: WorkspaceStore.Contents())
        #expect(try String(contentsOf: text.url, encoding: .utf8) == "OTHER")
    }

    @Test func theFilesGoWithTheirWorkspace() throws {
        let store = WorkspaceStore(folder: folder)
        let cats = [cat("会社案内", in: store), cat("見積", in: store)]
        for cat in cats { cat.shelf.append([.generated(try cat.storage.write(Data("本文".utf8), named: "本文.txt"), .text)]) }
        try save(cats, in: store)
        try save([cats[1]], in: store)
        #expect(exists(cats[0].storage.root))
        #expect(restart().contents.entries.map(\.workspace.name) == ["見積"])
        #expect(!exists(cats[0].storage.root) && exists(cats[1].storage.root))
    }

    // MARK: Recovery

    /// Only the directory of the main list is read-only. Workspaces.noindex remains writable.
    private func withoutListWrites<T>(_ body: () throws -> T) throws -> T {
        let manager = FileManager.default
        let permissions = try #require(manager.attributesOfItem(atPath: folder.path)[.posixPermissions])
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: folder.path) }
        return try body()
    }

    @Test(arguments: ["{", #"{"version":2,"entries":[]}"#], [false, true])
    func aListThatCannotBeReadIsPutAside(text: String, withRecovery: Bool) throws {
        let store = WorkspaceStore(folder: folder)
        let cat = cat("会社案内", in: store)
        let file = try cat.storage.write(Data("本文".utf8), named: "本文.txt")
        cat.shelf.append([.generated(file, .text)])
        try save([cat], in: store)
        try Data(text.utf8).write(to: list)
        let unread = folder.appendingPathComponent("Workspaces-unread.json")
        let earlier = folder.appendingPathComponent("Workspaces-unread-recovery.json")
        if withRecovery {
            try Data("previous".utf8).write(to: earlier)
            try Data("pending".utf8).write(to: recovery)
        }

        let (next, contents) = restart()
        #expect(next.hasUnreadList && contents.entries.isEmpty)
        #expect(!exists(list) && !exists(recovery))
        #expect(try String(contentsOf: unread, encoding: .utf8) == text)
        if withRecovery {
            #expect(try String(contentsOf: earlier, encoding: .utf8) == "previous")
            let copy = folder.appendingPathComponent("Workspaces-unread-recovery 2.json")
            #expect(try String(contentsOf: copy, encoding: .utf8) == "pending")
        }
        let other = self.cat("見積", in: next)
        try save([other], in: next)
        #expect(restart().contents.entries.map(\.workspace.name) == ["見積"])
        #expect(try Data(contentsOf: file.url) == Data("本文".utf8))
    }

    @Test(arguments: ["{", #"{"contents":{"version":2,"entries":[]}}"#])
    func anUnreadableRecoveryProtectsTheListAndUnlistedFiles(text: String) throws {
        let store = WorkspaceStore(folder: folder)
        let known = cat("記録済み", in: store)
        try save([known], in: store)
        let saved = try Data(contentsOf: list)
        let pending = try cat("未保存", in: store).storage.write(Data("未保存".utf8), named: "pending.txt")
        try Data(text.utf8).write(to: recovery)

        let (next, contents) = restart()
        #expect(next.hasUnreadList && contents.current == known.id)
        #expect(contents.entries.map(\.workspace.id) == [known.id])
        #expect(throws: CocoaError(.fileWriteNoPermission)) { try next.save(.init()) }
        next.cleanUp(keeping: .init())
        #expect(try Data(contentsOf: list) == saved)
        #expect(try Data(contentsOf: recovery) == Data(text.utf8))
        #expect(try Data(contentsOf: pending.url) == Data("未保存".utf8))
    }

    @Test func failingToPutTheListAsideBlocksLaterWritesAndCleanup() throws {
        let store = WorkspaceStore(folder: folder)
        let pending = try cat("未保存", in: store).storage.write(Data("本文".utf8), named: "pending.txt")
        try Data("{".utf8).write(to: list)
        let (next, contents) = try withoutListWrites { restart() }
        #expect(next.hasUnreadList && contents.entries.isEmpty)
        // Even after the directory becomes writable we still have no safe inventory.
        let other = cat("新規", in: next)
        #expect(throws: CocoaError(.fileWriteNoPermission)) { try save([other], in: next) }
        next.cleanUp(keeping: .init())
        #expect(try Data(contentsOf: list) == Data("{".utf8))
        #expect(try Data(contentsOf: pending.url) == Data("本文".utf8))
    }

    @Test func whatCannotBeWrittenIsReported() throws {
        try Data().write(to: folder)
        let store = WorkspaceStore(folder: folder)
        let entry = WorkspaceStore.Entry(workspace: Workspace(name: "会社案内", coat: .mike))
        #expect(throws: (any Error).self) { try store.save(WorkspaceStore.Contents(entries: [entry])) }
        try FileManager.default.removeItem(at: folder)
        try store.save(WorkspaceStore.Contents(entries: [entry]))
        #expect(restart().contents.entries == [entry])
    }

    /// The app can quit between replacing the list and removing its recovery copy.
    @Test func anOlderRecoveryNeverReplacesANewerList() throws {
        let store = WorkspaceStore(folder: folder)
        let cat = cat("会社案内", in: store)
        try save([cat], in: store)
        _ = try cat.storage.directory()
        let pending = try withoutListWrites {
            cat.rename("途中")
            #expect(throws: (any Error).self) { try save([cat], in: store) }
            return try Data(contentsOf: recovery)
        }
        cat.rename("完了")
        try save([cat], in: store)
        #expect(!exists(recovery))
        try pending.write(to: recovery)
        let (next, contents) = restart()
        #expect(contents.entries.map(\.workspace.name) == ["完了"])
        try next.save(contents)
        #expect(!exists(recovery))
    }

    @Test func aCrashAfterDeletionCleansOnlyWorkspacesCreatedAfterTheUnreadList() throws {
        let store = WorkspaceStore(folder: folder)
        let old = cat("会社案内", in: store)
        let protected = try old.storage.write(Data("old".utf8), named: "old.txt")
        try Data("{".utf8).write(to: list)
        let next = restart().store
        let later = cat("見積", in: next)
        let disposable = try later.storage.write(Data("new".utf8), named: "new.txt")
        later.shelf.append([.generated(disposable, .text)])
        try save([later], in: next)
        let restarted = restart().store
        try save([], in: restarted)
        #expect(exists(disposable.url))
        _ = restart()
        #expect(!exists(disposable.url))
        #expect(try String(contentsOf: protected.url, encoding: .utf8) == "old")
    }

    @Test func aReplacementAtTheRecoveryPathIsNeitherOverwrittenNorRemoved() throws {
        let store = WorkspaceStore(folder: folder)
        let cat = cat("会社案内", in: store)
        try save([cat], in: store)
        _ = try cat.storage.directory()
        try withoutListWrites {
            cat.rename("見積")
            #expect(throws: (any Error).self) { try save([cat], in: store) }
            try FileManager.default.removeItem(at: recovery)
            try Data("OTHER".utf8).write(to: recovery)
            #expect(throws: (any Error).self) { try save([cat], in: store) }
        }
        #expect(throws: (any Error).self) { try save([cat], in: store) }
        #expect(try String(contentsOf: recovery, encoding: .utf8) == "OTHER")
    }

    // MARK: Originals

    @Test(arguments: [false, true])
    func anUnmovedOriginalDoesNotRewriteTheList(useDiskSpelling: Bool) async throws {
        // POSIX keeps グ and デ composed on APFS. A file URL made from a path can split off the marks.
        let root = try files.storage.directory()
        try #require(mkdir(root.path + "/グループ", 0o700) == 0)
        let source = try files.makeFile("source", contents: "original")
        try #require(rename(source.path, root.path + "/グループ/データ.txt") == 0)
        let url = root.appendingPathComponent("グループ/データ.txt")
        let diskURL = try #require(FileReference(url: url).draggingURL.filePathURL)
        let store = WorkspaceStore(folder: folder)
        let first = cat("資料", in: store)
        first.shelf.append([.file(FileReference(url: useDiskSpelling ? diskURL : url))])
        try save([first], in: store)

        let time = TestClock()
        let written = try #require(FileIdentity(list))
        let manager = WorkspaceController(storage: files.storage, store: WorkspaceStore(folder: folder), clock: time.clock)
        let back = manager.current
        let shelf = back.shelf
        func checkList(_ expected: FileIdentity) async throws {
            try await waitUntil { !shelf.volumes.hasPendingAnswers }
            time.advance(by: 0.5)
            #expect(FileIdentity(list) == expected)
            let item = try #require(shelf.items.first)
            #expect(item.isAvailable)
            #expect(try String(contentsOf: item.url, encoding: .utf8) == "original")
            #expect(item.original?.isAtKnownLocation == true)
            try await shelf.refreshFilesAndWait()
            time.advance(by: 0.5)
            #expect(shelf.items.map(\.id) == [item.id])
            #expect(shelf.items.first?.identity == item.identity)
            let clipboard = TestClipboard()
            back.workbench.select([item.id])
            try #require(back.workbench.copyName(item.id, to: clipboard, settings: ToolSettings()))
            let name = try #require(clipboard.board.string(forType: .string))
            #expect(name.utf8.elementsEqual(diskURL.lastPathComponent.utf8))
            #expect(FileIdentity(list) == expected)
        }
        try await checkList(written)
        try #require(manager.rest(back))
        try #require(manager.wake(back.id) === back)
        // Waking the cat itself changes the list. Finding its originals afterwards must not.
        let woken = try #require(FileIdentity(list))
        try await checkList(woken)

        // Saving in place also renews the reference, without moving the original.
        let opened = try #require(shelf.items.first?.original)
        shelf.observeSaves(of: opened)
        try await coordinatedWrite(to: opened.url) { try Data("edited".utf8).write(to: $0) }
        try await waitUntil { shelf.items.first?.version != opened.version }
        try #require(manager.save())
        #expect(FileIdentity(list) == woken)

        let moved = root.appendingPathComponent("グループ/改名後.txt")
        try FileManager.default.moveItem(at: url, to: moved)
        try Data("other".utf8).write(to: url)
        try await shelf.refreshFilesAndWait()
        time.advance(by: 0.5)
        let original = try #require(shelf.items.first?.original)
        #expect(original.record.path == moved.path)
        #expect(try String(contentsOf: original.url, encoding: .utf8) == "edited")
        #expect(WorkspaceStore(folder: folder).load().entries.first?.items == [.original(original.record)])
    }

    @Test(arguments: [false, true])
    func renamingAnOriginalWhileAwayWritesTheNewPathOnlyOnce(inTrash: Bool) async throws {
        let store = WorkspaceStore(folder: folder)
        let first = cat("資料", in: store)
        let source = try files.makeFile("source.txt")
        first.shelf.append([.file(FileReference(url: source))])
        try save([first], in: store)
        var parent = source.deletingLastPathComponent()
        if inTrash {
            // Unavailable originals take the full lookup path on the next refresh.
            parent.appendPathComponent(".Trash")
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        }
        let moved = parent.path + "/データ.txt"
        try #require(rename(source.path, moved) == 0)

        let time = TestClock()
        let manager = WorkspaceController(storage: files.storage, store: WorkspaceStore(folder: folder), clock: time.clock)
        let shelf = manager.current.shelf
        try await waitUntil { !shelf.volumes.hasPendingAnswers }
        time.advance(by: 0.5)
        let written = try #require(FileIdentity(list))
        let original = try #require(shelf.items.first?.original)
        #expect(original.problem == (inTrash ? .trashed : nil))
        #expect(original.record.path == moved)
        #expect(WorkspaceStore(folder: folder).load().entries.first?.items == [.original(original.record)])
        try await shelf.refreshFilesAndWait()
        time.advance(by: 0.5)
        #expect(shelf.items.first?.problem == original.problem)
        #expect(FileIdentity(list) == written)
    }

    @Test func anOriginalWithoutAVolumeIDMustBeDroppedAgain() throws {
        let record = FileReference(url: try files.makeFile("本文.md")).record
        let unknown = FileReference.Record(id: record.id, path: record.path, bookmark: record.bookmark, identity: record.identity,
                                           volume: nil, mountPoint: record.mountPoint)
        let restored = FileReference(unknown).refreshed(followingSaves: true) { _ in Issue.record("unexpected access") }
        #expect(restored.problem == .unverified)
    }

    @Test func anOriginalThatWasMovedOrSavedMeanwhileIsFound() throws {
        let store = WorkspaceStore(folder: folder)
        let cat = cat("会社案内", in: store)
        let names = ["移動.txt", "保存.txt", "消した.txt", "別の書類.txt"]
        cat.shelf.append(try names.map { try original("会社案内/\($0)") })
        let urls = cat.shelf.items.map(\.url)
        try save([cat], in: store)

        let moved = try files.storage.directory().appendingPathComponent("移動先.txt")
        try FileManager.default.moveItem(at: urls[0], to: moved)
        // As most apps save: a new file takes the place, and the document keeps its creation date.
        let draft = try files.makeFile("draft.txt", contents: "saved")
        _ = try FileManager.default.replaceItemAt(urls[1], withItemAt: draft)
        try FileManager.default.removeItem(at: urls[2])
        try FileManager.default.removeItem(at: urls[3])
        try Data("OTHER".utf8).write(to: urls[3])
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: urls[3].path)

        let back = Cat(try #require(restart().contents.entries.first), storage: store.storage(for: cat.id))
        defer { back.shelf.releaseAccess() }
        let items = back.shelf.refreshedItems(back.shelf.items.map(\.id))
        #expect(items.map(\.problem) == [nil, nil, .missing, .unverified])
        #expect(items[0].url.lastPathComponent == "移動先.txt")
        #expect(try String(contentsOf: items[1].url, encoding: .utf8) == "saved")
        // What is known about a lost one is still there for the next start.
        #expect(back.entry?.items.suffix(2) == cat.entry?.items.suffix(2))
    }
}
