import AppKit
import ScreenCaptureKit

/// Saves the shelf of the product and its cat over bright and dark backgrounds, in every look and display option.
@MainActor
final class Gallery: NSObject, NSApplicationDelegate {
    enum Mode: String {
        /// Draws without any window on the screen and without the glass, so the background shows through undimmed.
        case draw
        /// Shows the shelf and saves what the screen shows, with the display options simulated in this process.
        case screen
        /// As `screen`, with the display options that System Settings has now.
        case actual
    }

    enum Background: String, CaseIterable { case document, photo, black }

    /// The cats of the workspaces: behind the folded cat, side by side beside it, under the open shelf, or asleep on it.
    enum Company: String, CaseIterable {
        case stacked, spread, open, asleep
        var isFolded: Bool { self == .stacked || self == .spread }
    }

    struct Shot {
        var state: ShelfState
        var isDark = false
        var options: Set<DisplayOption> = []
        var background = Background.photo
        var layout = ShelfLayout()
        /// Only the cat, which has the items in it.
        var isFolded = false
        var company: Company?
        var design = CatDesign.classic

        var name: String {
            ([isDark ? "dark" : "light"] + options.map(\.name).sorted()
                + [background.rawValue, state.rawValue, isFolded ? "folded" : "\(layout.columns)-\(layout.cardSize)"]
                + [company.map { "cats-\($0.rawValue)" }, design == .classic ? nil : design.rawValue].compactMap(\.self)).joined(separator: "_")
        }
    }

    private struct Failure: Error { let message: String }
    private struct TooLarge: Error { let size: NSSize }

    private let mode: Mode
    private let output: URL
    private let files: URL
    private var report: [String] = []
    private var problems = 0
    private var images: [(shot: Shot, contrast: Double)] = []
    /// What the screen has no room for.
    private var missing: [String] = []

    init(mode: Mode, output: URL) {
        self.mode = mode
        self.output = output
        files = output.appendingPathComponent("files", isDirectory: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                try await run()
            } catch {
                print("中断しました: \((error as? Failure)?.message ?? "\(error)")")
                problems += 1
            }
            try? FileManager.default.removeItem(at: files)
            exit(problems == 0 && missing.isEmpty ? 0 : 1)
        }
    }

    private func run() async throws {
        let options: [Set<DisplayOption>] = mode == .actual ? [[]] : [[], [.contrast], [.transparency]]
        for isDark in [false, true] {
            for options in options {
                for background in Background.allCases {
                    for state in [ShelfState.single, .several, .preview, .pdf, .zipped, .zipping, .failedTransfer, .copied, .undo] {
                        try await save(Shot(state: state, isDark: isDark, options: options, background: background))
                    }
                    for company in Company.allCases {
                        try await save(Shot(state: .single, isDark: isDark, options: options, background: background,
                                            isFolded: company.isFolded, company: company))
                    }
                }
            }
        }
        for isDark in [false, true] {
            for design in CatDesign.allCases where design != .classic {
                for company in [Company.spread, .asleep] {
                    try await save(Shot(state: .single, isDark: isDark, isFolded: company.isFolded, company: company, design: design))
                }
            }
            for background in Background.allCases {
                for state in [ShelfState.empty, .single, .cards, .keeping, .receiving, .failedTransfer, .added, .undo] {
                    try await save(Shot(state: state, isDark: isDark, background: background, isFolded: true))
                }
            }
        }
        for layout in [ShelfLayout(columns: 2, cardSize: .tiny), ShelfLayout(columns: 6, cardSize: .large)] {
            for state in ShelfState.allCases {
                let shot = Shot(state: state, layout: layout)
                do {
                    try await save(shot)
                } catch let error as TooLarge {
                    missing.append(shot.name)
                    note("撮れません  \(shot.name)  \(Int(error.size.width))×\(Int(error.size.height)) pt")
                }
            }
        }
        if mode == .screen {
            for options in [[], [DisplayOption.motion]] as [Set<DisplayOption>] {
                let moves = try await moves(Shot(state: .zipping, options: options, background: .document))
                note("処理中の表示  視差効果を減らす=\(options.isEmpty ? "オフ" : "オン")  \(moves ? "動く" : "静止")")
                if moves != options.isEmpty { problems += 1 }
            }
        }
        let worst = images.min { $0.contrast < $1.contrast }!
        note("画像 \(images.count) 枚  文字の最小コントラスト \(format(worst.contrast)) (\(worst.shot.name))")
        if !missing.isEmpty { note("\(missing.count) 枚は、どの画面の作業領域にも収まらず撮っていない") }
        note(problems > 0 ? "FAIL \(problems) か所" : missing.isEmpty ? "PASS" : "未完了")
        try report.joined(separator: "\n").write(to: output.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        try writeIndex()
    }

    private func note(_ line: String) {
        print(line)
        report.append(line)
    }

    private func format(_ contrast: Double) -> String { String(format: "%.2f", contrast) }

    // MARK: One image

    /// Shows `shot`. The display options change only once it is there, as they can while the app runs.
    private func withShelf<Value>(_ shot: Shot, _ body: (ShelfSample, [NSWindow], NSWindow) async throws -> Value) async throws -> Value {
        DisplayOption.simulate(mode == .actual ? nil : [])
        let panel = ShelfPanel(contentRect: NSRect(origin: .zero, size: shot.layout.size))
        panel.appearance = NSAppearance(named: shot.isDark ? .darkAqua : .aqua)
        panel.ignoresMouseEvents = true
        let sample = try await ShelfSample(shot.state, in: files) { view in
            view.pointer = { NSPoint(x: -1e6, y: -1e6) }
            view.onSizeChange = { [weak view, weak panel] in if let view { panel?.setContentSize(view.panelSize) } }
            panel.contentViewController = view
            panel.setContentSize(view.panelSize)
        }
        sample.view.shelfLayout = shot.layout
        sample.view.pocket.design = shot.design
        panel.setContentSize(sample.view.panelSize)
        let cat = PocketPanel(sample.view.pocket)
        cat.appearance = panel.appearance
        cat.ignoresMouseEvents = true
        sample.view.pocket.isOpen = !shot.isFolded
        cat.setContentSize(NSSize(width: PocketView.size.width, height: shot.isFolded ? PocketView.size.height : PocketView.openHeight))
        let screens = NSScreen.screens
        // The shelf stands on the head of the cat.
        let size = shot.isFolded ? cat.frame.size
            : NSSize(width: panel.frame.width, height: panel.frame.height + PocketView.shelfLine)
        guard let (index, screen) = screens.enumerated().first(where: { _, screen in
            let area = screen.visibleFrame
            return size.width <= area.width && size.height <= area.height
        }) else {
            await sample.close()
            panel.close()
            cat.close()
            if screens.isEmpty { throw Failure(message: "画面がありません") }
            throw TooLarge(size: size)
        }
        let area = screen.visibleFrame
        cat.setFrameOrigin(NSPoint(x: (area.midX - cat.frame.width / 2).rounded(), y: (area.midY - size.height / 2).rounded()))
        panel.setFrameOrigin(NSPoint(x: (area.midX - panel.frame.width / 2).rounded(), y: cat.frame.minY + PocketView.shelfLine))
        let row = try shot.company.map { try companions($0, of: sample, beside: cat) }
        row?.appearance = panel.appearance
        if let row, !shot.isFolded { panel.setFrameOrigin(NSPoint(x: panel.frame.minX + row.row.row.middle, y: panel.frame.minY)) }
        // From the back to the front.
        let shown = [row, shot.isFolded ? nil : panel, cat].compactMap(\.self)
        let backdrop = NSWindow(contentRect: shown.reduce(NSRect.null) { $0.union($1.frame) }.insetBy(dx: -40, dy: -40).intersection(screen.frame), styleMask: .borderless,
                                backing: .buffered, defer: true)
        backdrop.isReleasedWhenClosed = false
        backdrop.level = panel.level
        backdrop.ignoresMouseEvents = true
        backdrop.contentView = BackdropView(shot.background)
        if mode != .draw {
            backdrop.orderFrontRegardless()
            shown.forEach { $0.orderFrontRegardless() }
        }
        if mode != .actual { DisplayOption.simulate(shot.options) }
        // The covers of the cards load, and the glass settles.
        try await Task.sleep(for: .milliseconds(mode == .draw ? 60 : 400))
        sample.view.view.layoutSubtreeIfNeeded()
        let value = try await body(sample, shown, backdrop)
        let placement = shot.isFolded ? "たたんだ状態" : "\(shot.layout.columns)-\(shot.layout.cardSize)  画面 \(index + 1)  作業領域 \(Int(area.width))×\(Int(area.height)) pt  \(screen.backingScaleFactor) 倍"
        if !report.contains(placement) { note(placement) }
        backdrop.close()
        await sample.close()
        panel.close()
        cat.close()
        row?.close()
        return value
    }

    /// The other cats, placed as the controller does it.
    private func companions(_ company: Company, of sample: ShelfSample, beside cat: PocketPanel) throws -> CatRowPanel {
        let storage = TemporaryStorage(root: files.appendingPathComponent(UUID().uuidString, isDirectory: true))
        let design = sample.view.pocket.design
        let cats = try zip(["会社案内のパンフレット", "見積", "撮影", "写真"], [Coat.chatora, .mike, .hachiware, .shiro]).map { name, coat in
            let cat = Cat(Workspace(name: name, coat: coat), storage: storage)
            let small = PocketView(coat: coat, isSmall: true)
            small.design = design
            cat.shelf.append([.generated(try storage.write(Data("\(name)の本文".utf8), named: "\(name).txt"), .text)])
            if company == .spread, coat == .mike { cat.confirm(.init(addedCount: 1), done: "追加") }
            small.show(cat.status)
            return CatRowView.Resident(id: cat.id, small: small, tag: company == .stacked ? nil : NameTag(name))
        }
        let hand = UUID()
        let row: CatRow = switch company {
        case .stacked: .stacked(cats.map(\.id), toRight: true)
        case .spread: .spread(cats.map(\.id), toRight: true, room: 1000)
        case .open, .asleep: .open([hand] + cats.map(\.id), using: hand, extras: [.newcomer, .box], onLeft: false, width: 1400)
        }
        let panel = CatRowPanel(pocket: cat)
        panel.row.design = design
        panel.ignoresMouseEvents = true
        panel.row.box.sleepers = [.saba, .chatora]
        panel.row.arrange(row, [CatRowView.Resident(id: hand, tag: NameTag("手元"))] + cats)
        panel.row.draw(openness: 1)
        panel.setFrame(CGRect(origin: CGPoint(x: cat.frame.midX + row.left.rounded() - CatRowView.margin, y: cat.frame.minY - CatRowView.below),
                              size: CatRowView.size(for: row)), display: false)
        if company == .asleep {
            panel.row.box.isOpen = true
            let box = SleepingCatsView([("サイトの改修", Coat.saba, 12), ("引っ越し", .chatora, 3)].map { name, coat, count in
                SleepingCatsView.Sleeper(id: UUID(), name: name, coat: coat, count: count, since: Date(timeIntervalSince1970: 1_790_000_000))
            }) {}
            box.setDesign(design)
            sample.view.cover = box
        }
        return panel
    }

    private func save(_ shot: Shot) async throws {
        try await withShelf(shot) { sample, shown, backdrop in
            let image = try await image(of: shown, over: backdrop)
            guard let png = image.representation(using: .png, properties: [:]) else { throw Failure(message: "PNG を作れません") }
            try png.write(to: output.appendingPathComponent(shot.name + ".png"))
            var worst = Double.infinity
            for (text, contrast) in contrasts(of: sample, beside: shown.first as? CatRowPanel, in: image, area: backdrop.frame) {
                worst = min(worst, contrast)
                guard contrast < 4.5 else { continue }
                problems += 1
                note("\(format(contrast))  \(shot.name)  \(text)")
            }
            images.append((shot, worst))
        }
    }

    private func moves(_ shot: Shot) async throws -> Bool {
        try await withShelf(shot) { _, shown, backdrop in
            let first = try await image(of: shown, over: backdrop)
            try await Task.sleep(for: .milliseconds(250))
            let second = try await image(of: shown, over: backdrop)
            return first.tiffRepresentation != second.tiffRepresentation
        }
    }

    private func image(of shown: [NSWindow], over backdrop: NSWindow) async throws -> NSBitmapImageRep {
        mode == .draw ? try drawn(shown, over: backdrop) : try await captured(shown + [backdrop], backdrop.frame)
    }

    private func drawn(_ shown: [NSWindow], over backdrop: NSWindow) throws -> NSBitmapImageRep {
        func draw(_ view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
                .retagging(with: .sRGB) else { throw Failure(message: "画像を作れません") }
            bitmap.size = size
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }
        let result = try draw(backdrop.contentView!)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: result)
        for window in shown {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let origin = NSPoint(x: window.frame.minX - backdrop.frame.minX, y: window.frame.minY - backdrop.frame.minY)
            var parts = window.contentView!.subviews
            if window is ShelfPanel {
                NSBezierPath(roundedRect: NSRect(origin: origin, size: window.frame.size), xRadius: 28, yRadius: 28).addClip()
                // The glass.
                parts.removeFirst()
            }
            // The content view as a whole would be drawn on the opaque color of a window.
            for part in parts where !part.isHidden {
                try draw(part).draw(in: part.frame.offsetBy(dx: origin.x, dy: origin.y), from: .zero, operation: .sourceOver, fraction: 1,
                                    respectFlipped: true, hints: nil)
            }
        }
        return result
    }

    /// Only the windows of this process, which macOS lets it capture without asking the user.
    private func captured(_ windows: [NSWindow], _ area: NSRect) async throws -> NSBitmapImageRep {
        let content = try await SCShareableContent.currentProcess
        let numbers = Set(windows.map { CGWindowID($0.windowNumber) })
        let own = content.windows.filter { numbers.contains($0.windowID) }
        guard own.count == windows.count, let screen = windows[0].screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let display = content.displays.first(where: { $0.displayID == number })
        else { throw Failure(message: "自分のウインドウを取得できません") }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: area.minX - screen.frame.minX, y: screen.frame.maxY - area.maxY,
                                          width: area.width, height: area.height)
        configuration.width = Int(area.width * screen.backingScaleFactor)
        configuration.height = Int(area.height * screen.backingScaleFactor)
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, including: own), configuration: configuration)
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = area.size
        return bitmap
    }

    // MARK: Contrast

    /// Every text against what is behind it in `image`. Letters cover less than half of its area, so the pixel of median
    /// luminance belongs to the background.
    private func contrasts(of sample: ShelfSample, beside row: CatRowPanel?, in image: NSBitmapImageRep,
                           area: NSRect) -> [(text: String, contrast: Double)] {
        let scale = CGFloat(image.pixelsWide) / area.width
        func contrast(_ part: NSView, _ color: NSColor) -> Double? {
            // The outline of a button is not behind its title.
            let shown = part.bounds.insetBy(dx: part is NSButton ? 5 : 0, dy: part is NSButton ? 5 : 0).intersection(part.visibleRect)
            guard !part.isHiddenOrHasHiddenAncestor, shown.height > 8, shown.width > 8, let window = part.window else { return nil }
            let place = window.convertToScreen(part.convert(shown, to: nil))
            var pixels: [Legibility.RGB] = []
            for x in stride(from: Int((place.minX - area.minX) * scale), to: Int((place.maxX - area.minX) * scale), by: 2) {
                for y in stride(from: Int((area.maxY - place.maxY) * scale), to: Int((area.maxY - place.minY) * scale), by: 2) {
                    guard let color = image.colorAt(x: x, y: y) else { continue }
                    pixels.append([color.redComponent, color.greenComponent, color.blueComponent].map(Double.init))
                }
            }
            guard !pixels.isEmpty else { return nil }
            let behind = pixels.sorted { Legibility.luminance($0) < Legibility.luminance($1) }[pixels.count / 2]
            return Legibility.contrast(Legibility.over(behind, Legibility.resolved(color, in: part.effectiveAppearance)), behind)
        }
        // Only the windows of the shot are on the screen. The other one has parts of its own.
        let pocket = sample.view.pocket
        func descendants<View: NSView>(_ type: View.Type) -> [View] {
            func all(_ view: NSView) -> [View] { ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return (pocket.isOpen ? all(sample.view.cover ?? sample.view.view) : []) + all(pocket) + (row.map { all($0.row) } ?? [])
        }
        let fields = descendants(NSTextField.self).filter { !$0.stringValue.isEmpty }
            .map { ($0.stringValue, contrast($0, $0.textColor ?? .labelColor)) }
        let buttons = descendants(ShelfButton.self).filter { $0.isEnabled && $0.imagePosition != .imageOnly && !$0.title.isEmpty }
            .map { ($0.title, contrast($0, $0.contentTintColor ?? .labelColor)) }
        return (fields + buttons).compactMap { text, contrast in contrast.map { (text, $0) } }
    }

    // MARK: Overview

    private func writeIndex() throws {
        let groups = Dictionary(grouping: images) { image in
            let shot = image.shot
            if let company = shot.company { return "cats \(shot.isDark ? "dark" : "light") \(company)" }
            if shot.isFolded { return "folded \(shot.isDark ? "dark" : "light")" }
            return shot.layout == ShelfLayout() ? "\(shot.isDark ? "dark" : "light") \(shot.state)" : "\(shot.layout.columns)-\(shot.layout.cardSize)"
        }
        let sections = groups.sorted { $0.key < $1.key }.map { title, images in
            let figures = images.map { image in
                let file = image.shot.name + ".png"
                return "<figure><a href='\(file)'><img src='\(file)'></a><figcaption>\(image.shot.name) \(format(image.contrast))</figcaption></figure>"
            }
            return "<h2>\(title)</h2><div>\(figures.joined())</div>"
        }
        let style = "body{font:13px sans-serif;background:#888}div{display:flex;flex-wrap:wrap;gap:12px}figure{margin:0;width:460px}img{width:100%}"
        try "<!doctype html><meta charset='utf-8'><title>Okineko の表示</title><style>\(style)</style>\(sections.joined())"
            .write(to: output.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }
}

private extension DisplayOption {
    nonisolated var name: String {
        switch self {
        case .contrast: "contrast"
        case .transparency: "opaque"
        case .motion: "still"
        }
    }
}

/// What can be behind the shelf.
private final class BackdropView: NSView {
    private let kind: Gallery.Background

    init(_ kind: Gallery.Background) {
        self.kind = kind
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        switch kind {
        case .black:
            NSColor.black.setFill()
            bounds.fill()
        case .document:
            NSColor.white.setFill()
            bounds.fill()
            let line = String(repeating: "明るい書類の本文 The quick brown fox 0123456789 ", count: 8) as NSString
            for (index, y) in stride(from: 0, to: bounds.height, by: 22).enumerated() {
                let font = index % 6 == 0 ? NSFont.boldSystemFont(ofSize: 17) : .systemFont(ofSize: 13)
                line.draw(at: NSPoint(x: CGFloat(-20 * (index % 5)), y: y), withAttributes: [.font: font, .foregroundColor: NSColor.black])
            }
        case .photo:
            NSGradient(colors: [.systemGreen, .systemYellow, .white, .systemTeal, .systemBlue])?.draw(in: bounds, angle: 90)
            // The same leaves, clouds and highlights every time.
            var seed: UInt64 = 75
            func random(_ limit: CGFloat) -> CGFloat {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return CGFloat(seed >> 33) / CGFloat(1 << 31) * limit
            }
            let colors: [NSColor] = [.white, .systemOrange, .systemPink, .systemGreen, .black, .systemYellow]
            for index in 0..<260 {
                colors[index % colors.count].withAlphaComponent(0.75).setFill()
                let size = 8 + random(46)
                NSBezierPath(ovalIn: NSRect(x: random(bounds.width), y: random(bounds.height), width: size, height: size * 0.7)).fill()
            }
        }
    }
}

@main
enum Main {
    @MainActor
    static func main() {
        guard CommandLine.arguments.count > 2, let mode = Gallery.Mode(rawValue: CommandLine.arguments[1]) else { exit(2) }
        let gallery = Gallery(mode: mode, output: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
        let app = NSApplication.shared
        app.setActivationPolicy(mode == .draw ? .prohibited : .accessory)
        app.delegate = gallery
        withExtendedLifetime(gallery) { app.run() }
    }
}
