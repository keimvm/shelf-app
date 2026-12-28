import WebKit

/// Quick Look is a read-only surface. Even dragging over WebKit can make it ask for the pasteboard.
private final class PreviewWebView: WKWebView {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }
    override func rightMouseDown(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// One visit to one HTML, XHTML or SVG file. Switching files discards the entire web view and its data store.
final class WebPreview: NSView, WKNavigationDelegate {
    private let page: WebPreviewFile
    private let source: WebPreviewSource
    private var loading: Task<Void, Never>?
    private var timeout: DispatchWorkItem?
    private var resourceTimeout: DispatchWorkItem?
    private var began = false
    private var needsPermission = false
    private var openingLink = false
    private(set) var webView: WKWebView?
    private let message = NSTextField(wrappingLabelWithString: "読み込み中…")
    private static let notice = "JavaScript とネット上の素材は読み込みません。"
    private let note = NSTextField(wrappingLabelWithString: WebPreview.notice)
    private(set) lazy var allow = ShelfButton("フォルダを許可…", radius: 7, target: self, action: #selector(ask))
    private let body = NSView()
    private var chooser: NSOpenPanel?
    var onAllow: ((PreviewFolder) -> Void)?
    var onLink: ((URL) -> Void)?

    init(frame: NSRect, page: WebPreviewFile, folders: [PreviewFolder], clock: MainClock = MainClock()) {
        self.page = page
        source = WebPreviewSource(page: page, folders: folders)
        super.init(frame: frame)
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        body.addSubview(message)
        message.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            message.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -32),
        ])
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        allow.isHidden = true
        allow.toolTip = "このファイルの画像、スタイルシート、フォントを読み取れるようにします"
        allow.setContentCompressionResistancePriority(.required, for: .horizontal)
        let footer = NSStackView.row([note, NSView(), allow])
        footer.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        let stack = NSStackView.column([], spacing: 0)
        stack.addRow(body)
        stack.addRow(footer)
        embed(stack)

        source.onLink = { [weak self] url in self?.follow(url) }
        source.onFailure = { [weak self] failure, isPage in
            self?.report(failure, isPage: isPage)
        }
        resourceTimeout = clock.after(4) { [weak source] in source?.expireResources() }
        timeout = clock.after(6) { [weak self] in self?.fail("表示に時間がかかりすぎたため中止しました。") }
        loading = Task { [weak self, source] in
            do {
                let configuration = try await source.configuration()
                guard let self, !Task.isCancelled else { return }
                let web = PreviewWebView(frame: body.bounds, configuration: configuration)
                web.allowsLinkPreview = false
                web.navigationDelegate = self
                webView = web
                body.embed(web)
                web.isHidden = true
                web.load(URLRequest(url: page.url))
            } catch {
                if !Task.isCancelled { self?.fail("表示の準備ができませんでした。") }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func stop() {
        timeout?.cancel()
        resourceTimeout?.cancel()
        loading?.cancel()
        source.stop()
        chooser?.cancel(nil)
        chooser = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        onAllow = nil
        onLink = nil
    }

    private func explain(_ text: String) {
        note.stringValue = text + "\n" + Self.notice
    }

    private func report(_ failure: WebPreviewFile.Failure, isPage: Bool) {
        if isPage {
            switch failure {
            case .empty: fail("ファイルは空です。")
            case .tooLarge: fail("24 MiB を超えるファイルは表示できません。")
            default: fail("表示できませんでした。")
            }
        } else if failure == .needsPermission {
            needsPermission = true
            explain("一部の素材を読み取るにはフォルダの許可が必要です。")
            // A sheet must never be dismissed by a loading timeout.
            allow.isHidden = webView?.isHidden != false
        } else if !needsPermission {
            explain(failure == .noPersistentAccess
                ? "この場所ではフォルダの許可を保存できません。"
                : "一部の画像やスタイルなどを表示できませんでした。")
        }
    }

    private func fail(_ reason: String) {
        stop()
        allow.isHidden = true
        note.stringValue = Self.notice
        message.isHidden = false
        message.stringValue = reason + "\n" + (page.item.original == nil
            ? "Finder にコピーしてから開いてください。" : "上のボタンで原本を開いてください。")
    }

    func follow(_ url: URL?) {
        guard !openingLink, let onLink else { return }
        guard let url else { return linkFailed() }
        openingLink = true
        onLink(url)
    }

    func linkFailed() {
        openingLink = false
        explain("リンクを開けませんでした。URL と既定のブラウザを確認してください。")
    }

    @objc private func ask() {
        guard let window, chooser == nil, page.item.original != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.directoryURL = page.item.url.deletingLastPathComponent()
        panel.prompt = "許可"
        panel.message = "このファイルを含むフォルダを選んでください。次回からも画像、スタイルシート、フォントを読み取ります。許可は設定で取り消せます。"
        chooser = panel
        panel.beginSheetModal(for: window) { [weak self, page] response in
            self?.chooser = nil
            guard response == .OK, let url = panel.url else { return }
            self?.allow.isEnabled = false
            // The panel's implicit access can include writing. Keep only a read-only bookmark.
            VolumeQueues.makeQueue().async { [weak self] in
                let folder = try? PreviewFolder(url, for: page.item)
                url.stopAccessingSecurityScopedResource()
                DispatchQueue.main.async { [weak self] in
                    guard let self, let onAllow else { return }
                    if let folder { return onAllow(folder) }
                    allow.isEnabled = true
                    explain("許可を保存できませんでした。ファイルの場所とフォルダを確認してください。")
                }
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !began, self.webView === webView, action.targetFrame?.isMainFrame == true,
              action.request.url == page.url, action.navigationType == .other else { return .cancel }
        began = true
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Loading can finish before layout. Keep the timeout until the renderer has answered.
        webView.evaluateJavaScript("document.documentElement.getBoundingClientRect().height", in: nil,
                                   in: .defaultClient) { [weak self, weak webView] result in
            guard let self, let webView, self.webView === webView else { return }
            guard case .success = result else { return fail("表示できませんでした。") }
            timeout?.cancel()
            resourceTimeout?.cancel()
            message.isHidden = true
            webView.isHidden = false
            allow.isHidden = !needsPermission
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if self.webView === webView { fail("表示できませんでした。") }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if self.webView === webView { fail("表示できませんでした。") }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if self.webView === webView { fail("表示できませんでした。") }
    }
}
