import AppKit
import Quartz

/// Keep keyboard input on the shelf while Quick Look displays the file (F29).
final class ShelfQuickLookPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let preview: QLPreviewView
    private(set) var item: ShelfItem

    init?(item: ShelfItem, near shelf: NSWindow) {
        guard let screen = shelf.screen ?? NSScreen.main else { return nil }
        let rect = Self.placement(near: Self.area(of: shelf), in: screen.visibleFrame)
        let style: NSWindow.StyleMask = [.nonactivatingPanel, .titled, .closable, .resizable]
        let content = NSWindow.contentRect(forFrameRect: rect, styleMask: style)
        guard let preview = QLPreviewView(frame: NSRect(origin: .zero, size: content.size), style: .normal) else {
            return nil
        }
        self.preview = preview
        self.item = item
        super.init(contentRect: content, styleMask: style, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        minSize = NSSize(width: 300, height: 220)
        contentView = preview
        preview.autostarts = false
        show(item)
    }

    func show(_ item: ShelfItem) {
        self.item = item
        title = item.name.singleLineFilename
        preview.previewItem = item.url as NSURL
        orderFrontRegardless()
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
