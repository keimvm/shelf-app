import AppKit

final class CatPunchPanel: NSPanel {
    private struct Animation {
        let punch: CatPunch
        let shelf: ShelfPanel
        let top: CGFloat
        let link: CADisplayLink
        let start = CACurrentMediaTime()
    }

    private var animation: Animation?
    private let paw = PawView()
    var mirrored = false
    var isClosing: Bool { animation?.punch == .closing }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 176, height: 144),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = paw
    }

    func play(_ punch: CatPunch, on shelf: ShelfPanel) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let screen = shelf.screen else {
            switch punch {
            case .opening: shelf.orderFrontRegardless()
            case .closing: shelf.orderOut(nil)
            }
            return
        }
        display(punch.frame(at: 0), on: shelf)
        if punch == .opening { shelf.orderFrontRegardless() }
        shelf.ignoresMouseEvents = punch == .closing
        setFrameTopLeftPoint(CGPoint(x: shelf.frame.midX - frame.width / 2, y: shelf.frame.maxY + 88))
        shelf.addChildWindow(self, ordered: .above)
        let link = screen.displayLink(target: self, selector: #selector(tick))
        animation = Animation(punch: punch, shelf: shelf, top: shelf.frame.maxY, link: link)
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let animation, link === animation.link else { return }
        let progress = (link.targetTimestamp - animation.start) / animation.punch.duration
        guard progress < 1 else { return finish() }
        let pose = animation.punch.frame(at: progress)
        let shelf = animation.shelf
        if isClosing, pose.top < 0 {
            let y = min(animation.top - pose.top, shelf.screen?.visibleFrame.maxY ?? animation.top)
            shelf.setFrameTopLeftPoint(CGPoint(x: shelf.frame.minX, y: y))
        }
        display(pose, on: shelf)
    }

    func finish() {
        guard let animation else { return }
        animation.link.invalidate()
        let shelf = animation.shelf
        shelf.removeChildWindow(self)
        orderOut(nil)
        if isClosing { shelf.orderOut(nil) }
        shelf.ignoresMouseEvents = false
        display(CatPunch.opening.frame(at: 1), on: shelf)
        self.animation = nil
    }

    private func display(_ pose: CatPunch.Frame, on shelf: ShelfPanel) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        (shelf.contentViewController as? ShelfViewController)?.applyCatPunch(pose)
        paw.pose = pose
        CATransaction.commit()
    }
}

private final class PawView: NSView {
    var pose: CatPunch.Frame? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let pose, let overlay = window as? CatPunchPanel, let shelf = overlay.parent,
              let context = NSGraphicsContext.current?.cgContext else { return }
        // AppKit can shift the child panel down to keep it below the menu bar.
        let topCenter = CGPoint(x: shelf.frame.midX - overlay.frame.minX, y: overlay.frame.maxY - shelf.frame.maxY)
        pose.drawPaw(in: context, at: topCenter, mirrored: overlay.mirrored)
    }
}
