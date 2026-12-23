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

/// The reception status and the notices, between the handle and the cards.
final class ShelfNotices: NSStackView {
    private let reception = NSTextField(labelWithString: "")
    private var notices: [ShelfNotice] = []
    private var textWidth: CGFloat = 0

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 6
        setHuggingPriority(.required, for: .vertical)
        reception.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        reception.textColor = .secondaryLabelColor
        reception.alignment = .center
        reception.setAccessibilityElement(true)
        reception.setAccessibilityLabel("ファイルの受信状況")
        reception.isHidden = true
        addRow(reception)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The height that the shelf has no room for.
    func overflow(besides strip: NSScrollView) -> CGFloat {
        guard !isHidden else { return 0 }
        // One line fits above the cards, unless a scroll bar that always shows takes its room.
        let room = strip.scrollerStyle == .legacy ? 0 : reception.intrinsicContentSize.height
        return max(0, fittingSize.height - room)
    }

    func show(reception status: String, notices: [ShelfNotice], width: CGFloat) {
        reception.stringValue = status
        reception.isHidden = status.isEmpty
        isHidden = status.isEmpty && notices.isEmpty
        guard notices != self.notices || width != textWidth else { return }
        self.notices = notices
        textWidth = width
        arrangedSubviews.filter { $0 !== reception }.forEach { $0.removeFromSuperview() }
        notices.forEach { addRow(row(for: $0)) }
    }

    private func row(for notice: ShelfNotice) -> NSView {
        let row = NSStackView.column([], spacing: 1, alignment: .centerX)
        if let title = notice.title {
            let label = settingsLabel(title.singleLineFilename, size: NSFont.smallSystemFontSize, weight: .semibold, color: .systemRed)
            label.alignment = .center
            // The end of a single name tells it from its neighbors. In a list the first name should stay whole.
            label.lineBreakMode = notice.names.count == 1 ? .byTruncatingMiddle : .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let shown = notice.names.prefix(20)
            let rest = notice.names.count - shown.count
            label.toolTip = notice.names.isEmpty ? nil : (shown + (rest > 0 ? ["ほか \(rest)件"] : [])).joined(separator: "\n")
            label.setAccessibilityLabel(notice.source)
            row.addRow(label)
        }
        let message = NSTextField(wrappingLabelWithString: notice.message)
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        message.alignment = .center
        message.isSelectable = false
        message.preferredMaxLayoutWidth = textWidth
        message.setAccessibilityLabel(notice.source)
        row.addRow(message)
        return row
    }
}
