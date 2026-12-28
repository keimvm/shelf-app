import AppKit
import Quartz

/// Keep keyboard input on the shelf while Quick Look displays the file (F29).
final class ShelfQuickLookPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Called with the item to open its original (F28).
    var onOpen: ((ShelfItem.ID) -> Void)?
    var onOpenLink: ((URL, WebPreview) -> Void)?

    private let preview: QLPreviewView
    private let folders: PreviewFolders
    private(set) var item: ShelfItem
    private(set) lazy var openButton = ShelfButton("", radius: 7, target: self, action: #selector(open(_:)))
    private let openAccessory = NSTitlebarAccessoryViewController()

    init?(item: ShelfItem, near shelf: NSWindow, folders: PreviewFolders = PreviewFolders()) {
        guard let screen = shelf.screen ?? NSScreen.main else { return nil }
        let rect = Self.placement(near: Self.area(of: shelf), in: screen.visibleFrame)
        let style: NSWindow.StyleMask = [.nonactivatingPanel, .titled, .closable, .resizable]
        let content = NSWindow.contentRect(forFrameRect: rect, styleMask: style)
        guard let preview = QLPreviewView(frame: NSRect(origin: .zero, size: content.size), style: .normal) else {
            return nil
        }
        self.preview = preview
        self.folders = folders
        self.item = item
        super.init(contentRect: content, styleMask: style, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Leaves room for the title beside the button.
        minSize = NSSize(width: 360, height: 220)
        contentView = preview
        preview.autostarts = false
        addOpenButton()
        // The toolbar has made the panel taller.
        setFrame(rect, display: false)
        show(item)
    }

    private func addOpenButton() {
        openButton.cell?.lineBreakMode = .byTruncatingMiddle
        openButton.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.addSubview(openButton)
        // The accessory has zero width until shown, so the button sizes itself independently.
        NSLayoutConstraint.activate([
            openButton.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            openButton.widthAnchor.constraint(lessThanOrEqualToConstant: 170),
            openButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            openButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        openAccessory.view = view
        openAccessory.layoutAttribute = .trailing
        // Without a toolbar, a long title runs on under the accessory (verification.md §60).
        let toolbar = NSToolbar()
        toolbar.allowsDisplayModeCustomization = false
        self.toolbar = toolbar
        toolbarStyle = .unifiedCompact
        addTitlebarAccessoryViewController(openAccessory)
    }

    @objc private func open(_ sender: NSButton) { onOpen?(item.id) }

    override func close() {
        (contentView as? WebPreview)?.stop()
        super.close()
    }

    func show(_ item: ShelfItem) {
        (contentView as? WebPreview)?.stop()
        self.item = item
        if let page = WebPreviewFile(item) {
            preview.previewItem = nil
            load(page)
        } else {
            if contentView !== preview { contentView = preview }
            preview.previewItem = item.url as NSURL
        }
        showOpenButton(for: item.original)
        title = item.name.singleLineFilename
        orderFrontRegardless()
    }

    /// A change in Settings must not bring the preview in front of that window.
    func reloadWebPreview() {
        guard let web = contentView as? WebPreview, let page = WebPreviewFile(item) else { return }
        web.stop()
        load(page)
    }

    private func load(_ page: WebPreviewFile) {
        let web = WebPreview(frame: contentView?.bounds ?? preview.bounds, page: page, folders: folders.folders)
        web.onAllow = { [weak self] folder in
            guard let self else { return }
            folders.allow(folder)
            reloadWebPreview()
        }
        web.onLink = { [weak self, weak web] url in
            if let web { self?.onOpenLink?(url, web) }
        }
        contentView = web
    }

    private func showOpenButton(for original: FileReference?) {
        // The accessory itself does not go away when it is hidden later.
        openButton.isHidden = original == nil
        guard let original else {
            openAccessory.view.frame.size.width = 0
            return
        }
        // Asking about a file on a server could wait for the server.
        let app = original.isOnNetwork ? nil : NSWorkspace.shared.urlForApplication(toOpen: original.url)
        openButton.title = Self.openTitle(for: app)
        openButton.setAccessibilityLabel(openButton.title)
        openButton.toolTip = "\(openButton.title)（⌘O）"
        openAccessory.view.frame.size.width = openButton.fittingSize.width + 8
    }

    /// Without an app that is known, macOS decides or the shelf says that the file did not open.
    static func openTitle(for app: URL?) -> String {
        guard let app else { return "開く" }
        var name = FileManager.default.displayName(atPath: app.path)
        // Finder can be set to show all extensions.
        if name.hasSuffix(".app") { name.removeLast(4) }
        return name + (name.last?.isASCII == true ? " " : "") + "で開く"
    }

    /// Moves the preview along when the shelf goes to another screen or the screen gets smaller.
    func follow(_ shelf: NSWindow, in screen: NSRect) {
        if !screen.contains(frame) { setFrame(Self.placement(near: Self.area(of: shelf), in: screen), display: true) }
    }

    /// The shelf and the cat that it hangs on.
    private static func area(of shelf: NSWindow) -> NSRect {
        shelf.parent.map { $0.frame.union(shelf.frame) } ?? shelf.frame
    }

    /// Use the side with the most room, keeping the shelf accessible for switching files.
    nonisolated static func placement(near shelf: NSRect, in screen: NSRect) -> NSRect {
        let gap: CGFloat = 12
        let left = shelf.minX - screen.minX - gap
        let right = screen.maxX - shelf.maxX - gap
        let below = shelf.minY - screen.minY - gap
        let above = screen.maxY - shelf.maxY - gap
        let width = min(720, screen.width)
        let height = min(540, screen.height)
        var rect = NSRect(x: shelf.midX - width / 2, y: shelf.midY - height / 2, width: width, height: height)
        if max(left, right) / width >= max(below, above) / height {
            rect.size.width = min(width, max(360, left, right))
            rect.origin.x = right >= left ? shelf.maxX + gap : shelf.minX - gap - rect.width
        } else {
            rect.size.height = min(height, max(270, below, above))
            rect.origin.y = above >= below ? shelf.maxY + gap : shelf.minY - gap - rect.height
        }
        rect.origin.x = min(max(rect.minX, screen.minX), screen.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, screen.minY), screen.maxY - rect.height)
        return rect
    }
}
