/// A snapshot for both sizes of the cat and its shelf. The items, the notices and the result are never stored a second time.
struct CatStatus {
    let name: String
    let isWorkspace: Bool
    let items: [ShelfItem]
    let keepsItems: Bool
    let pending: Int
    let failed: Int
    let notices: [ShelfNotice]
    /// What the button for it is about, while it is shown.
    let undoCount: Int
    let result: CatResult?

    var availableCount: Int { items.count(where: \.isAvailable) }
    var hasProblem: Bool { !notices.isEmpty }
    var isUnused: Bool { items.isEmpty && pending == 0 && !hasProblem }
    var title: String { isWorkspace ? "作業場「\(name)」" : name }

    var reception: String {
        switch (pending, failed) {
        case (0, 0): ""
        case (0, _): "受信完了・失敗 \(failed)件"
        case (_, 0): "受信待ち \(pending)件"
        default: "受信待ち \(pending)件・失敗 \(failed)件"
        }
    }
}
