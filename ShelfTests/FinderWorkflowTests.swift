import AppKit
import Carbon.HIToolbox
import Testing
@testable import Shelf

@MainActor
struct FinderWorkflowTests {
    private let files = TestFiles()
    private let manager = FileManager.default
    private let first = HotKey(keyCode: UInt16(kVK_ANSI_N), modifiers: [.control, .shift])
    private let second = HotKey(keyCode: UInt16(kVK_ANSI_K), modifiers: [.control, .option, .shift])
    private let service = FinderWorkflow(helperURL: URL(fileURLWithPath: "/Sample/Test.app"),
                                         identifier: "test.workflow", menuTitle: "検証に置く")

    private func install() throws -> URL {
        let url = try files.storage.directory().appendingPathComponent("Test.workflow")
        try service.install(at: url, hotKey: first)
        return url
    }

    private func declaration(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        let fields = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let entries = try #require(fields["NSServices"] as? [[String: Any]])
        #expect(entries.count == 1)
        return try #require(entries.first)
    }

    @Test func editAndClearOnlyChangeTheShortcut() throws {
        let url = try install()
        let action = url.appendingPathComponent("Contents/document.wflow")
        let original = try Data(contentsOf: action)
        let entry = try declaration(url)
        #expect(entry["NSMessage"] as? String == "runWorkflowAsService")
        #expect(entry["NSRequiredContext"] as? [String: String] == ["NSApplicationIdentifier": "com.apple.finder"])
        #expect(entry["NSSendFileTypes"] as? [String] == ["public.item"])
        #expect(entry["NSKeyEquivalent"] as? [String: String] == ["default": "$^N"])
        #expect(try service.read(at: url) == first)

        try service.update(at: url, hotKey: second)
        #expect(try service.read(at: url) == second)
        #expect(try declaration(url)["NSKeyEquivalent"] as? [String: String] == ["default": "$^~K"])
        try service.update(at: url, hotKey: nil)
        #expect(try service.read(at: url) == nil)
        #expect(try declaration(url)["NSKeyEquivalent"] == nil)
        #expect(try Data(contentsOf: action) == original)
        try service.update(at: url, hotKey: first)
        #expect(try service.read(at: url) == first)
    }

    @Test func rejectsAnExistingDestinationAndUnsupportedKeys() throws {
        let url = try install()
        #expect(throws: (any Error).self) { try service.install(at: url, hotKey: second) }
        let key = HotKey(keyCode: UInt16(kVK_F6), modifiers: [])
        #expect(throws: (any Error).self) { try service.update(at: url, hotKey: key) }
        #expect(try service.read(at: url) == first)
    }

    @Test func relocationPreservesTheShortcut() throws {
        let url = try install()
        let moved = FinderWorkflow(helperURL: URL(fileURLWithPath: "/移動後/Test.app"),
                                   identifier: service.identifier, menuTitle: service.menuTitle)
        #expect(throws: (any Error).self) { try moved.read(at: url) }
        #expect(throws: (any Error).self) { try moved.update(at: url, hotKey: second) }
        try moved.relocate(at: url)
        #expect(try moved.read(at: url) == first)
        let text = try String(contentsOf: url.appendingPathComponent("Contents/document.wflow"), encoding: .utf8)
        #expect(text.contains(moved.helperURL.path))
        #expect(!text.contains(service.helperURL.path))
    }

    @Test(arguments: ["Info.plist", "document.wflow"])
    func rejectsChangesToEitherPropertyList(_ name: String) throws {
        let url = try install()
        let file = url.appendingPathComponent("Contents/" + name)
        let original = try Data(contentsOf: file)
        var list = try #require(try PropertyListSerialization.propertyList(from: original, format: nil) as? [String: Any])
        list["actions"] = []
        let edited = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
        try edited.write(to: file)
        #expect(throws: (any Error).self) { try service.update(at: url, hotKey: nil) }
        #expect(throws: (any Error).self) { try service.relocate(at: url) }
        #expect(try Data(contentsOf: file) == edited)
    }

    @Test(arguments: ["", "Contents", "Contents/Info.plist", "Contents/document.wflow"])
    func rejectsSymbolicLinks(_ path: String) throws {
        let url = try install()
        let item = path.isEmpty ? url : url.appendingPathComponent(path)
        let moved = files.storage.root.appendingPathComponent("original")
        try manager.moveItem(at: item, to: moved)
        try manager.createSymbolicLink(at: item, withDestinationURL: moved)
        #expect(throws: (any Error).self) { try service.update(at: url, hotKey: second) }
        #expect(try manager.destinationOfSymbolicLink(atPath: item.path) == moved.path)
        try manager.removeItem(at: item)
        try manager.moveItem(at: moved, to: item)
        #expect(try service.read(at: url) == first)
    }

    @Test func alternateDocumentAndHardLinksPreventEditing() throws {
        let url = try install()
        let path = url.appendingPathComponent("Contents/document.wflow")
        let linked = files.storage.root.appendingPathComponent("duplicate")
        try manager.linkItem(at: path, to: linked)
        #expect(throws: (any Error).self) { try service.update(at: url, hotKey: nil) }
        try manager.removeItem(at: linked)
        let resources = url.appendingPathComponent("Contents/Resources")
        try manager.createDirectory(at: resources, withIntermediateDirectories: false)
        try Data("different".utf8).write(to: resources.appendingPathComponent("document.wflow"))
        #expect(throws: (any Error).self) { try service.update(at: url, hotKey: nil) }
        #expect(try declaration(url)["NSKeyEquivalent"] as? [String: String] == ["default": "$^N"])
    }
}
