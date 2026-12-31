import AppKit
import Testing
@testable import Shelf

/// The pictures of the cats, most of all of those that the GPU draws.
@MainActor
struct CatFigureTests {
    /// The space of the head in whole pixels, `density` for one unit, with 40 units above it.
    private func draw(_ cat: CatHead, density: CGFloat = 1, contrast: Bool = false) throws -> NSBitmapImageRep {
        if cat.design == .wool || cat.design == .crayon { try #require(cat.design.figure != nil) }
        let width = Int(144 * density), height = Int(180 * density)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                   bytesPerRow: width * 4, bitsPerPixel: 32))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        cat.draw(at: NSPoint(x: 72 * density, y: 28 * density), scale: density, contrast: contrast)
        return bitmap
    }

    private func bytes(_ bitmap: NSBitmapImageRep) throws -> Data {
        Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerPlane)
    }

    /// In the space of the head.
    private func color(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> NSColor {
        try #require(bitmap.colorAt(x: x, y: y + 40))
    }

    @Test(arguments: CatDesign.allCases)
    func aClickLandsOnWhatIsDrawn(design: CatDesign) throws {
        let head = design.head
        let middle = NSPoint(x: 72, y: 68)
        for coat in Coat.allCases {
            let bitmap = try draw(CatHead(coat: coat, design: design))
            for y in stride(from: 1, to: 118, by: 3) {
                for x in stride(from: 1, to: 143, by: 3) {
                    let alpha = try color(bitmap, x, y).alphaComponent
                    // Threads and shaky lines end a little inside or outside the outline.
                    func around(_ factor: CGFloat) -> NSPoint {
                        NSPoint(x: middle.x + (CGFloat(x) + 0.5 - middle.x) * factor, y: middle.y + (CGFloat(y) + 0.5 - middle.y) * factor)
                    }
                    if head.contains(around(1.08)), head.contains(around(1)) {
                        #expect(alpha > 0.5, "\(coat) has a hole at \(x), \(y)")
                    } else if !head.contains(around(0.9)), !head.contains(around(1)) {
                        #expect(alpha < 0.5, "\(coat) sticks out at \(x), \(y)")
                    }
                }
            }
        }
    }

    @Test(arguments: CatDesign.allCases)
    func everyCatIsDifferentAwakeAndAsleep(design: CatDesign) throws {
        var pictures: Set<Data> = []
        for coat in Coat.allCases {
            for isAsleep in [false, true] {
                pictures.insert(try bytes(draw(CatHead(coat: coat, design: design, isAsleep: isAsleep))))
            }
        }
        #expect(pictures.count == Coat.allCases.count * 2)
    }

    /// It sets a pale cat off from a bright page.
    @Test(arguments: CatDesign.allCases)
    func everyCatCastsTheSameShadow(design: CatDesign) throws {
        let rows = (0..<120).filter { design.head.contains(NSPoint(x: 72, y: $0)) }
        let top = try #require(rows.first), bottom = try #require(rows.last)
        for coat in Coat.allCases {
            let bitmap = try draw(CatHead(coat: coat, design: design))
            let above = try color(bitmap, 72, top - 3).alphaComponent, below = try color(bitmap, 72, bottom + 3).alphaComponent
            #expect(below > 0.12 && below < 0.5, "\(coat) \(below)")
            #expect(above < 0.1, "\(coat) \(above)")
        }
    }

    /// The blue line of a drop target and the line of the higher contrast go around the head.
    @Test(arguments: CatDesign.allCases)
    func theRingGoesAroundTheHead(design: CatDesign) throws {
        let cat = CatHead(coat: .chatora, design: design)
        let plain = try draw(cat, density: 2)
        var target = cat
        target.isTargeted = true
        let blue = try draw(target, density: 2)
        let strong = try draw(cat, density: 2, contrast: true)
        func edge(_ bitmap: NSBitmapImageRep, _ matches: (NSColor) -> Bool) -> Int {
            // How many rows between the ears and the chin have such a pixel in their outer quarters on both sides.
            (120..<250).filter { y in
                [0..<72, 216..<288].allSatisfy { $0.contains { x in bitmap.colorAt(x: x, y: y).map(matches) ?? false } }
            }.count
        }
        func isBlue(_ color: NSColor) -> Bool {
            color.alphaComponent > 0.9 && color.blueComponent > 0.8 && color.redComponent < 0.3
        }
        // The label on the cheek of the wool lies over a little of it.
        #expect(edge(blue, isBlue) > 105 && edge(plain, isBlue) == 0)
        #expect(try bytes(strong) != bytes(plain))
    }

    @Test func theMatteCatLooksTowardTheFileAndLowersItsEarsAgain() throws {
        var cat = CatHead(coat: .kuro, design: .matte)
        let still = try draw(cat)
        // Follow the bright reflection in the upper half of the left eye.
        func reflection(_ image: NSBitmapImageRep) throws -> Int {
            for x in 30..<58 {
                for y in 46..<60 where try color(image, x, y).blueComponent > 0.8 { return x }
            }
            Issue.record("Missing reflection")
            return -1
        }
        cat.pose = .watching(CGPoint(x: -60, y: 0))
        let left = try draw(cat)
        cat.pose = .watching(CGPoint(x: 60, y: 0))
        let right = try draw(cat)
        let middle = try reflection(still)
        #expect(try reflection(left) < middle)
        #expect(try reflection(right) > middle)
        #expect(try color(left, 26, 5).alphaComponent > 0.8)
        #expect(try color(still, 26, 5).alphaComponent < 0.2)
        cat.pose = .still
        #expect(try bytes(draw(cat)) == bytes(still))
    }

    /// The bell and the row ask for the same picture again and again.
    @Test(arguments: [CatDesign.wool, .crayon])
    func aMovingCatComesBackToTheSamePicture(design: CatDesign) throws {
        let still = CatHead(coat: .mike, design: design)
        let before = try bytes(draw(still))
        var moving = still
        moving.pose = .watching(CGPoint(x: 40, y: 0))
        moving.act.attention = 1
        let waiting = try bytes(draw(moving))
        moving.pose = .still
        moving.act = CatAct(landed: 0.3, gift: .photo, isFromLeft: true)
        let busy = try bytes(draw(moving))
        #expect(Set([before, waiting, busy]).count == 3)
        #expect(try bytes(draw(still)) == before)
        // Only stills are kept. This is drawn again, after another cat.
        _ = try draw(CatHead(coat: .kuro, design: design, pose: .watching(CGPoint(x: -40, y: 0))))
        #expect(try bytes(draw(moving)) == busy)
    }
}
