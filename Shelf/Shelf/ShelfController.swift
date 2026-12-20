import AppKit

/// The one shelf: shows, hides, and moves its panel, and takes items off it or empties it (F4, F6, F7, F14).
///
/// Hiding the shelf keeps its items; only taking them out or removing them does away with them.
@MainActor
final class ShelfController {
    static let size = ShelfLayout().size
    /// Space between the cursor and the shelf shown beside it, so the item under the cursor stays in view.
    static let gap: CGFloat = 32
    /// How long a generated file outlives its item after it was dragged out. The destination may still
    /// be copying it after the drop.
    static let temporaryFilesGrace: TimeInterval = 30

    let shelf = Shelf()
    let reader: InboundReader
    private let transfers: ResultTransfers
    var layout = ShelfLayout() {
        didSet {
            guard layout != oldValue, let panel, isVisible, let screen = panel.screen else { return }
            motion.finish()
            viewController?.shelfLayout = layout.fitting(width: screen.visibleFrame.width)
        }
    }
    var toolSettings = ToolSettings() {
        didSet { viewController?.toolSettings = toolSettings }
    }
    var hidesWhenEmpty = true
    /// Called after the items change or the shelf is shown or hidden.
    var onChange: (() -> Void)?

    private var panel: ShelfPanel?
    private lazy var motion = CatPunchPanel()
    private(set) var viewController: ShelfViewController?
    /// The shelf was emptied while promised files were still arriving; hide it if they leave it empty.
    private var emptiedWhileReceiving = false

    init(storage: TemporaryStorage, transfers: ResultTransfers = ResultTransfers()) {
        reader = InboundReader(storage: storage)
        self.transfers = transfers
        shelf.onChange = { [weak self] in
            guard let self else { return }
            if viewController?.isViewLoaded == true { viewController?.reload() }
            onChange?()
        }
        reader.onPendingFilesChanged = { [weak self] in
            guard let self else { return }
            if viewController?.isViewLoaded == true { viewController?.updatePromiseStatus() }
            if emptiedWhileReceiving { hideIfEmpty() }
        }
    }

    var isVisible: Bool { panel?.isVisible == true && !motion.isClosing }

    /// Shows the shelf beside `point` (global, bottom-left origin), kept inside that screen. A shelf
    /// already on screen comes over to `point` unless it is under it. The app is not activated (F4).
    func show(near point: CGPoint) {
        if contains(point) { return }
        motion.finish()
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? CGRect(origin: .zero, size: Self.size)
        let room = max(visibleFrame.maxX - point.x, point.x - visibleFrame.minX) - Self.gap
        let fitted = layout.fitting(width: room)
        let panel = panel ?? makePanel(layout: fitted)
        viewController?.shelfLayout = fitted
        let size = viewController?.panelSize ?? fitted.size
        panel.setFrame(Self.frame(for: size, beside: point, gap: Self.gap, in: visibleFrame), display: true)
        motion.mirrored = point.x > panel.frame.midX
        if !panel.isVisible {
            motion.play(.opening, on: panel)
            onChange?()
        }
    }

    func hide() {
        guard let panel, isVisible else { return }
        motion.finish()
        motion.play(.closing, on: panel)
        onChange?()
    }

    func toggle(near point: CGPoint) {
        isVisible ? hide() : show(near: point)
    }

    func openFiles(_ urls: [URL], near point: CGPoint) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        shelf.append(files.map { .file(FileReference(url: $0)) })
        show(near: point)
    }

    func remove(_ ids: [ShelfItem.ID], keepingFilesFor delay: TimeInterval) {
        let generated = shelf.remove(ids).compactMap { item -> GeneratedFile? in
            if case .generated(let file, _) = item { file } else { nil }
        }
        if !generated.isEmpty {
            if delay > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [storage = reader.storage] in
                    generated.forEach(storage.discard)
                }
            } else {
                generated.forEach(reader.storage.discard)
            }
        }
        hideIfEmpty()
    }

    func clear() {
        remove(shelf.items.map(\.id), keepingFilesFor: 0)
    }

    /// Whether `point` (global, bottom-left origin) is over the shelf. Used to keep shakes over it from
    /// moving it (F3).
    func contains(_ point: CGPoint) -> Bool {
        guard let panel, isVisible else { return false }
        return NSMouseInRect(point, panel.frame, false)
    }

    /// Hides an empty shelf, waiting for promised files that are still arriving (F7).
    private func hideIfEmpty() {
        emptiedWhileReceiving = shelf.items.isEmpty && reader.pendingFileCount > 0
        if hidesWhenEmpty && shelf.items.isEmpty && !emptiedWhileReceiving { hide() }
    }

    private func makePanel(layout: ShelfLayout) -> ShelfPanel {
        let controller = ShelfViewController(shelf: shelf, reader: reader, transfers: transfers)
        controller.shelfLayout = layout
        controller.toolSettings = toolSettings
        controller.onHide = { [weak self] in self?.hide() }
        controller.onTakeOut = { [weak self] ids in self?.remove(ids, keepingFilesFor: Self.temporaryFilesGrace) }
        controller.onRemove = { [weak self] ids in self?.remove(ids, keepingFilesFor: 0) }
        controller.onClear = { [weak self] in self?.clear() }
        let panel = ShelfPanel(contentRect: controller.view.frame)
        controller.onSizeChange = { [weak controller, weak panel] in
            guard let controller, let panel, let screen = panel.screen else { return }
            let size = controller.panelSize
            let origin = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height)
            panel.setFrame(Self.frame(for: size, at: origin, in: screen.visibleFrame), display: true)
        }
        panel.contentViewController = controller
        self.panel = panel
        viewController = controller
        return panel
    }

    /// A frame of `size` vertically centered on `point`, `gap` to its right, or to its left when the right
    /// side of `bounds` has no room. Shifted as little as needed to fit in `bounds`.
    nonisolated static func frame(for size: CGSize, beside point: CGPoint, gap: CGFloat, in bounds: CGRect) -> CGRect {
        var origin = CGPoint(x: point.x + gap, y: point.y - size.height / 2)
        if origin.x + size.width > bounds.maxX { origin.x = point.x - gap - size.width }
        return frame(for: size, at: origin, in: bounds)
    }

    private nonisolated static func frame(for size: CGSize, at point: CGPoint, in bounds: CGRect) -> CGRect {
        let size = CGSize(width: min(size.width, bounds.width), height: min(size.height, bounds.height))
        var origin = point
        origin.x = min(max(origin.x, bounds.minX), bounds.maxX - size.width)
        origin.y = min(max(origin.y, bounds.minY), bounds.maxY - size.height)
        return CGRect(origin: origin, size: size)
    }
}
