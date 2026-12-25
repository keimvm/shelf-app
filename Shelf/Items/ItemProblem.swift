/// Why an item cannot be used now, and what brings it back (F10).
///
/// The words say only what was found out. A file that cannot be found may have been deleted, but nothing shows that.
enum ItemProblem: Error, Equatable, Sendable {
    /// In a Trash folder. It works again once it is put back.
    case trashed
    /// Its disk or server is not mounted.
    case disconnected
    /// Its disk or server has not answered yet.
    case unanswered
    /// There is a file at its last place, but nothing shows that it is the original.
    case unverified
    /// It cannot be found, and nothing is at its last place.
    case missing
    /// Found, but it cannot be read. That is also so beyond the number of originals that macOS gives access to at a
    /// time (verification.md §64), which cannot be told from other causes.
    case unreadable
    /// A file this app wrote is gone or was replaced.
    case temporaryMissing

    /// Short enough for the smallest card.
    var title: String {
        switch self {
        case .trashed: "ゴミ箱の中"
        case .disconnected: "接続待ち"
        case .unanswered: "応答待ち"
        case .unverified: "置き直しが必要"
        case .missing, .temporaryMissing: "見つかりません"
        case .unreadable: "読み取れません"
        }
    }

    var advice: String {
        switch self {
        case .trashed: "原本はゴミ箱にあります。Finder で元に戻すと使えます。"
        case .disconnected: "保存先のディスクかサーバーに接続し、シェルフにポインタを重ねてください。"
        case .unanswered: "保存先がまだ応答していません。応答すると使えるようになります。"
        case .unverified: "元の場所のファイルが同じ原本か確認できません。内容を確かめて、シェルフに置き直してください。"
        case .missing: "原本の場所を確認できません。Finder で探し、シェルフに置き直してください。"
        case .unreadable: "原本を読み取れません。Finder で開けるか確かめ、開ける場合はシェルフに置き直してください。数百件以上あるときは、先に減らしてください。"
        case .temporaryMissing: "一時ファイルを確認できません。必要なら、もう一度シェルフに追加してください。"
        }
    }
}
