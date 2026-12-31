import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Shelf

/// One shelf in a window of its own, without the cat below it. The suites about what is done on the shelf inherit this.
@MainActor
class ShelfViewFixture {
    let files = TestFiles()
    let clipboard = TestClipboard()
    let time = TestClock()
    let transfers = ResultTransfers()
    let cat: Cat
    let controller: ShelfViewController
    let window: NSWindow
    var shelf: Shelf { cat.shelf }
    var reader: InboundReader { cat.reader }
    var messages: [String] { controller.view.texts }
    /// The originals that the shelf had the system open.
    private(set) var opened: [URL] = []

    init() {
        cat = Cat(storage: files.storage, clock: time.clock)
        controller = ShelfViewController(testing: cat, transfers: transfers, clipboard: clipboard)
        window = controller.makeTestWindow()
        // Selecting a card opens the tools. In a window left at its old height they would cover the card.
        controller.onSizeChange = { [unowned self] in window.setContentSize(controller.panelSize) }
        controller.openFile = { [unowned self] url, finish in
            opened.append(url)
            finish(true)
        }
    }

    isolated deinit {
        window.close()
        shelf.releaseAccess()
    }

    @discardableResult
    func addText(_ text: String = "本文", named name: String = "Note.txt") throws -> GeneratedFile {
        let file = try files.storage.write(Data(text.utf8), named: name)
        shelf.append([.generated(file, .text)])
        return file
    }

    @discardableResult
    func addFile(_ name: String, contents: String = "x") throws -> FileReference {
        let file = FileReference(url: try files.makeFile(name, contents: contents))
        shelf.append([.file(file)])
        return file
    }

    /// Lets the shelf have what is on the pasteboard, as at the end of a drag.
    func drop() throws -> Bool {
        let target = try #require(controller.view.subviews.compactMap { $0 as? ShelfDropView }.first)
        let accepted = target.onDrop?(clipboard.board) == true
        controller.view.layoutSubtreeIfNeeded()
        return accepted
    }

    func drop(_ urls: [URL]) throws {
        clipboard.board.clearContents()
        try #require(clipboard.board.writeObjects(urls as [NSURL]))
        try #require(try drop())
    }

    func paste(_ value: String, as type: NSPasteboard.PasteboardType = .string) throws {
        clipboard.board.clearContents()
        try #require(clipboard.board.setString(value, forType: type))
        try controller.press("ペースト")
    }

    /// A click on a card, straight to its view.
    func click(_ index: Int, _ flags: NSEvent.ModifierFlags = [], count: Int = 1) throws {
        let origin = try controller.cell(index).view
        origin.mouseDown(with: try event(.leftMouseDown, in: origin, flags: flags, count: count))
        origin.mouseUp(with: try event(.leftMouseUp, in: origin, flags: flags, count: count))
    }

    /// Adds the cards to the selection, or takes them out of it.
    func select(_ indexes: Int...) throws {
        for index in indexes { try controller.cell(index).onSelect?(shelf.items[index].id, true) }
        controller.view.layoutSubtreeIfNeeded()
    }
}

extension ShelfDragSource {
    var ids: [ShelfItem.ID] {
        switch local?.transfer {
        case .move(let items), .copy(let items): items.map(\.id)
        case .pdf, nil: []
        }
    }
}

extension ShelfViewController {
    func makeTestWindow(height: CGFloat = ShelfLayout.defaultSize.height) -> NSWindow {
        let size = NSSize(width: ShelfLayout.defaultSize.width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = self
        window.setContentSize(size)
        view.layoutSubtreeIfNeeded()
        return window
    }

    var textPreview: NSTextView? {
        view.descendants(of: NSTextView.self).first
    }

    var dragAllOrigin: ShelfDragOriginView? {
        // Only the controller of the shelf gives the cat its window.
        if pocket.window == nil { view.window?.addChildWindow(PocketPanel(pocket), ordered: .above) }
        return pocket.papers
    }

    var htmlOrigin: ShelfDragOriginView? {
        resultOrigin(named: "index.html")
    }

    func resultOrigin(named name: String) -> ShelfDragOriginView? {
        view.descendants(of: ShelfDragOriginView.self).first {
            $0.accessibilityLabel() == "\(name) をドラッグしてコピー"
        }
    }

    func drag(_ origin: ShelfDragOriginView, count: Int = 1) throws
        -> (writers: [Any], image: NSImage, source: ShelfDragSource, end: (NSDragOperation) -> Void) {
        var started: ([NSDraggingItem], ShelfDragSource)?
        let start = dragSession.startDragging
        defer { dragSession.startDragging = start }
        dragSession.startDragging = { _, items, _, source in
            #expect(started == nil)
            started = (items, source)
        }
        let center = NSPoint(x: origin.bounds.midX, y: origin.bounds.midY)
        origin.mouseDown(with: try event(.leftMouseDown, in: origin, x: center.x, y: center.y, count: count))
        origin.mouseDragged(with: try event(.leftMouseDragged, in: origin, x: center.x + 4, y: center.y, count: count))
        let (items, source) = try #require(started)
        #expect(source.operationMask(for: .outsideApplication) == .copy)
        // The only result another cat can take directly is a PDF.
        let isPDF = (items.first?.item as? NSFilePromiseProvider)?.fileType == UTType.pdf.identifier
        #expect(source.operationMask(for: .withinApplication) == (source.ids.isEmpty && !isPDF ? [] : .private))
        let image = try #require(items.first?.imageComponents?.first?.contents as? NSImage)
        #expect(items.dropFirst().flatMap { $0.imageComponents ?? [] }.allSatisfy { $0.contents == nil })
        #expect(image.accessibilityDescription == source.announcement)
        #expect(image.tiffRepresentation != nil)
        return (items.map(\.item), image, source, source.end)
    }

    func dragResult(named name: String = "index.html") throws -> (provider: NSFilePromiseProvider, end: (NSDragOperation) -> Void) {
        let origin = try #require(resultOrigin(named: name))
        let (writers, _, source, end) = try drag(origin)
        try #require(writers.count == 1 && source.ids.isEmpty)
        let provider = try #require(writers.first as? NSFilePromiseProvider)
        let delegate = try #require(provider.delegate)
        #expect(delegate.filePromiseProvider(provider, fileNameForType: provider.fileType) == name)
        return (provider, end)
    }

    func card(named name: String) throws -> ShelfDragOriginView {
        try #require(view.descendants(of: ShelfDragOriginView.self).first {
            $0.subviews.contains { ($0 as? NSTextField)?.stringValue == name }
        })
    }

    func cell(_ index: Int) throws -> ShelfItemView {
        view.layoutSubtreeIfNeeded()
        let grid = try #require(view.descendants(of: NSCollectionView.self).first)
        return try #require(grid.item(at: IndexPath(item: index, section: 0)) as? ShelfItemView)
    }

    /// Leaves out what is selected, and clicks the card of `id`.
    func pickOnly(_ id: ShelfItem.ID) {
        for other in selectedIDs where other != id { select(other, command: true) }
        if !selectedIDs.contains(id) { select(id, command: false) }
    }

    func button(_ title: String) -> NSButton? { view.button(title) }

    func showText(_ format: TextProduct.Format = .plain) async throws {
        try press("テキストにする")
        await cat.workbench.task?.value
        view.layoutSubtreeIfNeeded()
        if format == .markdown { try press("Markdown") }
    }

    func showHTMLResult() async throws {
        try await showText()
        try press("HTML ファイルにする")
    }

    func press(_ title: String) throws {
        let button = try #require(button(title), "Missing button \(title)")
        button.performClick(nil)
        view.layoutSubtreeIfNeeded()
    }
}
