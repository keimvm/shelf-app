import AppKit
import AVFoundation

struct ShelfDragPreview {
    enum Scope {
        case single, selection, all

        func title(count: Int) -> String {
            switch self {
            case .single: "この1件をコピー"
            case .selection: "選択分\(count)件をコピー"
            case .all: "全\(count)件をコピー"
            }
        }
    }

    let title: String
    let detail: String
    let icon: NSImage
    var announcement: String { "\(title)、\(detail)" }

    @MainActor func image() -> NSImage {
        let heading = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let name = NSAttributedString(string: detail, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white, .paragraphStyle: style,
        ])
        let width = ceil(max(heading.size().width, min(168, name.size().width)))
        let blue = ShelfCardPreview.blue
        let image = NSImage(size: NSSize(width: width + 68, height: 52), flipped: false) { [icon] rect in
            blue.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
            let tile = NSRect(x: 6, y: 6, width: 40, height: 40)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: tile, xRadius: 9, yRadius: 9).fill()
            icon.draw(in: AVMakeRect(aspectRatio: icon.size, insideRect: tile.insetBy(dx: 2, dy: 2)))
            heading.draw(at: NSPoint(x: 55, y: 26))
            name.draw(in: NSRect(x: 55, y: 9, width: width + 1, height: 15))
            return true
        }
        image.accessibilityDescription = announcement
        return image
    }
}
