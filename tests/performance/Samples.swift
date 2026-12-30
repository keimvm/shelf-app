import AppKit
import AVFoundation

/// Makes the files that run.py measures with, and offers them on named pasteboards.
/// Runs outside the sandbox, so the app receives access to each original as it would from Finder.
@main
enum Samples {
    static func main() async throws {
        let arguments = CommandLine.arguments
        let folder = URL(filePath: arguments[2], directoryHint: .isDirectory)
        switch arguments[1] {
        case "make": try await make(in: folder)
        case "offer":
            let contents = try contents(of: folder), prefix = arguments[3]
            // Without its source, the pasteboard can lack access to the last files. Input ends with run.py.
            Thread.detachNewThread {
                while readLine() != nil {}
                boards.forEach { NSPasteboard(name: .init(prefix + $0)).releaseGlobally() }
                exit(0)
            }
            var offered: [String: Int] = [:]
            func offerAgain() {
                for name in boards {
                    let board = NSPasteboard(name: .init(prefix + name))
                    // The app clears a board to have it filled again.
                    if offered[name] != board.changeCount { offered[name] = offer(contents[name]!, on: board) }
                }
            }
            offerAgain()
            print("ready")
            fflush(stdout)
            while true {
                usleep(10_000)
                offerAgain()
            }
        default: fatalError("usage: samples make|offer FOLDER [PREFIX]")
        }
    }

    static let boards = ["files100", "files10", "files1", "text", "movie", "pdf", "photos", "photo", "large"]

    static func contents(of folder: URL) throws -> [String: [any NSPasteboardWriting]] {
        let small = try files(in: folder.appending(path: "small")) as [NSURL]
        return [
            "files100": small, "files10": Array(small.prefix(10)), "files1": [folder.appending(path: "extra.txt") as NSURL],
            "movie": [folder.appending(path: "movie.mp4") as NSURL], "pdf": [folder.appending(path: "report.pdf") as NSURL],
            "photos": try files(in: folder.appending(path: "photos")) as [NSURL],
            "photo": [folder.appending(path: "photo.jpg") as NSURL],
            "large": try files(in: folder.appending(path: "large")) as [NSURL],
            "text": [try String(contentsOf: folder.appending(path: "long.txt"), encoding: .utf8) as NSString],
        ]
    }

    /// Returns the change count to compare with later.
    static func offer(_ contents: [any NSPasteboardWriting], on board: NSPasteboard) -> Int {
        board.clearContents()
        precondition(board.writeObjects(contents))
        return board.changeCount
    }

    static func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func make(in folder: URL) async throws {
        let small = folder.appending(path: "small"), large = folder.appending(path: "large"), photos = folder.appending(path: "photos")
        for folder in [small, large, photos] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // 25 of each kind that a card reads differently.
        for index in 0..<100 {
            let name = String(format: "sample-%03d", index)
            switch index % 4 {
            case 0: try Data("\(name)\n資料の本文です。\n".utf8).write(to: small.appending(path: name + ".txt"))
            case 1: try png(index).write(to: small.appending(path: name + ".png"))
            case 2: try pdf(small.appending(path: name + ".pdf"), pages: 1)
            default: try Data("<!doctype html><title>\(name)</title>\n".utf8).write(to: small.appending(path: name + ".html"))
            }
        }
        try Data("あとから追加する資料\n".utf8).write(to: folder.appending(path: "extra.txt"))
        let line = "調べた資料から引用した文章。The quick brown fox 0123456789\n"
        let long = String(repeating: line, count: 1_008_000 / line.utf8.count)
        try Data(long.utf8).write(to: folder.appending(path: "long.txt"))
        // 60 MiB together, for the ZIP of large files.
        var random = SeededGenerator(state: 1)
        for index in 0..<10 {
            var data = Data(count: 6 * 1024 * 1024)
            data.withUnsafeMutableBytes { bytes in
                let words = bytes.bindMemory(to: UInt64.self)
                for i in words.indices { words[i] = random.next() }
            }
            try data.write(to: large.appending(path: "large-\(index).bin"))
        }
        for index in 0..<20 { try photo(photos.appending(path: String(format: "photo-%02d.jpg", index)), using: &random) }
        try photo(folder.appending(path: "photo.jpg"), using: &random)
        try pdf(folder.appending(path: "report.pdf"), pages: 100)
        try await movie(folder.appending(path: "movie.mp4"))
    }

    static func png(_ index: Int) -> Data {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 900, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSGradient(starting: .init(deviceHue: CGFloat(index) / 100, saturation: 0.7, brightness: 0.9, alpha: 1),
                   ending: .white)!.draw(in: NSRect(x: 0, y: 0, width: 1200, height: 900), angle: 45)
        NSGraphicsContext.current = nil
        return image.representation(using: .png, properties: [:])!
    }

    /// 12 megapixels with some grain, which make a few MB like a photo from a phone.
    static func photo(_ url: URL, using random: inout SeededGenerator) throws {
        let grain = Data((0..<672 * 504).map { _ in UInt8.random(in: 0...255, using: &random) })
        let context = CGContext(data: nil, width: 4032, height: 3024, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(CGImage(width: 672, height: 504, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 672,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: CGDataProvider(data: grain as CFData)!,
                             decode: nil, shouldInterpolate: true, intent: .defaultIntent)!,
                     in: CGRect(x: 0, y: 0, width: 4032, height: 3024))
        let image = NSBitmapImageRep(cgImage: context.makeImage()!)
        try image.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!.write(to: url)
    }

    /// The middle of every page is blue, which the measurement looks for.
    static func pdf(_ url: URL, pages: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        for page in 1...pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for line in 0..<(pages > 1 ? 40 : 1) {
                "\(page) ページの \(line) 行目に置いた本文".draw(at: NSPoint(x: 40, y: 800 - line * 19),
                                                              withAttributes: [.font: NSFont.systemFont(ofSize: 11)])
            }
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 197, y: 321, width: 200, height: 200))
            context.endPDFPage()
        }
        NSGraphicsContext.current = nil
        context.closePDF()
    }

    /// Ten seconds of full HD video. The middle of every frame is red on moving noise.
    static func movie(_ url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
        ])
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var random = SeededGenerator(state: 2)
        for frame in 0..<300 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: 1920, height: 1080, bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            let noise = Data((0..<240 * 135).map { _ in UInt8.random(in: 0...255, using: &random) })
            let blocks = CGImage(width: 240, height: 135, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 240,
                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: CGDataProvider(data: noise as CFData)!,
                                 decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            context.draw(blocks, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 660, y: 240, width: 600, height: 600))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            precondition(adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        precondition(writer.status == .completed)
    }
}

/// SplitMix64, so that every Mac makes the same bytes.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
