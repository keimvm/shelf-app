import Foundation

/// Something that did not work: what it was about, if known, and what to do next.
struct ShelfNotice: Equatable {
    /// Read out before the text, which does not say where it came from.
    let source: String
    var title: String?
    var names: [String] = []
    let message: String
}

extension ShelfNotice {
    init(_ failure: PromiseStatus.Failure) {
        let unnamed = failure.unnamed == 0 ? [] : ["名前を確認できないファイル \(failure.unnamed)件"]
        let message = switch failure.cause {
        case .notReceived: "届きませんでした。元のアプリからもう一度ドラッグしてください"
        case .notSaved(.full): "Mac の空き容量が足りず、保存できませんでした。空きを作り、もう一度ドラッグしてください"
        case .notSaved: "保存できませんでした。もう一度ドラッグしてください"
        }
        self.init(source: "ファイルの受信状況", title: (unnamed + failure.names).joined(separator: "、"),
                  names: failure.names, message: message)
    }

    init(_ error: InboundReader.PasteError) {
        let message = switch error {
        case .empty: "ペーストする内容がありません。コピーしてからもう一度試してください"
        case .multiple: "複数の項目は追加できません。1件ずつコピーしてください"
        case .file: "ファイルはペーストできません。シェルフにドラッグしてください"
        case .link: "Web リンクではありません。http か https のリンクをコピーしてください"
        case .unsupported: "この形式は追加できません。テキスト、画像、Web リンクのどれかをコピーしてください"
        case .concealed: "コピー元が保護した内容は追加できません。使う場所に直接ペーストしてください"
        case .unavailable: "クリップボードを読み取れませんでした。コピーし直してからペーストしてください"
        case .saveFailed(.full): "Mac の空き容量が足りず、追加できませんでした。空きを作り、もう一度ペーストしてください"
        case .saveFailed: "一時ファイルを保存できず、追加できませんでした。もう一度ペーストしてください"
        }
        self.init(source: "ペーストの結果", message: message)
    }

    /// A drop that was refused because its contents could not be saved.
    init(refusedDrop reason: WriteFailure) {
        self.init(source: "ドロップの結果", message: reason == .full
            ? "Mac の空き容量が足りず、追加できませんでした。空きを作り、もう一度ドラッグしてください"
            : "一時ファイルを保存できず、追加できませんでした。もう一度ドラッグしてください")
    }

    /// Everything stays where it is then.
    init(failedToRegister reason: WriteFailure) {
        self.init(source: "作業場の登録の結果", message: reason == .full
            ? "Mac の空き容量が足りず、作業場にできませんでした。空きを作り、もう一度試してください"
            : "一時ファイルを移せず、作業場にできませんでした。もう一度試してください")
    }

    /// Everything stays where it is then, too.
    init(failedToMove reason: WriteFailure) {
        self.init(source: "別の作業場に移した結果", message: reason == .full
            ? "Mac の空き容量が足りず、移せませんでした。空きを作り、もう一度試してください"
            : "一時ファイルを移せず、項目はそのまま残っています。もう一度試してください")
    }

    init(failedToCopy reason: WriteFailure) {
        self.init(source: "別の猫に追加した結果", message: reason == .full
            ? "Mac の空き容量が足りず、追加できませんでした。空きを作り、もう一度試してください"
            : "ファイルを保存できず、追加できませんでした。もう一度試してください")
    }

    /// The app will try again before quitting.
    init(failedToSaveWorkspaces reason: WriteFailure) {
        self.init(source: "作業場の保存の結果", message: reason == .full
            ? "Mac の空き容量が足りず、作業場の変更を保存できません。Okineko を終了する前に空きを作ってください"
            : "作業場の変更を保存できません。このまま Okineko を終了すると、変更が失われることがあります")
    }

    static let unreadWorkspaces = ShelfNotice(
        source: "作業場の読み込みの結果",
        message: "前回までの作業場の一覧を読み込めませんでした。記録と中身は消さずに残してあります")

    /// macOS cannot be told to give up, so the file still opens when the server answers.
    init(waitingToOpen name: String) {
        self.init(source: "原本を開く操作の結果", title: name, names: [name],
                  message: "サーバーの応答を待っています。応答があれば開きます")
    }

    init(failedToOpen name: String) {
        self.init(source: "原本を開く操作の結果", title: name, names: [name],
                  message: "開けませんでした。右クリックで Finder に表示し、そこから開いてください")
    }

    init(failedToPreview name: String) {
        self.init(source: "クイックルックの結果", title: name, names: [name],
                  message: "プレビューを表示できませんでした。もう一度試すか、Finder に表示して確かめてください")
    }

    /// The destination may have got nothing, or something else than the original.
    init(unconfirmed names: [String]) {
        self.init(source: "ドラッグの結果", title: names.joined(separator: "、"), names: names,
                  message: "\(names.count)件は渡せたか未確認です。渡し先の内容を確かめてから、もう一度ドラッグしてください")
    }

    /// `canRetry` is false once the shelf no longer shows the result that failed.
    init(_ failure: ResultTransfers.Failure, canRetry: Bool) {
        let next = switch (failure.reason, canRetry) {
        case (.full, true): "空きを作るか、別の場所にドラッグしてください"
        case (.full, false): "空きを作り、もう一度作ってドラッグしてください"
        case (.other, true): "もう一度ドラッグするか、別のフォルダを試してください"
        case (_, true): "別のフォルダにドラッグしてください"
        case (_, false): "もう一度作り、別のフォルダにドラッグしてください"
        }
        self.init(source: "ファイルの転送結果", title: canRetry ? failure.name : "前に作った \(failure.name)",
                  names: [failure.name], message: "\(failure.reason.atDestination)。\(next)")
    }
}

extension WriteFailure {
    var atDestination: String {
        switch self {
        case .full: "渡し先の空き容量が足りません"
        case .refused: "渡し先のフォルダに書き込めません"
        case .exists: "渡し先に同じ名前の項目があります"
        case .other: "渡し先に書き込めませんでした"
        }
    }
}
