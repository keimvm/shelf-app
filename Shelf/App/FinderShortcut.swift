import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// Only the bookmark lives in preferences. The workflow is the source of the assignment.
@MainActor
final class FinderShortcut {
    enum State: Equatable {
        case notInstalled
        case installed(HotKey?)
        case needsRepair

        @MainActor var buttonTitle: String {
            switch self {
            case .notInstalled: "設定する…"
            case .installed(let key): key?.displayName ?? "なし"
            case .needsRepair: "再設定…"
            }
        }
    }

    static let initialKey = HotKey(keyCode: UInt16(kVK_ANSI_N), modifiers: [.control, .shift])

    static func validate(finder: HotKey?, display: HotKey?) throws {
        guard let finder else { return }
        guard let equivalent = finder.finderServiceEquivalent else { throw FinderWorkflow.Error.unsupportedShortcut }
        if equivalent == display?.finderServiceEquivalent { throw SetupError.conflict }
    }

    private static let name = "Okinekoに置く"
    private let preferences: Preferences
    private let workflow: FinderWorkflow
    private(set) var state: State = .notInstalled

    init(preferences: Preferences) {
        self.preferences = preferences
        workflow = FinderWorkflow(
            helperURL: Bundle.main.bundleURL.appending(path: "Contents/Helpers/OkinekoFinderService.app"),
            identifier: Bundle.main.bundleIdentifier! + ".FinderWorkflow", menuTitle: Self.name)
    }

    private var destination: URL? {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appending(path: "Library/Services/\(Self.name).workflow", directoryHint: .isDirectory)
    }

    func refresh() {
        guard preferences.finderServiceBookmark != nil else {
            state = .notInstalled
            return
        }
        do {
            try access { url in
                do {
                    state = .installed(try workflow.read(at: url))
                } catch FinderWorkflow.Error.helperMoved {
                    try workflow.relocate(at: url)
                    state = .installed(try workflow.read(at: url))
                    NSUpdateDynamicServices()
                }
            }
        } catch {
            state = .needsRepair
        }
    }

    private func access(_ operation: (URL) throws -> Void) throws {
        guard let bookmark = preferences.finderServiceBookmark else { throw CocoaError(.fileNoSuchFile) }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        guard url.standardizedFileURL.path == destination?.standardizedFileURL.path,
              url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        if stale { preferences.finderServiceBookmark = try url.bookmarkData(options: .withSecurityScope) }
        try operation(url)
    }

    func save(_ hotKey: HotKey?) throws {
        try Self.validate(finder: hotKey, display: preferences.shelfHotKey)
        if case .installed = state {
            try access { try workflow.update(at: $0, hotKey: hotKey) }
        } else {
            guard let hotKey else { throw CocoaError(.userCancelled) }
            guard let destination else { throw CocoaError(.fileNoSuchFile) }
            let panel = NSSavePanel()
            panel.title = "Finder から追加するショートカット"
            panel.message = "ホームの「ライブラリ」内の「Services」に保存します。Services がない場合は「新規フォルダ」で作成してください。"
            panel.directoryURL = destination.deletingLastPathComponent()
            panel.nameFieldStringValue = destination.lastPathComponent
            panel.allowedContentTypes = [.init(filenameExtension: "workflow")!]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { throw CocoaError(.userCancelled) }
            defer { url.stopAccessingSecurityScopedResource() }
            guard url.standardizedFileURL.path == destination.standardizedFileURL.path else {
                throw SetupError.wrongDestination
            }
            if FileManager.default.fileExists(atPath: url.path) {
                // A lost bookmark can be restored only for the exact service we created.
                do {
                    try workflow.update(at: url, hotKey: hotKey)
                } catch FinderWorkflow.Error.helperMoved {
                    try workflow.relocate(at: url)
                    try workflow.update(at: url, hotKey: hotKey)
                }
            } else {
                try workflow.install(at: url, hotKey: hotKey)
            }
            do {
                preferences.finderServiceBookmark = try url.bookmarkData(options: .withSecurityScope)
            } catch {
                state = .needsRepair
                NSUpdateDynamicServices()
                throw SetupError.bookmark
            }
        }
        state = .installed(hotKey)
        NSUpdateDynamicServices()
    }

    enum SetupError: LocalizedError {
        case conflict, wrongDestination, unavailable, bookmark
        var errorDescription: String? {
            switch self {
            case .conflict: "表示用と Finder 用には別のキーを設定してください。"
            case .wrongDestination: "ファイル名を変えず、ホームの「ライブラリ」内の「Services」に保存してください。"
            case .unavailable: "このキーは登録できません。ほかの組み合わせを押してください。"
            case .bookmark: "サービスは保存しましたが、次回の編集権限を保存できませんでした。「一般」から再設定してください。"
            }
        }
    }
}
