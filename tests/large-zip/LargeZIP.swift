import AppKit
import Foundation

/// Makes an archive of exactly as much as fits and hands it over the way a drag does. `run.py` compares the contents.
@main @MainActor
private enum LargeZIP {
    static func main() throws {
        let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let items = ["large.mov", "rest.bin", "last.txt"].map { name in
            let url = folder.appending(path: "originals/" + name)
            precondition(FileIdentity(url) != nil, "\(name) is missing")
            return ShelfItem.file(FileReference(url: url))
        }
        let work = folder.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        let memory = footprint()
        var start = Date()
        let archive = try ZIPArchive.make(items, in: work)
        report("make", since: start, memory)
        precondition(try! FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty, "The archive left a file")

        let transfers = ResultTransfers()
        let offer = transfers.offer(.zip(archive))
        offer.end(.copy)
        start = Date()
        var reply: Error?
        offer.provider.delegate!.filePromiseProvider(offer.provider, writePromiseTo: folder.appending(path: "Okineko.zip")) { error in
            MainActor.assumeIsolated { reply = error }
        }
        if let reply { fatalError("Could not hand it over: \(reply)") }
        report("hand over", since: start, memory)
    }

    static func report(_ name: String, since start: Date, _ memory: Double) {
        print(String(format: "%@: %.2f s, footprint %+.1f MiB", name, Date().timeIntervalSince(start), footprint() - memory))
    }

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1_048_576
    }
}
