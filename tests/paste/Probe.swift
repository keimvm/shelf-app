import AppKit

enum Input: Equatable {
    case text(String)
    case web(String)
}

@MainActor
final class Probe {
    private let board: () -> NSPasteboard
    private(set) var attempts = 0
    private(set) var queries = 0
    private(set) var outside = 0
    private(set) var accepted = 0
    private(set) var selected = false
    private(set) var moves = 0
    private var pasting = false
    var onQuery: ((String) -> Void)?

    init(board: @escaping () -> NSPasteboard) {
        self.board = board
    }

    var summary: String {
        "attempts=\(attempts) queries=\(queries) outside=\(outside) accepted=\(accepted) moves=\(moves)"
    }

    func hover() { moves += 1 }
    func select() { selected.toggle() }

    func copyBody() -> Bool {
        selected && write([item([.string: Sample.body])], to: board())
    }

    func paste() -> Input? {
        guard !pasting else { return nil }
        attempts += 1
        pasting = true
        defer { pasting = false }
        guard let input = read() else { return nil }
        guard input == .text(Sample.body) || input == .web(Sample.link) else { return nil }
        accepted += 1
        return input
    }

    private func query<T>(_ name: String, _ get: () -> T) -> T {
        queries += 1
        if !pasting { outside += 1 }
        onQuery?(name)
        return get()
    }

    func read() -> Input? {
        guard let items = query("items", { board().pasteboardItems }) else {
            report("paste items=nil")
            return nil
        }
        guard !items.isEmpty else {
            report("paste items=0")
            return nil
        }
        let itemTypes = items.map { item in query("types") { item.types } }
        let boardTypes = query("boardTypes") { board().types }
        let summary = fileTypeSummary(board: boardTypes, items: itemTypes)
        report("paste \(summary) string=\(itemTypes.contains { $0.contains(.string) })")
        guard items.count == 1, let boardTypes, !boardTypes.contains(.fileURL) else { return nil }
        let item = items[0]
        let types = Set(itemTypes[0])
        guard types.isSubset(of: [.string, .URL, TypeID("public.url-name")]) else { return nil }
        if types.contains(.URL) {
            guard let string = query("value", { item.string(forType: .URL) }),
                  let url = URL(string: string, encodingInvalidCharacters: false),
                  ["http", "https"].contains(url.scheme?.lowercased()),
                  url.host()?.isEmpty == false else { return nil }
            return .web(string)
        }
        guard types.contains(.string) else { return nil }
        guard let text = query("value", { item.string(forType: .string) }) else {
            report("paste string=nil")
            return nil
        }
        guard !text.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("file:")
        else { return nil }
        return .text(text)
    }
}
