import AppKit
import os

@MainActor
final class FinderService: NSObject, NSApplicationDelegate {
    private var idleTimer: Timer?
    private var pendingOpens = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        scheduleExit()
    }

    @objc(transferSelection:userData:error:)
    func transferSelection(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            error.pointee = "選択したファイルやフォルダを読み取れませんでした。"
            return
        }
        let helpers = Bundle.main.bundleURL.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let host = contents.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents", host.pathExtension == "app" else {
            error.pointee = "Okineko が見つかりません。Okineko を起動し直してください。"
            return
        }

        idleTimer?.invalidate()
        pendingOpens += 1
        Task {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            configuration.promptsUserIfNeeded = false
            do {
                _ = try await NSWorkspace.shared.open(urls, withApplicationAt: host, configuration: configuration)
            } catch {
                Logger(subsystem: "dev.keimvm.Shelf", category: "finder")
                    .error("Could not send selection to Okineko: \((error as NSError).code)")
            }
            pendingOpens -= 1
            if pendingOpens == 0 { scheduleExit() }
        }
    }

    private func scheduleExit() {
        idleTimer = Timer.scheduledTimer(timeInterval: 15, target: NSApplication.shared,
                                         selector: #selector(NSApplication.terminate(_:)), userInfo: nil, repeats: false)
    }
}

let delegate = FinderService()
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
