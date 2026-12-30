import AppKit
import Testing
@testable import Shelf

/// The keys on the shelf's own panel, with a clipboard of the test.
@MainActor
class ShelfKeyboardFixture {
    let files = TestFiles()
    let clipboard = TestClipboard()
    let shelf: Shelf
    let view: ShelfViewController
    let panel: ShelfPanel
    /// How often the shelf has asked to fold.
    private(set) var folds = 0

    init() {
        let cat = Cat(storage: files.storage)
        shelf = cat.shelf
        view = ShelfViewController(testing: cat, clipboard: clipboard)
        panel = ShelfPanel(contentRect: view.view.frame)
        panel.contentViewController = view
        panel.delegate = view
        view.onSizeChange = { [weak panel, weak view] in
            if let view { panel?.setContentSize(view.panelSize) }
        }
        view.onFold = { [weak self] in self?.folds += 1 }
        panel.orderFrontRegardless()
    }

    isolated deinit {
        panel.close()
        shelf.releaseAccess()
    }

    @discardableResult
    func add(_ names: String...) throws -> [ShelfItem.ID] {
        let items = try names.map { name -> ShelfItem in
            switch (name as NSString).pathExtension {
            case "text": .generated(try files.storage.write(Data("本文".utf8), named: name), .text)
            case "webloc": .generated(try files.storage.write(Data(), named: name), .webURL)
            default: .file(FileReference(url: try files.makeFile(name)))
            }
        }
        shelf.append(items)
        return items.map(\.id)
    }

    /// The cards that show the mark, which can only be one.
    var marked: [ShelfItem.ID] {
        view.collectionView.visibleItems().compactMap { $0 as? ShelfItemView }.filter(\.isMarked).compactMap { $0.item?.id }
    }
}
