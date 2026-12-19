import AppKit
import UniformTypeIdentifiers

final class PromisedHTML: NSObject, NSFilePromiseProviderDelegate {
    private static let writes = OperationQueue()
    let number: Int
    let data: Data
    private let mode: PanelMode

    init(number: Int, mode: PanelMode = .promise) {
        self.number = number
        self.mode = mode
        self.data = Self.pageData(number)
    }

    static func pageData(_ number: Int) -> Data {
        var data = page(number)
        data.append(contentsOf: "\r\n<!-- 棚 🗂️\r\n".utf8)
        data.append(Data(repeating: 0x78, count: 1_000_000))
        data.append(contentsOf: " -->\r\n".utf8)
        return data
    }

    func provider(id: UUID) -> NSFilePromiseProvider {
        let provider = NSFilePromiseProvider(fileType: UTType.html.identifier, delegate: self)
        // The delegate is weak. A write can start after the drag ends or the panel changes.
        provider.userInfo = (self, id)
        return provider
    }

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        "index.html"
    }

    // The XPC request for the queue can arrive off the main thread.
    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        Self.writes
    }

    nonisolated func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void
    ) {
        guard let (_, id) = provider.userInfo as? (PromisedHTML, UUID) else {
            return completionHandler(Failure("missing transfer"))
        }
        defer {
            // The main queue may be inside terminate(_:) waiting for the reply.
            RunLoop.main.perform(inModes: [.modalPanel, .default]) {
                MainActor.assumeIsolated {
                    guard let panel = NSApp.delegate as? Panel else { return log("missing panel") }
                    panel.finished(id)
                }
            }
        }
        log("request #\(number) mode=\(mode.rawValue) name=\(url.lastPathComponent)")
        if mode == .early { Thread.sleep(forTimeInterval: 4) }
        if mode == .delayed {
            DispatchQueue.main.async {
                guard let panel = NSApp.delegate as? Panel else { return log("missing panel") }
                panel.convert()
                NSApp.terminate(nil)
            }
            Thread.sleep(forTimeInterval: 6)
        }
        do {
            try write(to: url)
            log("wrote #\(number) bytes=\(data.count)")
            completionHandler(nil)
        } catch {
            log("failed #\(number) error=\(error)")
            completionHandler(error)
        }
    }

    func write(to url: URL) throws {
        let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.seek(toOffset: 0)
        try check(try file.readToEnd() == data, "destination bytes differ")
        try file.close()
    }
}

func checkDestinations(_ work: URL) throws {
    let first = PromisedHTML(number: 1)
    let next = PromisedHTML(number: 2)
    let original = work.appendingPathComponent("index.html")
    try next.write(to: original)
    let link = work.appendingPathComponent("link.html")
    try fm.createSymbolicLink(at: link, withDestinationURL: original)
    for url in [original, link] {
        do {
            try first.write(to: url)
            throw Failure("overwrote \(url.lastPathComponent)")
        } catch POSIXError.EEXIST {}
    }
    try check(try fm.destinationOfSymbolicLink(atPath: link.path) == original.path, "link replaced")
    try check(try Data(contentsOf: original) == next.data, "destination modified")
    for i in 1...10 {
        let folder = work.appendingPathComponent(String(i))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = folder.appendingPathComponent("index.html")
        try first.write(to: url)
        try check(try Data(contentsOf: url) == first.data, "wrong page in copy \(i)")
    }
}
