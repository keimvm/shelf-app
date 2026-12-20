import AppKit

let canvas = NSRect(x: 0, y: 0, width: 640, height: 360)
let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 720, bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                             bytesPerRow: 0, bitsPerPixel: 0)!
image.size = canvas.size
let context = NSGraphicsContext(bitmapImageRep: image)!
NSGraphicsContext.current = context
let ink = NSColor(srgbRed: 0.035, green: 0.12, blue: 0.24, alpha: 1)
let accent = NSColor(srgbRed: 0, green: 0.37, blue: 0.46, alpha: 1)
NSColor.white.setFill()
canvas.fill()
let mint = NSColor(srgbRed: 0.77, green: 0.99, blue: 0.95, alpha: 1)
let sky = NSColor(srgbRed: 0.80, green: 0.92, blue: 1, alpha: 1)
for (x, color) in [(50.0, mint), (390.0, sky)] {
    let center = NSPoint(x: x, y: 338)
    NSGradient(starting: color, ending: color.withAlphaComponent(0))!
        .draw(fromCenter: center, radius: 0, toCenter: center, radius: 248, options: [])
}

func label(_ text: String, size: CGFloat, color: NSColor, weight: NSFont.Weight) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                   .foregroundColor: color])
}

func step(_ number: String, _ text: String, at y: CGFloat) {
    let title = label(text, size: 21, color: ink, weight: .semibold)
    let numeral = label(number, size: 16, color: .white, weight: .bold)
    let x = (canvas.width - title.size().width - 40) / 2
    accent.setFill()
    NSBezierPath(ovalIn: NSRect(x: x, y: y - 14, width: 28, height: 28)).fill()
    numeral.draw(at: NSPoint(x: x + 14 - numeral.size().width / 2, y: y - numeral.size().height / 2))
    title.draw(at: NSPoint(x: x + 40, y: y - title.size().height / 2))
}

step("1", "Okineko を右のフォルダにドラッグ", at: 306)
step("2", "右のフォルダを開き、Okineko をダブルクリック", at: 76)

let iconCenterY = canvas.height - 158
let arrow = NSBezierPath()
arrow.lineWidth = 6
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: 275, y: iconCenterY))
arrow.line(to: NSPoint(x: 370, y: iconCenterY))
arrow.move(to: NSPoint(x: 351, y: iconCenterY + 19))
arrow.line(to: NSPoint(x: 370, y: iconCenterY))
arrow.line(to: NSPoint(x: 351, y: iconCenterY - 19))
accent.setStroke()
arrow.stroke()

let cat = NSImage(contentsOfFile: "Shelf/Resources/Assets.xcassets/StatusCatSleeping.imageset/StatusCatSleeping.svg")!
let tip = label("メニューバーに猫が現れたら準備完了です", size: 14, color: ink, weight: .regular)
let left = (canvas.width - tip.size().width - 26) / 2
cat.draw(in: NSRect(x: left, y: 30, width: 20, height: 20))
tip.draw(at: NSPoint(x: left + 26, y: 40 - tip.size().height / 2))
context.flushGraphics()
try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
