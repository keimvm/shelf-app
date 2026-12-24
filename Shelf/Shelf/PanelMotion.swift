import AppKit

/// A panel that grows out of the cat and goes back into it.
protocol FoldingPanel: NSPanel {
    /// Puts the panel on the screen without activating the app.
    func appear()
    func disappear()
    /// Draws the panel between folded away (0) and fully there (1), whatever its frame is.
    func draw(openness: CGFloat)
}

/// Opens and closes the cat and the shelf. Each can turn around at any time, from where it is.
@MainActor
final class PanelMotion: NSObject {
    private struct Animation {
        let panel: any FoldingPanel
        let opens: Bool
        /// The openness that it started from.
        let from: CGFloat
        let start: CFTimeInterval
        let duration: CFTimeInterval
        var shown: CGFloat

        func openness(at time: CFTimeInterval) -> CGFloat? {
            let progress = CGFloat((time - start) / duration)
            guard progress < 1 else { return nil }
            let rest = 1 - max(0, progress)
            // Fast at first when opening, as it answers the hand; the other way round when closing.
            return opens ? from + (1 - from) * (1 - rest * rest * rest * rest) : from * (1 - pow(1 - rest, 3))
        }
    }

    private static let openingTime = 0.32
    private static let closingTime = 0.22
    private var animations: [ObjectIdentifier: Animation] = [:]
    private var link: CADisplayLink?

    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Set by tests, which then call `advance(to:)` in place of the display.
    var clock: (() -> CFTimeInterval)?

    var isRunning: Bool { !animations.isEmpty }

    func isClosing(_ panel: any FoldingPanel) -> Bool {
        animations[ObjectIdentifier(panel)]?.opens == false
    }

    func open(_ panel: any FoldingPanel) { play(opens: true, on: panel) }
    func close(_ panel: any FoldingPanel) { play(opens: false, on: panel) }

    private func play(opens: Bool, on panel: any FoldingPanel) {
        let id = ObjectIdentifier(panel)
        guard !reducesMotion(), let screen = panel.screen ?? NSScreen.main else {
            animations[id] = Animation(panel: panel, opens: opens, from: 1, start: 0, duration: 1, shown: 1)
            end(id)
            if opens { panel.appear() }
            return
        }
        let from = animations[id]?.shown ?? (opens ? 0 : 1)
        let share = opens ? 1 - from : from
        animations[id] = Animation(
            panel: panel, opens: opens, from: from, start: clock?() ?? CACurrentMediaTime(),
            duration: max(0.08, (opens ? Self.openingTime : Self.closingTime) * Double(share)), shown: from)
        panel.draw(openness: from)
        if opens {
            panel.appear()
            // The first display builds the layers, and AppKit drops the transform. The panel would show in full.
            panel.displayIfNeeded()
            panel.draw(openness: from)
        }
        if link == nil, clock == nil {
            link = screen.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        advance(to: link.targetTimestamp)
    }

    func advance(to time: CFTimeInterval) {
        for (id, animation) in animations {
            // Ending the cat also ends the shelf that hangs on it.
            guard animations[id] != nil else { continue }
            if let openness = animation.openness(at: time) {
                animations[id]?.shown = openness
                animation.panel.draw(openness: openness)
            } else {
                end(id)
            }
        }
    }

    /// Moves the panel to `frame`, where it is once it is open. An animation goes on there.
    func place(_ panel: any FoldingPanel, at frame: CGRect) {
        panel.setFrame(frame, display: true)
        // AppKit drops the transform when the size changes. The panel would show in full until the next tick.
        if let animation = animations[ObjectIdentifier(panel)] { panel.draw(openness: animation.shown) }
    }

    func finish() {
        for id in Array(animations.keys) { end(id) }
    }

    private func end(_ id: ObjectIdentifier) {
        guard let animation = animations.removeValue(forKey: id) else { return }
        let panel = animation.panel
        if !animation.opens {
            for case let child as any FoldingPanel in panel.childWindows ?? [] { end(ObjectIdentifier(child)) }
            panel.disappear()
        }
        panel.draw(openness: 1)
        if animations.isEmpty {
            link?.invalidate()
            link = nil
        }
    }
}
