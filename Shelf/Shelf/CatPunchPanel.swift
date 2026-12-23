import AppKit

final class CatPunchPanel: NSPanel {
    private struct Animation {
        let punch: CatPunch
        let shelf: ShelfPanel
        /// The frame of the animation that this one cut in on, and where in this one it was taken up.
        let cut: (frame: CatPunch.Frame, progress: CGFloat)?
        let start: CFTimeInterval
        let link: CADisplayLink?
        var shown: CatPunch.Frame
    }

    private var animation: Animation?
    private let paw = PawView()
    var mirrored = false
    var isClosing: Bool { animation?.punch == .closing }
    /// How far the animation now holds the shelf above its place.
    private(set) var lift: CGFloat = 0

    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Set by tests, which then call `advance(to:)` in place of the display.
    var clock: (() -> CFTimeInterval)?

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

    /// Opens or closes the shelf. An animation in progress is taken up where it is.
    func play(_ punch: CatPunch, on shelf: ShelfPanel) {
        guard !reducesMotion(), let screen = shelf.screen else {
            finish()
            switch punch {
            case .opening: shelf.orderFrontRegardless()
            case .closing: shelf.orderOut(nil)
            }
            return
        }
        let cut = animation.map { ($0.shown, punch.progress(at: $0.shown)) }
        animation?.link?.invalidate()
        let link = clock == nil ? screen.displayLink(target: self, selector: #selector(tick)) : nil
        let shown = cut?.0 ?? punch.frame(at: 0)
        animation = Animation(punch: punch, shelf: shelf, cut: cut, start: clock?() ?? CACurrentMediaTime(),
                              link: link, shown: shown)
        display(shown, on: shelf)
        if punch == .opening {
            shelf.orderFrontRegardless()
            // The first display builds the layers, and AppKit drops the transform. The shelf would show in full.
            shelf.displayIfNeeded()
            display(shown, on: shelf)
        }
        shelf.ignoresMouseEvents = punch == .closing
        shelf.removeChildWindow(self)
        moveToShelf(shelf)
        shelf.addChildWindow(self, ordered: .above)
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard link === animation?.link else { return }
        advance(to: link.targetTimestamp)
    }

    func advance(to time: CFTimeInterval) {
        guard let animation else { return }
        let punch = animation.punch
        let progress = (animation.cut?.progress ?? 0) + (time - animation.start) / punch.duration
        guard progress < 1 else { return finish() }
        let frame = if let cut = animation.cut {
            punch.frame(at: progress, from: cut.frame, since: cut.progress)
        } else {
            punch.frame(at: progress)
        }
        self.animation?.shown = frame
        display(frame, on: animation.shelf)
    }

    /// Moves the shelf to `frame`, where it is once it is open. An animation goes on there.
    func place(_ shelf: ShelfPanel, at frame: CGRect) {
        shelf.setFrame(frame, display: true)
        guard let animation else { return }
        lift = 0
        moveToShelf(shelf)
        // AppKit drops the transform when the size changes. The shelf would show in full until the next tick.
        display(animation.shown, on: shelf)
    }

    func finish() {
        guard let animation else { return }
        animation.link?.invalidate()
        let shelf = animation.shelf
        shelf.removeChildWindow(self)
        orderOut(nil)
        if isClosing { shelf.orderOut(nil) }
        shelf.ignoresMouseEvents = false
        display(CatPunch.opening.frame(at: 1), on: shelf)
        self.animation = nil
    }

    private func moveToShelf(_ shelf: ShelfPanel) {
        setFrameTopLeftPoint(CGPoint(x: shelf.frame.midX - frame.width / 2, y: shelf.frame.maxY + 88))
    }

    private func display(_ pose: CatPunch.Frame, on shelf: ShelfPanel) {
        let place = shelf.frame.maxY - lift
        let top = min(place + pose.lift, max(place, shelf.screen?.visibleFrame.maxY ?? place))
        if top != shelf.frame.maxY {
            shelf.setFrameTopLeftPoint(CGPoint(x: shelf.frame.minX, y: top))
            lift = shelf.frame.maxY - place
        }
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
