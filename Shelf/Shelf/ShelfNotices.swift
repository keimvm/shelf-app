import AppKit

/// Something that did not work: what it was about, if known, and what to do next.
struct ShelfNotice: Equatable {
    /// Read out before the text, which does not say where it came from.
    let source: String
    var title: String?
    var names: [String] = []
    let message: String
}

extension ShelfNotice {
    init(_ failure: InboundReader.PromiseStatus.Failure) {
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
        case .unsupported: "この形式は追加できません。テキストか Web リンクをコピーしてください"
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

    /// The app will try again before quitting.
    init(failedToSaveWorkspaces reason: WriteFailure) {
        self.init(source: "作業場の保存の結果", message: reason == .full
            ? "Mac の空き容量が足りず、作業場の変更を保存できません。Okineko を終了する前に空きを作ってください"
            : "作業場の変更を保存できません。このまま Okineko を終了すると、変更が失われることがあります")
    }

    static let unreadWorkspaces = ShelfNotice(
        source: "作業場の読み込みの結果",
        message: "前回までの作業場の一覧を読み込めませんでした。記録と中身は消さずに残してあります")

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

/// One notice, with a symbol that tells it from a success without its color.
final class ShelfNoticeRow: NSStackView {
    init(_ notice: ShelfNotice, width: CGFloat, size: CGFloat = NSFont.smallSystemFontSize) {
        super.init(frame: .zero)
        let symbol = settingsIcon("exclamationmark.triangle.fill", color: .shelfAlert, size: size)
        symbol.unregisterDraggedTypes()
        symbol.heightAnchor.constraint(equalToConstant: ceil(size * 1.3)).isActive = true
        let text = NSStackView.column([], spacing: 1)
        if let title = notice.title {
            let label = settingsLabel(title.singleLineFilename, size: size, weight: .semibold, color: .shelfAlert)
            // The end of a single name tells it from its neighbors. In a list the first name should stay whole.
            label.lineBreakMode = notice.names.count == 1 ? .byTruncatingMiddle : .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let shown = notice.names.prefix(20)
            let rest = notice.names.count - shown.count
            label.toolTip = notice.names.isEmpty ? nil : (shown + (rest > 0 ? ["ほか \(rest)件"] : [])).joined(separator: "\n")
            label.setAccessibilityLabel(notice.source)
            text.addArrangedSubview(label)
        }
        let message = NSTextField(wrappingLabelWithString: notice.message)
        message.font = .systemFont(ofSize: size, weight: .medium)
        message.isSelectable = false
        message.preferredMaxLayoutWidth = width - symbol.fittingSize.width - 6
        // Next to a short title the text would be cut off.
        message.setContentCompressionResistancePriority(.required, for: .horizontal)
        message.setAccessibilityLabel(notice.source)
        text.addArrangedSubview(message)
        alignment = .top
        spacing = 6
        addArrangedSubview(symbol)
        addArrangedSubview(text)
        widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        for stack in [self, text] { stack.setHuggingPriority(.defaultHigh, for: .horizontal) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The reception status and the notices, between the handle and the cards.
final class ShelfNotices: NSStackView {
    private static let padding: CGFloat = 10
    private let backing = BackedStack()
    private let status = NSStackView.row([], spacing: 4)
    private let progress = ProgressMark()
    private let reception = NSTextField(labelWithString: "")
    private var notices: [ShelfNotice] = []
    private var textWidth: CGFloat = 0

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        setHuggingPriority(.required, for: .vertical)
        backing.radius = 10
        backing.orientation = .vertical
        backing.spacing = 6
        backing.setHuggingPriority(.required, for: .vertical)
        backing.setHuggingPriority(.defaultHigh, for: .horizontal)
        reception.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        reception.textColor = .shelfSecondary
        reception.setAccessibilityElement(true)
        reception.setAccessibilityLabel("ファイルの受信状況")
        status.addArrangedSubview(progress)
        status.addArrangedSubview(reception)
        status.isHidden = true
        backing.addArrangedSubview(status)
        addArrangedSubview(backing)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The height that the shelf has no room for.
    func overflow(besides strip: NSScrollView) -> CGFloat {
        guard !isHidden else { return 0 }
        // The status fits above the cards, unless a scroll bar that always shows takes its room.
        let room = strip.scrollerStyle == .legacy ? 0 : progress.fittingSize.height
        return max(0, fittingSize.height - room)
    }

    func show(reception text: String, isReceiving: Bool, notices: [ShelfNotice], width: CGFloat) {
        reception.stringValue = text
        progress.isHidden = !isReceiving
        status.isHidden = text.isEmpty
        isHidden = text.isEmpty && notices.isEmpty
        guard notices != self.notices || width != textWidth else { return }
        self.notices = notices
        textWidth = width
        backing.arrangedSubviews.filter { $0 !== status }.forEach { $0.removeFromSuperview() }
        backing.edgeInsets = NSEdgeInsets(top: notices.isEmpty ? 0 : 6, left: Self.padding, bottom: notices.isEmpty ? 0 : 6, right: Self.padding)
        // On a wide shelf a line this long would be hard to read.
        for notice in notices { backing.addArrangedSubview(ShelfNoticeRow(notice, width: min(width, 460) - Self.padding * 2)) }
    }
}
