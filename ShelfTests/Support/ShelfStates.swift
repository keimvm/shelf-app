import AppKit
#if canImport(Shelf)
@testable import Shelf
#endif

/// The states whose layout and legibility are compared, in the tests and in tests/appearance.
enum ShelfState: String, CaseIterable {
    case empty, single, cards, keeping
    case text, preview, pdf, file, webPage, problem
    case several, markdown, zipping, zipped, zipFailed, html
    case receiving, refusedPaste, failedTransfer, failedOpen, unconfirmed
    case added, copied, restored, undo
}

/// The display options of System Settings, set for this process only. What macOS itself changes with them, such as the
/// look of the glass, stays as it is.
@MainActor
enum DisplayOption: String, CaseIterable {
    case contrast = "accessibilityDisplayShouldIncreaseContrast"
    case transparency = "accessibilityDisplayShouldReduceTransparency"
    case motion = "accessibilityDisplayShouldReduceMotion"

    private static var originals: [DisplayOption: IMP] = [:]

    /// Turns on `options` and turns off the others. `nil` returns to the settings of the Mac.
    static func simulate(_ options: Set<DisplayOption>?) {
        for option in allCases {
            let method = class_getInstanceMethod(NSWorkspace.self, NSSelectorFromString(option.rawValue))!
            if let options {
                let isOn = options.contains(option)
                let block: @convention(block) (AnyObject) -> Bool = { _ in isOn }
                let earlier = method_setImplementation(method, imp_implementationWithBlock(block))
                if originals[option] == nil { originals[option] = earlier }
            } else if let original = originals.removeValue(forKey: option) {
                method_setImplementation(method, original)
            }
        }
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
    }
}

extension ShelfViewController {
    /// Standalone windows in the layout and interaction tests have no ShelfController to forward updates and drops.
    convenience init(testing cat: Cat, transfers: ResultTransfers = ResultTransfers(), clipboard: any ShelfClipboard) {
        self.init(cat: cat, transfers: transfers, clipboard: { clipboard })
        cat.onChange = { [weak self] change in self?.update(change) }
        for target in dropTargets { target.onDrop = { [weak cat] in cat?.receive($0) == true } }
    }
}

/// A shelf brought into one state by the same callbacks as in the app.
@MainActor
final class ShelfSample {
    private struct Missing: Error {}

    let shelf: Shelf
    let view: ShelfViewController
    private let storage: TemporaryStorage
    private let reader: InboundReader
    private let board = NSPasteboard.withUniqueName()
    private var receiver: DeferredPromiseReceiver?
    private let resume = DispatchSemaphore(value: 0)

    /// Creates its files in `root`, which the caller deletes. `prepare` puts the view into a window.
    init(_ state: ShelfState, in root: URL, clock: MainClock = MainClock(), prepare: (ShelfViewController) -> Void) async throws {
        storage = TemporaryStorage(root: root.appendingPathComponent(UUID().uuidString, isDirectory: true))
        let cat = Cat(storage: storage, clock: clock)
        shelf = cat.shelf
        reader = cat.reader
        view = ShelfViewController(testing: cat, clipboard: board)
        view.shelfLayout = ShelfLayout(columns: 6, cardSize: .large)
        prepare(view)
        try await enter(state)
        view.view.layoutSubtreeIfNeeded()
    }

    /// Ends the work and the access that the state has left open.
    func close() async {
        let task = view.cat.workbench.task
        view.cat.workbench.cancelMaking()
        resume.signal()
        await task?.value
        view.view.window?.orderOut(nil)
        view.view.window?.contentViewController = nil
        shelf.releaseAccess()
        board.releaseGlobally()
    }

    private func enter(_ state: ShelfState) async throws {
        let names = ["2026年度 第3四半期 地域別売上報告書 改訂版 12.pdf", "湖.png", "集計.xlsx"]
        switch state {
        case .empty: break
        case .single:
            try drop(names[1])
        case .cards, .keeping, .undo, .restored:
            for name in names { try drop(name) }
            for index in 1...9 { try drop("写真 \(index).png") }
            if state == .keeping { view.cat.keepsItems = true }
            if state == .undo {
                for index in 1...12 { try drop("控え \(index).txt") }
                view.cat.remove(shelf.items.suffix(12).map(\.id))
            }
            if state == .restored { view.cat.confirm(.restored(12, from: shelf.items.first?.id)) }
        case .text, .preview, .pdf, .copied, .html, .failedTransfer:
            try write("引用\n二行目の本文です。\n" + String(repeating: "長い本文は折り返して表示します。", count: 12))
            try select(0)
            if state == .text { return }
            if state == .pdf {
                try press("PDF にする")
                await view.cat.workbench.task?.value
                return
            }
            try press("テキストにする")
            await view.cat.workbench.task?.value
            if state == .html || state == .failedTransfer {
                try press("HTML ファイルにする")
                if state == .failedTransfer { try failTransfer() }
                return
            }
            if state == .copied { try press("コピー") }
        case .file:
            try drop(names[0])
            try select(0)
        case .webPage:
            view.toolSettings.showsScriptedPDFButton = true
            try drop("図表.html")
            try select(0)
        case .problem:
            let url = try drop(names[0])
            try select(0)
            try FileManager.default.removeItem(at: url)
            try Data("OTHER".utf8).write(to: url)
            _ = shelf.refreshedItem(id: shelf.items[0].id)
        case .several, .markdown, .zipping, .zipped, .zipFailed:
            for name in names { try drop(name) }
            try write("引用\n本文")
            for index in [3, 0, 1, 2] { try select(index) }
            switch state {
            case .markdown:
                try press("テキストにする")
                await view.cat.workbench.task?.value
                try press("Markdown")
            case .zipping, .zipped, .zipFailed:
                let resume = state == .zipping ? resume : nil
                if state == .zipFailed {
                    view.cat.workbench.makeArchive = { _ in
                        throw ZIPArchive.Failure(index: 1, reason: "見つかりません：" + ItemProblem.missing.advice)
                    }
                } else if let resume {
                    view.cat.workbench.makeArchive = { items in
                        resume.wait()
                        return try ZIPArchive.make(items)
                    }
                }
                try press("ZIP にまとめる")
                if state != .zipping { await view.cat.workbench.task?.value }
                if state == .zipped { try press("中身") }
            default: break
            }
        case .receiving:
            try drop(names[1])
            let failed = DeferredPromiseReceiver(names: [names[0]])
            let waiting = DeferredPromiseReceiver(names: ["写真.heic", "動画.mov"])
            for receiver in [failed, waiting] {
                guard reader.receivePromises([receiver], completion: { [shelf] in shelf.append($0) }) else { throw Missing() }
            }
            await failed.deliver(to: reader, error: CocoaError(.fileWriteUnknown))
            receiver = waiting
        case .refusedPaste:
            try drop(names[1])
            board.clearContents()
            try press("ペースト")
        case .failedOpen:
            try drop(names[0])
            view.openFile = { $1(false) }
            try select(0)
            try cell(0).onOpen?(shelf.items[0].id)
        case .unconfirmed:
            for name in names { try drop(name) }
            let urls = shelf.items.map(\.url)
            var end: ((NSDragOperation) -> Void)?
            view.dragSession.startDragging = { _, _, _, source in end = source.end }
            guard let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { throw Missing() }
            view.pocket.papers.onDragOut?(event)
            for url in urls.dropLast() { try FileManager.default.removeItem(at: url) }
            end?(.copy)
        case .added:
            board.clearContents()
            board.setString("引用\n本文", forType: .string)
            try press("ペースト")
        }
    }

    private func failTransfer() throws {
        var writers: [Any] = []
        view.dragSession.startDragging = { _, items, _, _ in writers = items.map(\.item) }
        guard let result = view.view.descendants(of: ShelfDragOriginView.self).first(where: { $0.accessibilityLabel()?.hasSuffix("ドラッグしてコピー") == true }),
              let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { throw Missing() }
        result.onDragOut?(event)
        guard let provider = writers.first as? NSFilePromiseProvider, let delegate = provider.delegate else { throw Missing() }
        let taken = try storage.directory().appendingPathComponent("index.html")
        try Data("existing".utf8).write(to: taken)
        delegate.filePromiseProvider(provider, writePromiseTo: taken) { _ in }
        RunLoop.main.run(mode: .default, before: Date())
    }

    @discardableResult
    private func drop(_ name: String) throws -> URL {
        let url = try storage.directory().appendingPathComponent(name)
        try (name.hasSuffix("png") ? Self.picture : Data("x".utf8)).write(to: url)
        shelf.append([.file(FileReference(url: url))])
        return url
    }

    private func write(_ text: String) throws {
        shelf.append([.generated(try storage.write(Data(text.utf8), named: "引用.txt"), .text)])
    }

    private func cell(_ index: Int) throws -> ShelfItemView {
        view.view.layoutSubtreeIfNeeded()
        guard let cards = view.view.descendants(of: NSCollectionView.self).first,
              let cell = cards.item(at: IndexPath(item: index, section: 0)) as? ShelfItemView else { throw Missing() }
        return cell
    }

    private func select(_ index: Int) throws {
        try cell(index).onSelect?(shelf.items[index].id, true)
    }

    private func press(_ title: String) throws {
        guard let button = view.view.button(title) else { throw Missing() }
        button.performClick(nil)
        view.view.layoutSubtreeIfNeeded()
    }

    /// A landscape, so that a card without text of its own shows a photo.
    private static let picture: Data = {
        let size = 256
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let area = NSRect(x: 0, y: 0, width: size, height: size)
        NSGradient(starting: .systemTeal, ending: .white)?.draw(in: area, angle: 90)
        NSColor.systemGreen.setFill()
        NSBezierPath(ovalIn: NSRect(x: -80, y: -120, width: 420, height: 220)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])!
    }()
}
