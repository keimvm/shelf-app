import AppKit

/// Where windows can go on one screen. Plain values, so that tests can arrange screens freely.
struct ScreenArea: Equatable {
    let frame: CGRect
    /// The part that the menu bar and the Dock leave free.
    let visibleFrame: CGRect

    @MainActor static var current: [ScreenArea] {
        NSScreen.screens.map { ScreenArea(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }
}

extension [ScreenArea] {
    /// The screen that the pointer is on. The lower and right edges of the outermost screens belong to none, and
    /// neither does a point on a screen that was removed. The nearest screen is used for those.
    func containing(_ point: CGPoint) -> ScreenArea? {
        func distance(to rect: CGRect) -> CGFloat {
            hypot(point.x - Swift.min(Swift.max(point.x, rect.minX), rect.maxX),
                  point.y - Swift.min(Swift.max(point.y, rect.minY), rect.maxY))
        }
        return first { NSMouseInRect(point, $0.frame, false) }
            ?? self.min { distance(to: $0.frame) < distance(to: $1.frame) }
    }

    /// The screen that shows most of `rect`, or the nearest one.
    func showing(_ rect: CGRect) -> ScreenArea? {
        func overlap(_ area: ScreenArea) -> CGFloat {
            let shared = area.frame.intersection(rect)
            return shared.width * shared.height
        }
        guard let largest = self.max(by: { overlap($0) < overlap($1) }), overlap(largest) > 0 else {
            return containing(rect.center)
        }
        return largest
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }

    /// Moved as little as needed to lie in `bounds`, and cut to its size if larger.
    func fitted(in bounds: CGRect) -> CGRect {
        let size = CGSize(width: min(width, bounds.width), height: min(height, bounds.height))
        return CGRect(x: min(max(minX, bounds.minX), bounds.maxX - size.width),
                      y: min(max(minY, bounds.minY), bounds.maxY - size.height), width: size.width, height: size.height)
    }
}
